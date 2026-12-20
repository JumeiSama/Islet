using System.ComponentModel;
using System.Diagnostics;
using System.Runtime.InteropServices;
using Microsoft.Win32.SafeHandles;

namespace Islet.Windows;

// 只封装运行器所需的 Windows 能力。没有全局钩子、输入注入或按进程名操作。
internal static class Win32
{
    // 监听归属是代理启动的必要条件，只从系统目录加载网络表接口。
    [DefaultDllImportSearchPaths(DllImportSearchPath.System32)]
    [DllImport("iphlpapi.dll")]
    private static extern uint GetExtendedTcpTable(nint table, ref int bytes, bool sort,
        int family, int tableClass, uint reserved);

    internal static bool OwnsListener(int pid, int port)
    {
        if (pid <= 0 || port is < 1 or > 65535) return false;
        // AF_INET + TCP_TABLE_OWNER_PID_LISTENER。端口在查询和启动之间可能被抢占，
        // 单纯 Connect 成功无法证明正在提供服务的是本次启动的代理。
        int bytes = 0;
        for (int attempt = 0; attempt < 5; attempt++)
        {
            int capacity = bytes;
            nint table = capacity == 0 ? 0 : Marshal.AllocHGlobal(capacity);
            try
            {
                uint error = GetExtendedTcpTable(table, ref bytes, false, 2, 3, 0);
                if (error == 122) continue; // 两次调用间系统监听表可能增长。
                if (error != 0) throw new Win32Exception((int)error);
                if (capacity < 4) return false;
                int count = Marshal.ReadInt32(table);
                // MIB_TCPROW_OWNER_PID 为六个 DWORD，端口只取网络序的前两个字节。
                if (count < 0 || count > (capacity - 4) / 24) return false;
                bool found = false;
                for (int i = 0; i < count; i++)
                {
                    nint row = table + 4 + i * 24;
                    if ((Marshal.ReadByte(row, 8) << 8 | Marshal.ReadByte(row, 9)) != port) continue;
                    int address = Marshal.ReadInt32(row, 4);
                    if (address == 0) return false; // 不接受暴露给局域网的通配监听。
                    int owner = Marshal.ReadInt32(row, 20);
                    // 同一代理若同时绑定了其他网卡也不能通过；其他程序在不同
                    // 网卡独立使用该端口则不影响本次 127.0.0.1 的归属判断。
                    if (address != 0x0100007f)
                    {
                        if (owner == pid) return false;
                        continue;
                    }
                    if (owner != pid) return false;
                    found = true;
                }
                return found;
            }
            finally { Marshal.FreeHGlobal(table); }
        }
        return false;
    }

    // Windows x64 / ARM64 的 JOBOBJECT_EXTENDED_LIMIT_INFORMATION。
    // 按原生顺序布局，避免硬编码指针宽度及结构尾部对齐。
    [StructLayout(LayoutKind.Sequential)]
    private struct Limits
    {
        public long ProcessTime, JobTime;
        public uint Flags;
        public nuint MinWorkingSet, MaxWorkingSet;
        public uint ActiveProcesses;
        public nuint Affinity;
        public uint Priority, Scheduling;
        public ulong Reads, Writes, Other, ReadBytes, WrittenBytes, OtherBytes;
        public nuint ProcessMemory, JobMemory, PeakProcess, PeakJob;
    }

    [DllImport("kernel32.dll", EntryPoint = "CreateJobObjectW", SetLastError = true)]
    private static extern SafeFileHandle CreateJobObject(nint attributes, nint name);
    [DllImport("kernel32.dll", SetLastError = true)]
    private static extern bool SetInformationJobObject(SafeFileHandle job, int kind, ref Limits limits, int size);
    [DllImport("kernel32.dll", SetLastError = true)]
    private static extern bool AssignProcessToJobObject(SafeFileHandle job, SafeProcessHandle process);
    [DllImport("kernel32.dll")]
    private static extern SafeProcessHandle OpenProcess(uint access, bool inherit, uint pid);
    [DllImport("kernel32.dll")]
    private static extern bool IsProcessInJob(SafeProcessHandle process, SafeFileHandle job, out bool member);

