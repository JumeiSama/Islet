using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using System.Diagnostics;

namespace Islet.Windows;

internal sealed partial class MainWindow
{
    private static readonly string[] sizes=["","1280x800","1366x768","1440x900","1536x960","1600x900","1920x1080"];
    private static CheckBox Check(string label,bool value=false)=>new() { Content=label,IsChecked=value };
    private static TextBox Input(string title,string text="",string hint="")=>new() {Header=title,Text=text,PlaceholderText=hint};
    private static ComboBox SizePicker(string size)
    {
        var picker=Choices(sizes.Select(x=>x.Length==0?"浏览器默认":x),size,"窗口尺寸");
        picker.SelectedIndex=Math.Max(0,Array.IndexOf(sizes,size));
        return picker;
    }
    private ComboBox Nodes(string id,out string[] ids)
    {
        // 下拉框与 ID 数组使用相同的快照，防止重名的节点选错。
        var pool=proxies.Nodes.ToList();
        if (id!="" && !pool.Any(x=>x.Key==id)) pool.Add(new(id,"节点不可用"));
        ids=["",..pool.Select(x=>x.Key)];
        var box=Choices(new[]{"系统网络"}.Concat(pool.Select(x=>x.Value)),null,"网络出口");
        box.SelectedIndex=Math.Max(0,Array.IndexOf(ids,id));
        box.MaxWidth=360;
        return box;
    }
    private async Task StartProfile(Profile p)
    {
        string? page=await extensions.PendingUrlAsync(p);
        await runtime.StartAsync(p,page);
        if (page!=null) extensions.Acknowledge(p,page);
    }
    private UIElement ProfilesPage()
    {
        var find=new TextBox {PlaceholderText="搜索环境、分组或节点",Text=search,Width=225};
        var state=Choices(["全部状态","运行中","已停止"]);
        state.SelectedIndex=filter;
        var cards=new StackPanel {Spacing=7};
        var count=Label("");
        var all=Check("全选已停止");
        var edit=ActionButton("批量修改",BatchEdit);
        var create=ActionButton("新建环境",()=>Edit(new Profile {Group=group??""}),true);
        void Update() {
            count.Text=$"共 {cards.Children.Count} 个环境   ·   已选 {selected.Count}";
            edit.IsEnabled=selected.Count>0;
        }
        string[] available=[];
        void Refresh() {
            var nodes=proxies.Nodes;
            string Proxy(Profile p)=>p.ProxyId==""?"系统网络":nodes.GetValueOrDefault(p.ProxyId,"节点不可用");
            var visible=store.Profiles.Where(p=>(group==null||p.Group==group) &&
                (filter==0||runtime.Running(p.Id)==(filter==1)) &&
                $"{p.Name} {p.Browser} {p.Group} {Proxy(p)}".Contains(search.Trim(),StringComparison.OrdinalIgnoreCase)).ToArray();
            available=visible.Where(p=>!runtime.Running(p.Id)).Select(p=>p.Id).ToArray();
            selected.IntersectWith(available);
            cards.Children.Clear();
            all.IsChecked=selected.Count>0 && selected.Count==visible.Count(p=>!runtime.Running(p.Id));
            foreach(var p in visible) {
                bool live=runtime.Running(p.Id);
                var check=Check("",selected.Contains(p.Id));
                check.MinWidth=30;check.Width=32;check.IsEnabled=!live;
                Automation(check,"选择 "+p.Name);
                check.Click+=(_,_)=>{if(check.IsChecked==true)selected.Add(p.Id);else selected.Remove(p.Id);Update();
                    all.IsChecked=selected.Count>0 && selected.Count==visible.Count(x=>!runtime.Running(x.Id));};
                var identity=Column(4,Label(p.Name,15,true),Muted(p.Group==""?"未分组":p.Group)); identity.Width=165;
                var browser=Column(4,Label(p.Browser),Muted(p.Language==""?"系统语言":p.Language));browser.Width=124;
                var node=Label(Proxy(p));node.Width=140;
                var status=Label(live?"● 运行中":"○ 已停止",13);status.Width=70;
                var action=ActionButton(live?"停止":"启动",()=>live?runtime.StopAsync(p.Id):StartProfile(p),!live);
                var menu=new MenuFlyout();
                void Add(string title,Func<Task> run,bool available=true) {
                    var entry=new MenuFlyoutItem { Text=title,IsEnabled=available };
                    entry.Click+=async (_,_)=>await Guard(run);
                    menu.Items.Add(entry);
                }
                if(live) Add("显示窗口",()=>{runtime.Focus(p.Id);return Task.CompletedTask;});
                Add("编辑环境",()=>Edit(p),!live);
                Add("启动本地检测",()=>runtime.StartAsync(p,new Uri(Path.Combine(AppContext.BaseDirectory,"inspect.html")).AbsoluteUri),!live);
                Add("存为模板",()=>Edit(p with {Id="",ProxyId=""},template:true));
                Add("复制配置",()=>Edit(p with {Id="",Name=p.Name+" 副本",ProxyId=""}));
                Add("移除环境",async ()=>{
                    if(!await Confirm("移除「"+p.Name+"」？","从列表移除，浏览数据保留在本机原目录。","移除"))return;
                    RequireStopped([p.Id]);
                    await store.Change("delete",ids:[p.Id]);
                    Updated();
                },!live);
                var more=new Button {Content="•••",Flyout=menu,VerticalAlignment=VerticalAlignment.Center};
                Automation(more,p.Name+" 更多操作");
                cards.Children.Add(Card(Line(check,identity,browser,node,status,action,more)));
            }
            Update();
            if(visible.Length==0) cards.Children.Add(Muted("没有匹配的环境。可以清除筛选条件或新建环境。"));
        }
        all.Click+=(_,_)=>{
            selected.Clear();
            // 用筛选后稳定的环境 ID 全选，避免依赖行的视觉层级和显示名称。
            if(all.IsChecked==true) selected.UnionWith(available);
            Refresh();
        };
        find.TextChanged+=(_,_)=>{search=find.Text;Refresh();};
        state.SelectionChanged+=(_,_)=>{filter=state.SelectedIndex;Refresh();};
        Refresh();
        var toolbar=Line(find,state,edit,ActionButton("批量新建",()=>Edit(new Profile {Name="工作区",Group=group??""},batch:true)),create);
        var sub=Line(all,count,ActionButton("全部停止",async ()=>{
            if (await Confirm("停止全部运行环境？","包括当前筛选范围以外的环境。","全部停止")) await runtime.StopAllAsync();
        }));
        var grid=new Grid{RowSpacing=10};
        grid.RowDefinitions.Add(new RowDefinition{Height=GridLength.Auto});
        grid.RowDefinitions.Add(new RowDefinition{Height=GridLength.Auto});
        grid.RowDefinitions.Add(new RowDefinition());
        grid.Children.Add(toolbar); Grid.SetRow(sub,1); grid.Children.Add(sub);
        var list=Scroll(cards); Grid.SetRow(list,2); grid.Children.Add(list);
        return new ScrollViewer {Content=grid,HorizontalScrollBarVisibility=ScrollBarVisibility.Auto,
            HorizontalScrollMode=ScrollMode.Enabled,VerticalScrollBarVisibility=ScrollBarVisibility.Disabled};
    }
    private static void Automation(DependencyObject target,string name) =>
        Microsoft.UI.Xaml.Automation.AutomationProperties.SetName(target,name);
    private void Updated() {
        selected.Clear(); search=""; filter=0;
        if(group!=null && !store.Profiles.Any(p=>p.Group==group)) group=null;
        Navigation();Render();
    }
    private void RequireStopped(string[] ids)
    {
        if (ids.Length==0 || ids.Any(runtime.Running)) throw new InvalidOperationException("请先停止选中的环境。");
    }

