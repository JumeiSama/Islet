using System.IO;
using System.Net.Http;
using System.Text.Json;
using System.Text.RegularExpressions;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;

namespace Islet.Windows;

internal sealed class ExtensionCenter
{
    private readonly Func<IReadOnlyList<Profile>> profiles;
    private readonly BrowserRuntime runtime;
    private readonly Func<object, Task<string>> getStatus;

    // 每个商店条目只有一份分配记录。Pending 是 Targets 的子集，打开详情页
    // 只消耗该环境的提醒，保留分配关系，后续仍能查看实际版本和重新提醒。
    private sealed record Entry(string Label, string Code, bool Gecko, string Identifier,
        string Minimum, string[] Targets, string[] Pending, string[] History);
    private sealed record Row(string name, string version, string state, string identifier);

    public ExtensionCenter(Func<IReadOnlyList<Profile>> profiles, BrowserRuntime runtime,
        Func<object, Task<string>> getStatus)
    {
        this.profiles = profiles;
        this.runtime = runtime;
        this.getStatus = getStatus;
    }

    private static bool Gecko(Profile p) => p.Browser is "IsletGecko" or "Firefox";
    private static bool Compatible(Profile p, Entry e) => e.Gecko ? Gecko(p) :
        p.Browser is "IsletChromium" or "Chrome" or "Edge" or "Brave";

    // 仅接受商店标识。即使收藏文件被手工编辑，也不能引入任意网址或启动参数。
    private static string Listing(bool gecko, string code)
    {
        if (!Regex.IsMatch(code, gecko ? @"\A[a-zA-Z0-9_-]{1,100}\z" : @"\A[a-p]{32}\z"))
            throw new ArgumentException(gecko ? "请输入 Firefox 商店短名，如 ublock-origin。" :
                "请输入 Chrome 商店的 32 位扩展 ID（小写 a 到 p）。");
        return gecko ? $"https://addons.mozilla.org/firefox/addon/{code}/" :
            $"https://chromewebstore.google.com/detail/{code}";
    }

    // 只检查输入格式，比较、多版本选择和尾部零的处理统一交给 Swift。
    private static bool Number(string value) => Regex.IsMatch(value, @"\A[0-9]{1,9}(\.[0-9]{1,9}){0,5}\z");
    private static bool ValidId(string id) => id.Length is > 0 and <= 255 &&
        !id.Any(c => char.IsControl(c) || char.IsWhiteSpace(c));

    // 按层拒绝符号链接、目录联接和其他重解析点。只有确实不存在才视为空；
    // 遇到权限错误、损坏或大小异常时停止判断，以免误报“缺失”并打开商店。
    private static bool Exists(string path, bool directory)
    {
        FileAttributes attr;
        try { attr = File.GetAttributes(path); }
        catch (FileNotFoundException) { return false; }
        catch (DirectoryNotFoundException) { return false; }
        if ((attr & FileAttributes.ReparsePoint) != 0 ||
            ((attr & FileAttributes.Directory) != 0) != directory)
            throw new InvalidDataException("扩展路径类型异常或包含链接。");
        return true;
    }

    private const int Limit = 16 * 1024 * 1024;
    private static byte[] Read(string path)
    {
        if (!Exists(path, false)) throw new InvalidDataException("扩展清单已发生变化。");
        using var file = File.OpenRead(path);
        if (file.Length > Limit) throw new InvalidDataException("扩展清单过大。");
        var buffer = new byte[(int)file.Length];
        file.ReadExactly(buffer);
        return buffer;
    }

    private static string Field(JsonElement item, string key, string fallback = "") =>
        item.TryGetProperty(key, out var v) && v.ValueKind == JsonValueKind.String ? v.GetString()! : fallback;

