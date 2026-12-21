// C++17 仅用于复用双内核的匹配实现，Swift 端继续使用普通 C 接口。
#include "IsletCore.h"
#include "../../Kernel/IsletGPU.h"

ISGPUIdentity ISMatchGPU(const char* model) {
    // 匹配结果仅引用编译时常量，绝不会保留 Swift 的临时 UTF-8 指针。
    const auto match = islet_gpu::Lookup(model ? model : "");
    return {match.vendor, match.architecture, match.device, match.representative};
}
