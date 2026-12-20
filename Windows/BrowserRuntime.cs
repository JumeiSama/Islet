using System.Diagnostics;
using System.Net;
using System.Net.Sockets;
using System.Text;
using System.Text.Json;
using System.Text.Json.Nodes;
using System.Text.RegularExpressions;
using Microsoft.Win32.SafeHandles;

namespace Islet.Windows;

internal sealed class BrowserRuntime : IDisposable
{
    private readonly ProxyService proxies;
    private readonly Func<string, string?> resolve;
    private readonly Action changed;
    private readonly object gate = new();
    private readonly Dictionary<string, Session> sessions = new(StringComparer.OrdinalIgnoreCase);
    private bool disposed;

    // 每个环境只有一个负责创建和回收资源的任务。停止只发出取消信号，
    // 不并发释放 Process，也不会让旧的退出通知误关同一 ID 的新实例。
    private sealed class Session
    {
        public readonly CancellationTokenSource Stop = new();
        public readonly TaskCompletionSource Ready = new(TaskCreationOptions.RunContinuationsAsynchronously);
        public Task Lifetime = Task.CompletedTask;
        public SafeFileHandle? Windows;
    }

    public BrowserRuntime(ProxyService proxies, Func<string, string?> resolve, Action changed)
    {
        this.proxies = proxies;
        this.resolve = resolve;
        this.changed = changed;
    }

    public bool Running(string id)
    {
        // 启动中和回收中也要禁止删除、修改或再次打开同一个环境。
        lock (gate) return sessions.ContainsKey(id);
    }

    public Task StartAsync(Profile profile, string? overrideUrl = null)
    {
        lock (gate)
        {
            ObjectDisposedException.ThrowIf(disposed, this);
            if (sessions.TryGetValue(profile.Id, out var existing))
                return existing.Stop.IsCancellationRequested
                    ? Task.FromException(new InvalidOperationException("此环境正在停止。"))
                    : existing.Ready.Task;
            var session = new Session();
            sessions.Add(profile.Id, session);
            session.Lifetime = Task.Run(() => RunAsync(profile, overrideUrl, session));
            return session.Ready.Task;
        }
    }

    private void Notify()
    {
        // 窗口关闭时 DispatcherQueue 可能已停止，UI 通知失败不能打断进程回收。
        try { changed(); }
        catch (Exception error) { Debug.WriteLine(error.GetType().Name); }
    }

    private async Task RunAsync(Profile p, string? url, Session session)
    {
        var token = session.Stop.Token;
        Process? browser = null, proxy = null;
        SafeFileHandle? browserJob = null, proxyJob = null;
        string? temporary = null;
        FileStream? lease = null;
        Exception? failure = null;
        try
        {
            Notify();
            token.ThrowIfCancellationRequested();
            string? exe = resolve(p.Browser);
            if (string.IsNullOrEmpty(exe) || !Path.IsPathFullyQualified(exe) || !File.Exists(exe))
                throw new FileNotFoundException($"未找到 {p.Browser}，请先安装浏览器或内核。");
            string directory = ProfileDirectory(p.Id);
            lease = LockDirectory(directory);
            int? port = null;
            if (!string.IsNullOrEmpty(p.ProxyId))
            {
                temporary = CheckedDirectory(Path.Combine(CheckedDirectory(Path.Combine(Paths.Root, "Runtime")),
                    Guid.NewGuid().ToString("N")));
                port = FreePort();
                proxy = await proxies.StartAsync(p.ProxyId, port.Value, temporary);
                proxyJob = Win32.Track(proxy);
                var timer = Stopwatch.StartNew();
                while (!Listening(proxy, port.Value))
                {
                    if (proxy.HasExited || timer.Elapsed.TotalSeconds >= 8)
                        throw new InvalidOperationException("代理未在本机指定端口监听，已取消启动。");
                    await Task.Delay(80, token);
                }
            }

            token.ThrowIfCancellationRequested();
            var start = Prepare(p, exe, directory, url, port);
            if (proxy != null && !Listening(proxy, port!.Value))
                throw new InvalidOperationException("代理监听已失效，已取消启动。");
            token.ThrowIfCancellationRequested();
            browser = Process.Start(start) ?? throw new InvalidOperationException("无法启动浏览器。");
            browserJob = Win32.Track(browser);
            // 立即退出通常表示参数无效、环境被占用或内核启动失败。
            var exited = browser.WaitForExitAsync();
            if (await Task.WhenAny(exited, Task.Delay(350, token)) == exited)
                throw new InvalidOperationException($"浏览器过早退出，退出码 {browser.ExitCode}。");
            token.ThrowIfCancellationRequested();
            if (proxy != null && !Listening(proxy, port!.Value))
                throw new InvalidOperationException("代理在浏览器启动期间退出。");
            lock (gate) session.Windows = browserJob;
            session.Ready.TrySetResult();
            Notify();

            // 同时观察端口与进程。即使代理进程仍活着，监听消失也要结束该环境。
            if (proxy == null) await exited.WaitAsync(token);
            else
            {
                var proxyExit = proxy.WaitForExitAsync();
                while (!token.IsCancellationRequested)
                {
                    var done = await Task.WhenAny(exited, proxyExit, Task.Delay(1000, token));
                    if (done != exited && done != proxyExit && Listening(proxy, port!.Value)) continue;
                    break;
                }
            }
        }
        catch (Exception error) { failure = error; }
        finally
        {
            lock (gate)
            {
                session.Windows = null;
                session.Stop.Cancel();
            }
            // 先让浏览器保存资料，最后才撤销代理。任一阶段失败都不能跳过后续回收。
            try { await FinishAsync(browser, browserJob, true); }
            catch (Exception error) { failure ??= error; }
            try { await FinishAsync(proxy, proxyJob, false); }
            catch (Exception error) { failure ??= error; }
            try { if (temporary != null) await RemoveTemporaryAsync(temporary); }
            catch (Exception error) { failure ??= error; }
            try { lease?.Dispose(); }
            catch (Exception error) { failure ??= error; }
            lock (gate) sessions.Remove(p.Id);
            session.Stop.Dispose();
            if (session.Ready.Task.IsCompletedSuccessfully && failure is not null and not OperationCanceledException)
                Debug.WriteLine($"环境回收异常：{failure.GetType().Name}");
            if (failure is OperationCanceledException) session.Ready.TrySetCanceled();
            else if (failure != null) session.Ready.TrySetException(failure);
            else session.Ready.TrySetCanceled();
            Notify();
        }
    }

