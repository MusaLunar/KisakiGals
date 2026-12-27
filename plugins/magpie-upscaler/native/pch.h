#pragma once

#include <SDKDDKVer.h>
#include <Windows.h>
#include <windowsx.h>

#undef GetCurrentTime

#include <d3d11_4.h>
#include <dxgi1_6.h>

#include <algorithm>
#include <atomic>
#include <chrono>
#include <cstdint>
#include <cstdlib>
#include <filesystem>
#include <functional>
#include <mutex>
#include <optional>
#include <queue>
#include <span>
#include <string>
#include <string_view>
#include <thread>
#include <vector>

#include <wil/filesystem.h>
#include <wil/resource.h>
#include <wil/win32_helpers.h>
#define WIL_ENABLE_EXCEPTIONS
#define RESOURCE_SUPPRESS_STL
#include <wil/stl.h>
#undef RESOURCE_SUPPRESS_STL
#undef WIL_ENABLE_EXCEPTIONS

#include <hstring.h>
#include <restrictederrorinfo.h>
#include <unknwn.h>
#include <winrt/Windows.ApplicationModel.Resources.Core.h>
#include <winrt/Windows.ApplicationModel.Resources.h>
#include <winrt/Windows.Foundation.Collections.h>
#include <winrt/Windows.Foundation.Metadata.h>
#include <winrt/Windows.Foundation.h>
#include <winrt/Windows.System.h>
#include <winrt/base.h>

namespace winrt {
using namespace Windows::ApplicationModel::Resources;
using namespace Windows::ApplicationModel::Resources::Core;
using namespace Windows::Foundation;
using namespace Windows::Foundation::Collections;
using namespace Windows::Foundation::Metadata;
using namespace Windows::System;
} // namespace winrt

#include <fmt/format.h>
#include <fmt/xchar.h>

#include "CommonDefines.h"
#include "SmallVector.h"
#include "StrHelper.h"
#include "StrMacros.h"
