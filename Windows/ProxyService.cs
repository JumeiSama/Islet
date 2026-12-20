using System.Diagnostics;
using System.Globalization;
using System.Net;
using System.Net.Http;
using System.Security.Cryptography;
using System.Text;
using System.Text.Json;
using YamlDotNet.Core;
using YamlDotNet.Core.Events;
using Fields = System.Collections.Generic.Dictionary<string, string>;

namespace Islet.Windows;

internal sealed partial class ProxyService
{
    private const int MaxBytes = 4 * 1024 * 1024, MaxNodes = 2000;
    private static string StorePath => Path.Combine(Paths.Root, "proxies.dpapi");
    private static string Kernel => Path.Combine(AppContext.BaseDirectory, "mihomo.exe");
    private Dictionary<string, Fields> entries = new();
    private bool unreadable;

    // 只向编辑器公开名称。用随机 ID 绑定环境，同名节点不会互相覆盖或改变已有环境的出口。
    public IReadOnlyDictionary<string, string> Nodes =>
        entries.ToDictionary(pair => pair.Key, pair => pair.Value["name"]);

    public ProxyService()
    {
        try
        {
            var bytes = File.ReadAllBytes(StorePath);
            var restored = Decode(bytes);
            if (restored.Count > MaxNodes || restored.Any(p =>
                !Guid.TryParseExact(p.Key, "N", out _) || !Valid(p.Value)))
                throw new InvalidDataException();
            entries = restored;
        }
        catch (FileNotFoundException) { }
        catch (DirectoryNotFoundException) { }
        catch (Exception) { unreadable = true; } // 换用户或密文损坏时禁止覆盖原文件。
    }

    private static byte[] Encode(Dictionary<string, Fields> data)
    {
        byte[] plain = JsonSerializer.SerializeToUtf8Bytes(data);
        try { return ProtectedData.Protect(plain, null, DataProtectionScope.CurrentUser); }
        finally { CryptographicOperations.ZeroMemory(plain); }
    }

    private static Dictionary<string, Fields> Decode(byte[] bytes)
    {
        byte[] plain = ProtectedData.Unprotect(bytes, null, DataProtectionScope.CurrentUser);
        try { return JsonSerializer.Deserialize<Dictionary<string, Fields>>(plain) ?? throw new InvalidDataException(); }
        finally { CryptographicOperations.ZeroMemory(plain); }
    }

    private void Save(Dictionary<string, Fields> next)
    {
        if (unreadable || next.Count > MaxNodes) throw new InvalidOperationException();
        Directory.CreateDirectory(Paths.Root);
        var temp = StorePath + "." + Guid.NewGuid().ToString("N");
        try
        {
            // 临时文件也只写密文。替换成功后再发布新快照，写入失败时界面仍能使用旧节点。
            File.WriteAllBytes(temp, Encode(next));
            File.Move(temp, StorePath, true);
            entries = next;
        }
        finally { File.Delete(temp); }
    }

    private static bool Host(string value) => value.Length is > 0 and <= 253 &&
        value.All(c => char.IsAsciiLetterOrDigit(c) || c is '.' or '-' or ':') &&
        Uri.CheckHostName(value) is UriHostNameType.Dns or UriHostNameType.IPv4 or UriHostNameType.IPv6;

