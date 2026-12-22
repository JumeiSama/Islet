#pragma once
// 管理器桥接代码使用 C++17，Gecko 和 Chromium 使用各自的 C++20 工具链。
// 匹配发生在本地，目录和规则随三个程序一起编译。无需网络、用户目录或图形驱动。
#include <string>
#include <string_view>

namespace islet_gpu {
struct Match {
  const char* model;
  const char* vendor;
  const char* architecture;
  const char* device;
  bool representative;
};

// 商品名与 PCI ID 依据 NVIDIA supportedchips 580.95.05、libdrm amdgpu.ids
// 及 pci.ids 的 Intel Arc 条目。架构采用本版 Dawn 的公开名称。一个商品名
// 可能对应多个 ID，固定选用其中一项并标明参考值，避免每次启动随机变化。
// Apple Silicon 使用 Metal 家族名，没有可从商品名确定的 PCI ID。
inline constexpr Match kModels[] = {
    {"rx470", "amd", "gcn-4", "0x67df", false},
    {"rx5300", "amd", "rdna-1", "0x7340", false},
    {"rx5300m", "amd", "rdna-1", "0x7340", false},
    {"rx550", "amd", "gcn-4", "0x67ff", false},
    {"rx5500", "amd", "rdna-1", "0x7340", false},
    {"rx5500m", "amd", "rdna-1", "0x7340", false},
    {"rx5500xt", "amd", "rdna-1", "0x7340", false},
    {"rx560", "amd", "gcn-4", "0x67ef", true},
    {"rx5600m", "amd", "rdna-1", "0x731f", false},
    {"rx5600oem", "amd", "rdna-1", "0x731f", false},
    {"rx5600xt", "amd", "rdna-1", "0x731f", false},
    {"rx560x", "amd", "gcn-4", "0x67ef", false},
    {"rx570", "amd", "gcn-4", "0x67df", false},
    {"rx5700", "amd", "rdna-1", "0x731f", false},
    {"rx5700m", "amd", "rdna-1", "0x731f", false},
    {"rx5700xt", "amd", "rdna-1", "0x731f", false},
    {"rx580", "amd", "gcn-4", "0x67df", false},
    {"rx5802048sp", "amd", "gcn-4", "0x6fdf", false},
    {"rx590", "amd", "gcn-4", "0x67df", false},
    {"rx590gme", "amd", "gcn-4", "0x6fdf", false},
    {"rx6300", "amd", "rdna-2", "0x7424", false},
    {"rx6300m", "amd", "rdna-2", "0x743f", false},
    {"rx640", "amd", "gcn-4", "0x6987", false},
    {"rx6400", "amd", "rdna-2", "0x743f", false},
    {"rx6450m", "amd", "rdna-2", "0x743f", false},
    {"rx6500m", "amd", "rdna-2", "0x743f", false},
    {"rx6500xt", "amd", "rdna-2", "0x743f", false},
    {"rx6550m", "amd", "rdna-2", "0x743f", false},
    {"rx6600", "amd", "rdna-2", "0x73ff", false},
    {"rx6600le", "amd", "rdna-2", "0x73ff", false},
    {"rx6600m", "amd", "rdna-2", "0x73e0", true},
    {"rx6600s", "amd", "rdna-2", "0x73ff", false},
    {"rx6600xt", "amd", "rdna-2", "0x73ff", false},
    {"rx6650m", "amd", "rdna-2", "0x73ef", false},
    {"rx6650mxt", "amd", "rdna-2", "0x73ef", false},
    {"rx6650xt", "amd", "rdna-2", "0x73ef", false},
    {"rx6700", "amd", "rdna-2", "0x73df", false},
    {"rx6700m", "amd", "rdna-2", "0x73df", false},
    {"rx6700s", "amd", "rdna-2", "0x73ef", false},
    {"rx6700xt", "amd", "rdna-2", "0x73df", false},
    {"rx6750gre10gb", "amd", "rdna-2", "0x73ff", false},
    {"rx6750gre12gb", "amd", "rdna-2", "0x73df", false},
    {"rx6750xt", "amd", "rdna-2", "0x73df", false},
    {"rx6800", "amd", "rdna-2", "0x73bf", false},
    {"rx6800m", "amd", "rdna-2", "0x73df", false},
    {"rx6800s", "amd", "rdna-2", "0x73ef", false},
    {"rx6800xt", "amd", "rdna-2", "0x73bf", false},
    {"rx6900xt", "amd", "rdna-2", "0x73bf", true},
    {"rx6950xt", "amd", "rdna-2", "0x73a5", false},
    {"rx7600", "amd", "rdna-3", "0x7480", false},
    {"rx7600m", "amd", "rdna-3", "0x7483", false},
    {"rx7600mxt", "amd", "rdna-3", "0x7480", false},
    {"rx7600s", "amd", "rdna-3", "0x7480", false},
    {"rx7600xt", "amd", "rdna-3", "0x7480", false},
    {"rx7650gre", "amd", "rdna-3", "0x7480", false},
    {"rx7700", "amd", "rdna-3", "0x747e", false},
    {"rx7700s", "amd", "rdna-3", "0x7480", false},
    {"rx7700xt", "amd", "rdna-3", "0x747e", false},
    {"rx7800m", "amd", "rdna-3", "0x747e", false},
    {"rx7800xt", "amd", "rdna-3", "0x747e", false},
    {"rx7900gre", "amd", "rdna-3", "0x744c", false},
    {"rx7900m", "amd", "rdna-3", "0x744c", false},
    {"rx7900xt", "amd", "rdna-3", "0x744c", false},
    {"rx7900xtx", "amd", "rdna-3", "0x744c", false},
    {"rx9050", "amd", "rdna-4", "0x7590", false},
    {"rx9060", "amd", "rdna-4", "0x7590", false},
    {"rx9060xt", "amd", "rdna-4", "0x7590", false},
    {"rx9070", "amd", "rdna-4", "0x7550", false},
    {"rx9070gre", "amd", "rdna-4", "0x7550", false},
    {"rx9070xt", "amd", "rdna-4", "0x7550", false},
    {"m1", "apple", "metal-3", "", false},
    {"m1max", "apple", "metal-3", "", false},
    {"m1pro", "apple", "metal-3", "", false},
    {"m1ultra", "apple", "metal-3", "", false},
    {"m2", "apple", "metal-3", "", false},
    {"m2max", "apple", "metal-3", "", false},
    {"m2pro", "apple", "metal-3", "", false},
    {"m2ultra", "apple", "metal-3", "", false},
    {"m3", "apple", "metal-3", "", false},
    {"m3max", "apple", "metal-3", "", false},
    {"m3pro", "apple", "metal-3", "", false},
    {"m3ultra", "apple", "metal-3", "", false},
    {"m4", "apple", "metal-3", "", false},
    {"m4max", "apple", "metal-3", "", false},
    {"m4pro", "apple", "metal-3", "", false},
    {"m5", "apple", "metal-3", "", false},
    {"m5max", "apple", "metal-3", "", false},
    {"m5pro", "apple", "metal-3", "", false},
    {"arca310", "intel", "gen-12hp", "0x56a6", false},
    {"arca350m", "intel", "gen-12hp", "0x5694", false},
    {"arca370m", "intel", "gen-12hp", "0x5693", false},
    {"arca380", "intel", "gen-12hp", "0x56a5", false},
    {"arca530m", "intel", "gen-12hp", "0x5697", false},
    {"arca550m", "intel", "gen-12hp", "0x5692", false},
    {"arca570m", "intel", "gen-12hp", "0x5696", false},
    {"arca580", "intel", "gen-12hp", "0x56a2", false},
    {"arca730m", "intel", "gen-12hp", "0x5691", false},
    {"arca750", "intel", "gen-12hp", "0x56a1", false},
    {"arca770", "intel", "gen-12hp", "0x56a0", false},
    {"arca770m", "intel", "gen-12hp", "0x5690", false},
    {"arcb370", "intel", "xe-3lpg", "0xb081", true},
    {"arcb390", "intel", "xe-3lpg", "0xb080", true},
    {"arcb570", "intel", "xe-2hpg", "0xe20c", false},
    {"arcb580", "intel", "xe-2hpg", "0xe20b", false},
    {"arcproa30m", "intel", "gen-12hp", "0x56b0", false},
    {"arcproa60", "intel", "gen-12hp", "0x56b3", false},
    {"arcproa60m", "intel", "gen-12hp", "0x56b2", false},
    {"arcprob370", "intel", "xe-3lpg", "0xb085", true},
    {"arcprob390", "intel", "xe-3lpg", "0xb084", true},
    {"arcprob50", "intel", "xe-2hpg", "0xe212", false},
    {"arcprob60", "intel", "xe-2hpg", "0xe211", false},
    {"arcprob65", "intel", "xe-2hpg", "0xe222", false},
    {"arcprob70", "intel", "xe-2hpg", "0xe223", false},
    {"gtx1050", "nvidia", "pascal", "0x1c22", true},
    {"gtx1050ti", "nvidia", "pascal", "0x1c21", true},
    {"gtx1060", "nvidia", "pascal", "0x1c20", true},
    {"gtx1070", "nvidia", "pascal", "0x1b81", true},
    {"gtx1070ti", "nvidia", "pascal", "0x1b82", false},
    {"gtx1080", "nvidia", "pascal", "0x1b80", true},
    {"gtx1080ti", "nvidia", "pascal", "0x1b06", false},
    {"gtx1630", "nvidia", "turing", "0x1f83", false},
    {"gtx1650", "nvidia", "turing", "0x1f0a", true},
    {"gtx1650super", "nvidia", "turing", "0x2187", false},
    {"gtx1650ti", "nvidia", "turing", "0x1f95", true},
    {"gtx1660", "nvidia", "turing", "0x2184", false},
    {"gtx1660super", "nvidia", "turing", "0x21c4", false},
    {"gtx1660ti", "nvidia", "turing", "0x2182", true},
    {"rtx2050", "nvidia", "ampere", "0x25a7", true},
    {"rtx2060", "nvidia", "turing", "0x1e89", true},
    {"rtx2060super", "nvidia", "turing", "0x1f06", true},
    {"rtx2070", "nvidia", "turing", "0x1f02", true},
    {"rtx2070super", "nvidia", "turing", "0x1e84", true},
    {"rtx2080", "nvidia", "turing", "0x1e82", true},
    {"rtx2080super", "nvidia", "turing", "0x1e81", false},
    {"rtx2080ti", "nvidia", "turing", "0x1e04", true},
    {"rtx3050", "nvidia", "ampere", "0x2507", true},
    {"rtx3050laptopgpu", "nvidia", "ampere", "0x25a2", true},
    {"rtx3050tilaptopgpu", "nvidia", "ampere", "0x2523", true},
    {"rtx3060", "nvidia", "ampere", "0x2503", true},
    {"rtx3060laptopgpu", "nvidia", "ampere", "0x2520", true},
    {"rtx3060ti", "nvidia", "ampere", "0x2486", true},
    {"rtx3070", "nvidia", "ampere", "0x2484", true},
    {"rtx3070laptopgpu", "nvidia", "ampere", "0x249d", true},
    {"rtx3070ti", "nvidia", "ampere", "0x2207", true},
    {"rtx3070tilaptopgpu", "nvidia", "ampere", "0x24a0", true},
    {"rtx3080", "nvidia", "ampere", "0x2206", true},
    {"rtx3080laptopgpu", "nvidia", "ampere", "0x249c", true},
    {"rtx3080ti", "nvidia", "ampere", "0x2208", false},
    {"rtx3080tilaptopgpu", "nvidia", "ampere", "0x2420", true},
    {"rtx3090", "nvidia", "ampere", "0x2204", false},
    {"rtx3090ti", "nvidia", "ampere", "0x2203", false},
    {"rtx4050laptopgpu", "nvidia", "lovelace", "0x28a1", true},
    {"rtx4060", "nvidia", "lovelace", "0x2808", true},
    {"rtx4060laptopgpu", "nvidia", "lovelace", "0x28a0", true},
    {"rtx4060ti", "nvidia", "lovelace", "0x2788", true},
    {"rtx4070", "nvidia", "lovelace", "0x2786", true},
    {"rtx4070laptopgpu", "nvidia", "lovelace", "0x2820", true},
    {"rtx4070super", "nvidia", "lovelace", "0x2783", false},
    {"rtx4070ti", "nvidia", "lovelace", "0x2782", false},
    {"rtx4070tisuper", "nvidia", "lovelace", "0x2689", true},
    {"rtx4080", "nvidia", "lovelace", "0x2704", false},
    {"rtx4080laptopgpu", "nvidia", "lovelace", "0x27a0", true},
    {"rtx4080super", "nvidia", "lovelace", "0x2702", false},
    {"rtx4090", "nvidia", "lovelace", "0x2684", false},
    {"rtx4090d", "nvidia", "lovelace", "0x2685", false},
    {"rtx4090laptopgpu", "nvidia", "lovelace", "0x2717", true},
    {"rtx5050", "nvidia", "blackwell", "0x2d83", false},
    {"rtx5050laptopgpu", "nvidia", "blackwell", "0x2d98", true},
    {"rtx5060", "nvidia", "blackwell", "0x2d05", false},
    {"rtx5060laptopgpu", "nvidia", "blackwell", "0x2d19", true},
    {"rtx5060ti", "nvidia", "blackwell", "0x2d04", false},
    {"rtx5070", "nvidia", "blackwell", "0x2f04", false},
    {"rtx5070laptopgpu", "nvidia", "blackwell", "0x2d18", true},
    {"rtx5070ti", "nvidia", "blackwell", "0x2c05", false},
    {"rtx5070tilaptopgpu", "nvidia", "blackwell", "0x2f18", true},
    {"rtx5080", "nvidia", "blackwell", "0x2c02", false},
    {"rtx5080laptopgpu", "nvidia", "blackwell", "0x2c19", true},
    {"rtx5090", "nvidia", "blackwell", "0x2b85", false},
    {"rtx5090d", "nvidia", "blackwell", "0x2b87", false},
    {"rtx5090laptopgpu", "nvidia", "blackwell", "0x2c18", true},
};

// 只移除已知的品牌前缀。保留 Ti、Super、Laptop 等区分具体产品的后缀，
// 不按子串猜测设备，也不允许显式品牌和型号冲突。返回值只含静态字符串。
inline Match Lookup(std::string_view model) {
  constexpr Match unknown = {"", "", "", "", false};
  if (model.empty() || model.size() > 240) return unknown;
  std::string key;
  for (char c : model) {
    if (c == ' ' || c == '-' || c == '\t') continue;
    if (c >= 'A' && c <= 'Z') c = static_cast<char>(c - 'A' + 'a');
    if (!(c >= 'a' && c <= 'z') && !(c >= '0' && c <= '9')) return unknown;
    key.push_back(c);
  }
  std::string_view name(key);
  auto consume = [&name](std::string_view prefix) {
    if (name.substr(0, prefix.size()) != prefix) return false;
    name.remove_prefix(prefix.size());
    return true;
  };
  std::string_view vendor;
  if (consume("nvidia") || consume("geforce")) {
    vendor = "nvidia";
    if (key.find("nvidia") == 0) consume("geforce");
  } else if (consume("amd") || consume("radeon")) {
    vendor = "amd";
    if (key.find("amd") == 0) consume("radeon");
  } else if (consume("intel")) {
    vendor = "intel";
  } else if (consume("apple")) {
    vendor = "apple";
  }
  for (const auto& item : kModels) {
    if (name == item.model && (vendor.empty() || vendor == item.vendor)) {
      return item;
    }
  }
  return unknown;
}
}  // namespace islet_gpu