    private static Row[] Inventory(Profile p)
    {
        var parent = Path.Combine(Paths.Root, "Profiles");
        if (!Regex.IsMatch(p.Id, @"\A[a-zA-Z0-9_-]+\z") ||
            !Path.GetFullPath(Paths.Data(p.Id)).Equals(Path.GetFullPath(Path.Combine(parent, p.Id)),
                StringComparison.OrdinalIgnoreCase))
            throw new InvalidDataException("环境目录无效。");
        var root = Path.Combine(parent, p.Id);
        if (!Exists(Paths.Root, true) || !Exists(parent, true) || !Exists(root, true)) return [];
        var rows = new HashSet<Row>();
        if (Gecko(p))
        {
            var file = Path.Combine(root, "extensions.json");
            if (!Exists(file, false)) return [];
            using var doc = JsonDocument.Parse(Read(file));
            foreach (var item in doc.RootElement.GetProperty("addons").EnumerateArray())
            {
                if (Field(item, "type") != "extension" || Field(item, "location") != "app-profile") continue;
                var id = Field(item, "id");
                if (!ValidId(id)) throw new InvalidDataException("Firefox 扩展标识无效。");
                var name = item.TryGetProperty("defaultLocale", out var locale) && locale.ValueKind == JsonValueKind.Object
                    ? Field(locale, "name", id) : id;
                var state = item.TryGetProperty("active", out var active) ? active.ValueKind switch
                {
                    JsonValueKind.True => "启用", JsonValueKind.False => "停用", _ => "未知"
                } : "未知";
                rows.Add(new(name, Field(item, "version", "—"), state, id));
            }
        }
        else
        {
            var profile = Path.Combine(root, "Default");
            var folder = Path.Combine(profile, "Extensions");
            if (!Exists(profile, true) || !Exists(folder, true)) return [];
            foreach (var extension in Directory.EnumerateDirectories(folder))
            {
                var id = Path.GetFileName(extension);
                if (!Regex.IsMatch(id, @"\A[a-p]{32}\z") || !Exists(extension, true)) continue;
                foreach (var version in Directory.EnumerateDirectories(extension))
                {
                    if (!char.IsAsciiDigit(Path.GetFileName(version)[0]) || !Exists(version, true)) continue;
                    // 同一 ID 可能留有旧目录。保留全部文件版本，不能据此推断是否启用。
                    using var doc = JsonDocument.Parse(Read(Path.Combine(version, "manifest.json")));
                    var name = Field(doc.RootElement, "name");
                    if (name.Length == 0 || name.StartsWith("__MSG_", StringComparison.Ordinal)) name = id;
                    rows.Add(new(name, Field(doc.RootElement, "version", "—"), "本地文件", id));
                }
            }
        }
        return rows.OrderBy(r => r.name).ThenBy(r => r.version).ToArray();
    }

    // 从磁盘重新取得快照，避免多个环境异步启动后，较晚的确认覆盖先前的确认。
    // 锁内只读写小型配置，不等待 Swift 或浏览器。写入失败时旧文件仍然可用。
    private static readonly object Gate = new();
    // 自测实例使用独立文件，避免测试期间覆盖主窗口或其他测试的收藏和回执。
    private string Catalog { get; init; } = Path.Combine(Paths.Root, "extension-center.json");
    private Entry[] Load()
    {
        lock (Gate)
        {
            if (!Exists(Paths.Root, true) || !Exists(Catalog, false)) return [];
            var items = JsonSerializer.Deserialize<Entry[]>(Read(Catalog)) ?? throw new InvalidDataException();
            var seen = new HashSet<(bool, string)>();
            foreach (var e in items)
            {
                if (e is null || string.IsNullOrWhiteSpace(e.Label) || e.Label.Length > 60 ||
                    e.Label.Any(char.IsControl) || e.Code is null || !seen.Add((e.Gecko, e.Code)) ||
                    e.Targets is null || e.Pending is null || e.History is null || e.Identifier is null ||
                    e.Minimum is null || (e.Minimum != "" && !Number(e.Minimum)) ||
                    e.History.Any(v => v is null || !Number(v)) || e.Pending.Except(e.Targets).Any() ||
                    (!e.Gecko && e.Identifier != e.Code) || (e.Targets.Length > 0 && !ValidId(e.Identifier)))
                    throw new InvalidDataException("扩展收藏文件无效，已保留原文件。");
                _ = Listing(e.Gecko, e.Code);
            }
            return items;
        }
    }

