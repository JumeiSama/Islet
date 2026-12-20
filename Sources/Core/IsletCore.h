#pragma once
#include <stdbool.h>
#include <stdint.h>
#include <yaml.h>

// Swift 通过系统 C 接口检查自己创建的子进程。只看到端口可连不足以确认内核身份。
int32_t ISFreePort(void);
bool ISOwnsListener(int32_t pid, int32_t port);
