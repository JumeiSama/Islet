using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using System.Diagnostics;

namespace Islet.Windows;

internal sealed partial class MainWindow
{
    private UIElement Templates()
    {
        var list=Column(12,Muted("模板保存浏览器、分组、语言、显示和隐私设置。新环境使用独立目录和系统网络。"));
        list.Children.Add(Line(ActionButton("新建模板",()=>Edit(new Profile(),template:true),true),
            ActionButton("从已有环境保存",async ()=>{
                var p=await PickProfile("选择参考环境",store.Profiles);
                if(p!=null)await Edit(p with {Id="",ProxyId=""},template:true);
            })));
        foreach(var t in store.Templates) {
            var title=Column(4,Label(t.Name,17,true),Muted(string.Join("  ·  ",new[]{t.Browser,t.Group,t.Language,t.Size}.Where(s=>s.Length>0))));
            var actions=Line(
                ActionButton("新建环境",()=>Edit(t with {Name=t.Name+" 副本"}),true),
                ActionButton("批量新建",()=>Edit(t,batch:true)),
                ActionButton("应用到环境",async ()=>{
                    var p=await PickProfile("替换目标环境偏好，保留原网络和资料",store.Profiles
                        .Where(p=>p.Browser==t.Browser&&!runtime.Running(p.Id)).ToArray());
                    if(p==null)return;
                    RequireStopped([p.Id]);
                    await store.Change("apply",t,[p.Id]);Updated();
                }),
                ActionButton("编辑",()=>Edit(t,template:true,replacing:t)),
                ActionButton("移除",async ()=>{
                    if(await Confirm("移除模板？","保留所有已创建的环境。","移除")){store.RemoveTemplate(t);Updated();}
                }));
            list.Children.Add(Card(Column(13,title,actions)));
        }
        if(store.Templates.Length==0)list.Children.Add(Muted("还没有模板。也可以从环境菜单中选择「存为模板」。"));
        return Scroll(list);
    }
    private async Task<Profile?> PickProfile(string title,Profile[] available)
    {
        if(available.Length==0)throw new InvalidOperationException("没有可选环境。应用模板前请先停止同类环境。");
        var choose=Choices(available.Select(p=>p.Name));
        return await Dialog(title,choose,"确认").ShowAsync()==ContentDialogResult.Primary?available[choose.SelectedIndex]:null;
    }

    private UIElement SyncPage()
    {
        var running=store.Profiles.Where(p=>runtime.Running(p.Id)).ToArray();
        var panel=Column(14,Muted("仅同步 Islet 所启动的浏览器主窗口尺寸。不会读取键盘、鼠标或剪贴板。"),
            ActionButton("刷新窗口",()=>{Render();return Task.CompletedTask;}));
        if(running.Length<2) {panel.Children.Add(Label("请先启动至少两个环境。"));return Scroll(panel);}
        var source=Choices(running.Select(p=>p.Name),null,"参考窗口");
        var targets=running.Select(p=>Check(p.Name)).ToArray();
        void Reset() {
            for(int i=0;i<targets.Length;i++){
                targets[i].IsEnabled=i!=source.SelectedIndex;
                targets[i].IsChecked=i!=source.SelectedIndex;
            }
        }
        source.SelectionChanged+=(_,_)=>Reset();Reset();
        panel.Children.Add(source);panel.Children.Add(Label("目标窗口",16,true));
        foreach(var cb in targets)panel.Children.Add(cb);
        var status=Muted("");
        void Sync() {
            var ids=running.Where((p,i)=>targets[i].IsChecked==true&&i!=source.SelectedIndex).Select(p=>p.Id).ToArray();
            if(ids.Length==0)throw new InvalidOperationException("请选择目标窗口。");
            runtime.SyncSize(running[source.SelectedIndex].Id,ids);
            status.Text=$"上次同步 {DateTime.Now:T}  ·  {ids.Length} 个窗口";
        }
        var follow=Check("持续同步，离开此页时停止");
        var loop=new DispatcherTimer {Interval=TimeSpan.FromMilliseconds(750)};
        loop.Tick+=(_,_)=>{try {Sync();}catch(Exception ex){follow.IsChecked=false;Error(ex);}};
        follow.Checked+=(_,_)=>loop.Start(); follow.Unchecked+=(_,_)=>loop.Stop();
        panel.Unloaded+=(_,_)=>loop.Stop();
        panel.Children.Add(Line(ActionButton("同步一次",()=>{Sync();return Task.CompletedTask;},true),follow));
        panel.Children.Add(status);return Scroll(panel);
    }

    private UIElement Settings()
    {
        var choice=Choices(looks,store.Appearance,"工作区外观");
        choice.SelectionChanged+=async (_,_)=>await Guard(()=>{
            store.AppearanceChanged((string)choice.SelectedItem);Appearance();return Task.CompletedTask;
        });
        var list=Column(16,Label("Islet 0.8.0  ·  Windows x64 预览版",19,true),choice,
            Card(Column(7,Label("本机资料库",16,true),Muted(Paths.Root),ActionButton("在资源管理器中显示",()=>{
                var start=new ProcessStartInfo("explorer.exe"){UseShellExecute=false};
                start.ArgumentList.Add(Paths.Root);Process.Start(start);return Task.CompletedTask;
            }))),
            Card(Column(7,Label("组件",16,true),Muted("Swift 业务进程  ·  "+(File.Exists(Path.Combine(AppContext.BaseDirectory,"bridge","IsletBridge.exe"))?"已检测到":"缺失")),
                Muted("Mihomo 1.19.35  ·  "+(File.Exists(Path.Combine(AppContext.BaseDirectory,"mihomo.exe"))?"已检测到":"缺失")))));
        foreach(var b in engines) list.Children.Add(Label(b+"    "+(kernels.Resolve(b)??"未安装")));
        return Scroll(list);
    }
}
