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
                "name" or "type" or "server" or "port" or "password" => true,
                "username" => kind is "http" or "socks5",
                "udp" or "tfo" or "mptcp" => value is "true" or "false",
                "tls" => (kind is "http" or "socks5") && value is "true" or "false",
                "skip-cert-verify" => value == "false",
                "sni" => (kind is "trojan" or "http" or "socks5" or "hysteria2") && Host(value),
                "cipher" => kind == "ss" && value is "aes-128-gcm" or "aes-192-gcm" or "aes-256-gcm"
                    or "chacha20-ietf-poly1305" or "xchacha20-ietf-poly1305",
                "network" => kind == "trojan" && value == "tcp",
                _ => false
            };
            if (!allowed) return false;
        }
        return kind switch
        {
            "http" or "socks5" => node.ContainsKey("username") == node.ContainsKey("password"),
            "ss" => node.ContainsKey("cipher") && node.ContainsKey("password"),
            "trojan" or "hysteria2" => node.ContainsKey("password"),
            _ => false
        };
    }

    private static (List<Fields> Nodes, int Skipped) Parse(string yaml)
    {
        if (Encoding.UTF8.GetByteCount(yaml) > MaxBytes) throw new InvalidDataException();
        using var input = new StringReader(yaml.TrimStart('\uFEFF'));
        var parser = new Parser(input);
        int count = 0, depth = 0, skipped = 0;
        var nodes = new List<Fields>();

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
                if (nodes.Count + skipped >= MaxNodes) throw new InvalidDataException();
                if (item is not MappingStart) { Skip(item); skipped++; continue; }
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
                if (valid && Valid(fields)) nodes.Add(fields);
                else skipped++;
            }
        }
        if (!found || parser.Current is not MappingEnd || Read() is not DocumentEnd || Read() is not StreamEnd)
            throw new InvalidDataException();
        return (nodes, skipped);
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
                "port" => int.Parse(value, CultureInfo.InvariantCulture),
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

    public async Task SelfTestAsync()
    {
        // 仅使用合成数据，验证过滤、凭据原文、DPAPI 往返及内核解析。-t 不启用监听或访问代理。
        var sample = Parse("""
            external-controller: 0.0.0.0:9999
            proxies:
              - {name: DIRECT, type: http, server: 127.0.0.1, port: 8080, username: demo, password: 00123}
              - {name: bad, type: socks5, server: example.org, port: 80, dialer-proxy: DIRECT}
              - {name: bad, type: http, server: example.org, port: 80, port: 90}
            """);
        if (sample.Nodes.Count != 1 || sample.Skipped != 2) throw new InvalidDataException();
        var node = Decode(Encode(new() { ["sample"] = sample.Nodes.Single() }))["sample"];
        using var doc = JsonDocument.Parse(Configuration(node, 18888));
        var root = doc.RootElement;
        if (root.TryGetProperty("external-controller", out _) ||
            root.GetProperty("proxies")[0].GetProperty("name").GetString() != "islet-out" ||
            node["password"] != "00123") throw new InvalidDataException();
        var temp = Directory.CreateTempSubdirectory("Islet-Test-");
        try
        {
            var process = await LaunchAsync(node, 18888, temp.FullName, true);
            try
            {
                await process.WaitForExitAsync().WaitAsync(TimeSpan.FromSeconds(12));
                if (process.ExitCode != 0) throw new InvalidDataException("内置 Mihomo 配置自检失败。");
            }
            finally { Stop(process); }
        }
        finally { temp.Delete(true); }
    }
}