    // 只接收各协议需要的标量，拒绝链式代理、插件、文件、外部程序及关闭证书验证。
    // 保留密码等字段的原始文本，避免把 00123、true 之类的密码转换成数字或布尔值。
    private static bool Valid(Fields node)
    {
        string Get(string key) => node.GetValueOrDefault(key, "");
        if (node.Any(p => string.IsNullOrWhiteSpace(p.Value) || p.Value.Length > 4096 ||
                          p.Value.Any(char.IsControl)) ||
            Get("name").Length is 0 or > 200 || !Host(Get("server")) ||
            !ushort.TryParse(Get("port"), NumberStyles.None, CultureInfo.InvariantCulture, out var port) || port == 0)
            return false;

        var kind = Get("type");
        foreach (var (key, value) in node)
        {
            bool allowed = key switch
            {
                "name" or "type" or "server" or "port" => true,
                "password" => kind is "http" or "socks5" or "ss" or "trojan" or "hysteria2" or "anytls" or "tuic",
                "username" => kind is "http" or "socks5",
                "udp" or "tfo" or "mptcp" => value is "true" or "false",
                "tls" => (kind is "http" or "socks5" or "vmess" or "vless") && value is "true" or "false",
                "skip-cert-verify" => value == "false",
                "sni" => (kind is "trojan" or "http" or "socks5" or "hysteria2" or "anytls" or "tuic") && Host(value),
                "servername" => (kind is "vmess" or "vless") && Get("tls") == "true" && Host(value),
                "uuid" => (kind is "vmess" or "vless" or "tuic") &&
                          Guid.TryParseExact(value, "D", out var uuid) && uuid != Guid.Empty && value.Length == 36,
                "token" => kind == "tuic",
                "alterId" => kind == "vmess" && value == "0",
                "cipher" => kind switch
                {
                    "ss" => value is "aes-128-gcm" or "aes-192-gcm" or "aes-256-gcm"
                        or "chacha20-ietf-poly1305" or "xchacha20-ietf-poly1305",
                    "vmess" => value is "auto" or "aes-128-gcm" or "chacha20-poly1305",
                    _ => false
                },
                "network" => (kind is "trojan" or "vmess" or "vless") && value == "tcp",
                _ => false
            };
            if (!allowed) return false;
        }
        return kind switch
        {
            "http" or "socks5" => node.ContainsKey("username") == node.ContainsKey("password"),
            "ss" => node.ContainsKey("cipher") && node.ContainsKey("password"),
            "trojan" or "hysteria2" or "anytls" => node.ContainsKey("password"),
            "vmess" => node.ContainsKey("uuid") && node.ContainsKey("cipher"),
            // VLESS 自身不加密，只允许经过证书验证的 TLS。TUIC 两代凭据不能混用。
            "vless" => node.ContainsKey("uuid") && Get("tls") == "true",
            "tuic" => node.ContainsKey("token")
                ? !node.ContainsKey("uuid") && !node.ContainsKey("password")
                : node.ContainsKey("uuid") && node.ContainsKey("password"),
            _ => false
        };
    }

    private sealed class ImportResult
    {
        public List<Fields> Nodes { get; } = new();
        public List<long> InvalidLines { get; } = new();
        public int Skipped => InvalidLines.Count;
        public int Duplicates { get; private set; }

        // 比较实际连接参数，忽略显示名和字段顺序。凭据参与比较，不能把同一服务器上的不同账户合并。
        // 只保留本轮比较用的摘要，不向界面暴露密码或将摘要写入磁盘。
        private static string Key(Fields node)
        {
            var canonical = new SortedDictionary<string, string>(node, StringComparer.Ordinal);
            canonical.Remove("name");
            canonical["server"] = node["server"].ToLowerInvariant();
            canonical["port"] = int.Parse(node["port"], CultureInfo.InvariantCulture).ToString(CultureInfo.InvariantCulture);
            if (node.ContainsKey("uuid")) canonical["uuid"] = node["uuid"].ToLowerInvariant();
            if (node.GetValueOrDefault("network") == "tcp") canonical.Remove("network");
            if (node.GetValueOrDefault("alterId") == "0") canonical.Remove("alterId");
            canonical.Remove("skip-cert-verify"); // 仅允许 false，与未指定等价。
            byte[] bytes = JsonSerializer.SerializeToUtf8Bytes(canonical);
            try { return Convert.ToHexString(SHA256.HashData(bytes)); }
            finally { CryptographicOperations.ZeroMemory(bytes); }
        }

        public void ExcludeDuplicates(IEnumerable<Fields> stored)
        {
            var seen = stored.Select(Key).ToHashSet(StringComparer.Ordinal);
            Duplicates += Nodes.RemoveAll(node => !seen.Add(Key(node)));
        }
    }

    private static readonly UTF8Encoding StrictUtf8 = new(false, true);

