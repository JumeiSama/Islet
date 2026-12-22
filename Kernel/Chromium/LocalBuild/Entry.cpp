// C++17。本地验证版使用固定 r4 的 Framework 和 libaperitif，仅重链 Mac 入口。
// 与此提交的 chrome/app/chrome_exe_main_mac.c 一致，预检、初始化顺序和
// ChromeMain 返回值必须保留。完整源码构建不使用此入口或本地兼容库。
#include "../ShutdownQoS.h"
#include <vector>

extern "C" void AperitifCheckInitialized();
extern "C" int ChromeMain(int, char**);
extern "C" void IsletConfigureQoS(const void* framework_function);

__attribute__((constructor)) static void CheckAperitif() {
  AperitifCheckInitialized();
}

int main(int argc, char** argv) {
  IsletConfigureQoS(reinterpret_cast<const void*>(&ChromeMain));
#ifndef HELPER_EXECUTABLE
  // 将内部开关放在 URL 和可能的 "--" 之前，避免它被解释为要打开的文件。
  // 整个 argv 数组保留到 ChromeMain 返回，包含最后一个空指针。
  if (argc > 0 && islet::BackgroundQueueStalled()) {
    char option[] = "--disable-renderer-backgrounding";
    std::vector<char*> adjusted{argv[0], option};
    adjusted.insert(adjusted.end(), argv + 1, argv + argc + 1);
    exit(ChromeMain(argc + 1, adjusted.data()));
  }
#endif
  exit(ChromeMain(argc, argv));
}
