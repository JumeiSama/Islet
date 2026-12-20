using System.Diagnostics;
using System.IO.Compression;
using System.Net;
using System.Net.Http;
using System.Reflection.PortableExecutable;
using System.Security.Cryptography;
using System.Text.Json;
using System.Text.Json.Serialization;
using System.Text.RegularExpressions;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Microsoft.Win32;
using Org.BouncyCastle.Crypto.Parameters;
using Org.BouncyCastle.Crypto.Signers;

namespace Islet.Windows;

internal sealed class KernelCenter
{
    private const string Gecko = "IsletGecko", Chromium = "IsletChromium";
    private const string Catalog = "catalog-win-x64.json";
    private const int ManifestLimit = 65536, PackageLimit = 900_000_000;
    private static readonly string[] Engines = [Gecko, Chromium];
    private static readonly JsonSerializerOptions Json = new(JsonSerializerDefaults.General)
    {
        PropertyNamingPolicy = JsonNamingPolicy.CamelCase,
        UnmappedMemberHandling = JsonUnmappedMemberHandling.Disallow,
        MaxDepth = 12
    };
    private sealed record Envelope(byte[] Payload, byte[] Signature);
    private sealed record Feed(int Schema, string Platform, Release[] Releases);
    private sealed record Release(string Browser, string Version, int Revision, long Bytes, string Sha256)
    {
        public string Label() => $"{Version} · r{Revision}";
        public string Archive() => $"{Browser}-{Version}-r{Revision}-win-x64.zip";
        public int Compare(Release other)
        {
            int result = Number(Version).CompareTo(Number(other.Version));
            return result == 0 ? Revision.CompareTo(other.Revision) : result;
        }
    }

    // 历史记录保存原始签名，重启时重新验签。配置中没有可直接启动的路径。
    private sealed record Track
    {
        public string? Active { get; init; }
        public Envelope[] History { get; init; } = [];
        public bool Automatic { get; init; }
        public DateTimeOffset? Checked { get; init; }
        public string Message { get; init; } = "";
    }
    private sealed record State
    {
        public string Source { get; init; } = "";
        public Track GeckoTrack { get; init; } = new();
        public Track ChromiumTrack { get; init; } = new();
        public Track For(string browser) => browser == Gecko ? GeckoTrack : ChromiumTrack;
        public State With(string browser, Track track) => browser == Gecko
            ? this with { GeckoTrack = track } : this with { ChromiumTrack = track };
    }

    private readonly Func<string, bool> _busy;
    private readonly Action _refresh;
    private readonly string _root = Path.Combine(Paths.Root, "Kernels");
    private string Settings => Path.Combine(_root, "win-x64.json");
    private volatile State _state = new();
    private readonly string? _loadError;
    private bool _working;
    private TextBlock? _status;
    private StackPanel? _cards;

    public KernelCenter(Func<string, bool> busy, Action refresh)
    {
        _busy = busy;
        _refresh = refresh;
        try
        {
            if (!File.Exists(Settings)) return;
            CheckPath(Settings);
            var state = JsonSerializer.Deserialize<State>(File.ReadAllBytes(Settings), Json)
                ?? throw new InvalidDataException("内核配置为空。");
            if (state.Source != "") Source(state.Source);
            foreach (string browser in Engines)
            {
                var track = state.For(browser);
                var history = History(browser, track);
                Require(track.Active == null || history.Any(r => r.Sha256 == track.Active),
                    "启用的内核缺少签名记录。");
            }
            _state = state;
        }
        catch (Exception e) { _loadError = "读取内核配置失败，已停止切换版本。" + e.Message; }
    }

    private static void Require(bool condition, string message)
    {
        if (!condition) throw new InvalidDataException(message);
    }

