// Separate test executable, never packaged or linked into the assistant.
// Use the same startup_files.inc as the runner under test.
#define NOMINMAX
#include "startup_guard.h"

static std::wstring scenario;

static int simulate(HINSTANCE, int) {
    startup::mark(startup::controller);
    if (scenario == L"early-exit") return static_cast<int>(0xc0000409u);
    if (scenario == L"abort") {
        std::raise(SIGABRT);
        return 3;
    }
    if (scenario == L"no-frame") {
        startup::mark(startup::frame);
        Sleep(startup::timeoutMs + 1500);
        return 0;
    }
    if (scenario == L"log-fallback") startup::folder += L"unavailable-directory\\";
    return startup::fail(16, L"无法创建 Flutter 界面。", L"请重启助手。", ERROR_INVALID_WINDOW_HANDLE);
}

int WINAPI wWinMain(HINSTANCE instance, HINSTANCE, PWSTR args, int show) {
    scenario = args;
    return startup::run(args, simulate, instance, show);
}
