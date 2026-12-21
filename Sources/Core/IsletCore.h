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