    // 先落盘再替换快照。下载失败、程序退出或磁盘写满时，原版本仍可用。
    private void Save(State next)
    {
        if (_loadError != null) throw new InvalidDataException(_loadError);
        Directory.CreateDirectory(_root);
        CheckPath(_root);
        string temp = Settings + "." + Guid.NewGuid().ToString("N");
        try
        {
            using (var file = new FileStream(temp, FileMode.CreateNew, FileAccess.Write, FileShare.None))
            {
                JsonSerializer.Serialize(file, next, Json);
                file.Flush(true);
            }
            File.Move(temp, Settings, true);
            _state = next;
        }
        finally { File.Delete(temp); }
    }

    private static string Exe(string browser) => browser == Gecko ? "firefox.exe" : "chrome.exe";
    private static string Bundled(string browser) =>
        Path.Combine(AppContext.BaseDirectory, "Kernels", browser, Exe(browser));
    private string Installed(string browser, string hash) => Path.Combine(_root, browser, hash, Exe(browser));

    public string? Resolve(string browser)
    {
        if (browser is Gecko or Chromium)
        {
            if (_loadError != null) return null;
            string? hash = _state.For(browser).Active;
            string file = hash == null ? Bundled(browser) : Installed(browser, hash);
            try
            {
                if (!File.Exists(file)) return null;
                CheckPath(file);
                return file;
            }
            catch (Exception) { return null; }
        }

        // 普通浏览器只读查询安装位置，不执行注册表中的命令行，也不搜索 PATH。
        string? relative = browser switch
        {
            "Chrome" => @"Google\Chrome\Application\chrome.exe",
            "Edge" => @"Microsoft\Edge\Application\msedge.exe",
            "Firefox" => @"Mozilla Firefox\firefox.exe",
            "Brave" => @"BraveSoftware\Brave-Browser\Application\brave.exe",
            _ => null
        };
        if (relative == null || !OperatingSystem.IsWindows()) return null;
        foreach (var folder in new[] { Environment.SpecialFolder.ProgramFiles,
                     Environment.SpecialFolder.ProgramFilesX86, Environment.SpecialFolder.LocalApplicationData })
        {
            string dir = Environment.GetFolderPath(folder);
            if (!Path.IsPathFullyQualified(dir)) continue;
            string path = Path.Combine(dir, relative);
            if (File.Exists(path)) return path;
        }
        string name = Path.GetFileName(relative);
        foreach (var hive in new[] { RegistryHive.CurrentUser, RegistryHive.LocalMachine })
        foreach (var view in new[] { RegistryView.Registry64, RegistryView.Registry32 })
        {
            try
            {
                using var root = RegistryKey.OpenBaseKey(hive, view);
                using var key = root.OpenSubKey(@"SOFTWARE\Microsoft\Windows\CurrentVersion\App Paths\" + name);
                if (key?.GetValue(null) is not string value) continue;
                string path = value.Trim().Trim('"');
                if (Regex.IsMatch(path, @"\A[A-Za-z]:[\\/]") &&
                    name.Equals(Path.GetFileName(path), StringComparison.OrdinalIgnoreCase) &&
                    File.Exists(path)) return path;
            }
            catch (Exception e) when (e is IOException or UnauthorizedAccessException or System.Security.SecurityException) { }
        }
        return null;
    }

    private static Version Number(string version)
    {
        Require(Regex.IsMatch(version, @"\A(?:0|[1-9][0-9]{0,7})(?:\.(?:0|[1-9][0-9]{0,7})){1,3}\z"),
            "版本号应由 2 至 4 段数字组成。");
        var v = Version.Parse(version);
        return new Version(v.Major, v.Minor, Math.Max(0, v.Build), Math.Max(0, v.Revision));
    }

    private static Ed25519PublicKeyParameters PublicKey()
    {
        string path = Path.Combine(AppContext.BaseDirectory, "KernelFeed.pub");
        CheckPath(path);
        var key = Convert.FromBase64String(File.ReadAllText(path));
        Require(key.Length == 32, "管理器公钥格式错误。");
        return new Ed25519PublicKeyParameters(key, 0);
    }

    private static Release[] Verify(Envelope envelope)
    {
        Require(envelope.Payload is { Length: > 0 and <= ManifestLimit } &&
                envelope.Signature is { Length: 64 }, "签名清单格式错误。");
        // 认证发布者签名的原始字节，不对 JSON 做重新排序或重新编码。
        var signer = new Ed25519Signer();
        signer.Init(false, PublicKey());
        signer.BlockUpdate(envelope.Payload, 0, envelope.Payload.Length);
        Require(signer.VerifySignature(envelope.Signature), "清单签名无效。");
        var feed = JsonSerializer.Deserialize<Feed>(envelope.Payload, Json)
            ?? throw new InvalidDataException("内核清单为空。");
        Require(feed.Schema == 1 && feed.Platform == "win-x64" && feed.Releases is { Length: 1 or 2 },
            "清单与 Windows x64 不兼容。");
        var seen = new HashSet<string>();
        foreach (var r in feed.Releases)
        {
            Require(r.Browser is Gecko or Chromium && seen.Add(r.Browser) && r.Revision > 0 &&
                    r.Bytes is > 0 and <= PackageLimit && Regex.IsMatch(r.Sha256, @"\A[a-f0-9]{64}\z"),
                "清单包含重复或无效的内核版本。");
            Number(r.Version);
        }
        return feed.Releases;
    }

    private static Release[] History(string browser, Track track) =>
        track.History.Select(e => Verify(e).Single(r => r.Browser == browser)).ToArray();

    // 同时检查父目录，防止通过目录联接、符号链接把本地源或目标重定向。
    private static void CheckPath(string path)
    {
        for (string? p = Path.GetFullPath(path); p != null; p = Path.GetDirectoryName(p))
            Require((File.GetAttributes(p) & FileAttributes.ReparsePoint) == 0, "内核路径不能包含链接或重解析点。");
    }

    private static Uri? Source(string value)
    {
        if (Path.IsPathFullyQualified(value) && (!OperatingSystem.IsWindows() ||
            Regex.IsMatch(value, @"\A[A-Za-z]:[\\/]")))
        {
            if (OperatingSystem.IsWindows())
                Require(new DriveInfo(Path.GetPathRoot(value)!).DriveType is DriveType.Fixed or DriveType.Removable,
                    "请选择本地磁盘目录。");
            return null;
        }
        if (!Uri.TryCreate(value, UriKind.Absolute, out var uri) || uri.Scheme != "https" ||
            uri.Host.Length == 0 || uri.UserInfo.Length != 0 || uri.Query.Length != 0 || uri.Fragment.Length != 0)
            throw new InvalidDataException("请输入无账号、查询参数和片段的 HTTPS 目录或本地绝对目录。");
        return new Uri(uri.AbsoluteUri.TrimEnd('/') + "/");
    }

    private static readonly HttpClient Client = new(new HttpClientHandler
    {
        UseCookies = false, AllowAutoRedirect = false
    });

    private static async Task Fetch(string source, string name, Stream output, long limit)
    {
        using var timeout = new CancellationTokenSource(TimeSpan.FromMinutes(name == Catalog ? 1 : 30));
        var token = timeout.Token;
        async Task Copy(Stream input)
        {
            byte[] buffer = new byte[81920];
            long remaining = limit;
            int n;
            while ((n = await input.ReadAsync(buffer, token)) > 0)
            {
                Require(n <= remaining, "更新文件超出大小限制。");
                remaining -= n;
                await output.WriteAsync(buffer.AsMemory(0, n), token);
            }
        }

        var url = Source(source);
        if (url == null)
        {
            string file = Path.Combine(source, name);
            CheckPath(file);
            using var input = File.OpenRead(file);
            Require(input.Length <= limit, "本地更新文件过大。");
            await Copy(input);
            return;
        }
        // 发布平台可能跳转至 CDN。逐跳验证协议，避免重定向到 HTTP 或本地文件。
        url = new Uri(url, name);
        for (int i = 0; i <= 5; i++)
        {
            using var response = await Client.GetAsync(url, HttpCompletionOption.ResponseHeadersRead, token);
            if (response.StatusCode is HttpStatusCode.Moved or HttpStatusCode.Redirect or
                HttpStatusCode.SeeOther or HttpStatusCode.TemporaryRedirect or HttpStatusCode.PermanentRedirect
                && response.Headers.Location is Uri location)
            {
                url = new Uri(url, location);
                Require(url.Scheme == "https" && url.UserInfo == "", "更新源重定向不安全。");
                continue;
            }
            Require(response.StatusCode == HttpStatusCode.OK && !(response.Content.Headers.ContentLength > limit),
                $"更新源响应异常或文件过大（HTTP {(int)response.StatusCode}）。");
            using var stream = await response.Content.ReadAsStreamAsync(token);
            await Copy(stream);
            return;
        }
        throw new InvalidDataException("更新源重定向次数过多。");
    }

    private static async Task<Envelope> ReadFeed(string source)
    {
        using var data = new MemoryStream();
        await Fetch(source, Catalog, data, ManifestLimit);
        var envelope = JsonSerializer.Deserialize<Envelope>(data.ToArray(), Json)
            ?? throw new InvalidDataException("未找到签名清单。");
        Verify(envelope);
        return envelope;
    }

    private static string EntryPath(string root, string name)
    {
        // Windows 会折叠尾部空格和点，冒号还可打开 NTFS 备用数据流。只允许 ZIP 标准分隔符。
        Require(name.Length is > 0 and <= 512 && !name.Contains('\\'), "ZIP 路径无效。");
        string relative = name.EndsWith('/') ? name[..^1] : name;
        foreach (string part in relative.Split('/'))
        {
            Require(part.Length is > 0 and <= 255 && !part.EndsWith('.') && !part.EndsWith(' ') &&
                !Regex.IsMatch(part, @"[\x00-\x1f<>:""|?*]") &&
                !Regex.IsMatch(part, @"\A(?:CON|PRN|AUX|NUL|CONIN\$|CONOUT\$|COM[0-9¹²³]|LPT[0-9¹²³]) *(?:\.|\z)",
                    RegexOptions.IgnoreCase | RegexOptions.CultureInvariant), "ZIP 含危险路径。");
        }
        string full = Path.GetFullPath(Path.Combine(root, relative));
        Require(full.StartsWith(root + Path.DirectorySeparatorChar, StringComparison.OrdinalIgnoreCase),
            "ZIP 文件超出目标目录。");
        return full;
    }

    private static void Extract(Stream input, string root)
    {
        // 仅接受普通单卷、无注释 ZIP。在 ZipArchive 创建条目对象之前限制中央目录。
        Span<byte> end = stackalloc byte[22];
        input.Seek(-22, SeekOrigin.End);
        input.ReadExactly(end);
        Require(BitConverter.ToUInt32(end) == 0x06054b50 && BitConverter.ToUInt32(end[4..]) == 0 &&
            BitConverter.ToUInt16(end[10..]) is > 0 and <= 20000 &&
            BitConverter.ToUInt32(end[12..]) <= 16_777_216 && BitConverter.ToUInt16(end[20..]) == 0 &&
            (long)BitConverter.ToUInt32(end[16..]) + BitConverter.ToUInt32(end[12..]) == input.Length - 22,
            "ZIP 目录无效、条目过多或使用了不支持的格式。");
        input.Position = 0;
        using var zip = new ZipArchive(input, ZipArchiveMode.Read, true);
        Require(zip.Entries.Count == BitConverter.ToUInt16(end[10..]), "ZIP 条目数量不一致。");
        var paths = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
        long remaining = 3_000_000_000;
        byte[] buffer = new byte[81920];
        foreach (var entry in zip.Entries)
        {
            bool directory = entry.FullName.EndsWith('/');
            int type = (entry.ExternalAttributes >> 16) & 0xf000;
            Require((type == 0 || type == (directory ? 0x4000 : 0x8000)) &&
                (entry.ExternalAttributes & (int)FileAttributes.ReparsePoint) == 0,
                "ZIP 含链接或特殊文件。");
            string path = EntryPath(root, entry.FullName);
            Require(paths.Add(path) && entry.Length >= 0 && entry.Length <= Math.Min(remaining, 1_500_000_000),
                "ZIP 含重复路径或解压大小超限。");
            if (directory)
            {
                Require(entry.Length == 0, "ZIP 目录携带数据。");
                Directory.CreateDirectory(path);
                CheckPath(path);
                continue;
            }
            string parent = Path.GetDirectoryName(path)!;
            Directory.CreateDirectory(parent);
            CheckPath(parent);
            using var src = entry.Open();
            using var dest = new FileStream(path, FileMode.CreateNew, FileAccess.Write, FileShare.None);
            long left = entry.Length;
            int n;
            while ((n = src.Read(buffer)) > 0)
            {
                Require(n <= left, "ZIP 实际解压量超限。");
                dest.Write(buffer, 0, n);
                left -= n;
                remaining -= n;
            }
            Require(left == 0, "ZIP 文件被截断。");
        }
    }

    private static Version Inspect(string file)
    {
        CheckPath(file);
        using var input = File.OpenRead(file);
        using var pe = new PEReader(input);
        var headers = pe.PEHeaders;
        Require(headers.CoffHeader.Machine == Machine.Amd64 && headers.PEHeader?.Magic == PEMagic.PE32Plus &&
            headers.IsExe && !headers.IsDll && headers.PEHeader.AddressOfEntryPoint > 0, "内核必须是 Windows x64 应用程序。");
        var info = FileVersionInfo.GetVersionInfo(file);
        Require(info.FileMajorPart > 0, "无法识别内核文件版本。");
        return new Version(info.FileMajorPart, info.FileMinorPart, info.FileBuildPart, info.FilePrivatePart);
    }

    private static void Validate(string file, Release release)
    {
        Require(Inspect(file) == Number(release.Version), "内核文件版本与签名清单不一致。");
    }

    private async Task Install(Release release, string source)
    {
        string browser = release.Browser;
        string parent = Path.Combine(_root, browser);
        Directory.CreateDirectory(parent);
        CheckPath(parent);
        string stage = Path.Combine(parent, ".prepare-" + Guid.NewGuid().ToString("N"));
        string files = Path.Combine(stage, "files");
        Directory.CreateDirectory(files);
        try
        {
            // 本地和远程源共用同一份私有副本，摘要验证与解压始终使用同一文件句柄。
            using var zip = new FileStream(Path.Combine(stage, "package.zip"),
                FileMode.CreateNew, FileAccess.ReadWrite, FileShare.None);
            await Fetch(source, release.Archive(), zip, release.Bytes);
            Require(zip.Length == release.Bytes, "内核包长度不符。");
            zip.Position = 0;
            Require(Convert.ToHexString(await SHA256.HashDataAsync(zip))
                .Equals(release.Sha256, StringComparison.OrdinalIgnoreCase), "内核包 SHA-256 摘要不符。");
            Extract(zip, files);
            Validate(Path.Combine(files, Exe(browser)), release);
            string dest = Path.Combine(parent, release.Sha256);
            // 若上次在移动后、保存前退出，保留孤立目录并重新使用刚验证的完整副本。
            if (Directory.Exists(dest))
            {
                CheckPath(dest);
                Directory.Move(dest, Path.Combine(stage, "orphan"));
            }
            Directory.Move(files, dest);
        }
        finally
        {
            try { Directory.Delete(stage, true); }
            catch (Exception e) when (e is IOException or UnauthorizedAccessException) { Debug.WriteLine(e); }
        }
    }

    private void EnsureIdle(string browser)
    {
        if (_busy(browser)) throw new InvalidOperationException("请先停止使用此内核的环境。");
    }

    private async Task Update(string browser)
    {
        var state = _state;
        var track = state.For(browser);
        try
        {
            EnsureIdle(browser);
            var envelope = await Task.Run(() => ReadFeed(state.Source));
            var release = Verify(envelope).SingleOrDefault(r => r.Browser == browser)
                ?? throw new InvalidDataException("更新源未提供该内核。");
            var history = History(browser, track);
            string original = Bundled(browser);
            if (File.Exists(original))
                Require(Number(release.Version) >= Inspect(original), "更新版本低于随附内核。");
            // 比较所有已知版本，避免手动回退后旧清单重放；同一构建号也不得换包。
            foreach (var item in history)
            {
                int order = release.Compare(item);
                Require(order >= 0, "清单低于已安装的最高版本。");
                Require(order != 0 || release == item, "相同版本和修订号对应的包发生变化。");
            }
            bool known = history.Contains(release);
            if (!known || !File.Exists(Installed(browser, release.Sha256)))
                await Task.Run(() => Install(release, state.Source));
            else
                Validate(Installed(browser, release.Sha256), release);
            // await 返回 UI 线程后再检查一次。下载期间可能有新环境启动。
            EnsureIdle(browser);
            track = track with
            {
                Active = release.Sha256,
                History = known ? track.History : [envelope, .. track.History],
                Message = "已是更新源最新版本 · " + release.Label()
            };
        }
        catch (Exception e) { track = track with { Message = "更新未应用 · " + e.Message }; }
        Save(state.With(browser, track with { Checked = DateTimeOffset.UtcNow }));
    }

    private void Switch(string browser, Release? release)
    {
        EnsureIdle(browser);
        var track = _state.For(browser);
        if (release == null) Inspect(Bundled(browser));
        else
        {
            Require(History(browser, track).Contains(release), "此版本不在签名历史中。");
            Validate(Installed(browser, release.Sha256), release);
        }
        EnsureIdle(browser);
        Save(_state.With(browser, track with
        {
            Active = release?.Sha256, Automatic = false, Message = "已切换版本，自动更新已暂停。"
        }));
    }

    private async Task Run(Func<Task> action)
    {
        if (_working || _loadError != null) return;
        _working = true;
        if (_status != null) _status.Text = "正在处理，请稍候…";
        try
        {
            await action();
            if (_status != null) _status.Text = SourceLabel();
            _refresh();
        }
        catch (Exception e)
        {
            if (_status != null) _status.Text = e.Message;
            Debug.WriteLine(e);
        }
        finally
        {
            _working = false;
            Render();
        }
    }

    public async Task ScheduledAsync()
    {
        if (_working || _loadError != null || _state.Source == "") return;
        foreach (string browser in Engines)
        {
            var track = _state.For(browser);
            if (!track.Automatic || _busy(browser) ||
                track.Checked is { } last && DateTimeOffset.UtcNow - last < TimeSpan.FromHours(12)) continue;
            await Run(() => Update(browser));
        }
    }

    private string SourceLabel() => _loadError ?? (_state.Source.Length == 0
        ? "尚未配置更新源。可直接使用随附内核。" : "已验证的更新源 · " + _state.Source);

    private static TextBlock Label(string text, double size = 14) =>
        new() { Text = text, FontSize = size, TextWrapping = TextWrapping.Wrap };

    private Button Command(string title, Func<Task> action, bool enabled = true)
    {
        var button = new Button { Content = title, IsEnabled = enabled && _loadError == null };
        button.Click += async (_, _) => await Run(action);
        return button;
    }

    public UIElement Page()
    {
        var input = new TextBox { Header = "Windows x64 更新源", Text = _state.Source,
            PlaceholderText = @"HTTPS 目录或本地目录，例如 D:\Islet\Feed" };
        var save = Command("验证并保存更新源", async () =>
        {
            string source = input.Text.Trim();
            await Task.Run(() => ReadFeed(source));
            var next = _state with { Source = source };
            if (source != _state.Source)
                foreach (string browser in Engines)
                    next = next.With(browser, next.For(browser) with { Checked = null, Message = "" });
            Save(next);
        });
        _status = Label(SourceLabel());
        _cards = new StackPanel { Spacing = 20 };
        Render();
        var content = new StackPanel { Spacing = 12, Margin = new Thickness(20) };
        content.Children.Add(Label("只更新 Islet 双内核。自动检查间隔为 12 小时，使用中跳过，手动切换会暂停自动更新。"));
        content.Children.Add(input);
        content.Children.Add(save);
        content.Children.Add(_status);
        content.Children.Add(_cards);
        content.Children.Add(Label("系统浏览器 · 仅检测", 18));
        foreach (string name in new[] { "Chrome", "Edge", "Firefox", "Brave" })
            content.Children.Add(Label(name + "    " + (Resolve(name) ?? "未检测到安装")));
        return new ScrollViewer { Content = content };
    }

    private void Render()
    {
        if (_cards == null) return;
        _cards.Children.Clear();
        if (_loadError != null) return;
        foreach (string browser in Engines)
        {
            var track = _state.For(browser);
            var card = new StackPanel { Spacing = 8 };
            _cards.Children.Add(card);
            try
            {
                bool idle = !_busy(browser);
                var history = History(browser, track);
                string? path = Resolve(browser);
                string label = track.Active == null ? "随附版本" :
                    history.Single(r => r.Sha256 == track.Active).Label();
                if (path == null) label = track.Active == null ? "未安装" : label + " · 文件缺失";
                else if (track.Active == null) label += " " + FileVersionInfo.GetVersionInfo(path).FileVersion;
                card.Children.Add(Label($"{browser}    {label}" + (idle ? "" : " · 使用中"), 19));
                if (track.Checked is { } last) card.Children.Add(Label($"上次检查 {last.LocalDateTime:g}"));
                if (track.Message != "") card.Children.Add(Label(track.Message));
                var row = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 8 };
                card.Children.Add(row);
                row.Children.Add(Command("检查并更新", () => Update(browser), idle && _state.Source != ""));
                row.Children.Add(Command(track.Automatic ? "暂停自动更新" : "开启自动更新", () =>
                {
                    Save(_state.With(browser, track with { Automatic = !track.Automatic, Checked = null, Message = "" }));
                    return Task.CompletedTask;
                }, track.Automatic || _state.Source != ""));
                if (track.Active != null && File.Exists(Bundled(browser)))
                    card.Children.Add(Command("回退到随附版本", () =>
                    {
                        Switch(browser, null);
                        return Task.CompletedTask;
                    }, idle));
                foreach (var item in history.Where(r => r.Sha256 != track.Active))
                    card.Children.Add(Command("切换到 " + item.Label(), () =>
                    {
                        Switch(browser, item);
                        return Task.CompletedTask;
                    }, idle));
            }
            catch (Exception e) { card.Children.Add(Label(browser + " · " + e.Message)); }
        }
    }

