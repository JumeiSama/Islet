using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Media;
using Microsoft.UI.Xaml.Media.Imaging;
using Microsoft.UI;
using System.Diagnostics;
using global::Windows.Graphics;
using Microsoft.UI.Text;

namespace Islet.Windows;

internal sealed partial class MainWindow : Window
{
    private readonly Workspace store = new();
    private readonly ProxyService proxies = new();
    private readonly BrowserRuntime runtime;
    private readonly ExtensionCenter extensions;
    private readonly KernelCenter kernels;
    // 退出期间禁用整个内容树，阻止键盘快捷键和鼠标重复触发启动。
    private readonly ContentControl root = new() { HorizontalContentAlignment=HorizontalAlignment.Stretch,VerticalContentAlignment=VerticalAlignment.Stretch };
    private readonly Grid nav = new();
    private readonly StackPanel menu = new() { Spacing=5, Margin=new Thickness(12,18,12,18) };
    private readonly ContentControl host = new() { HorizontalContentAlignment=HorizontalAlignment.Stretch, VerticalContentAlignment=VerticalAlignment.Stretch };
    private readonly InfoBar info = new() { Severity=InfoBarSeverity.Error };
    private readonly TextBlock heading = Label("浏览器环境",26,true);
    private readonly DispatcherTimer timer = new() { Interval=TimeSpan.FromMinutes(15) };
    private readonly HashSet<string> selected = [];
    private string current="浏览器环境", search="";
    private string? group;
    private int filter;
    private bool closing, closed, editing;
    private static readonly string[] names = ["浏览器环境","环境模板","内核管理","代理池","扩展中心","窗口同步","本机设置"];
    private static readonly string[] icons = ["\uE80A","\uE8C8","\uE950","\uE774","\uEA86","\uE8B9","\uE713"];
    private static readonly string[] looks = ["跟随系统","瓷白","石墨","雾蓝","松绿","藤紫","砂金"];
    private static readonly string[] engines = ["Edge","Chrome","Firefox","Brave","IsletGecko","IsletChromium"];

    public MainWindow()
    {
        Title="Islet  ·  屿境浏览器";
        AppWindow.SetIcon(Path.Combine(AppContext.BaseDirectory,"Islet.ico"));
        AppWindow.Resize(new SizeInt32(1220,800));
        kernels=new KernelCenter(InUse,RefreshKernels);
        runtime=new BrowserRuntime(proxies,kernels.Resolve,RuntimeChanged);
        extensions=new ExtensionCenter(()=>store.Profiles,runtime,Bridge.Status);
        var mark = new Image {Width=40,Height=40,Source=new BitmapImage(new Uri(Path.Combine(AppContext.BaseDirectory,"Islet.png")))};
        var brand=Line(mark,Column(1,Label("Islet",19,true),Muted("屿境浏览器")));
        brand.Margin=new Thickness(16,5,0,18);
        // 导航项由实际的分组和当前页生成。按钮持有目标分组，避免筛选重建时
        // NavigationView 的选择索引仍指向已经删除的容器。
        nav.ColumnDefinitions.Add(new ColumnDefinition {Width=new GridLength(220)});
        nav.ColumnDefinitions.Add(new ColumnDefinition());
        var sidebar = new ScrollViewer {Content=Column(0,brand,menu),Padding=new Thickness(0,20,0,0)};
        nav.Children.Add(sidebar);
        var content = new Grid {Padding=new Thickness(24,20,24,20),RowSpacing=14};
        content.RowDefinitions.Add(new RowDefinition {Height=GridLength.Auto});
        content.RowDefinitions.Add(new RowDefinition {Height=GridLength.Auto});
        content.RowDefinitions.Add(new RowDefinition());
        content.Children.Add(heading);
        Grid.SetRow(info,1); content.Children.Add(info);
        Grid.SetRow(host,2); content.Children.Add(host);
        Grid.SetColumn(content,1);
        nav.Children.Add(content);
        root.Content=nav;
        Content=root;
        Appearance();
        Navigation();
        Render();
        AppWindow.Closing += async (_,args) => {
            if (closed) return;
            args.Cancel=true;
            if (closing) return;
            closing=true;
            try {
                if (store.Profiles.Any(p=>runtime.Running(p.Id)) &&
                    !await Confirm("停止所有环境并退出？","请先保存浏览器中的工作。","停止并退出")) return;
                timer.Stop();
                root.IsEnabled=false;
                await runtime.StopAllAsync();
                runtime.Dispose();
                closed=true;
                Close();
            } catch(Exception ex) { Error(ex); root.IsEnabled=true; }
            finally { closing=false; }
        };
    }

