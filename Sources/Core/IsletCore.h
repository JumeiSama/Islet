#pragma once
#include <stdbool.h>
#include <stdint.h>
#include <yaml.h>

// Swift 通过系统 C 接口检查自己创建的子进程。只看到端口可连不足以确认内核身份。
int32_t ISFreePort(void);
bool ISOwnsListener(int32_t pid, int32_t port);

// 只传递指向静态字符串的指针，Swift 可以立即复制读取，无需跨语言释放内存。
typedef struct {
    const char *vendor;
    const char *architecture;
    const char *device;
    bool representative;
} ISGPUIdentity;
#ifdef __cplusplus
extern "C"
#endif
ISGPUIdentity ISMatchGPU(const char *model);

// 只向管理器返回站点级统计。C ABI 使 Swift 不依赖 C++ 容器的布局。
// host 仅在回调期间有效，调用方须立即复制。
#ifdef __cplusplus
extern "C" {
#endif
// C++17 采集浏览器发信号前的 Helper 快照，不缓存资料目录或代理参数。
typedef struct {
    int32_t pid;
    uint64_t seconds, micros;
} ISBrowserChild;
int32_t ISChromiumChildren(int32_t parent, ISBrowserChild *result, int32_t capacity);
bool ISChromiumChildRunning(ISBrowserChild child);
bool ISChromiumGroupBusy(int32_t group);
bool ISChromiumHandlesStop(int32_t pid, int32_t signalNumber);
bool ISChromiumBackgroundStalled(void);

typedef void (*ISSiteVisitor)(void *context, const char *host, int64_t total,
                              int64_t secure, int64_t httpOnly);
int32_t ISVisitSites(const char *path, bool gecko, void *context, ISSiteVisitor visitor);
// 将确认时看到的三项统计一起传入。指针只借用到调用返回，C++ 不缓存域名。
typedef struct {
    const char *host;
    int64_t total, secure, httpOnly;
} ISSiteRemoval;
int32_t ISClearSites(const char *path, bool gecko, const ISSiteRemoval *sites, int32_t count);
#ifdef __cplusplus
}
#endif
