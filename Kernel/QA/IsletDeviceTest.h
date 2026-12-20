/* This Source Code Form is subject to the terms of the Mozilla Public
 * License, v. 2.0. If a copy of the MPL was not distributed with this
 * file, You can obtain one at https://mozilla.org/MPL/2.0/. */

#ifndef mozilla_dom_IsletDeviceTest_h
#define mozilla_dom_IsletDeviceTest_h

#include "mozilla/Preferences.h"
#include "mozilla/dom/Document.h"

namespace mozilla::dom::islet_qa {

// 仅在专用 QA 进程的顶层本机文件上允许设备测试。必须同时验证当前文档、
// 安全主体、固定文件名和本次进程指定的完整地址。网页、子框架及普通配置
// 无法通过仅改变 URL 片段或页面标题打开测试接口。
inline bool IsFixture(Document* aDoc) {
  if (!NS_IsMainThread() || !aDoc || !aDoc->IsTopLevelContentDocument() ||
      !aDoc->NodePrincipal()->SchemeIs("file")) {
    return false;
  }
  nsIURI* uri = aDoc->GetDocumentURI();
  nsAutoCString actual, expected;
  return uri && uri->SchemeIs("file") &&
         NS_SUCCEEDED(uri->GetSpecIgnoringRef(actual)) &&
         StringBeginsWith(actual, "file:///"_ns) &&
         StringEndsWith(actual, "/IsletDeviceTest.html"_ns) &&
         NS_SUCCEEDED(Preferences::GetCString("islet.qa.fixture", expected)) &&
         actual.Equals(expected);
}

// 内存的配置使用整数 MiB。接口单位是 GiB，小于 1 GiB 的测试也不会
// 被整数除法截为零。无效值按功能关闭处理，保留 Gecko 缺省的不暴露行为。
inline uint32_t MemoryMiB(Document* aDoc) {
  if (!IsFixture(aDoc)) return 0;
  const int32_t size = Preferences::GetInt("islet.qa.memory_mib", 0);
  return size >= 256 && size <= 1048576 ? static_cast<uint32_t>(size) : 0;
}
}  // namespace mozilla::dom::islet_qa
#endif