    private static string DecodeBase64(string value)
    {
        // 同时支持标准和 URL 安全字母表。仅补齐缺失的尾部填充，不递归解码订阅。
        var text = string.Concat(value.Where(c => !char.IsWhiteSpace(c))).Replace('-', '+').Replace('_', '/');
        if (text.Length == 0 || text.Length % 4 == 1) throw new FormatException();
        return StrictUtf8.GetString(Convert.FromBase64String(text.PadRight((text.Length + 3) / 4 * 4, '=')));
    }

    private static string Unescape(string input)
    {
        // URI 的加号是密码的一部分。只解码一次，严格检查百分号和 UTF-8，避免导入被悄悄改写的密码。
        byte[] data = StrictUtf8.GetBytes(input);
        int used = 0;
        for (int i = 0; i < data.Length; i++)
        {
            if (data[i] != '%') { data[used++] = data[i]; continue; }
            if (i + 2 >= data.Length || !byte.TryParse(data.AsSpan(i + 1, 2), NumberStyles.AllowHexSpecifier,
                CultureInfo.InvariantCulture, out byte decoded)) throw new FormatException();
            data[used++] = decoded;
            i += 2;
        }
        return StrictUtf8.GetString(data, 0, used);
    }

    private static Fields ParseShadowsocks(string line, int index)
    {
        if (!line.StartsWith("ss://", StringComparison.OrdinalIgnoreCase) || line.Length > 65536)
            throw new FormatException();
        var parts = line[5..].Split('#', 2);
        var body = parts[0];
        // 拒绝插件及任意查询参数。旧式链接整体编码，新式链接只编码用户信息。
        if (body.Contains('?')) throw new FormatException();
        bool legacy = !body.Contains('@');
        if (legacy) body = DecodeBase64(body);
        int at = body.LastIndexOf('@');
        if (at < 1) throw new FormatException();
        var credentials = body[..at];
        if (!legacy)
        {
            credentials = Unescape(credentials);
            if (!credentials.Contains(':')) credentials = DecodeBase64(credentials);
        }
        int colon = credentials.IndexOf(':');
        var endpoint = body[(at + 1)..];
        if (endpoint.EndsWith('/')) endpoint = endpoint[..^1];
        int separator = endpoint.LastIndexOf(':');
        if (colon < 1 || separator < 1) throw new FormatException();
        var host = endpoint[..separator];
        if (host.StartsWith('[') && host.EndsWith(']') &&
            Uri.CheckHostName(host[1..^1]) == UriHostNameType.IPv6) host = host[1..^1];
        else if (host.Contains(':')) throw new FormatException();
        return new Fields
        {
            ["name"] = parts.Length == 2 && parts[1].Length > 0 ? Unescape(parts[1]) : $"SS {index}",
            ["type"] = "ss", ["server"] = host, ["port"] = endpoint[(separator + 1)..],
            ["cipher"] = credentials[..colon], ["password"] = credentials[(colon + 1)..]
        };
    }

    private static ImportResult Parse(string source)
    {
        if (StrictUtf8.GetByteCount(source) > MaxBytes) throw new InvalidDataException();
        string text = source.TrimStart('\uFEFF');
        if (!text.Contains(':')) text = DecodeBase64(text).TrimStart('\uFEFF');
        var result = new ImportResult();
        var first = text.AsSpan().TrimStart();
        int scheme = first.IndexOf("://", StringComparison.Ordinal);
        if (scheme is > 0 and <= 32 && Uri.CheckSchemeName(first[..scheme].ToString()))
        {
            using var reader = new StringReader(text);
            int lineNumber = 0, index = 0;
            while (reader.ReadLine() is { } raw)
            {
                lineNumber++;
                string line = raw.Trim();
                if (line.Length == 0) continue;
                if (++index > MaxNodes) throw new InvalidDataException();
                try
                {
                    var node = ParseShadowsocks(line, index);
                    if (Valid(node)) { result.Nodes.Add(node); continue; }
                }
                catch (Exception ex) when (ex is FormatException or DecoderFallbackException) { }
                result.InvalidLines.Add(lineNumber);
            }
            return result;
        }
        return ParseYaml(text);
    }

