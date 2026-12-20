using System.Diagnostics;
using System.Text.Json;

namespace Islet.Windows;

// Swift 与 WinUI 之间只交换可移植配置。节点密文、进程句柄与浏览器数据
// 始终留在 Windows，在任何操作中都不从 JSON 接受可执行文件路径。
internal sealed record Profile
{
    public string Id { get; init; } = "";
    public string Name { get; init; } = "";
    public string Group { get; init; } = "";
    public string Browser { get; init; } = "Edge";
    public string Homepage { get; init; } = "";
    public string Language { get; init; } = "";
    public string Timezone { get; init; } = "";
    public string Size { get; init; } = "";
    public string ProxyId { get; init; } = "";
    public string Theme { get; init; } = "system";
    public int Cpu { get; init; }
    public bool BlockWebGL { get; init; }
    public bool BlockRTC { get; init; }
    public bool BlockAudio { get; init; }
    public bool BlockLocation { get; init; }
    public bool BlockNotifications { get; init; }
    public bool BlockOfflineAudio { get; init; }
    // 新增限制在旧资料中缺省为 false，升级后不会意外阻止网站的正常权限请求。
    public bool BlockCanvas { get; init; }
    public bool BlockWebGL2 { get; init; }
    public bool BlockWebGPU { get; init; }
    public bool BlockMedia { get; init; }
    public bool BlockPrompts { get; init; }
    public bool BlockRendererInfo { get; init; }
    public bool BlockDeviceMemory { get; init; }
}

internal static class Paths
{
    // 测试使用独立的随机临时目录，即使在已安装应用的主机运行也不读取用户索引。
    public static bool IsTest => Environment.GetCommandLineArgs().Contains("--self-test");
    public static string Root { get; } = IsTest
        ? Directory.CreateTempSubdirectory("Islet-test-").FullName
        : Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData), "Islet");
    public static string Data(string id)
    {
        if (!Guid.TryParseExact(id,"D",out var key) || key.ToString("D") != id)
            throw new InvalidDataException("环境标识无效。");
        return Path.Combine(Root,"Profiles",id);
    }
}

internal static class Bridge
{
    private sealed record Reply(bool Ok, string Error, Profile[] Profiles, string Status);
    private static readonly JsonSerializerOptions Options = new(JsonSerializerDefaults.Web);
    private static async Task<Reply> Send(object request)
    {
        using var child = new Process { StartInfo = new ProcessStartInfo {
            FileName = Path.Combine(AppContext.BaseDirectory,"bridge","IsletBridge.exe"),
            UseShellExecute=false, RedirectStandardInput=true, RedirectStandardOutput=true,
            RedirectStandardError=true, CreateNoWindow=true
        }};
        child.Start();
        using var timeout = new CancellationTokenSource(TimeSpan.FromSeconds(35));
        try
        {
            // 同时抽取两个输出流，防止较长的响应填满进程管道后发生死锁。
            var output = child.StandardOutput.BaseStream;
            var read = JsonSerializer.DeserializeAsync<Reply>(output,Options,timeout.Token).AsTask();
            var stderr = child.StandardError.ReadToEndAsync(timeout.Token);
            await child.StandardInput.BaseStream.WriteAsync(JsonSerializer.SerializeToUtf8Bytes(request,Options),timeout.Token);
            child.StandardInput.Close();
            await child.WaitForExitAsync(timeout.Token);
            await stderr;
            if (child.ExitCode != 0) throw new InvalidOperationException($"Swift 业务进程退出码 {child.ExitCode}。请重新解压完整软件包。");
            var reply = await read ?? throw new InvalidDataException("Swift 响应为空。");
            if (!reply.Ok) throw new InvalidOperationException(reply.Error);
            return reply;
        }
        finally { if (!child.HasExited) child.Kill(true); }
    }
    public static async Task<Profile[]> Profiles(object request) => (await Send(request)).Profiles;
    public static async Task<string> Status(object request) => (await Send(request)).Status;
}

