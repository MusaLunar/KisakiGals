// KisakiGals Headless Magpie Core Host (GPL-3.0)
// Links directly against Blinue/Magpie's Magpie.Core without WinUI UI or tray icon.

#include "pch.h"

#include <rapidjson/document.h>
#include <rapidjson/stringbuffer.h>
#include <rapidjson/writer.h>

#include "CommonSharedConstants.h"
#include "LocalizationService.h"
#include "Logger.h"
#include "ScalingOptions.h"
#include "ScalingRuntime.h"
#include "Win32Helper.h"

using namespace Magpie;

namespace {

constexpr UINT WM_KISAKI_CMD = WM_APP + 101;
constexpr const char* kHostVersion = "1.0.0";

std::mutex g_outMutex;
std::mutex g_cmdMutex;
std::queue<std::string> g_cmdQueue;
DWORD g_mainThreadId = 0;

void EmitRawLine(const std::string& jsonLine) noexcept {
	std::lock_guard<std::mutex> lock(g_outMutex);
	HANDLE hOut = GetStdHandle(STD_OUTPUT_HANDLE);
	if (hOut == nullptr || hOut == INVALID_HANDLE_VALUE) {
		return;
	}
	std::string line = jsonLine;
	line.push_back('\n');
	DWORD written = 0;
	WriteFile(hOut, line.data(), static_cast<DWORD>(line.size()), &written, nullptr);
	FlushFileBuffers(hOut);
}

void EmitEvent(const char* eventName, const char* key1 = nullptr, const char* val1 = nullptr) noexcept {
	rapidjson::StringBuffer sb;
	rapidjson::Writer<rapidjson::StringBuffer> w(sb);
	w.StartObject();
	w.Key("event");
	w.String(eventName);
	if (key1 && val1) {
		w.Key(key1);
		w.String(val1);
	}
	w.EndObject();
	EmitRawLine(std::string(sb.GetString(), sb.GetSize()));
}

const char* ScalingErrorName(ScalingError err) noexcept {
	switch (err) {
	case ScalingError::NoError:
		return "NoError";
	case ScalingError::InvalidScalingMode:
		return "InvalidScalingMode";
	case ScalingError::TouchSupport:
		return "TouchSupport";
	case ScalingError::Windowed3DGameMode:
		return "Windowed3DGameMode";
	case ScalingError::WindowedDesktopDuplication:
		return "WindowedDesktopDuplication";
	case ScalingError::InvalidSourceWindow:
		return "InvalidSourceWindow";
	case ScalingError::Maximized:
		return "Maximized";
	case ScalingError::LowIntegrityLevel:
		return "LowIntegrityLevel";
	case ScalingError::InvalidCropping:
		return "InvalidCropping";
	case ScalingError::BannedInWindowedMode:
		return "BannedInWindowedMode";
	case ScalingError::ScalingFailedGeneral:
		return "ScalingFailedGeneral";
	case ScalingError::CaptureFailed:
		return "CaptureFailed";
	case ScalingError::CreateFenceFailed:
		return "CreateFenceFailed";
	default:
		return "UnknownError";
	}
}

void OnScalingError(HWND /*hwndTarget*/, ScalingError error) noexcept {
	rapidjson::StringBuffer sb;
	rapidjson::Writer<rapidjson::StringBuffer> w(sb);
	w.StartObject();
	w.Key("event");
	w.String("error");
	w.Key("code");
	w.Int(static_cast<int>(error));
	w.Key("message");
	w.String(ScalingErrorName(error));
	w.EndObject();
	EmitRawLine(std::string(sb.GetString(), sb.GetSize()));
}

void OnScalingToast(HWND /*hwndTarget*/, std::wstring_view title, std::wstring_view msg) noexcept {
	const std::string titleUtf8 = StrHelper::UTF16ToUTF8(title);
	const std::string msgUtf8 = StrHelper::UTF16ToUTF8(msg);
	rapidjson::StringBuffer sb;
	rapidjson::Writer<rapidjson::StringBuffer> w(sb);
	w.StartObject();
	w.Key("event");
	w.String("toast");
	w.Key("title");
	w.String(titleUtf8.c_str(), static_cast<rapidjson::SizeType>(titleUtf8.size()));
	w.Key("message");
	w.String(msgUtf8.c_str(), static_cast<rapidjson::SizeType>(msgUtf8.size()));
	w.EndObject();
	EmitRawLine(std::string(sb.GetString(), sb.GetSize()));
}

const char* ScalingStateName(ScalingState state) noexcept {
	switch (state) {
	case ScalingState::Idle:
		return "idle";
	case ScalingState::Scaling:
		return "scaling";
	case ScalingState::Waiting:
		return "waiting";
	default:
		return "idle";
	}
}

bool ParseScalingOptions(const rapidjson::Document& doc, HWND& outHwnd, ScalingOptions& options) noexcept {
	if (!doc.HasMember("hwnd") || !doc["hwnd"].IsUint64()) {
		return false;
	}
	const uint64_t rawHwnd = doc["hwnd"].GetUint64();
	outHwnd = reinterpret_cast<HWND>(static_cast<uintptr_t>(rawHwnd));
	if (outHwnd == nullptr || !IsWindow(outHwnd)) {
		return false;
	}

	if (!doc.HasMember("effects") || !doc["effects"].IsArray() || doc["effects"].Empty()) {
		return false;
	}

	options.effects.clear();
	for (const auto& ef : doc["effects"].GetArray()) {
		if (!ef.IsObject() || !ef.HasMember("name") || !ef["name"].IsString()) {
			continue;
		}
		EffectOption opt;
		opt.name = ef["name"].GetString();

		if (ef.HasMember("scalingType") && ef["scalingType"].IsInt()) {
			const int st = ef["scalingType"].GetInt();
			if (st >= 0 && st <= 3) {
				opt.scalingType = static_cast<ScalingType>(st);
			}
		}

		if (ef.HasMember("scale") && ef["scale"].IsObject()) {
			const auto& sc = ef["scale"];
			float sx = 1.0f;
			float sy = 1.0f;
			if (sc.HasMember("x") && sc["x"].IsNumber()) {
				sx = static_cast<float>(sc["x"].GetDouble());
			}
			if (sc.HasMember("y") && sc["y"].IsNumber()) {
				sy = static_cast<float>(sc["y"].GetDouble());
			}
			opt.scale = { sx, sy };
		}

		if (ef.HasMember("parameters") && ef["parameters"].IsObject()) {
			for (auto it = ef["parameters"].MemberBegin(); it != ef["parameters"].MemberEnd(); ++it) {
				if (it->name.IsString() && it->value.IsNumber()) {
					opt.parameters[it->name.GetString()] = static_cast<float>(it->value.GetDouble());
				}
			}
		}

		options.effects.push_back(std::move(opt));
	}

	if (options.effects.empty()) {
		return false;
	}

	if (doc.HasMember("captureMethod") && doc["captureMethod"].IsInt()) {
		const int cm = doc["captureMethod"].GetInt();
		if (cm >= 0 && cm < static_cast<int>(CaptureMethod::COUNT)) {
			options.captureMethod = static_cast<CaptureMethod>(cm);
		}
	}

	if (doc.HasMember("windowedMode") && doc["windowedMode"].IsBool()) {
		options.IsWindowedMode(doc["windowedMode"].GetBool());
	}
	if (doc.HasMember("allowScalingMaximized") && doc["allowScalingMaximized"].IsBool()) {
		options.IsAllowScalingMaximized(doc["allowScalingMaximized"].GetBool());
	}
	if (doc.HasMember("adjustCursorSpeed") && doc["adjustCursorSpeed"].IsBool()) {
		options.IsAdjustCursorSpeed(doc["adjustCursorSpeed"].GetBool());
	}
	if (doc.HasMember("is3DGameMode") && doc["is3DGameMode"].IsBool()) {
		options.Is3DGameMode(doc["is3DGameMode"].GetBool());
	}
	if (doc.HasMember("keepScreenOn") && doc["keepScreenOn"].IsBool()) {
		options.IsKeepScreenOn(doc["keepScreenOn"].GetBool());
	} else {
		options.IsKeepScreenOn(true);
	}
	if (doc.HasMember("disableTopmost") && doc["disableTopmost"].IsBool()) {
		options.IsTopmostDisabled(doc["disableTopmost"].GetBool());
	}
	if (doc.HasMember("maxFrameRate") && doc["maxFrameRate"].IsNumber()) {
		const float fps = static_cast<float>(doc["maxFrameRate"].GetDouble());
		if (fps >= 10.0f) {
			options.maxFrameRate = fps;
		}
	}
	if (doc.HasMember("screenshotsDir") && doc["screenshotsDir"].IsString()) {
		const std::string dirUtf8 = doc["screenshotsDir"].GetString();
		if (!dirUtf8.empty()) {
			options.screenshotsDir = std::filesystem::path(StrHelper::UTF8ToUTF16(dirUtf8));
		}
	}
	if (doc.HasMember("screenshotFilenameTemplate") && doc["screenshotFilenameTemplate"].IsString()) {
		options.screenshotFilenameTemplate = doc["screenshotFilenameTemplate"].GetString();
	}

	// Headless mode: never show Magpie floating toolbar over the game.
	options.fullscreenInitialToolbarState = ToolbarState::Off;
	options.windowedInitialToolbarState = ToolbarState::Off;
	options.showError = &OnScalingError;
	options.showToast = &OnScalingToast;

	return true;
}

void HandleCommandLine(const std::string& line, ScalingRuntime& runtime) noexcept {
	rapidjson::Document doc;
	doc.Parse(line.c_str(), line.size());
	if (doc.HasParseError() || !doc.IsObject() || !doc.HasMember("cmd") || !doc["cmd"].IsString()) {
		EmitEvent("error", "message", "InvalidCommandJson");
		return;
	}

	const std::string_view cmd(doc["cmd"].GetString(), doc["cmd"].GetStringLength());
	if (cmd == "ping") {
		EmitEvent("pong", "version", kHostVersion);
		return;
	}
	if (cmd == "start") {
		HWND hwnd = nullptr;
		ScalingOptions options;
		if (!ParseScalingOptions(doc, hwnd, options)) {
			EmitEvent("error", "message", "InvalidStartOptions");
			return;
		}
		const bool force = doc.HasMember("force") && doc["force"].IsBool() ? doc["force"].GetBool() : true;
		runtime.Start(hwnd, std::move(options), force);
		return;
	}
	if (cmd == "stop") {
		runtime.Stop();
		return;
	}
	if (cmd == "screenshot") {
		if (runtime.State() == ScalingState::Scaling) {
			runtime.TakeScreenshot();
			EmitEvent("screenshot_requested");
		} else {
			EmitEvent("error", "message", "NotScaling");
		}
		return;
	}
	if (cmd == "quit") {
		runtime.Stop();
		PostQuitMessage(0);
		return;
	}

	EmitEvent("error", "message", "UnknownCommand");
}

void StdinReaderProc() noexcept {
	HANDLE hIn = GetStdHandle(STD_INPUT_HANDLE);
	if (hIn == nullptr || hIn == INVALID_HANDLE_VALUE) {
		PostThreadMessageW(g_mainThreadId, WM_QUIT, 0, 0);
		return;
	}

	std::string buffer;
	char chunk[4096];
	DWORD bytesRead = 0;

	while (ReadFile(hIn, chunk, sizeof(chunk), &bytesRead, nullptr) && bytesRead > 0) {
		buffer.append(chunk, bytesRead);
		size_t pos = 0;
		while ((pos = buffer.find('\n')) != std::string::npos) {
			std::string line = buffer.substr(0, pos);
			buffer.erase(0, pos + 1);
			if (!line.empty() && line.back() == '\r') {
				line.pop_back();
			}
			if (line.empty()) {
				continue;
			}
			{
				std::lock_guard<std::mutex> lock(g_cmdMutex);
				g_cmdQueue.push(std::move(line));
			}
			PostThreadMessageW(g_mainThreadId, WM_KISAKI_CMD, 0, 0);
		}
	}

	// Stdin closed (parent KisakiGals exited) -> exit cleanly without leaving orphans.
	PostThreadMessageW(g_mainThreadId, WM_QUIT, 0, 0);
}

} // namespace