    private async Task Edit(Profile p,bool batch=false,bool template=false,Profile? replacing=null)
    {
        var name=Input(batch?"名称前缀":template?"模板名称":"环境名称",p.Name);
        var folder=Input("分组",p.Group);
        var browser=Choices(engines,p.Browser,"浏览器");
        browser.IsEnabled=p.Id=="";
        var nodes=Nodes(p.ProxyId,out var ids);
        var home=Input("启动首页",p.Homepage,"https://");
        var language=Input("网页语言",p.Language,"例如 zh-CN");
        var size=SizePicker(p.Size);
        var appearance=Choices(["跟随系统","浅色","深色"],null,"浏览器外观");
        appearance.SelectedIndex=p.Theme switch {"dark"=>2,"light"=>1,_=>0};
        var graphics=Check("禁用 WebGL",p.BlockWebGL);
        var rtc=Check("限制 WebRTC",p.BlockRTC);
        var geo=Check("阻止定位",p.BlockLocation);
        var notices=Check("阻止通知",p.BlockNotifications);
        var audio=Check("禁用 Web Audio",p.BlockAudio);
        var offline=Check("禁用离线音频",p.BlockOfflineAudio);
        var canvas=Check("限制画布读取",p.BlockCanvas);
        var webgl2=Check("仅禁用 WebGL 2",p.BlockWebGL2);
        var gpu=Check("禁用 WebGPU",p.BlockWebGPU);
        var media=Check("禁用媒体设备",p.BlockMedia);
        var prompts=Check("拒绝权限提示",p.BlockPrompts);
        var renderer=Check("禁用渲染器信息",p.BlockRendererInfo);
        var memory=Check("禁用内存接口",p.BlockDeviceMemory);
        var first=new NumberBox {Header="起始编号",Value=1,Minimum=1,Maximum=9999,Width=150};
        var amount=new NumberBox {Header="数量",Value=3,Minimum=1,Maximum=100,Width=150};
        var message=Muted("");
        void BrowserChanged(){
            var family=(string)browser.SelectedItem;
            // 只显示所选内核有实际实现的控件。切换内核时保留未提交的选择，
            // 最终保存时过滤不可用项，避免用户误以为系统浏览器支持定制开关。
            bool gecko=family is "Firefox" or "IsletGecko";
            audio.IsEnabled=gpu.IsEnabled=media.IsEnabled=gecko;
            canvas.IsEnabled=true;
            webgl2.IsEnabled=prompts.IsEnabled=!gecko;
            renderer.IsEnabled=memory.IsEnabled=family=="IsletChromium";
            offline.IsEnabled=family is "IsletGecko" or "IsletChromium";
            message.Text=(kernels.Resolve(family)==null?"尚未安装该浏览器。可先保存配置。 ":"")+
                (gecko?"禁用媒体设备也会关闭 WebRTC。限制画布读取可能需要手动授权。":
                    "WebRTC 限制非代理 UDP。拒绝权限提示会影响摄像头等功能。");
            foreach (var option in new[]{audio,offline,webgl2,gpu,media,prompts,renderer,memory})
                option.Visibility=option.IsEnabled?Visibility.Visible:Visibility.Collapsed;
        }
        browser.SelectionChanged+=(_,_)=>BrowserChanged();BrowserChanged();
        var panel=Column(9,name);
        if(batch) panel.Children.Add(Line(first,amount));
        panel.Children.Add(folder);
        panel.Children.Add(Line(browser,size));
        if(!template) panel.Children.Add(nodes);
        panel.Children.Add(home);
        panel.Children.Add(Line(language,appearance));
        panel.Children.Add(Line(graphics,rtc));
        panel.Children.Add(Line(geo,notices));
        panel.Children.Add(Line(audio,offline));
        panel.Children.Add(Line(canvas,webgl2));
        panel.Children.Add(Line(gpu,media,prompts));
        panel.Children.Add(Line(renderer,memory));
        panel.Children.Add(message);
        if(template) panel.Children.Add(Muted("模板保留设置，新建时使用独立目录和系统网络。"));
        var dialog=Dialog(template?"保存环境模板":batch?"批量新建环境":p.Id==""?"新建环境":"编辑环境",
            new ScrollViewer {Content=panel,MaxHeight=480,MinWidth=365},"保存");
        await Submit(dialog,async ()=>{
            if(p.Id!="") RequireStopped([p.Id]);
            var value=p with { Name=name.Text,Group=folder.Text,Browser=(string)browser.SelectedItem,Homepage=home.Text,
                Language=language.Text,Size=sizes[size.SelectedIndex],ProxyId=template?"":ids[nodes.SelectedIndex],
                Theme=new[]{"system","light","dark"}[appearance.SelectedIndex],
                BlockWebGL=graphics.IsChecked==true,BlockRTC=rtc.IsChecked==true,BlockLocation=geo.IsChecked==true,
                BlockNotifications=notices.IsChecked==true,BlockAudio=audio.IsEnabled && audio.IsChecked==true,
                BlockCanvas=canvas.IsChecked==true,BlockWebGL2=webgl2.IsEnabled && webgl2.IsChecked==true,
                BlockWebGPU=gpu.IsEnabled && gpu.IsChecked==true,BlockMedia=media.IsEnabled && media.IsChecked==true,
                BlockPrompts=prompts.IsEnabled && prompts.IsChecked==true,
                BlockRendererInfo=renderer.IsEnabled && renderer.IsChecked==true,
                BlockDeviceMemory=memory.IsEnabled && memory.IsChecked==true,
                BlockOfflineAudio=offline.IsEnabled && offline.IsChecked==true };
            if(template) await store.SaveTemplate(value,replacing);
            else {
                if(value.ProxyId!=""&&!proxies.Nodes.ContainsKey(value.ProxyId)) throw new InvalidOperationException("需要重新选择节点。");
                await store.Change(batch?"batch":"save",value,count:checked((int)amount.Value),first:checked((int)first.Value));
                current=names[0]; group=null;
            }
        });
    }