    private static bool Listening(Process proxy, int port) =>
        !proxy.HasExited && Win32.OwnsListener(proxy.Id, port) && !proxy.HasExited;

    private static int FreePort()
    {
        // 交给系统分配动态端口。释放后仍须使用进程归属再次校验。
        using var listener = new TcpListener(IPAddress.Loopback, 0) { ExclusiveAddressUse = true };
        listener.Start();
        return ((IPEndPoint)listener.LocalEndpoint).Port;
    }

    private static async Task FinishAsync(Process? process, SafeFileHandle? job, bool graceful)
    {
        if (process == null) return;
        using (process)
        {
            try
            {
                if (graceful && job != null && !process.HasExited)
                {
                    Win32.CloseWindows(job);
                    try { await process.WaitForExitAsync().WaitAsync(TimeSpan.FromSeconds(5)); }
                    catch (TimeoutException) { }
                }
            }
            finally
            {
                // 作业关闭时只终止其成员。若尚未成功加入作业，仅回收本次创建的进程树。
                job?.Dispose();
                if (job == null && !process.HasExited)
                {
                    try { process.Kill(entireProcessTree: true); }
                    catch (InvalidOperationException) when (process.HasExited) { }
                }
                await process.WaitForExitAsync().WaitAsync(TimeSpan.FromSeconds(4));
            }
        }
    }

    private static async Task RemoveTemporaryAsync(string path)
    {
        for (int i = 0; Directory.Exists(path); i++)
        {
            try { Directory.Delete(path, true); return; }
            catch (IOException) when (i < 5) { await Task.Delay(100 * (i + 1)); }
            catch (UnauthorizedAccessException) when (i < 5) { await Task.Delay(100 * (i + 1)); }
        }
    }

    public Task StopAsync(string id)
    {
        lock (gate)
        {
            if (!sessions.TryGetValue(id, out var session)) return Task.CompletedTask;
            session.Stop.Cancel();
            return session.Lifetime;
        }
    }

    public Task StopAllAsync()
    {
        lock (gate)
        {
            foreach (var session in sessions.Values) session.Stop.Cancel();
            return Task.WhenAll(sessions.Values.Select(s => s.Lifetime));
        }
    }

    public void Dispose()
    {
        lock (gate) disposed = true;
        // 会话始终在线程池运行，不依赖 WinUI 的消息循环继续执行清理。
        StopAllAsync().GetAwaiter().GetResult();
    }

