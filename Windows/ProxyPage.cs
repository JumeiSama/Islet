using System.Diagnostics;
using System.Net;
using System.Net.Http;
using System.Net.Sockets;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using global::Windows.ApplicationModel.DataTransfer;
using global::Windows.Storage.Pickers;
using Fields = System.Collections.Generic.Dictionary<string, string>;

namespace Islet.Windows;

internal sealed partial class ProxyService
{
    private bool busy;

    // 检测实例只服务这一次请求。先验证监听属于刚启动的进程，再发送无 Cookie、无跳转的 HTTPS 请求。
    private async Task<long> CheckAsync(string id)
    {
        using var timeout = new CancellationTokenSource(TimeSpan.FromSeconds(18));
        int port;
        using (var listener = new TcpListener(IPAddress.Loopback, 0))
        {
            listener.Start();
            port = ((IPEndPoint)listener.LocalEndpoint).Port;
        }
        var temp = Directory.CreateTempSubdirectory("Islet-Check-");
        try
        {
            var process = await StartAsync(id, port, temp.FullName);
            try
            {
                using var job = Win32.Track(process);
                while (!Win32.OwnsListener(process.Id, port))
                {
                    if (process.HasExited) throw new IOException();
                    await Task.Delay(100, timeout.Token);
                }
                using var http = new HttpClient(new HttpClientHandler
                {
                    Proxy = new WebProxy($"http://127.0.0.1:{port}"), UseProxy = true,
                    AllowAutoRedirect = false, UseCookies = false
                });
                var timer = Stopwatch.StartNew();
                using var response = await http.GetAsync("https://www.gstatic.com/generate_204",
                    HttpCompletionOption.ResponseHeadersRead, timeout.Token);
                if (response.StatusCode != HttpStatusCode.NoContent || process.HasExited ||
                    !Win32.OwnsListener(process.Id, port)) throw new IOException();
                return timer.ElapsedMilliseconds;
            }
            finally { Stop(process); }
        }
        finally { temp.Delete(true); }
    }

