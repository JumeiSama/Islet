using Microsoft.UI.Xaml;
using System.Diagnostics;
using System.Runtime.InteropServices;

namespace Islet.Windows;

public partial class App : Application
{
    private MainWindow? window;
    private FileStream? lease;
    public App()
    {
        InitializeComponent();
        UnhandledException += (_, e) => Report(e.Exception);
    }
    [DllImport("user32.dll", CharSet=CharSet.Unicode)]
    private static extern int MessageBoxW(nint owner,string text,string caption,uint flags);
    internal static void Report(Exception error)
    {
        if (Paths.IsTest) {
            File.WriteAllText(Path.Combine(AppContext.BaseDirectory,"self-test.log"),error.ToString());
            Environment.Exit(1);
        }
        else MessageBoxW(0,error.Message,"Islet · 未完成操作",16);
    }

    protected override void OnLaunched(LaunchActivatedEventArgs args)
    {
        try {
            // 非打包版也使用文件锁。避免重复启动的进程同时写配置或竞争浏览器目录。
            Directory.CreateDirectory(Paths.Root);
            try { lease=new FileStream(Path.Combine(Paths.Root,"manager.lock"),FileMode.OpenOrCreate,FileAccess.ReadWrite,FileShare.None); }
            catch (IOException) { throw new InvalidOperationException("无法锁定本地资料库，请检查 Islet 是否已打开。"); }
            window = new MainWindow();
            window.Closed += (_,_)=>lease.Dispose();
            window.Activate();
            window.Start();
        }
        catch(Exception e) { Report(e); Exit(); }
    }
}