    internal static SafeFileHandle Track(Process process)
    {
        // 每个浏览器和代理分别持有独立的匿名作业。管理器意外退出时，系统也会
        // 关闭最后一个句柄并回收作业内的进程，不影响同名的日常浏览器。
        var job = CreateJobObject(0, 0);
        try
        {
            var limits = new Limits { Flags = 0x2000 }; // JOB_OBJECT_LIMIT_KILL_ON_JOB_CLOSE
            if (job.IsInvalid || !SetInformationJobObject(job, 9, ref limits, Marshal.SizeOf<Limits>())
                || !AssignProcessToJobObject(job, process.SafeHandle))
                throw new Win32Exception(Marshal.GetLastWin32Error());
            return job;
        }
        catch
        {
            // 若进程在获取 SafeHandle 时就已退出，托管异常也要释放刚创建的作业。
            job.Dispose();
            throw;
        }
    }

    private delegate bool EnumCallback(nint window, nint state);
    [DllImport("user32.dll")]
    private static extern bool EnumWindows(EnumCallback callback, nint state);
    [DllImport("user32.dll")]
    private static extern uint GetWindowThreadProcessId(nint window, out uint pid);
    [DllImport("user32.dll")]
    private static extern bool IsWindowVisible(nint window);
    [DllImport("user32.dll")]
    private static extern bool IsIconic(nint window);
    [DllImport("user32.dll")]
    private static extern bool IsZoomed(nint window);
    [DllImport("user32.dll")]
    private static extern bool ShowWindowAsync(nint window, int command);
    [DllImport("user32.dll")]
    private static extern bool SetForegroundWindow(nint window);
    [DllImport("user32.dll", EntryPoint = "PostMessageW")]
    private static extern bool PostMessage(nint window, uint message, nuint wParam, nint lParam);
    [DllImport("user32.dll", SetLastError = true)]
    private static extern bool GetWindowRect(nint window, out Rect rect);
    [DllImport("user32.dll", SetLastError = true)]
    private static extern bool SetWindowPos(nint window, nint after, int x, int y, int width, int height, uint flags);

    [StructLayout(LayoutKind.Sequential)]
    private struct Rect { public int Left, Top, Right, Bottom; }

    private static bool Owned(nint window, SafeFileHandle job)
    {
        // Firefox 的可见窗口可能属于启动器的子进程。用作业成员关系确认归属，
        // 不依赖标题、窗口类名或可复用的进程号。
        if (GetWindowThreadProcessId(window, out uint pid) == 0) return false;
        using var process = OpenProcess(0x1000, false, pid); // PROCESS_QUERY_LIMITED_INFORMATION
        return !process.IsInvalid && IsProcessInJob(process, job, out bool member) && member;
    }

    private static List<nint> Visible(SafeFileHandle job)
    {
        var windows = new List<nint>();
        EnumWindows((window, _) =>
        {
            if (IsWindowVisible(window) && Owned(window, job)) windows.Add(window);
            return true;
        }, 0);
        return windows;
    }

    private static nint First(SafeFileHandle job)
    {
        var window = Visible(job).FirstOrDefault();
        if (window == 0 || !Owned(window, job)) throw new InvalidOperationException("未找到此环境的可见窗口。");
        return window;
    }

    internal static void CloseWindows(SafeFileHandle job)
    {
        foreach (var window in Visible(job))
            if (Owned(window, job)) PostMessage(window, 0x0010, 0, 0); // WM_CLOSE，异步请求保存并退出。
    }

    internal static void Focus(SafeFileHandle job)
    {
        var window = First(job);
        if (IsIconic(window)) ShowWindowAsync(window, 9);
        SetForegroundWindow(window); // 尊重 Windows 对前台激活的限制。
    }

    internal static void SyncSize(SafeFileHandle source, IEnumerable<SafeFileHandle> targets)
    {
        var from = First(source);
        if (IsIconic(from) || !GetWindowRect(from, out var rect))
            throw new InvalidOperationException("请先还原源窗口。");
        int width = rect.Right - rect.Left, height = rect.Bottom - rect.Top;
        if (width <= 0 || height <= 0) throw new InvalidOperationException("源窗口尺寸无效。");
        var windows = targets.Select(job => (job, window: First(job))).ToArray();
        if (windows.Any(t => IsIconic(t.window) || IsZoomed(t.window)))
            throw new InvalidOperationException("请先将目标窗口还原为普通窗口。");
        foreach (var (job, window) in windows)
        {
            // NOMOVE | NOZORDER | NOACTIVATE | ASYNCWINDOWPOS，只调整外框尺寸。
            if (!Owned(window, job)) throw new InvalidOperationException("目标窗口已关闭。");
            if (!SetWindowPos(window, 0, 0, 0, width, height, 0x4016))
                throw new Win32Exception(Marshal.GetLastWin32Error());
        }
    }
}