    public Task SelfTestAsync() => Task.Run(() =>
    {
        // 不访问网络、不启动浏览器、不修改真实版本或更新源。
        _ = PublicKey();
        static void Reject(Action test)
        {
            try { test(); }
            catch (InvalidDataException) { return; }
            throw new InvalidOperationException("内核安全自检未能拒绝无效输入。");
        }
        Reject(() => Verify(new Envelope([1], new byte[64])));
        Reject(() => Source("http://example.invalid/"));
        Reject(() => Source("https://example.invalid/?token=test"));
        Require(Number("130.10") > Number("130.9.9") && Number("130.0") == Number("130.0.0"),
            "内核版本排序错误。");
        string root = Directory.CreateTempSubdirectory("islet-kernel-").FullName;
        try
        {
            foreach (string bad in new[] { "../evil", "/absolute", @"a\..\b", "C:/evil", "x:ads", "nul.txt", "a./b" })
                Reject(() => EntryPath(root, bad));
            using var data = new MemoryStream();
            using (var zip = new ZipArchive(data, ZipArchiveMode.Create, true))
                zip.CreateEntry("link").ExternalAttributes = unchecked((int)0xa1ff0000);
            Reject(() => Extract(data, root));
        }
        finally { Directory.Delete(root, true); }
    });
}