    private bool InUse(string name) => store.Profiles.Any(p=>p.Browser==name && runtime.Running(p.Id));
    private void RuntimeChanged() => DispatcherQueue.TryEnqueue(()=>{
        if (!closing && !closed && current=="浏览器环境" && !editing) Render();
    });
    private void RefreshKernels() => DispatcherQueue.TryEnqueue(()=>{
        if (!closing && !closed && current=="内核管理") Render();
    });

    internal async void Start()
    {
        try {
            if (Paths.IsTest) {
                await TestAsync();
                return;
            }
            timer.Tick+=async (_,_)=>await Guard(kernels.ScheduledAsync);
            timer.Start();
            await kernels.ScheduledAsync();
        } catch(Exception ex) { if (Paths.IsTest) App.Report(ex); else Error(ex); }
    }
    private async Task TestAsync()
    {
        // 在真正的 WinUI 消息循环内逐页加载，再验证同一发行目录的 Swift 和 Mihomo。
        App.Trace("START desktop self-test");
        await store.SelfTestAsync(); App.Trace("PASS Swift bridge, persistence, templates, batch, extension versions");
        await proxies.SelfTestAsync(); App.Trace("PASS embedded Mihomo and protected storage");
        await proxies.TestForwardingAsync(); App.Trace("PASS Mihomo HTTP forwarding via loopback");
        await runtime.SelfTestAsync(); App.Trace("PASS Windows processes, ports, profile preferences");
        await extensions.SelfTestAsync(); App.Trace("PASS extension inventory, assignments, history and store reminders");
        await kernels.SelfTestAsync(); App.Trace("PASS kernel validation");
        foreach(var page in names) {
            App.Trace("Loading "+page);
            current=page;
            Navigation();
            Render();
            await Task.Delay(350);
            if (host.Content is not FrameworkElement element || element.ActualWidth<=0) throw new Exception("Empty view: "+page);
            App.Trace("PASS WinUI "+page);
        }
        var installed=engines.Where(name=>kernels.Resolve(name)!=null).ToArray();
        App.Trace("Detected "+string.Join(", ",installed));
        // 两种上游浏览器分别验证，不允许浏览器缺失时跳过整个启动测试。
        if (!installed.Contains("Firefox") || !installed.Any(b=>b is "Edge" or "Chrome"))
            throw new InvalidOperationException("验收机需要 Firefox 和 Edge 或 Chrome。");
        foreach(var browser in installed) {
            var profile=new Profile { Id=Guid.NewGuid().ToString(),Name="独立启动测试",Browser=browser };
            await runtime.StartAsync(profile,"about:blank");
            await Task.Delay(1600);
            if (!runtime.Running(profile.Id)) throw new Exception("Browser exited early");
            await runtime.StopAsync(profile.Id);
            if (runtime.Running(profile.Id)) throw new Exception("Browser did not stop");
            App.Trace("PASS isolated launch and stop "+profile.Browser);
        }
        runtime.Dispose();
        App.Trace("PASS desktop self-test");
        closed=true; Close();
        try { Directory.Delete(Paths.Root,true); } catch(IOException) { }
        Environment.Exit(0);
    }