    private SafeFileHandle WindowJob(string id) =>
        sessions.TryGetValue(id, out var session) && !session.Stop.IsCancellationRequested && session.Windows != null
            ? session.Windows : throw new InvalidOperationException("环境尚未启动或已关闭。");

    public void Focus(string id)
    {
        lock (gate) Win32.Focus(WindowJob(id));
    }

    public void SyncSize(string sourceId, IEnumerable<string> targetIds)
    {
        var ids = targetIds.Distinct(StringComparer.OrdinalIgnoreCase).ToArray();
        if (ids.Length == 0 || ids.Contains(sourceId, StringComparer.OrdinalIgnoreCase))
            throw new ArgumentException("请选择与源窗口不同的目标窗口。");
        lock (gate) Win32.SyncSize(WindowJob(sourceId), ids.Select(WindowJob));
    }

    private static void CheckLink(string path)
    {
        try
        {
            if ((File.GetAttributes(path) & FileAttributes.ReparsePoint) != 0)
                throw new IOException("环境目录或配置文件不能是链接。");
        }
        catch (FileNotFoundException) { }
    }

    private static string CheckedDirectory(string path)
    {
        CheckLink(path);
        Directory.CreateDirectory(path);
        CheckLink(path);
        return path;
    }

    private static string ProfileDirectory(string id)
    {
        if (!Regex.IsMatch(id, @"\A[A-Za-z0-9_-]+\z")) throw new InvalidDataException("环境 ID 无效。");
        var parent = CheckedDirectory(Path.Combine(CheckedDirectory(Paths.Root), "Profiles"));
        string expected = Path.GetFullPath(Path.Combine(parent, id));
        if (!expected.Equals(Path.GetFullPath(Paths.Data(id)), StringComparison.OrdinalIgnoreCase))
            throw new InvalidDataException("环境目录不匹配。");
        return CheckedDirectory(expected);
    }

    private static FileStream LockDirectory(string directory)
    {
        // 独占句柄随进程退出自动释放，避免把上次退出留下的空文件误判为运行中。
        var path = Path.Combine(directory, ".islet.lock");
        CheckLink(path);
        return new FileStream(path, FileMode.OpenOrCreate, FileAccess.ReadWrite, FileShare.None);
    }

    private static void AtomicWrite(string path, string content)
    {
        var temp = path + "." + Guid.NewGuid().ToString("N");
        try
        {
            File.WriteAllText(temp, content, new UTF8Encoding(false));
            File.Move(temp, path, true);
        }
        finally { File.Delete(temp); }
    }

    private static ProcessStartInfo Prepare(Profile p, string exe, string directory, string? url, int? port)
    {
        bool gecko = p.Browser is "Firefox" or "IsletGecko";
        if (!gecko && p.Browser is not ("Chrome" or "Edge" or "Brave" or "IsletChromium"))
            throw new InvalidDataException("未知浏览器。");
        if (port.HasValue != !string.IsNullOrEmpty(p.ProxyId) || port is < 1 or > 65535)
            throw new InvalidDataException("代理绑定与本地端口不匹配。");

        // 只允许普通网页、空白页与应用自带的本地检查页，防止把输入解释为启动开关。
        var local = new Uri(Path.Combine(AppContext.BaseDirectory, "inspect.html"));
        string page = string.IsNullOrWhiteSpace(url) ? p.Homepage : url;
        if (string.IsNullOrWhiteSpace(page)) page = "about:blank";
        if (!Uri.TryCreate(page, UriKind.Absolute, out var uri) ||
            !(uri.Scheme is "http" or "https" || page == "about:blank" ||
              (url != null && uri.IsFile && uri.LocalPath.Equals(local.LocalPath, StringComparison.OrdinalIgnoreCase))))
            throw new InvalidDataException("首页必须是有效的 HTTP 或 HTTPS 网址。");

        var start = new ProcessStartInfo(exe) { UseShellExecute = false, WorkingDirectory = Path.GetDirectoryName(exe)! };
        var args = start.ArgumentList;
        if (!string.IsNullOrEmpty(p.Size))
        {
            var dimensions = p.Size.Split('x');
            if (dimensions.Length != 2 || dimensions.Any(s => !Regex.IsMatch(s, @"\A[0-9]{1,5}\z") ||
                int.Parse(s) is < 1 or > 32768)) throw new InvalidDataException("窗口尺寸无效。");
            if (gecko)
            {
                args.Add("-width"); args.Add(dimensions[0]);
                args.Add("-height"); args.Add(dimensions[1]);
            }
            else args.Add("--window-size=" + string.Join(",", dimensions));
        }

        if (gecko)
        {
            WriteGecko(p, directory, port);
            args.Add("-no-remote");
            args.Add("-wait-for-browser");
            args.Add("-profile");
            args.Add(directory);
        }
        else
        {
            WriteChromium(p, directory);
            args.Add("--user-data-dir=" + directory);
            args.Add("--no-first-run");
            args.Add("--no-default-browser-check");
            args.Add("--disable-background-mode");
            args.Add("--disable-sync");
            if (!string.IsNullOrWhiteSpace(p.Language)) args.Add("--lang=" + p.Language);
            if (p.Theme == "dark") args.Add("--force-dark-mode");
            if (p.BlockWebGL) args.Add("--disable-webgl");
            if (p.Browser == "IsletChromium" && p.BlockOfflineAudio) args.Add("--disable-blink-features=IsletOfflineAudio");
            if (p.BlockNotifications) args.Add("--disable-notifications");
            // Chromium 仅限制非代理 UDP，不能据此声称完全关闭 WebRTC。
            if (p.BlockRTC || port != null) args.Add("--force-webrtc-ip-handling-policy=disable_non_proxied_udp");
            if (port != null)
            {
                args.Add($"--proxy-server=http://127.0.0.1:{port}");
                args.Add("--disable-quic");
            }
        }
        // 不改系统时区，不修改硬件并发数，也不安装页面脚本。
        args.Add(uri.AbsoluteUri);
        return start;
    }

