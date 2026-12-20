# 只在本次构建的子 shell 中设置路径。避免构建脚本改写用户日常使用的工具目录。
export PATH="$ROOT/tools/bin:/opt/homebrew/opt/llvm/bin:/opt/homebrew/bin:/usr/bin:/bin:/usr/sbin:/sbin"
export MOZBUILD_STATE_PATH="$ROOT/state" CARGO_HOME="$ROOT/cargo"
export MOZCONFIG="$ROOT/mozconfig" MOZ_NOSPAM=1 MOZ_DISABLE_TELEMETRY=1
export CC=/opt/homebrew/opt/llvm/bin/clang CXX=/opt/homebrew/opt/llvm/bin/clang++
export LIBCLANG_PATH=/opt/homebrew/opt/llvm/lib
export SDKROOT="$(xcrun --sdk macosx --show-sdk-path)"
export MACH_BUILD_PYTHON_NATIVE_PACKAGE_SOURCE=none
# WASI SDK 自带匹配的 libc、编译器运行库和 wasm-ld，仅供隔离库使用。
export WASM_CC="$ROOT/wasi/bin/clang" WASM_CXX="$ROOT/wasi/bin/clang++"
export ISLET_WASI_SYSROOT="$ROOT/wasi/share/wasi-sysroot"