    private void Change(Func<List<Entry>, bool> edit)
    {
        lock (Gate)
        {
            var items = Load().ToList();
            if (!edit(items)) return;
            var bytes = JsonSerializer.SerializeToUtf8Bytes(items);
            if (bytes.Length > Limit) throw new InvalidDataException("扩展收藏文件过大。");
            Directory.CreateDirectory(Paths.Root);
            var temp = Catalog + "." + Guid.NewGuid().ToString("N") + ".tmp";
            try
            {
                using (var stream = new FileStream(temp, FileMode.CreateNew, FileAccess.Write))
                    stream.Write(bytes);
                File.Move(temp, Catalog, true);
            }
            finally { File.Delete(temp); }
        }
    }

    private Task<string> Status(Entry e, Row[] rows) => getStatus(new
    {
        action = "status", identifier = e.Identifier, minimum = e.Minimum,
        rows = rows.Where(r => r.identifier == e.Identifier).ToArray()
    });

    // 新旧浏览器都只打开官方详情页，由用户在目标环境里确认安装和权限。
    // Swift 返回的是共享策略的展示文字，未知版本、停用、读取失败均不触发提醒。
    private static bool Review(string status) => status == "未检测到" ||
        status.EndsWith(" · 需升级", StringComparison.Ordinal);

    public async Task<string?> PendingUrlAsync(Profile p)
    {
        try
        {
            var pending = Load().Where(e => Compatible(p, e) && e.Pending.Contains(p.Id)).ToArray();
            if (pending.Length == 0) return null;
            var rows = await Task.Run(() => Inventory(p));
            foreach (var e in pending)
            {
                if (!Review(await Status(e, rows))) continue;
                // 异步比较期间用户可能撤销了规则，需要用当前分配再次核对。
                if (Load().Any(x => x.Gecko == e.Gecko && x.Code == e.Code && x.Identifier == e.Identifier &&
                    x.Minimum == e.Minimum && x.Pending.Contains(p.Id)))
                    return Listing(e.Gecko, e.Code);
            }
        }
        catch (Exception ex)
        {
            // 扩展检查失败不阻塞常规启动，也不清除提醒。用户可在清单页重新检查。
            System.Diagnostics.Debug.WriteLine($"扩展检查失败：{ex.GetType().Name}");
        }
        return null;
    }

    public void Acknowledge(Profile p, string url) => Change(items =>
    {
        int index = items.FindIndex(e => Compatible(p, e) && e.Pending.Contains(p.Id) &&
            Listing(e.Gecko, e.Code) == url);
        if (index < 0) return false;
        var e = items[index];
        items[index] = e with { Pending = e.Pending.Where(id => id != p.Id).ToArray() };
        return true;
    });

    private void Assign(Entry entry, string identifier, string minimum, string[] targets)
    {
        if (targets.Length == 0) { minimum = ""; identifier = entry.Identifier; }
        else if (!ValidId(identifier) || (minimum != "" && !Number(minimum)))
            throw new ArgumentException("请核对扩展 ID，最低版本可留空或填写 1 至 6 段数字，每段最多 9 位。");
        var current = profiles().ToDictionary(p => p.Id);
        Change(items =>
        {
            var index = items.FindIndex(e => e.Gecko == entry.Gecko && e.Code == entry.Code);
            if (index < 0) throw new InvalidOperationException("收藏已移除，请刷新。");
            var old = items[index];
            if (targets.Any(id => !current.TryGetValue(id, out var p) || !Compatible(p, old)) ||
                targets.Union(old.Targets).Any(id => current.ContainsKey(id) && runtime.Running(id)))
                throw new InvalidOperationException("请先停止涉及的环境，并确认浏览器类型相符。");
            if (items.Any(e => e != old && e.Gecko == old.Gecko && e.Identifier == identifier &&
                e.Targets.Intersect(targets).Any()))
                throw new InvalidOperationException("同一环境中已为此扩展 ID 分配了其他规则。");
            // 历史仅记录最低要求，恢复要求不会改写已安装的扩展。
            var history = old.History.Prepend(old.Minimum).Where(v => v != "" && v != minimum)
                .Distinct().Take(10).ToArray();
            items[index] = old with { Identifier = identifier, Minimum = minimum, Targets = targets,
                Pending = targets, History = history };
            return true;
        });
    }