    // 对话框只持有可显示的标签，行号用于区分同名同地址但凭据不同的节点。
    // 在确认之前不生成 ID、不接触 DPAPI；取消或关闭窗口都不会改变已绑定的节点。
    private static async Task<List<Fields>?> ChooseAsync(XamlRoot root, ImportResult result, int capacity, string summary)
    {
        var labels = result.Nodes.Select((node, index) =>
        {
            var host = node["server"];
            if (host.Contains(':')) host = $"[{host}]";
            return $"{index + 1}.  {node["name"]}  ·  {node["type"].ToUpperInvariant()}  ·  {host}:{node["port"]}";
        }).ToArray();
        var choices = new ListView
        {
            Height = 235, ItemsSource = labels, SelectionMode = ListViewSelectionMode.Multiple,
            IsMultiSelectCheckBoxEnabled = true
        };
        var all = new Button { Content = "全选" };
        var none = new Button { Content = "清空" };
        var count = new TextBlock { VerticalAlignment = VerticalAlignment.Center };
        var bar = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 8, Children = { all, none, count } };
        var dialog = new ContentDialog
        {
            XamlRoot = root, Title = "预览并选择节点", PrimaryButtonText = "导入所选", CloseButtonText = "取消",
            IsPrimaryButtonEnabled = false,
            Content = new StackPanel
            {
                Spacing = 8, Children =
                {
                    new TextBlock { Text = summary, TextWrapping = TextWrapping.Wrap },
                    bar, choices,
                    new TextBlock { Text = "仅保存勾选的节点。解析通过后，仍需检测连接。", TextWrapping = TextWrapping.Wrap }
                }
            }
        };
        void Update()
        {
            int n = choices.SelectedItems.Count;
            count.Text = n > capacity ? $"最多可选 {capacity} 项" : $"已选 {n} / {labels.Length}";
            dialog.IsPrimaryButtonEnabled = n > 0 && n <= capacity;
        }
        choices.SelectionChanged += (_, _) => Update();
        all.Click += (_, _) => choices.SelectAll();
        none.Click += (_, _) => choices.SelectedItems.Clear();
        dialog.Opened += (_, _) => { choices.SelectAll(); Update(); };
        if (await dialog.ShowAsync() != ContentDialogResult.Primary) return null;
        var selected = choices.SelectedItems.Cast<string>().ToHashSet(StringComparer.Ordinal);
        return result.Nodes.Where((_, i) => selected.Contains(labels[i])).ToList();
    }

    public UIElement Page(Func<string, bool> isBound, Action refresh)
    {
        var panel = new StackPanel { Spacing = 12, Padding = new Thickness(20) };
        panel.Children.Add(new TextBlock { Text = "代理节点", FontSize = 24 });
        var note = new TextBlock { TextWrapping = TextWrapping.Wrap, Opacity = 0.8 };
        panel.Children.Add(note);
        var view = new ScrollViewer { Content = panel };
        if (unreadable)
        {
            note.Text = "无法用当前 Windows 用户解密或读取节点库。已保留原文件并暂停写入。";
            return view;
        }
        note.Text = "粘贴或选择 Clash YAML、SS 链接或 Base64 列表（UTF-8，最多 4 MiB）。支持 HTTP、SOCKS5、SS、Trojan、Hysteria2、VMess、VLESS（TLS）、AnyTLS 和 TUIC 基础配置。";
        var address = new PasswordBox { Header = "HTTPS 订阅", PlaceholderText = "https://…", MaxLength = 8192 };
        var actions = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 8 };
        var paste = new Button { Content = "粘贴并解析" };
        var local = new Button { Content = "选择文件…" };
        var download = new Button { Content = "解析订阅" };
        actions.Children.Add(paste);
        actions.Children.Add(local);
        actions.Children.Add(download);
        var status = new TextBlock { TextWrapping = TextWrapping.Wrap };
        var search = new TextBox { PlaceholderText = "搜索名称或协议" };
        var list = new ListView { Height = 250, SelectionMode = ListViewSelectionMode.Single };
        var buttons = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 8 };
        var check = new Button { Content = "检测连接" };
        var remove = new Button { Content = "删除节点" };
        buttons.Children.Add(check);
        buttons.Children.Add(remove);
        foreach (var element in new UIElement[] { address, actions,
            new TextBlock { Text = "确认后才保存。仅使用内联节点，忽略规则、脚本和外部订阅源，不保存订阅地址。",
                            TextWrapping = TextWrapping.Wrap, Opacity = 0.8 },
            status, search, list, buttons,
            new TextBlock { Text = "检测会通过所选节点访问 www.gstatic.com，仅在收到 HTTP 204 时显示耗时。",
                            TextWrapping = TextWrapping.Wrap, Opacity = 0.8 } })
            panel.Children.Add(element);

        // 用 ID 保持选中状态，即使重名、排序或搜索也不会删错节点。避免把凭据放进控件树。
        string? Selected() => (list.SelectedItem as ListViewItem)?.Tag as string;
        void UpdateButtons()
        {
            var id = Selected();
            check.IsEnabled = id != null;
            remove.IsEnabled = id != null && !isBound(id);
        }
        void Render()
        {
            var selected = Selected();
            list.Items.Clear();
            foreach (var (id, node) in entries.OrderBy(p => p.Value["name"]))
            {
                var label = $"{node["name"]}    ·    {node["type"].ToUpperInvariant()}";
                if (!label.Contains(search.Text.Trim(), StringComparison.OrdinalIgnoreCase)) continue;
                var row = new ListViewItem { Tag = id, Content = isBound(id) ? label + "    ·    已绑定" : label };
                list.Items.Add(row);
                if (id == selected) list.SelectedItem = row;
            }
            UpdateButtons();
        }
        async Task RunAsync(Func<Task> work, string failure)
        {
            if (busy) { status.Text = "请等待当前操作完成。"; return; }
            busy = true;
            panel.IsHitTestVisible = false;
            paste.IsEnabled = local.IsEnabled = download.IsEnabled = check.IsEnabled = remove.IsEnabled = false;
            try { await work(); }
            catch (OperationCanceledException) { status.Text = "操作超时或已取消。"; }
            catch (Exception) { status.Text = failure; } // 异常可能带有订阅令牌或 YAML 原文，不直接显示。
            finally
            {
                panel.IsHitTestVisible = true;
                paste.IsEnabled = local.IsEnabled = download.IsEnabled = true;
                busy = false;
                UpdateButtons();
            }
        }
        async Task ImportAsync(string source)
        {
            status.Text = "正在解析并检查重复节点…";
            var stored = entries;
            var result = await Task.Run(() =>
            {
                var parsed = Parse(source);
                parsed.ExcludeDuplicates(stored.Values);
                return parsed;
            });
            var summary = $"可导入 {result.Nodes.Count} 项，跳过重复 {result.Duplicates} 项、无效或不支持 {result.Skipped} 项。";
            if (result.Skipped != 0)
                summary += $"\n请检查第 {string.Join("、", result.InvalidLines.Take(6))}{(result.Skipped > 6 ? " 等" : "")} 行。";
            status.Text = summary;
            if (result.Nodes.Count == 0 || !panel.IsLoaded) return;
            if (entries.Count >= MaxNodes) { status.Text = $"已达到 {MaxNodes} 个节点上限，请先清理。"; return; }
            var selected = await ChooseAsync(panel.XamlRoot, result, MaxNodes - entries.Count, summary);
            if (selected == null || selected.Count == 0) { status.Text = "已取消导入，节点库未更改。"; return; }
            var next = new Dictionary<string, Fields>(entries);
            foreach (var node in selected) next.Add(Guid.NewGuid().ToString("N"), node);
            Save(next);
            search.Text = "";
            Render();
            status.Text = $"已导入 {selected.Count} 个节点，跳过重复 {result.Duplicates} 个、无效或不支持 {result.Skipped} 个。";
            refresh();
        }

        search.TextChanged += (_, _) => Render();
        list.SelectionChanged += (_, _) => UpdateButtons();
        // 只在明确点击时读取剪贴板文本，不监听剪贴板，也不将含密码的原文显示在页面上。
        paste.Click += async (_, _) => await RunAsync(async () =>
        {
            var data = Clipboard.GetContent();
            if (!data.Contains(StandardDataFormats.Text)) { status.Text = "剪贴板中没有文本。"; return; }
            await ImportAsync(await data.GetTextAsync());
        }, "无法读取或解析剪贴板。请检查文本格式、大小及节点库写入权限。");
        local.Click += async (_, _) => await RunAsync(async () =>
        {
            var picker = new FileOpenPicker();
            picker.FileTypeFilter.Add(".yaml");
            picker.FileTypeFilter.Add(".yml");
            picker.FileTypeFilter.Add(".txt");
            picker.FileTypeFilter.Add(".json");
            var handle = Microsoft.UI.Win32Interop.GetWindowFromWindowId(panel.XamlRoot.ContentIslandEnvironment.AppWindowId);
            WinRT.Interop.InitializeWithWindow.Initialize(picker, handle);
            var file = await picker.PickSingleFileAsync();
            if (file == null) return;
            status.Text = "正在读取配置…";
            await using var stream = await file.OpenStreamForReadAsync();
            await ImportAsync(await ReadYamlAsync(stream, CancellationToken.None));
        }, "文件导入失败。请检查 UTF-8 编码、文件大小、节点格式和写入权限。");
        download.Click += async (_, _) => await RunAsync(async () =>
        {
            var url = address.Password;
            address.Password = "";
            status.Text = "正在获取订阅…";
            await ImportAsync(await DownloadAsync(url));
        }, "订阅导入失败。请使用直接返回 Clash YAML、SS 或 Base64 列表的 HTTPS 地址，不支持重定向。");
        check.Click += async (_, _) => await RunAsync(async () =>
        {
            if (Selected() is not { } id) return;
            status.Text = "正在检测连接…";
            status.Text = $"{entries[id]["name"]} · HTTP 204 · {await CheckAsync(id)} ms";
        }, "检测失败。请检查内置 Mihomo、节点配置及测试站点可达性。");
        remove.Click += async (_, _) => await RunAsync(async () =>
        {
            if (Selected() is not { } id || isBound(id)) return;
            var confirm = new ContentDialog
            {
                XamlRoot = panel.XamlRoot, Title = "删除代理节点？", Content = entries[id]["name"],
                PrimaryButtonText = "删除", CloseButtonText = "取消", DefaultButton = ContentDialogButton.Close
            };
            if (await confirm.ShowAsync() != ContentDialogResult.Primary) return;
            if (isBound(id)) { status.Text = "请先解除环境绑定。"; return; }
            var next = new Dictionary<string, Dictionary<string, string>>(entries);
            if (!next.Remove(id)) return;
            Save(next);
            Render();
            status.Text = "已删除节点。";
            refresh();
        }, "删除失败，请检查节点库写入权限。");
        status.Text = $"共 {entries.Count} 个节点。已绑定的节点需先解除绑定才能删除。";
        Render();
        return view;
    }
}