    private static void WriteGecko(Profile p, string directory, int? port)
    {
        string parentLock = Path.Combine(directory, "parent.lock");
        CheckLink(parentLock);
        if (File.Exists(parentLock))
        {
            using var probe = File.Open(parentLock, FileMode.Open, FileAccess.Read, FileShare.None);
        }
        const string header = "// Islet managed preferences v1";
        string path = Path.Combine(directory, "user.js");
        CheckLink(path);
        if (File.Exists(path) && File.ReadLines(path).FirstOrDefault() != header)
            throw new IOException("发现非 Islet 管理的 user.js，已取消启动。");

        // 显式重置上一次的代理、端口和权限，避免 Firefox 从 prefs.js 恢复旧设置。
        var prefs = new Dictionary<string, object>
        {
            ["webgl.disabled"] = p.BlockWebGL,
            ["media.peerconnection.enabled"] = !p.BlockRTC && port == null,
            ["dom.webaudio.enabled"] = !p.BlockAudio,
            ["geo.enabled"] = !p.BlockLocation,
            ["dom.webnotifications.enabled"] = !p.BlockNotifications,
            ["layout.css.prefers-color-scheme.content-override"] = p.Theme switch { "dark" => 0, "light" => 1, _ => 2 },
            ["network.proxy.type"] = port == null ? 5 : 1,
            ["network.proxy.http"] = port == null ? "" : "127.0.0.1",
            ["network.proxy.ssl"] = port == null ? "" : "127.0.0.1",
            ["network.proxy.http_port"] = port ?? 0,
            ["network.proxy.ssl_port"] = port ?? 0,
            ["network.proxy.no_proxies_on"] = "",
            ["network.proxy.failover_direct"] = false,
            ["network.http.http3.enable"] = port == null,
            ["browser.shell.checkDefaultBrowser"] = false,
            ["browser.aboutwelcome.enabled"] = false
        };
        if (p.Browser == "IsletGecko") prefs["islet.privacy.blockOfflineAudio"] = p.BlockOfflineAudio;
        if (!string.IsNullOrWhiteSpace(p.Language)) prefs["intl.accept_languages"] = p.Language;
        var content = new StringBuilder().AppendLine(header);
        foreach (var (key, value) in prefs)
            content.AppendLine($"user_pref({JsonSerializer.Serialize(key)}, {JsonSerializer.Serialize(value)});");
        AtomicWrite(path, content.ToString());
    }