    public async Task SelfTestAsync()
    {
        // 必须在创建任何目录、读取收藏或调用桥接前退出。测试不依赖工作区已有环境，
        // 只复用运行状态查询和本地 Swift 比较，绝不调用 StartAsync 或商店查询。
        if (!Paths.IsTest) return;

        static void Check(bool condition, string detail)
        {
            if (!condition) throw new InvalidOperationException("扩展中心自检失败：" + detail);
        }
        static Profile Sample(string browser) => new() { Id = Guid.NewGuid().ToString(), Browser = browser };
        var edge = Sample("Edge");
        var chrome = Sample("IsletChromium");
        var firefox = Sample("Firefox");
        var test = new ExtensionCenter(() => new[] { edge, chrome, firefox }, runtime, getStatus)
        {
            Catalog = Path.Combine(Paths.Root, $"extensions-test-{edge.Id}.json")
        };
        var code = new string('a', 32);
        const string addonId = "sample@islet.invalid";
        var chromium = new Entry("测试 Chromium", code, false, code, "", [], [], []);
        var gecko = new Entry("测试 Firefox", "islet-sample", true, "", "", [], [], []);
        var storeUrl = $"https://chromewebstore.google.com/detail/{code}";
        const string firefoxUrl = "https://addons.mozilla.org/firefox/addon/islet-sample/";
        var edgeRoot = Paths.Data(edge.Id);
        var firefoxRoot = Paths.Data(firefox.Id);
        var parent = Path.Combine(Paths.Root, "Profiles");
        Check(Exists(Paths.Root, true), "测试根目录不可用");
        if (!Exists(parent, true)) Directory.CreateDirectory(parent);
        Check(!Exists(edgeRoot, true) && !Exists(firefoxRoot, true) && !Exists(test.Catalog, false),
            "测试目录或收藏已存在");

        void Manifest(string version)
        {
            var folder = Path.Combine(edgeRoot, "Default", "Extensions", code, version + "_0");
            Directory.CreateDirectory(folder);
            File.WriteAllBytes(Path.Combine(folder, "manifest.json"),
                JsonSerializer.SerializeToUtf8Bytes(new { name = "本地样例", version }));
        }

        try
        {
            test.Change(items => { items.Add(chromium); items.Add(gecko); return true; });
            Check(await test.PendingUrlAsync(edge) == null, "收藏未分配时出现提醒");
            bool rejected = false;
            try { test.Assign(chromium, code, "", [firefox.Id]); }
            catch (InvalidOperationException) { rejected = true; }
            Check(rejected && test.Load().All(e => e.Targets.Length == 0), "允许跨内核分配");

            // 只取 URL 不应消耗提醒。错误页的回执和其他环境的回执也不能代为确认。
            test.Assign(chromium, code, "", [edge.Id, chrome.Id]);
            Check(await test.PendingUrlAsync(edge) == storeUrl, "缺失扩展未提示");
            test.Acknowledge(edge, firefoxUrl);
            Check(await test.PendingUrlAsync(edge) == storeUrl, "错误回执消耗了提醒");
            test.Acknowledge(edge, storeUrl);
            Check(await test.PendingUrlAsync(edge) == null && await test.PendingUrlAsync(chrome) == storeUrl,
                "回执未按环境隔离");

            // 1.9 与 1.10 能区分数字比较和字符串比较。旧目录继续保留，验证选取最高版本。
            Manifest("1.9");
            Check(Inventory(edge).Single() == new Row("本地样例", "1.9", "本地文件", code), "Chromium 清单");
            test.Assign(chromium, code, "1.10", [edge.Id]);
            Check(await test.PendingUrlAsync(edge) == storeUrl && await test.PendingUrlAsync(chrome) == null,
                "版本过低或取消分配");
            Manifest("1.10.0");
            var rule = test.Load().Single(e => !e.Gecko);
            Check(await test.Status(rule, Inventory(edge)) == "1.10.0 · 版本达标" &&
                await test.PendingUrlAsync(edge) == null, "多版本与末尾零比较");
            test.Assign(chromium, code, "2", [edge.Id]);
            Check(test.Load().Single(e => !e.Gecko).History.SequenceEqual(new[] { "1.10" }) &&
                await test.PendingUrlAsync(edge) == storeUrl, "最低版本历史或重新提醒");
            test.Assign(chromium, code, "", []);
            Check(await test.PendingUrlAsync(edge) == null && Inventory(edge).Length == 2, "撤销分配应保留文件");

            // 故意放入同 ID 的系统扩展，确保只比较本环境的用户扩展。
            Directory.CreateDirectory(firefoxRoot);
            var file = Path.Combine(firefoxRoot, "extensions.json");
            File.WriteAllBytes(file, JsonSerializer.SerializeToUtf8Bytes(new
            {
                addons = new object[]
                {
                    new { type = "extension", location = "app-system", id = addonId, version = "99" },
                    new { type = "extension", location = "app-profile", id = addonId, version = "2.0",
                        active = false, defaultLocale = new { name = "停用样例" } }
                }
            }));
            Check(Inventory(firefox).Single() == new Row("停用样例", "2.0", "停用", addonId), "Firefox 清单过滤");
            test.Assign(gecko, addonId, "2", [firefox.Id]);
            Check(await test.PendingUrlAsync(firefox) == null, "停用但达标的扩展被视为缺失");
            test.Assign(gecko, addonId, "2.1", [firefox.Id]);
            Check(await test.PendingUrlAsync(firefox) == firefoxUrl, "Firefox 商店短名与扩展 ID 的映射");
            File.WriteAllText(file, "{");
            Check(await test.PendingUrlAsync(firefox) == null && test.Load().Single(e => e.Gecko).Pending.Contains(firefox.Id),
                "损坏清单应跳过提醒并保留待办");
        }
        finally
        {
            // 仅清理本次生成的两个目录和独立收藏，保留其他集成测试的工作区。
            File.Delete(test.Catalog);
            if (Exists(edgeRoot, true)) Directory.Delete(edgeRoot, true);
            if (Exists(firefoxRoot, true)) Directory.Delete(firefoxRoot, true);
        }
    }

