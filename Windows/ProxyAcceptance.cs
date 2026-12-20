using System.Globalization;
using System.Net;
using System.Net.Sockets;
using System.Text;

namespace Islet.Windows;

internal sealed partial class ProxyService
{
    // 本机模拟一个上游 HTTP 代理，测试真正的 Mihomo 数据转发。
    // 目标使用文档保留地址，代理只在回环地址上响应本次生成的随机标识。
    // 即便操作系统已设置代理，也不使用系统配置，不读取真实订阅或浏览器资料。
    public async Task TestForwardingAsync()
    {
        if (!Paths.IsTest) throw new InvalidOperationException();
        using var timeout = new CancellationTokenSource(TimeSpan.FromSeconds(15));
        var token = timeout.Token;
        using var upstream = new TcpListener(IPAddress.Loopback, 0);
        upstream.Start();
        int upstreamPort = ((IPEndPoint)upstream.LocalEndpoint).Port;
        int port;
        using (var reservation = new TcpListener(IPAddress.Loopback, 0))
        {
            reservation.Start();
            port = ((IPEndPoint)reservation.LocalEndpoint).Port;
        }
        string path = "/" + Guid.NewGuid().ToString("N");
        var temp = Directory.CreateTempSubdirectory("Islet-Forward-");
        try
        {
            var process = await LaunchAsync(new() {
                ["type"]="http", ["server"]="127.0.0.1", ["name"]="Local test",
                ["port"]=upstreamPort.ToString(CultureInfo.InvariantCulture)
            }, port, temp.FullName, false);
            try
            {
                using var job = Win32.Track(process);
                while (!Win32.OwnsListener(process.Id, port))
                {
                    if (process.HasExited) throw new IOException("Mihomo 监听失败。");
                    await Task.Delay(80, token);
                }
                // 使用明文 HTTP 发送测试标识。上游可直接回包，测试不必信任任何证书。
                using var client = new TcpClient();
                await client.ConnectAsync(IPAddress.Loopback, port, token);
                string request = $"GET http://192.0.2.1{path} HTTP/1.1\r\nHost: 192.0.2.1\r\nConnection: close\r\n\r\n";
                await client.GetStream().WriteAsync(Encoding.ASCII.GetBytes(request), token);
                using var connection = await upstream.AcceptTcpClientAsync(token);
                var stream = connection.GetStream();
                using var reader = new StreamReader(stream, Encoding.ASCII, leaveOpen:true);
                string? first = await reader.ReadLineAsync(token);
                // HTTP 出站可能先建立 CONNECT 隧道，再发送源站形式的 GET。
                // 两种形式都必须由同一个本地上游收到随机路径，才能证明没有直连。
                if (first == "CONNECT 192.0.2.1:80 HTTP/1.1")
                {
                    while (await reader.ReadLineAsync(token) is { Length: > 0 }) { }
                    await stream.WriteAsync("HTTP/1.1 200 Connection Established\r\n\r\n"u8.ToArray(), token);
                    first = await reader.ReadLineAsync(token);
                }
                if (first != $"GET {path} HTTP/1.1" && first != $"GET http://192.0.2.1{path} HTTP/1.1")
                    throw new InvalidDataException("Mihomo 未将请求转发给本机上游。");
                while (await reader.ReadLineAsync(token) is { Length: > 0 }) { }
                await stream.WriteAsync("HTTP/1.1 204 No Content\r\nConnection: close\r\n\r\n"u8.ToArray(), token);
                using var response = new StreamReader(client.GetStream());
                if (await response.ReadLineAsync(token) is not string status || !status.Contains(" 204 "))
                    throw new IOException("Mihomo 没有返回上游状态码。");
            }
            finally { Stop(process); }
        }
        finally { temp.Delete(true); }
    }
}