    private async Task Submit(ContentDialog dialog,Func<Task> save)
    {
        // 等待 Swift 验证和原子写入后才关闭编辑器。失败时保留所有表单输入。
        editing=true;
        dialog.PrimaryButtonClick+=async (_,args)=>{
            var completion=args.GetDeferral();
            try { await save(); }
            catch(Exception ex) {args.Cancel=true;dialog.Title=ex.Message;}
            finally {completion.Complete();}
        };
        try { if(await dialog.ShowAsync()==ContentDialogResult.Primary) Updated(); }
        finally {editing=false;}
    }
    private async Task BatchEdit()
    {
        var ids=selected.ToArray();
        RequireStopped(ids);
        var g=Check("修改分组");var h=Check("修改首页");var s=Check("修改尺寸");var n=Check("修改网络出口");
        var folder=Input("分组");var home=Input("首页");var size=SizePicker("");var proxy=Nodes("",out var keys);
        var dialog=Dialog($"修改 {ids.Length} 个环境",Column(6,Muted("只写入勾选的字段，留空会清除该项。"),
            g,folder,h,home,Line(s,n),Line(size,proxy)),"应用");
        await Submit(dialog,async ()=>{
            RequireStopped(ids);
            var fields=new List<string>();
            if(g.IsChecked==true)fields.Add("group");
            if(h.IsChecked==true)fields.Add("homepage");
            if(s.IsChecked==true)fields.Add("size");
            if(n.IsChecked==true)fields.Add("proxyId");
            await store.Change("edit",new Profile {Group=folder.Text,Homepage=home.Text,Size=sizes[size.SelectedIndex],
                ProxyId=keys[proxy.SelectedIndex]},ids,fields.ToArray());
        });
    }
}