    private static void WriteChromium(Profile p, string directory)
    {
        // 只改本环境 Default 中的默认权限，保留扩展、站点例外等其他设置。
        // 格式错误时直接报错，禁止以空配置覆盖已有资料。
        var folder = CheckedDirectory(Path.Combine(directory, "Default"));
        var path = Path.Combine(folder, "Preferences");
        CheckLink(path);
        if (!File.Exists(path) && !p.BlockLocation && !p.BlockNotifications) return;
        var root = File.Exists(path) ? JsonNode.Parse(File.ReadAllText(path)) as JsonObject
            ?? throw new InvalidDataException("浏览器偏好文件格式无效。") : new JsonObject();
        if (!p.BlockLocation && !p.BlockNotifications && !root.ContainsKey("islet_previous_defaults")) return;
        var profile = (root["profile"] ??= new JsonObject()).AsObject();
        var defaults = (profile["default_content_setting_values"] ??= new JsonObject()).AsObject();
        // 记录原值，关闭限制后恢复原先选择，避免误删用户原有的拒绝设置。
        var saved = (root["islet_previous_defaults"] ??= new JsonObject()).AsObject();
        void Apply(string key, bool block)
        {
            if (block)
            {
                if (!saved.ContainsKey(key)) saved[key] = defaults[key]?.DeepClone();
                defaults[key] = 2;
            }
            else if (saved.TryGetPropertyValue(key, out var old))
            {
                if (old == null) defaults.Remove(key);
                else defaults[key] = old.DeepClone();
                saved.Remove(key);
            }
        }
        Apply("geolocation", p.BlockLocation);
        Apply("notifications", p.BlockNotifications);
        if (saved.Count == 0) root.Remove("islet_previous_defaults");
        AtomicWrite(path, root.ToJsonString());
    }

    public async Task SelfTestAsync()
    {
        // 测试不调用 resolve 或读取代理库，所有文件均位于一次性目录。
        string temp = Directory.CreateTempSubdirectory("Islet-Runtime-").FullName;
        try
        {
            using (LockDirectory(temp))
            {
                try
                {
                    using var duplicate = LockDirectory(temp);
                    throw new InvalidOperationException("环境独占锁自检失败。");
                }
                catch (IOException) { }
            }
            var exe = Path.Combine(temp, "test.exe");
            var p = new Profile { Browser = "Firefox", Size = "1280x800", Homepage = "about:blank",
                ProxyId = "test", BlockWebGL = true, BlockLocation = true, BlockRTC = true };
            int port = FreePort();
            var firefox = Prepare(p, exe, temp, null, port);
            string js = Path.Combine(temp, "user.js");
            if (!firefox.ArgumentList.Contains(temp) || !File.ReadAllText(js).Contains($"http_port\", {port});"))
                throw new InvalidDataException("Firefox 独立目录或端口自检失败。");
            p = p with { ProxyId = "" };
            Prepare(p, exe, temp, null, null);
            if (!File.ReadAllText(js).Contains("http_port\", 0);")) throw new InvalidDataException("代理重置失败。");
            p = p with { Browser = "Edge" };
            var preferences = Path.Combine(CheckedDirectory(Path.Combine(temp, "Default")), "Preferences");
            File.WriteAllText(preferences, """{"profile":{"keep":"test"}}""");
            var edge = Prepare(p, exe, temp, null, null);
            if (!edge.ArgumentList.Contains("--user-data-dir=" + temp) ||
                !File.ReadAllText(preferences).Contains("\"geolocation\":2"))
                throw new InvalidDataException("Chromium 独立配置自检失败。");
            Prepare(p with { BlockLocation = false }, exe, temp, null, null);
            if (File.ReadAllText(preferences).Contains("\"geolocation\":2") ||
                !File.ReadAllText(preferences).Contains("\"keep\":\"test\""))
                throw new InvalidDataException("权限重置失败。");

            if (!OperatingSystem.IsWindows()) return;
            using var listener = new TcpListener(IPAddress.Loopback, 0);
            listener.Start();
            int actual = ((IPEndPoint)listener.LocalEndpoint).Port;
            if (!Win32.OwnsListener(Environment.ProcessId, actual) || Win32.OwnsListener(-1, actual))
                throw new InvalidOperationException("本机监听进程归属自检失败。");
            // 只启动系统命令解释器，禁用 AutoRun 并保持输入管道打开，无需桌面或真实浏览器。
            var child = Process.Start(new ProcessStartInfo(Path.Combine(Environment.SystemDirectory, "cmd.exe"))
            {
                UseShellExecute = false, CreateNoWindow = true, RedirectStandardInput = true,
                WorkingDirectory = temp, ArgumentList = { "/d", "/q", "/k" }
            }) ?? throw new InvalidOperationException("自测子进程启动失败。");
            SafeFileHandle? job = null;
            try { job = Win32.Track(child); }
            finally { await FinishAsync(child, job, false); }
        }
        finally { await RemoveTemporaryAsync(temp); }
    }
}