    private static TextBlock Text(string value, double size = 14) => new()
    {
        Text = value, FontSize = size, TextWrapping = TextWrapping.Wrap, IsTextSelectionEnabled = true
    };

    private static StackPanel Line(params UIElement[] controls)
    {
        var line = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 8 };
        foreach (var control in controls) line.Children.Add(control);
        return line;
    }

    public UIElement Page()
    {
        var root = new StackPanel { Spacing = 12, Margin = new Thickness(16) };
        var body = new StackPanel { Spacing = 12 };
        var notice = Text("");
        // 每次切换页签都换一代，异步加载完成时只允许更新原来的视图。
        int generation = 0;
        Button ActionButton(string caption, Func<Task> action)
        {
            var button = new Button { Content = caption };
            button.Click += async (_, _) =>
            {
                button.IsEnabled = false;
                notice.Text = "";
                try { await action(); }
                catch (Exception ex) { notice.Text = ex.Message; }
                finally { button.IsEnabled = true; }
            };
            return button;
        }
        Button Command(string caption, Action action) => ActionButton(caption, () =>
        {
            action();
            return Task.CompletedTask;
        });
        void Begin(string title)
        {
            generation++;
            body.Children.Clear();
            body.Children.Add(Text(title, 20));
            notice.Text = "";
        }

        async Task Open(Profile p, string url)
        {
            var current = profiles().FirstOrDefault(x => x.Id == p.Id && x.Browser == p.Browser);
            if (current == null || runtime.Running(p.Id))
                throw new InvalidOperationException("请刷新环境列表，并先停止目标环境。");
            await runtime.StartAsync(current, url);
            if (url.StartsWith("https://", StringComparison.Ordinal)) Acknowledge(current, url);
            notice.Text = $"已启动「{current.Name}」，请在浏览器中确认。";
        }

        void Store(Profile? selected = null)
        {
            Begin("官方商店与收藏");
            var all = profiles().ToArray();
            if (all.Length == 0) { body.Children.Add(Text("请先创建浏览器环境。")); return; }
            var picker = new ComboBox { Header = "目标环境", ItemsSource = all.Select(p => $"{p.Name} · {p.Browser}").ToArray(),
                SelectedIndex = Math.Max(0, Array.FindIndex(all, p => p.Id == selected?.Id)) };
            var form = new StackPanel { Spacing = 10 };
            body.Children.Add(picker);
            body.Children.Add(form);
            void Fill()
            {
                form.Children.Clear();
                if (picker.SelectedIndex < 0) return;
                var p = all[picker.SelectedIndex];
                var gecko = Gecko(p);
                var entries = Load().Where(e => Compatible(p, e)).ToArray();
                var saved = new ComboBox { Header = "同内核收藏", PlaceholderText = "选择收藏",
                    ItemsSource = entries.Select(e => $"{e.Label} · {e.Code}").ToArray() };
                var code = new TextBox { Header = gecko ? "Firefox 商店短名" : "Chrome 商店扩展 ID",
                    PlaceholderText = gecko ? "例如 ublock-origin" : "详情页地址末尾的 32 位小写字母", MaxLength = 100 };
                var label = new TextBox { Header = "收藏名称", MaxLength = 60 };
                var preview = Text("只打开官方详情页，安装和权限由你在浏览器中确认。");
                saved.SelectionChanged += (_, _) =>
                {
                    if (saved.SelectedIndex < 0) return;
                    var e = entries[saved.SelectedIndex];
                    code.Text = e.Code;
                    label.Text = e.Label;
                };
                code.TextChanged += (_, _) =>
                {
                    try { preview.Text = Listing(gecko, code.Text.Trim()); }
                    catch (ArgumentException ex) { preview.Text = ex.Message; }
                };
                form.Children.Add(saved);
                form.Children.Add(code);
                form.Children.Add(preview);
                form.Children.Add(label);
                form.Children.Add(Line(ActionButton("启动并查看", () => Open(p, Listing(gecko, code.Text.Trim()))),
                    Command("收藏", () =>
                    {
                        var key = code.Text.Trim();
                        _ = Listing(gecko, key);
                        var name = label.Text.Trim();
                        if (name.Length == 0 || name.Any(char.IsControl)) throw new ArgumentException("请填写有效的收藏名称。");
                        Change(items =>
                        {
                            if (items.Any(e => e.Gecko == gecko && e.Code == key))
                                throw new ArgumentException("该条目已经收藏。");
                            items.Add(new(name, key, gecko, gecko ? "" : key, "", [], [], []));
                            return true;
                        });
                        Store(p);
                        notice.Text = $"已收藏「{name}」，可在部署与版本页分配。";
                    }), Command("移除收藏", () =>
                    {
                        var key = code.Text.Trim();
                        Change(items =>
                        {
                            var entry = items.FirstOrDefault(e => e.Gecko == gecko && e.Code == key)
                                ?? throw new ArgumentException("请选择要移除的收藏。");
                            if (entry.Targets.Length != 0) throw new InvalidOperationException("请先撤销此扩展的分配。");
                            return items.Remove(entry);
                        });
                        Store(p);
                        notice.Text = "已移除收藏，保留浏览器中的扩展。";
                    })));
            }
            picker.SelectionChanged += (_, _) =>
            {
                try { Fill(); } catch (Exception ex) { notice.Text = ex.Message; }
            };
            Fill();
        }

        void Deploy(int index = 0)
        {
            Begin("集中部署与版本维护");
            var entries = Load();
            if (entries.Length == 0) { body.Children.Add(Text("请先到官方商店页收藏扩展。")); return; }
            var picker = new ComboBox { Header = "商店收藏", ItemsSource = entries.Select(e =>
                $"{e.Label} · {(e.Gecko ? "Firefox" : "Chromium")} · {e.Code}").ToArray(),
                SelectedIndex = Math.Clamp(index, 0, entries.Length - 1) };
            body.Children.Add(picker);
            picker.SelectionChanged += (_, _) => { if (picker.SelectedIndex >= 0) Render(picker.SelectedIndex); };
            void Render(int position)
            {
                // 切换条目时重建表单，防止把旧条目的勾选、版本或异步查询结果带到新条目。
                while (body.Children.Count > 2) body.Children.RemoveAt(2);
                int token = ++generation;
                notice.Text = "";
                var e = entries[position];
                var id = new TextBox { Header = e.Gecko ? "Firefox 扩展 ID（可在 about:support 核对）" : "扩展 ID",
                    IsReadOnly = !e.Gecko, Text = e.Identifier, MaxLength = 255 };
                var minimum = new TextBox { Header = "最低版本", PlaceholderText = "例如 1.10.0，留空只检查是否存在",
                    Text = e.Minimum, MaxLength = 59 };
                body.Children.Add(id);
                if (e.Gecko)
                {
                    var suggestion = new StackPanel();
                    body.Children.Add(ActionButton("查询 Mozilla 商店 ID 与版本", async () =>
                    {
                        // 仅按用户点击查询短名，不发送任何环境信息，也不跟随重定向。
                        using var client = new HttpClient(new HttpClientHandler { AllowAutoRedirect = false, UseCookies = false })
                            { Timeout = TimeSpan.FromSeconds(18), MaxResponseContentBufferSize = 2 * 1024 * 1024 };
                        var bytes = await client.GetByteArrayAsync($"https://addons.mozilla.org/api/v5/addons/addon/{e.Code}/");
                        if (token != generation) return;
                        using var doc = JsonDocument.Parse(bytes);
                        var info = doc.RootElement;
                        var guid = Field(info, "guid");
                        var version = Field(info.GetProperty("current_version"), "version");
                        if (Field(info, "slug") != e.Code || Field(info, "type") != "extension" || !ValidId(guid) ||
                            version.Length is 0 or > 100 || version.Any(char.IsControl))
                            throw new InvalidDataException("商店信息不匹配，请手动核对。");
                        if (id.Text.Trim() != "" && id.Text.Trim() != guid)
                            throw new InvalidOperationException("已填写的 ID 与商店不符，请核对后再查询。");
                        id.Text = guid;
                        suggestion.Children.Clear();
                        suggestion.Children.Add(Text("商店版本 " + version));
                        if (Number(version)) suggestion.Children.Add(Command("用作最低版本", () => minimum.Text = version));
                    }));
                    body.Children.Add(suggestion);
                }
                body.Children.Add(minimum);
                if (e.History.Length > 0)
                {
                    var history = new ComboBox { PlaceholderText = "恢复历史最低要求", ItemsSource = e.History };
                    history.SelectionChanged += (_, _) => { if (history.SelectedItem is string v) minimum.Text = v; };
                    body.Children.Add(history);
                }
                body.Children.Add(Text("每次常规启动最多打开一个缺失或版本过低的扩展页面。重新保存可再次提醒。撤销分配不会卸载扩展。"));
                var targets = profiles().Where(p => Compatible(p, e)).ToArray();
                var boxes = targets.Select(p => new CheckBox { Content = $"{p.Name} · {p.Group} · {p.Browser}",
                    IsChecked = e.Targets.Contains(p.Id), IsEnabled = !runtime.Running(p.Id) }).ToArray();
                void Select(bool value)
                {
                    foreach (var box in boxes.Where(b => b.IsEnabled)) box.IsChecked = value;
                }
                body.Children.Add(Line(Command("全选已停止", () => Select(true)), Command("清空", () => Select(false))));
                if (boxes.Length == 0) body.Children.Add(Text("暂无兼容环境。"));
                foreach (var box in boxes) body.Children.Add(box);
                void Save(string[] ids)
                {
                    Assign(e, id.Text.Trim(), minimum.Text.Trim(), ids);
                    Deploy(position);
                    notice.Text = ids.Length == 0 ? "已撤销分配。" : $"已为 {ids.Length} 个环境保存分配，可在本地清单查看版本状态。";
                }
                body.Children.Add(Line(Command("保存分配", () =>
                {
                    var ids = targets.Where((_, i) => boxes[i].IsChecked == true).Select(p => p.Id).ToArray();
                    if (ids.Length == 0) throw new ArgumentException("请选择兼容环境，或点击撤销分配。");
                    Save(ids);
                }), Command("撤销分配", () => Save([]))));
            }
            Render(picker.SelectedIndex);
        }

        async Task Refresh()
        {
            Begin("本地扩展清单");
            int token = generation;
            var entries = Load();
            var search = new TextBox { PlaceholderText = "搜索环境、分组、浏览器、扩展名称或 ID" };
            body.Children.Add(search);
            body.Children.Add(Text("仅检查 Islet 环境。Chromium 的 Default 目录可能保留旧版本文件，启用状态请在浏览器管理页确认。"));
            var progress = Text("正在读取…");
            body.Children.Add(progress);
            var cards = new List<(StackPanel panel, string keywords)>();
            void Filter()
            {
                int count = 0;
                foreach (var (panel, keywords) in cards)
                {
                    bool visible = keywords.Contains(search.Text.Trim(), StringComparison.OrdinalIgnoreCase);
                    panel.Visibility = visible ? Visibility.Visible : Visibility.Collapsed;
                    if (visible) count++;
                }
                progress.Text = $"显示 {count} 个环境";
            }
            search.TextChanged += (_, _) => Filter();
            foreach (var p in profiles().ToArray())
            {
                var card = new StackPanel { Spacing = 6, Margin = new Thickness(0, 6, 0, 8) };
                var title = $"{p.Name}   ·   {p.Browser}   {p.Group}";
                card.Children.Add(Text(title, 17));
                Row[]? rows = null;
                try { rows = await Task.Run(() => Inventory(p)); }
                catch (Exception) { card.Children.Add(Text("清单无法读取，请在浏览器中核对。")); }
                if (generation != token) return;
                var keywords = new List<string> { title };
                var stopped = !runtime.Running(p.Id);
                foreach (var e in entries.Where(e => Compatible(p, e) && e.Targets.Contains(p.Id)))
                {
                    var status = "清单未知";
                    if (rows != null)
                    {
                        try { status = await Status(e, rows); }
                        catch (Exception) { status = "版本检查失败"; }
                        if (generation != token) return;
                    }
                    var baseline = e.Minimum == "" ? "" : " ≥ " + e.Minimum;
                    keywords.Add($"{e.Label} {e.Identifier} {e.Code}");
                    card.Children.Add(Text($"已分配 · {e.Label}{baseline} · {status}"));
                    if (stopped && Review(status))
                        card.Children.Add(ActionButton("安装或更新 · " + e.Label, () => Open(p, Listing(e.Gecko, e.Code))));
                }
                if (rows?.Length == 0) card.Children.Add(Text("未发现本地扩展"));
                if (rows != null)
                {
                    foreach (var r in rows)
                    {
                        keywords.Add($"{r.name} {r.identifier}");
                        card.Children.Add(Text($"{r.name}   {r.version} · {r.state}" +
                            (r.name == r.identifier ? "" : $"   {r.identifier}")));
                    }
                }
                var manage = p.Browser switch
                {
                    "Edge" => "edge://extensions/", "Brave" => "brave://extensions/",
                    "Firefox" or "IsletGecko" => "about:addons", _ => "chrome://extensions/"
                };
                // 管理页仅由浏览器类型决定，走运行时的固定地址校验，不消耗商店提醒。
                if (stopped) card.Children.Add(Line(Command("商店安装", () => Store(p)),
                    ActionButton("打开扩展管理页", () => Open(p, manage))));
                else card.Children.Add(Text($"环境运行中，可在地址栏输入 {manage}，或停止后刷新清单。"));
                cards.Add((card, string.Join(" ", keywords)));
                body.Children.Add(card);
            }
            Filter();
        }

        root.Children.Add(Line(ActionButton("刷新清单", Refresh), Command("官方商店", () => Store()),
            Command("部署与版本", () => Deploy())));
        root.Children.Add(notice);
        root.Children.Add(body);
        var scroll = new ScrollViewer { Content = root };
        scroll.Loaded += async (_, _) =>
        {
            if (generation != 0) return;
            try { await Refresh(); } catch (Exception ex) { notice.Text = ex.Message; }
        };
        scroll.Unloaded += (_, _) => generation++;
        return scroll;
    }
}