    private static ImportResult ParseYaml(string yaml)
    {
        using var input = new StringReader(yaml);
        var parser = new Parser(input);
        int count = 0, depth = 0;
        var result = new ImportResult();

        // 顺序消费事件，不构造任意对象，也不展开锚点。被忽略的顶层配置同样受深度和事件数限制。
        ParsingEvent Read()
        {
            if (!parser.MoveNext() || parser.Current is not { } e || ++count > 250000 ||
                e is AnchorAlias || e is NodeEvent n && (!n.Tag.IsEmpty || !n.Anchor.IsEmpty))
                throw new InvalidDataException();
            depth += e.NestingIncrease;
            if (depth > 24) throw new InvalidDataException();
            return e;
        }
        void Skip(ParsingEvent first)
        {
            int level = depth - first.NestingIncrease;
            while (depth > level) Read();
        }
        if (Read() is not StreamStart || Read() is not DocumentStart || Read() is not MappingStart)
            throw new InvalidDataException();
        bool found = false;
        while (Read() is Scalar key)
        {
            var value = Read();
            if (key.Value != "proxies") { Skip(value); continue; }
            if (found || value is not SequenceStart) throw new InvalidDataException();
            found = true;
            while (true)
            {
                var item = Read();
                if (item is SequenceEnd) break;
                if (result.Nodes.Count + result.Skipped >= MaxNodes) throw new InvalidDataException();
                if (item is not MappingStart) { Skip(item); result.InvalidLines.Add(item.Start.Line); continue; }
                var fields = new Fields();
                bool valid = true;
                while (true)
                {
                    var k = Read();
                    if (k is MappingEnd) break;
                    Skip(k);
                    var v = Read();
                    Skip(v);
                    if (k is not Scalar name || v is not Scalar text || fields.Count >= 20 ||
                        !fields.TryAdd(name.Value, text.Value)) valid = false;
                }
                if (fields.TryGetValue("type", out var type)) fields["type"] = type.ToLowerInvariant();
                if (valid && Valid(fields)) result.Nodes.Add(fields);
                else result.InvalidLines.Add(item.Start.Line);
            }
        }
        if (!found || parser.Current is not MappingEnd || Read() is not DocumentEnd || Read() is not StreamEnd)
            throw new InvalidDataException();
        return result;
    }

    private static async Task<string> ReadYamlAsync(Stream stream, CancellationToken token)
    {
        // 即使服务器使用分块响应、压缩或虚报长度，也在解压后的实际字节数达到上限时停止。
        byte[] bytes = new byte[MaxBytes + 1];
        int size = await stream.ReadAtLeastAsync(bytes, bytes.Length, false, token);
        if (size > MaxBytes) throw new InvalidDataException();
        return new UTF8Encoding(false, true).GetString(bytes, 0, size);
    }

    private static async Task<string> DownloadAsync(string address)
    {
        if (!Uri.TryCreate(address.Trim(), UriKind.Absolute, out var url) ||
            url.Scheme != Uri.UriSchemeHttps || url.UserInfo.Length != 0 || url.Fragment.Length != 0)
            throw new InvalidDataException();
        using var timeout = new CancellationTokenSource(TimeSpan.FromSeconds(20));
        using var client = new HttpClient(new HttpClientHandler
        {
            AllowAutoRedirect = false, UseCookies = false, AutomaticDecompression = DecompressionMethods.All
        });
        client.DefaultRequestHeaders.UserAgent.ParseAdd("Clash.Meta/1.19.35 Islet/1.0");
        using var response = await client.GetAsync(url, HttpCompletionOption.ResponseHeadersRead, timeout.Token);
        response.EnsureSuccessStatusCode();
        await using var stream = await response.Content.ReadAsStreamAsync(timeout.Token);
        return await ReadYamlAsync(stream, timeout.Token);
    }

