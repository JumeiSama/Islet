using System.Diagnostics;
using System.Globalization;
using System.IO;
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
            {
                if (existing.Stop.IsCancellationRequested)
                    return Task.FromException(new InvalidOperationException("此环境正在停止。"));
                // 两个按钮可能同时完成异步检查。已有任务并未打开后来的指定页面，
                // 不能让调用方误以为商店提醒已展示，或把地址传给其他浏览器进程。
                if (!string.IsNullOrWhiteSpace(overrideUrl))
                    return Task.FromException(new InvalidOperationException("请先停止此环境，再打开指定页面。"));
                return existing.Ready.Task;
            }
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
            // 先校验完整启动计划。无效的页面、语言或尺寸均不启动代理、不写偏好。
            int? port = string.IsNullOrEmpty(p.ProxyId) ? null : FreePort();
            var start = Prepare(p, exe, directory, url, port);
            token.ThrowIfCancellationRequested();
            if (port.HasValue)
            {
                temporary = CheckedDirectory(Path.Combine(CheckedDirectory(Path.Combine(Paths.Root, "Runtime")),
                    Guid.NewGuid().ToString("N")));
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
            // 只有在确认端口归属后才将临时端口写入 Gecko，写盘后再复核一次。
            WritePreferences(p, directory, port);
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

    private static string InspectionPage => new Uri(Path.Combine(AppContext.BaseDirectory, "inspect.html")).AbsoluteUri;

    private static string Destination(Profile p, string? overrideUrl)
    {
        // 内部页面只接受调用方明确要求的固定地址，不能由持久化首页指定。
        // 在 URI 规范化前逐字比较，避免路径折叠、转义、查询串或片段扩大白名单。
        string page = string.IsNullOrWhiteSpace(overrideUrl) ? p.Homepage : overrideUrl;
        if (string.IsNullOrWhiteSpace(page) || page == "about:blank") return "about:blank";
        if (!string.IsNullOrWhiteSpace(overrideUrl))
        {
            string? manager = p.Browser switch
            {
                "IsletGecko" or "Firefox" => "about:addons",
                "IsletChromium" or "Chrome" => "chrome://extensions/",
                "Edge" => "edge://extensions/",
                "Brave" => "brave://extensions/",
                _ => null
            };
            if (page == manager || page == InspectionPage) return page;
        }

        // 与 Swift 的首页校验一致。即使配置被手工修改，也不把凭据、控制字符、
        // 其他内部协议或任意文件路径传入浏览器命令行。
        if (page.Any(c => char.IsControl(c) || char.IsWhiteSpace(c) || c == '\\') ||
            !Uri.TryCreate(page, UriKind.Absolute, out var uri) || uri.Scheme is not ("http" or "https") ||
            uri.Host.Length == 0 || uri.UserInfo.Length != 0 || uri.Port is < 1 or > 65535)
            throw new InvalidDataException("只允许无账号密码的 HTTP(S) 地址、空白页或指定的浏览器管理页和检测页。");
        return uri.AbsoluteUri;
    }

    private static ProcessStartInfo Prepare(Profile p, string exe, string directory, string? url, int? port)
    {
        bool gecko = p.Browser is "Firefox" or "IsletGecko";
        if (!gecko && p.Browser is not ("Chrome" or "Edge" or "Brave" or "IsletChromium"))
            throw new InvalidDataException("未知浏览器。");
        if (port.HasValue != !string.IsNullOrEmpty(p.ProxyId) || port is < 1 or > 65535)
            throw new InvalidDataException("代理绑定与本地端口不匹配。");

        string page = Destination(p, url);
        // 语言会同时进入启动参数和浏览器偏好，沿用共享层的单一语言标签约束。
        if (!string.IsNullOrEmpty(p.Language) && !Regex.IsMatch(p.Language, @"\A[a-z]{2,3}-[A-Z]{2}\z"))
            throw new InvalidDataException("网页语言格式无效，请填写如 zh-CN 的语言标签。");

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
            args.Add("-no-remote");
            args.Add("-wait-for-browser");
            args.Add("-profile");
            args.Add(directory);
        }
        else
        {
            args.Add("--user-data-dir=" + directory);
            // 固定到写入站点权限的配置目录，避免浏览器记住的上次选择指向另一份配置。
            args.Add("--profile-directory=Default");
            args.Add("--no-first-run");
            args.Add("--no-default-browser-check");
            args.Add("--disable-default-apps");
            args.Add("--disable-background-mode");
            args.Add("--disable-sync");
            // 后台网络总开关也会影响扩展更新。只在本地检测时使用，保留
            // 常规浏览、官方商店以及从空白页进入管理界面时的更新能力。
            if (page == InspectionPage) args.Add("--disable-background-networking");
            if (!string.IsNullOrEmpty(p.Language))
            {
                args.Add("--lang=" + p.Language);
                args.Add("--accept-lang=" + p.Language + "," + p.Language.Split('-')[0]);
            }
            // 网页的颜色偏好和工具栏外观分别处理，跟随系统时不传覆盖参数。
            if (p.Theme == "dark") args.Add("--force-dark-mode");
            if (p.Theme is "dark" or "light")
                args.Add("--blink-settings=preferredColorScheme=" + (p.Theme == "dark" ? "0" : "1"));
            if (p.BlockWebGL) args.Add("--disable-webgl");
            else if (p.BlockWebGL2) args.Add("--disable-webgl2");
            if (p.BlockCanvas) args.Add("--disable-reading-from-canvas");
            if (p.BlockPrompts) args.Add("--deny-permission-prompts");
            if (p.Browser == "IsletChromium")
            {
                // Chromium 同名参数以后一个为准。合并成一个列表，防止后选项覆盖前选项。
                // 这些开关只限制接口，不能用来指定设备型号、容量或音频输出值。
                var features = new List<string>();
                if (p.BlockRendererInfo) features.Add("IsletRendererInfo");
                if (p.BlockDeviceMemory) features.Add("IsletDeviceMemory");
                if (p.BlockOfflineAudio) features.Add("IsletOfflineAudio");
                if (features.Count != 0) args.Add("--disable-blink-features=" + string.Join(",", features));
            }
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
        args.Add(page);
        return start;
    }

    private static void WritePreferences(Profile p, string directory, int? port)
    {
        if (p.Browser is "Firefox" or "IsletGecko") WriteGecko(p, directory, port);
        else WriteChromium(p, directory);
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
            ["webgl.enable-debug-renderer-info"] = false,
            // 媒体设备和 WebRTC 会共同影响 Gecko 中的设备访问权限，禁用媒体时同时
            // 关闭两条访问路径。取消勾选后恢复由代理与 WebRTC 开关共同决定的状态。
            ["media.peerconnection.enabled"] = !p.BlockRTC && !p.BlockMedia && port == null,
            ["media.navigator.enabled"] = !p.BlockMedia,
            ["dom.webgpu.enabled"] = !p.BlockWebGPU,
            ["privacy.fingerprintingProtection"] = true,
            ["privacy.fingerprintingProtection.overrides"] = p.BlockCanvas
                ? "+CanvasImageExtractionPrompt,+CanvasExtractionBeforeUserInputIsBlocked,+CanvasExtractionFromThirdPartiesIsBlocked"
                : "",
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
            // 避免页面尚未访问就预先解析域名或拉取下一个链接。
            ["network.dns.disablePrefetch"] = true,
            ["network.prefetch-next"] = false,
            ["network.http.http3.enable"] = port == null,
            ["browser.startup.homepage_override.mstone"] = "ignore",
            ["browser.startup.page"] = 0,
            ["browser.shell.checkDefaultBrowser"] = false,
            ["browser.aboutwelcome.enabled"] = false,
            ["datareporting.policy.dataSubmissionEnabled"] = false
        };
        if (p.Browser == "IsletGecko") prefs["islet.privacy.blockOfflineAudio"] = p.BlockOfflineAudio;
        // 清空网页语言后也要覆盖 Firefox 缓存在 prefs.js 的旧语言，而非仅从 user.js 删除。
        string language = string.IsNullOrEmpty(p.Language) ? CultureInfo.CurrentUICulture.Name : p.Language;
        if (language.Length != 0)
        {
            string primary = language.Split('-')[0];
            prefs["intl.accept_languages"] = primary == language ? language : language + ", " + primary;
        }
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

    private static void CheckDestinations()
    {
        static void Reject(Profile profile, string? url)
        {
            try { _ = Destination(profile, url); }
            catch (InvalidDataException) { return; }
            throw new InvalidDataException("启动页白名单未拒绝非法地址。");
        }

        // 用独立的期望值覆盖全部浏览器，防止增加内核时意外继承其他协议。
        (string Browser, string Page)[] cases =
        [
            ("Firefox", "about:addons"), ("IsletGecko", "about:addons"),
            ("Chrome", "chrome://extensions/"), ("IsletChromium", "chrome://extensions/"),
            ("Edge", "edge://extensions/"), ("Brave", "brave://extensions/")
        ];
        foreach (var (browser, page) in cases)
        {
            var profile = new Profile { Browser = browser, Homepage = "https://example.invalid/" };
            if (Destination(profile, page) != page || Destination(profile, null) != profile.Homepage ||
                Destination(profile, InspectionPage) != InspectionPage || Destination(profile, "about:blank") != "about:blank")
                throw new InvalidDataException("启动页选择自检失败。");
            foreach (var other in cases)
                if (other.Page != page) Reject(profile, other.Page);
            Reject(profile with { Homepage = page }, null);
            Reject(profile with { Homepage = InspectionPage }, "");
            Reject(profile, page + "?id=1");
            Reject(profile, page + "#details");
            Reject(profile, page + "extra/../");
        }
        var chrome = new Profile { Browser = "Chrome" };
        foreach (string invalid in new[] { "chrome://settings/", "chrome://extensions.evil/", "about:config",
            "file:///other.html", InspectionPage + "?x=1", "javascript:void(0)", "data:text/plain,test",
            "--no-sandbox", "https://user:pass@example.invalid/", "https://example.invalid/\r\n" })
            Reject(chrome, invalid);
    }

    public async Task SelfTestAsync()
    {
        // 测试不调用 resolve 或读取代理库，所有文件均位于一次性目录。
        CheckDestinations();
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
            ProcessStartInfo Plan(Profile profile, string? url = null, int? localPort = null)
            {
                var start = Prepare(profile, exe, temp, url, localPort);
                WritePreferences(profile, temp, localPort);
                return start;
            }
            var p = new Profile { Browser = "Firefox", Size = "1280x800", Homepage = "about:blank",
                ProxyId = "test", BlockWebGL = true, BlockLocation = true, BlockRTC = true };
            int port = FreePort();
            var firefox = Plan(p, localPort: port);
            string js = Path.Combine(temp, "user.js");
            if (!firefox.ArgumentList.Contains(temp) || !File.ReadAllText(js).Contains($"http_port\", {port});"))
                throw new InvalidDataException("Firefox 独立目录或端口自检失败。");
            p = p with { ProxyId = "", Language = "zh-CN", Theme = "light", BlockOfflineAudio = true };
            Plan(p with { Browser = "IsletGecko" }, "about:addons");
            var prefs = File.ReadAllText(js);
            if (!prefs.Contains("http_port\", 0);") || !prefs.Contains("intl.accept_languages\", \"zh-CN, zh\"") ||
                !prefs.Contains("network.dns.disablePrefetch\", true") || !prefs.Contains("network.prefetch-next\", false") ||
                !prefs.Contains("islet.privacy.blockOfflineAudio\", true"))
                throw new InvalidDataException("Gecko 代理重置或隐私设置自检失败。");
            // 复用同一目录先限制再恢复，同时验证解除媒体限制不会残留旧偏好。
            var basic = p with { Browser = "IsletGecko", BlockRTC = false };
            Plan(basic with { BlockMedia = true, BlockWebGPU = true, BlockCanvas = true });
            var limited = File.ReadAllText(js);
            Plan(basic);
            var restored = File.ReadAllText(js);
            foreach (var key in new[] { "media.navigator.enabled", "media.peerconnection.enabled", "dom.webgpu.enabled" })
                if (!limited.Contains(key + "\", false") || !restored.Contains(key + "\", true"))
                    throw new InvalidDataException("Gecko 隐私偏好恢复失败。");
            if (!limited.Contains("CanvasImageExtractionPrompt") || restored.Contains("CanvasImageExtractionPrompt"))
                throw new InvalidDataException("Gecko 画布权限恢复失败。");
            p = p with { Browser = "Edge", BlockDeviceMemory = true, BlockRendererInfo = true };
            var preferences = Path.Combine(CheckedDirectory(Path.Combine(temp, "Default")), "Preferences");
            File.WriteAllText(preferences, """{"profile":{"keep":"test"}}""");
            var edge = Plan(p, "edge://extensions/");
            if (!edge.ArgumentList.Contains("--user-data-dir=" + temp) ||
                edge.ArgumentList.Last() != "edge://extensions/" || edge.ArgumentList.Contains("--disable-background-networking") ||
                !edge.ArgumentList.Contains("--accept-lang=zh-CN,zh") ||
                !edge.ArgumentList.Contains("--blink-settings=preferredColorScheme=1") ||
                edge.ArgumentList.Any(arg => arg.StartsWith("--disable-blink-features=")) ||
                !File.ReadAllText(preferences).Contains("\"geolocation\":2"))
                throw new InvalidDataException("Chromium 独立配置自检失败。");
            Plan(p with { BlockLocation = false });
            if (File.ReadAllText(preferences).Contains("\"geolocation\":2") ||
                !File.ReadAllText(preferences).Contains("\"keep\":\"test\""))
                throw new InvalidDataException("权限重置失败。");

            var custom = p with { Browser = "IsletChromium", Theme = "dark", BlockLocation = false };
            var enabled = Plan(custom, "chrome://extensions/");
            var disabled = Plan(custom with { BlockOfflineAudio = false, BlockRendererInfo = false,
                BlockDeviceMemory = false, BlockCanvas = true, BlockWebGL = false, BlockWebGL2 = true,
                BlockPrompts = true }, InspectionPage);
            if (enabled.ArgumentList.Count(arg => arg == "--disable-blink-features=IsletRendererInfo,IsletDeviceMemory,IsletOfflineAudio") != 1 ||
                !disabled.ArgumentList.Contains("--disable-webgl2") || !disabled.ArgumentList.Contains("--deny-permission-prompts") ||
                !disabled.ArgumentList.Contains("--disable-reading-from-canvas") ||
                disabled.ArgumentList.Any(arg => arg.Contains("IsletOfflineAudio")) ||
                !disabled.ArgumentList.Contains("--disable-background-networking") ||
                !enabled.ArgumentList.Contains("--blink-settings=preferredColorScheme=0"))
                throw new InvalidDataException("IsletChromium 离线音频或主题自检失败。");

            if (!OperatingSystem.IsWindows()) return;
            using var listener = new TcpListener(IPAddress.Loopback, 0);
            listener.Start();
            int actual = ((IPEndPoint)listener.LocalEndpoint).Port;
            if (!Win32.OwnsListener(Environment.ProcessId, actual) || Win32.OwnsListener(int.MaxValue, actual))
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
