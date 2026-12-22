// C++17。GN 的 Chromium 使用 C++20，本地重链和独立测试使用 C++17。
// 只供 IsletChromium 的 macOS 构建使用，不设置系统策略，也不改变其他应用。
#ifndef ISLET_CHROMIUM_SHUTDOWN_QOS_H_
#define ISLET_CHROMIUM_SHUTDOWN_QOS_H_

#include <dispatch/dispatch.h>
#include <pthread/qos.h>
#include <stdlib.h>
#include <string.h>

namespace islet {

// Chromium 的后台线程要先完成系统 QoS 切换，才能进入 RunWorker，后者才会
// 在关机阶段提升任务优先级。实测 Apple Silicon 的后台队列饥饿时，线程可能
// 连这个入口都到不了。保留原本的队列、并发上限、优先级排序和写回顺序，
// 只把浏览器和通用服务进程请求的最低系统等级设成 Utility，仍低于前台交互。
// 渲染、GPU、音频实时线程和系统框架有各自的调度策略，不扩大调整范围。
inline qos_class_t WorkerQoS(qos_class_t requested, const char* process) {
  if (requested == QOS_CLASS_BACKGROUND && process &&
      (strcmp(process, "IsletChromium") == 0 ||
       strcmp(process, "IsletChromium Helper") == 0)) {
    return QOS_CLASS_UTILITY;
  }
  return requested;
}

// 进程级的后台抑制与上面的线程 QoS 是两件事。仅在启动时实际测到后台
// 队列不能及时执行时，保留隐藏渲染器的调度机会，让它能响应关闭页面的 IPC。
// 不禁用定时器节流，也不改变可见性 API。此探针不访问网页、资料或网络。
// group 在排队任务完成前由 libdispatch 持有；超时返回也没有指向栈的回调。
inline bool BackgroundQueueStalled() {
  dispatch_group_t group = dispatch_group_create();
  dispatch_group_async_f(group, dispatch_get_global_queue(QOS_CLASS_BACKGROUND, 0),
                         nullptr, [](void*) {});
  const bool stalled = dispatch_group_wait(
      group, dispatch_time(DISPATCH_TIME_NOW, 50 * NSEC_PER_MSEC)) != 0;
#if !OS_OBJECT_USE_OBJC
  dispatch_release(group);
#endif
  return stalled;
}

}  // namespace islet
#endif  // ISLET_CHROMIUM_SHUTDOWN_QOS_H_