    private void Navigation()
    {
        menu.Children.Clear();
        void Link(int index,string text,string icon,string? target=null)
        {
            bool active=current==names[index] && group==target;
            var button=new Button {
                Content=Line(new FontIcon {Glyph=icon,FontSize=16}, Label(text,14,active)),
                HorizontalAlignment=HorizontalAlignment.Stretch, HorizontalContentAlignment=HorizontalAlignment.Left,
                Padding=new Thickness(12,10,8,10), BorderThickness=new Thickness(0),
                Background=active?Fill("#006D70"):new SolidColorBrush(Microsoft.UI.Colors.Transparent)
            };
            if(active) button.Foreground=Fill("#FFFFFF");
            Automation(button,text);
            button.Click+=(_,_)=>{
                current=names[index]; group=target;
                search="";filter=0;selected.Clear();info.IsOpen=false;
                Navigation();Render();
            };
            menu.Children.Add(button);
        }
        for(int index=0;index<names.Length;index++) Link(index,names[index],icons[index]);
        var groups=Muted("环境分组");
        groups.Margin=new Thickness(12,20,0,5);
        menu.Children.Add(groups);
        foreach(var g in store.Profiles.GroupBy(p=>p.Group).OrderBy(g=>g.Key))
            Link(0,$"{(g.Key==""?"未分组":g.Key)}   {g.Count()}","\uE8B7",g.Key);
    }
    private void Render()
    {
        heading.Text=group==null ? current : string.IsNullOrEmpty(group) ? "未分组" : group;
        host.Content=current switch {
            "环境模板"=>Templates(),
            "内核管理"=>kernels.Page(),
            "代理池"=>proxies.Page(id=>store.Profiles.Any(p=>p.ProxyId==id),Navigation),
            "扩展中心"=>extensions.Page(),
            "窗口同步"=>SyncPage(),
            "本机设置"=>Settings(),
            _=>ProfilesPage()
        };
    }
    private void Appearance()
    {
        nav.RequestedTheme=store.Appearance switch { "跟随系统"=>ElementTheme.Default,"石墨"=>ElementTheme.Dark,_=>ElementTheme.Light };
        nav.Background=store.Appearance switch {
            "雾蓝"=>Fill("#E8F1FC"),"松绿"=>Fill("#E9F4EA"),"藤紫"=>Fill("#F2ECFB"),"砂金"=>Fill("#F7F0E2"),
            "石墨"=>Fill("#1E232B"),"瓷白"=>Fill("#F6F8FA"),_=>null
        };
    }
    private static SolidColorBrush Fill(string value)=>new(ColorHelper.FromArgb(255,Convert.ToByte(value[1..3],16),
        Convert.ToByte(value[3..5],16),Convert.ToByte(value[5..7],16)));
    private static TextBlock Label(string s,double size=14,bool bold=false) => new() { Text=s,FontSize=size,
        FontWeight=bold?FontWeights.SemiBold:FontWeights.Normal,VerticalAlignment=VerticalAlignment.Center,TextWrapping=TextWrapping.Wrap };
    private static TextBlock Muted(string text) { var l=Label(text,12);l.Opacity=0.76;return l; }
    private static StackPanel Column(double gap,params UIElement[] items)
    {
        var panel=new StackPanel {Spacing=gap};
        foreach(var item in items) panel.Children.Add(item);
        return panel;
    }
    private static StackPanel Line(params UIElement[] items)
    {
        var p=Column(10,items);p.Orientation=Orientation.Horizontal;return p;
    }
    private static ScrollViewer Scroll(UIElement content)=>new() {Content=content, HorizontalScrollBarVisibility=ScrollBarVisibility.Auto,
        HorizontalScrollMode=ScrollMode.Enabled,VerticalScrollBarVisibility=ScrollBarVisibility.Auto};
    private static Border Card(UIElement child)=>new() {Child=child,Padding=new Thickness(15,12,15,12),CornerRadius=new CornerRadius(9),
        BorderBrush=Fill("#9199A4"),BorderThickness=new Thickness(0.5)};
    private static ComboBox Choices(IEnumerable<string> values,string? value=null,string? title=null)
    {
        var options=values.ToArray();
        return new ComboBox {Header=title,ItemsSource=options,SelectedIndex=Math.Max(0,Array.IndexOf(options,value)),MinWidth=120};
    }
    private void Error(Exception ex) { info.Severity=InfoBarSeverity.Error;info.Message=ex.Message;info.IsOpen=true; }
    private async Task Guard(Func<Task> act) {try {await act();} catch(Exception ex) {Error(ex);} }
    private Button ActionButton(string text,Func<Task> act,bool accent=false)
    {
        var b=new Button {Content=text,VerticalAlignment=VerticalAlignment.Center};
        if (accent) b.Style=(Style)Application.Current.Resources["AccentButtonStyle"];
        b.Click+=async (_,_)=>{b.IsEnabled=false;try {await Guard(act);} finally {b.IsEnabled=true;}};
        return b;
    }
    private ContentDialog Dialog(string title,object body,string ok)=>new() {Title=title,Content=body,CloseButtonText="取消",PrimaryButtonText=ok,
        DefaultButton=ContentDialogButton.Close,XamlRoot=nav.XamlRoot,RequestedTheme=nav.RequestedTheme};
    private async Task<bool> Confirm(string title,string details,string ok)=>await Dialog(title,details,ok).ShowAsync()==ContentDialogResult.Primary;
}