    private static byte[] Configuration(Fields node, int port)
    {
        if (port is < 1 or > 65535 || !Valid(node)) throw new InvalidDataException();
        var outbound = new Dictionary<string, object>();
        foreach (var (key, value) in node)
            outbound[key] = key switch
            {
                "name" => "islet-out",
                "port" or "alterId" => int.Parse(value, CultureInfo.InvariantCulture),
                "udp" or "tls" or "tfo" or "mptcp" or "skip-cert-verify" => value == "true",
                _ => value
            };

        // 固定出口名和唯一规则。订阅里的名称、规则、DNS、控制端口均无法改变本地监听或路由。
        return JsonSerializer.SerializeToUtf8Bytes(new Dictionary<string, object>
        {
            ["mixed-port"] = port, ["bind-address"] = "127.0.0.1", ["allow-lan"] = false,
            ["mode"] = "rule", ["log-level"] = "silent", ["tun"] = new { enable = false },
            ["dns"] = new { enable = false }, ["proxies"] = new[] { outbound },
            ["rules"] = new[] { "MATCH,islet-out" }
        });
    }

    public Task<Process> StartAsync(string id, int port, string directory)
    {
        if (!entries.TryGetValue(id, out var node)) throw new InvalidOperationException("代理节点不存在或无法解密。");
        return LaunchAsync(node, port, directory, false);
    }

    private static async Task<Process> LaunchAsync(Fields node, int port, string directory, bool test)
    {
        byte[] config = Configuration(node, port);
        try
        {
            Directory.CreateDirectory(directory);
            var start = new ProcessStartInfo(Kernel)
            {
                WorkingDirectory = directory, UseShellExecute = false, CreateNoWindow = true,
                RedirectStandardInput = true, ArgumentList = { "-d", directory, "-f", "-" }
            };
            if (test) start.ArgumentList.Add("-t");
            // 防止继承的内核环境变量覆盖标准输入、开启控制端口或执行启动脚本。
            foreach (var key in start.Environment.Keys.Where(k => k.StartsWith("CLASH_", StringComparison.OrdinalIgnoreCase)).ToArray())
                start.Environment.Remove(key);

            var process = Process.Start(start) ?? throw new InvalidOperationException("无法启动内置 Mihomo。");
            try
            {
                // -f - 从标准输入读到 EOF，配置不落盘，也不会出现在进程参数中。
                using var timeout = new CancellationTokenSource(TimeSpan.FromSeconds(10));
                await using (var pipe = process.StandardInput.BaseStream)
                    await pipe.WriteAsync(config, timeout.Token);
                return process; // 正常启动后，监听归属检查及进程回收由运行时统一处理。
            }
            catch
            {
                Stop(process);
                throw;
            }
        }
        finally { CryptographicOperations.ZeroMemory(config); }
    }

    private static void Stop(Process process)
    {
        using (process)
        {
            try { if (!process.HasExited) process.Kill(true); }
            catch (InvalidOperationException) { }
            process.WaitForExit(3000);
        }
    }

