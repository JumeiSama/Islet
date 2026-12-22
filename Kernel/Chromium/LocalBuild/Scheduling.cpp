// C++17。给已发布的 r4 Framework 验证相同的调度策略。此库只与本地测试包
// 的主程序和通用 Helper 一起链接和签名，不向系统或其他应用注入任何代码。
// 新 GN 构建直接改 Chromium 的 SetCurrentThreadTypeImpl，不需要此兼容层。
#include "../ShutdownQoS.h"
#include <atomic>
#include <dlfcn.h>

namespace {
// 动态加载阶段可能已经有系统线程。入口确认 Framework 前完全透传。
// 按调用者所在映像判断，无需假设安装目录、读取路径或依赖固定代码偏移。
std::atomic<const void*> framework{nullptr};

__attribute__((noinline)) int SetRequestedQoS(qos_class_t requested, int relative) {
  if (requested == QOS_CLASS_BACKGROUND && relative == 0) {
    Dl_info origin{};
    const void* target = framework.load(std::memory_order_acquire);
    if (target && dladdr(__builtin_return_address(0), &origin) &&
        origin.dli_fbase == target) {
      requested = islet::WorkerQoS(requested, getprogname());
    }
  }
  return pthread_set_qos_class_self_np(requested, relative);
}

// 在本应用的链接阶段声明替代关系。其他 QoS、优先级偏移、系统框架调用、
// 返回码和失败路径全都交回原 API，不使用 DYLD 环境变量或修改磁盘上的框架。
struct Mapping {
  decltype(&SetRequestedQoS) local;
  decltype(&pthread_set_qos_class_self_np) original;
};
__attribute__((used, section("__DATA,__interpose")))
const Mapping mapping{SetRequestedQoS, pthread_set_qos_class_self_np};
}  // namespace

extern "C" __attribute__((visibility("default")))
void IsletConfigureQoS(const void* framework_function) {
  Dl_info info{};
  if (dladdr(framework_function, &info)) {
    framework.store(info.dli_fbase, std::memory_order_release);
  }
}