int APIENTRY wWinMain(
	_In_ HINSTANCE /*hInstance*/,
	_In_opt_ HINSTANCE /*hPrevInstance*/,
	_In_ wchar_t* /*lpCmdLine*/,
	_In_ int /*nCmdShow*/
) {
	HeapSetInformation(nullptr, HeapEnableTerminationOnCorruption, nullptr, 0);

	// Set working directory to exe folder so Magpie.Core resolves effects/ & cache/ cleanly.
	const std::filesystem::path exeDir = Win32Helper::GetExePath().parent_path();
	SetCurrentDirectoryW(exeDir.c_str());

	std::error_code ec;
	std::filesystem::create_directories(exeDir / CommonSharedConstants::LOGS_DIR, ec);
	std::filesystem::create_directories(exeDir / CommonSharedConstants::CACHE_DIR, ec);

	Logger::Get().Initialize(
		spdlog::level::info,
		L"logs\\magpie_host.log",
		CommonSharedConstants::MAX_LOG_SIZE,
		1
	);

	winrt::init_apartment(winrt::apartment_type::single_threaded);
	LocalizationService::Get().EarlyInitialize();

	// Ensure main thread message queue exists before spawning reader thread.
	MSG msg{};
	PeekMessageW(&msg, nullptr, WM_USER, WM_USER, PM_NOREMOVE);
	g_mainThreadId = GetCurrentThreadId();

	ScalingRuntime runtime;
	runtime.StateChanged([](ScalingState state) noexcept {
		EmitEvent("state", "state", ScalingStateName(state));
	});

	EmitEvent("ready", "version", kHostVersion);

	std::thread readerThread(&StdinReaderProc);
	readerThread.detach();

	while (GetMessageW(&msg, nullptr, 0, 0) > 0) {
		if (msg.message == WM_KISAKI_CMD) {
			std::queue<std::string> batch;
			{
				std::lock_guard<std::mutex> lock(g_cmdMutex);
				std::swap(batch, g_cmdQueue);
			}
			while (!batch.empty()) {
				HandleCommandLine(batch.front(), runtime);
				batch.pop();
			}
			continue;
		}
		TranslateMessage(&msg);
		DispatchMessageW(&msg);
	}

	runtime.Stop();
	Logger::Get().Flush();
	return 0;
}