    // 解析和配置断言不依赖 Windows 或真实节点库，便于在跨平台构建时单独验证。
    private static List<Fields> TestImport()
    {
        const string yaml = """
            external-controller: 0.0.0.0:9999
            rules: [MATCH,DIRECT]
            proxies:
              - {name: DIRECT, type: http, server: 127.0.0.1, port: 8080, username: demo, password: 00123}
              - {name: VM, type: vmess, server: example.org, port: 443, uuid: 12345678-1234-4234-8234-123456789abc, cipher: auto, alterId: 0, tls: true, network: tcp}
              - {name: VL, type: vless, server: example.org, port: 443, uuid: 12345678-1234-4234-8234-123456789abc, tls: true, servername: example.org}
              - {name: AT, type: anytls, server: example.org, port: 443, password: abc, sni: example.org}
              - {name: T4, type: tuic, server: example.org, port: 443, token: demo}
              - {name: T5, type: tuic, server: example.org, port: 443, uuid: 12345678-1234-4234-8234-123456789abc, password: demo}
              - {name: bad, type: socks5, server: example.org, port: 80, dialer-proxy: DIRECT}
              - {name: bad, type: http, server: example.org, port: 80, port: 90}
              - {name: bad, type: vmess, server: example.org, port: 443, uuid: bad, cipher: auto}
              - {name: bad, type: vless, server: example.org, port: 443, uuid: 12345678-1234-4234-8234-123456789abc, tls: false}
              - {name: bad, type: tuic, server: example.org, port: 443, token: demo, password: abc}
              - {name: bad, type: anytls, server: example.org, port: 443, password: abc, skip-cert-verify: true}
              - {name: bad, type: anytls, server: example.org, port: 443, password: abc, certificate: file.pem}
            """;
        static string Base64(string value) => Convert.ToBase64String(StrictUtf8.GetBytes(value));
        var sample = Parse(yaml);
        if (sample.Nodes.Count != 6 || sample.Skipped != 7 || sample.Nodes[0]["password"] != "00123" ||
            Parse(Base64(yaml)).Nodes.Count != 6) throw new InvalidDataException("YAML 节点过滤自检失败。");

        const string login = "aes-128-gcm:p@ss:%2B+";
        string user = Base64(login).TrimEnd('=').Replace('+', '-').Replace('/', '_');
        string links = $"""
            ss://{user}@example.org:443/#%E6%B5%8B%E8%AF%95
            ss://{Base64(login + "@EXAMPLE.org:443")}#other
            ss://aes-128-gcm:p%40ss%3A%252B%2B@example.org:0443
            ss://aes-128-gcm:other@example.org:443
            ss://{user}@[::1]:8080
            ss://{user}@example.org:443/?plugin=unsupported
            ss://%GG@example.org:80
            ss://{user}@example.org:0
            """;
        var ss = Parse(Base64(links).Insert(12, "\r\n"));
        if (ss.Nodes.Count != 5 || Parse(links).Nodes.Count != 5 || ss.Skipped != 3 ||
            ss.Nodes[0]["name"] != "测试" || ss.Nodes[0]["password"] != "p@ss:%2B+" ||
            ss.Nodes[4]["server"] != "::1") throw new InvalidDataException("SS 链接自检失败。");
        ss.ExcludeDuplicates(Array.Empty<Fields>());
        if (ss.Duplicates != 2 || ss.Nodes.Count != 3) throw new InvalidDataException("批内去重自检失败。");
        sample.Nodes.Add(ss.Nodes[0]);
        ss.ExcludeDuplicates(sample.Nodes);
        if (ss.Nodes.Count != 2 || ss.Nodes[0]["password"] != "other")
            throw new InvalidDataException("已保存节点去重自检失败。");

        foreach (var node in sample.Nodes)
        {
            using var doc = JsonDocument.Parse(Configuration(node, 18888));
            var root = doc.RootElement;
            var outbound = root.GetProperty("proxies")[0];
            if (root.TryGetProperty("external-controller", out _) ||
                root.GetProperty("rules")[0].GetString() != "MATCH,islet-out" ||
                root.GetProperty("bind-address").GetString() != "127.0.0.1" ||
                outbound.GetProperty("name").GetString() != "islet-out" ||
                outbound.GetProperty("port").ValueKind != JsonValueKind.Number ||
                (node.ContainsKey("tls") && !outbound.GetProperty("tls").GetBoolean()) ||
                (node.ContainsKey("alterId") && outbound.GetProperty("alterId").GetInt32() != 0))
                throw new InvalidDataException("代理配置隔离或字段类型自检失败。");
        }
        return sample.Nodes;
    }

    public async Task SelfTestAsync()
    {
        // 仅在 Windows 自检入口使用 DPAPI 和内置内核。每个合成配置都走正式的标准输入路径，
        // -t 只校验配置即退出，不创建代理监听，也不请求真实订阅或访问用户节点库。
        var samples = TestImport().ToDictionary(n => n["name"]);
        var restored = Decode(Encode(samples));
        if (restored.Count != samples.Count || restored["DIRECT"]["password"] != "00123")
            throw new InvalidDataException("DPAPI 自检失败。");
        var temp = Directory.CreateTempSubdirectory("Islet-Test-");
        try
        {
            foreach (var node in restored.Values)
            {
                var process = await LaunchAsync(node, 18888, temp.FullName, true);
                try
                {
                    await process.WaitForExitAsync().WaitAsync(TimeSpan.FromSeconds(12));
                    if (process.ExitCode != 0) throw new InvalidDataException($"内置 Mihomo 配置自检失败（{node["type"]}）。");
                }
                finally { Stop(process); }
            }
        }
        finally { temp.Delete(true); }
    }
}