internal sealed class Workspace
{
    private sealed record Library(Profile[] Profiles, Profile[] Templates, string Appearance);
    private readonly string path = Path.Combine(Paths.Root,"workspace.json");
    private Library data;
    public Profile[] Profiles => data.Profiles;
    public Profile[] Templates => data.Templates;
    public string Appearance => data.Appearance;
    public Workspace()
    {
        Directory.CreateDirectory(Paths.Root);
        data = File.Exists(path) ? JsonSerializer.Deserialize<Library>(File.ReadAllBytes(path))
            ?? throw new InvalidDataException("配置损坏，未覆盖原文件。")
            : new Library([new Profile { Id=Guid.NewGuid().ToString(), Name="本地工作区", Group="默认分组" }],[],"跟随系统");
        foreach (var profile in Profiles) _ = Paths.Data(profile.Id);
        if (Profiles.Select(p=>p.Id).Distinct().Count()!=Profiles.Length) throw new InvalidDataException("环境标识重复。");
        if (!File.Exists(path)) Commit(data);
    }

    private void Commit(Library next)
    {
        // 同目录原子替换，写盘成功后才切换内存快照。崩溃或磁盘不足时原数据仍可用。
        var tmp = path + "." + Guid.NewGuid().ToString("N");
        try {
            File.WriteAllBytes(tmp,JsonSerializer.SerializeToUtf8Bytes(next));
            File.Move(tmp,path,true);
            data=next;
        } finally { File.Delete(tmp); }
    }
    public void AppearanceChanged(string name) => Commit(data with { Appearance=name });
    public void RemoveTemplate(Profile p) => Commit(data with { Templates=Templates.Except([p]).ToArray() });
    public async Task SaveTemplate(Profile p,Profile? replacing=null)
    {
        var item = (await Bridge.Profiles(new { action="template", profile=p })).Single();
        var rest = Templates.Where(t=>t!=replacing).ToArray();
        if (rest.Any(t=>t.Name.Equals(item.Name,StringComparison.OrdinalIgnoreCase)))
            throw new InvalidOperationException("模板名已存在。");
        Commit(data with {Templates=[item,..rest]});
    }
    public async Task Change(string action,Profile? profile=null,string[]? ids=null,string[]? fields=null,int count=1,int first=1)
    {
        var snapshot = Profiles;
        var items=await Bridge.Profiles(new {action,profiles=snapshot,profile,ids,fields,count,first});
        if (!ReferenceEquals(snapshot,Profiles)) throw new InvalidOperationException("环境列表有变化，请重新操作。");
        Commit(data with { Profiles=items });
    }

    public async Task SelfTestAsync()
    {
        if (!Paths.IsTest || await Bridge.Status(new {action="ping"})!="pong") throw new Exception("Bridge ping");
        var p = new Profile {Name="测试模板",Browser="Edge",Group="示例",ProxyId="unshared",BlockWebGL=true,BlockCanvas=true,BlockPrompts=true};
        await SaveTemplate(p);
        if (Templates.Single().ProxyId!="") throw new Exception("Template proxy isolation");
        // 初始工作区应维持原状，只有按模板新增的三个环境继承限制。
        // 按 ID 区分两组，防止因为列表排序变化而漏掉越界修改。
        var original = Profiles.Single();
        await Change("batch",Templates[0],count:3);
        var saved = new Workspace().Profiles;
        if (saved.Length != 4 || saved.Single(item=>item.Id==original.Id) != original ||
            saved.Where(item=>item.Id!=original.Id).Any(item=>!item.BlockCanvas || !item.BlockPrompts))
            throw new Exception("Template privacy round trip");
        var ids=Profiles.Take(2).Select(i=>i.Id).ToArray();
        await Change("edit",p with { Group="已修改" },ids,["group"]);
        if (new Workspace().Profiles.Count(i=>i.Group=="已修改")!=2) throw new Exception("Batch edit");
        await Change("apply",Templates[0],ids);
        await Change("delete",ids:ids);
        if (new Workspace().Profiles.Length!=2) throw new Exception("Delete");
        var status=await Bridge.Status(new {action="status",identifier="addon",minimum="1.10",rows=new[]{new {name="test",version="1.9",state="enabled",identifier="addon"}}});
        if (!status.Contains("需升级")) throw new Exception("Version comparison");
    }
}
