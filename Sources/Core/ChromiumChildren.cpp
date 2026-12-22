// C++17。只读快照只跟踪本次浏览器的直属 Helper，不枚举其他环境的命令行。
// 主程序先退出时，子进程会过继给 launchd，必须在发信号之前保存它们的身份。
#include "IsletCore.h"
#include "../../Kernel/Chromium/ShutdownQoS.h"

#include <libproc.h>
#include <sys/proc.h>
#include <signal.h>
#include <sys/sysctl.h>
#include <array>
#include <string_view>
#include <vector>

namespace {
bool identity(pid_t pid, proc_bsdinfo& info) {
    return pid > 0 && proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, sizeof(info)) == sizeof(info);
}

bool isHelper(pid_t pid) {
    std::array<char, PROC_PIDPATHINFO_MAXSIZE> path{};
    if (proc_pidpath(pid, path.data(), path.size()) <= 0) return false;
    const std::string_view executable(path.data());
    return executable.find("/IsletChromium Framework.framework/Versions/") != std::string_view::npos &&
           executable.find("/Contents/MacOS/IsletChromium Helper") != std::string_view::npos;
}
}  // namespace

extern "C" bool ISChromiumHandlesStop(int32_t pid, int32_t signalNumber) {
    // SingletonLock 先于 PostCreateMainMessageLoop 出现。只向本应用的子进程查询
    // 已捕获的信号位，不能用固定延时猜测浏览器是否已经接管 INT 或 TERM。
    if (pid <= 0 || (signalNumber != SIGINT && signalNumber != SIGTERM)) return false;
    int query[]{CTL_KERN, KERN_PROC, KERN_PROC_PID, pid};
    kinfo_proc info{};
    size_t bytes = sizeof(info);
    return sysctl(query, 4, &info, &bytes, nullptr, 0) == 0 && bytes == sizeof(info) &&
           info.kp_proc.p_pid == pid && (info.kp_proc.p_sigcatch & sigmask(signalNumber)) != 0;
}

extern "C" bool ISChromiumBackgroundStalled() {
    // 旧内核没有自检。管理器只在启动旧 IsletChromium 时从后台任务调用共享探针。
    return islet::BackgroundQueueStalled();
}

extern "C" bool ISChromiumGroupBusy(int32_t group) {
    // 用户自行退出时没有“停止前”的快照。仅查询启动时已确认由本次主进程
    // 独占的进程组，也能找到退出期间新启动和已过继的 Helper。绝不向组发信号。
    if (group <= 0) return false;
    std::array<pid_t, 512> pids{};
    const int bytes = proc_listpids(PROC_PGRP_ONLY, group, pids.data(), sizeof(pids));
    for (int i = 0; i < bytes / static_cast<int>(sizeof(pid_t)); ++i) {
        proc_bsdinfo info{};
        if (identity(pids[i], info) && info.pbi_pgid == static_cast<uint32_t>(group) &&
            info.pbi_status != SZOMB && isHelper(pids[i])) return true;
    }
    return false;
}

extern "C" int32_t ISChromiumChildren(int32_t parent, ISBrowserChild* result, int32_t capacity) {
    if (!result || capacity <= 0 || parent <= 0) return 0;
    // 限定直属子进程以及已知 Helper 的可执行文件。浏览器请求打开的外部应用
    // 和专用崩溃报告服务不属于资料目录的读写者，不应阻止用户关闭环境。
    std::vector<pid_t> pids(capacity);
    const int bytes = proc_listpids(PROC_PPID_ONLY, parent, pids.data(), capacity * sizeof(pid_t));
    int32_t count = 0;
    for (int i = 0; i < bytes / static_cast<int>(sizeof(pid_t)) && i < capacity; ++i) {
        proc_bsdinfo info{};
        if (!identity(pids[i], info) || info.pbi_ppid != static_cast<uint32_t>(parent) ||
            !isHelper(pids[i])) continue;
        result[count++] = {pids[i], info.pbi_start_tvsec, info.pbi_start_tvusec};
    }
    return count;
}

extern "C" bool ISChromiumChildRunning(ISBrowserChild child) {
    // PID 可被系统复用。时间戳不符即视为旧进程已经结束；僵尸也不能继续写文件。
    // 全程不向 Helper 发送信号，浏览器按自身的顺序关闭网络服务和缓存。
    proc_bsdinfo info{};
    return identity(child.pid, info) && info.pbi_status != SZOMB &&
           info.pbi_start_tvsec == child.seconds && info.pbi_start_tvusec == child.micros;
}
