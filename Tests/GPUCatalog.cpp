// C++17。穷举离线目录，确保每一项都能由用户输入的品牌加型号得到。
// 网页运行时的独立预期值另见 device_browsing.py，避免同源数据自证正确。
#include "../Kernel/IsletGPU.h"
#include <cassert>
#include <iostream>
#include <set>

int main() {
    std::set<std::string> models;
    for (const auto& row : islet_gpu::kModels) {
        assert(models.insert(row.model).second);
        const std::string vendor(row.vendor);
        const std::string id(row.device);
        const auto result = islet_gpu::Lookup(vendor + " " + row.model);
        assert(vendor == result.vendor && id == result.device);
        assert(std::string_view(row.architecture) == result.architecture);
        assert(result.representative == row.representative);
        if (vendor == "apple") {
            assert(id.empty() && !row.representative);
        } else {
            assert(id.size() == 6 && id.substr(0, 2) == "0x");
            assert(id.find_first_not_of("0123456789abcdef", 2) == std::string::npos);
        }
    }
    assert(models.size() >= 180);
    std::cout << "PASS: WebGPU catalog " << models.size() << '\n';
}
