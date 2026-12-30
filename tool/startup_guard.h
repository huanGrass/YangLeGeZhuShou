#pragma once
// No Flutter imports here. Even a missing engine must leave a useful report.
#include <windows.h>
#include <bcrypt.h>
#include <csignal>
#include <cstdint>
#include <cwchar>
#include <string>
#include <vector>

namespace startup {
using std::wstring;

struct File { const wchar_t* name; const char* sha; };
static constexpr File files[] = {
#include "startup_files.inc"
};

enum Stage : LONG { checking, tiles, flutter, window, engine, controller, view, frame, ready };
static constexpr const wchar_t* stages[] = {
    L"检查程序文件", L"加载识别组件 tiles.dll", L"加载界面组件 flutter_windows.dll",
    L"创建主窗口", L"初始化 Flutter 引擎", L"创建 Flutter 视图", L"连接窗口和视图",
    L"等待界面首帧", L"首帧已绘制"
};
struct State {
    DWORD pid;
    ULONGLONG start;
    volatile LONG stage, reported, closed;
    volatile LONG aborted;
    wchar_t stack[3000];
};
static State local{};
static State* state = &local;
static wstring exe, folder;

static void mark(Stage step) { InterlockedExchange(&state->stage, step); }
static wstring hex(DWORD value) {
    wchar_t s[16];
    swprintf(s, 16, L"0x%08lX", value);
    return s;
}

// Write only on failure. Never log the user's paths, command line, screenshots,
// map memory or arbitrary console output. The dialog gives the actual path.
static wstring saveReport(const wstring& body) {
    SYSTEMTIME t{};
    GetLocalTime(&t);
    wchar_t name[96];
    swprintf(name, 96, L"startup-%04d%02d%02d-%02d%02d%02d-%03d-%lu.txt",
             t.wYear, t.wMonth, t.wDay, t.wHour, t.wMinute, t.wSecond,
             t.wMilliseconds, state->pid);
    wstring text = wstring(L"\ufeff羊了个助手  Windows x64  ") + STARTUP_BUILD +
        L"\r\n" + name + L"\r\n" + body + L"\r\n";
    const int size = WideCharToMultiByte(CP_UTF8, 0, text.c_str(), -1, nullptr, 0, nullptr, nullptr);
    if (!size) return {};
    std::vector<char> bytes(size);
    WideCharToMultiByte(CP_UTF8, 0, text.c_str(), -1, bytes.data(), size, nullptr, nullptr);
    wchar_t temp[MAX_PATH + 1]{};
    DWORD n = GetTempPathW(MAX_PATH + 1, temp);
    for (const auto& dir : {folder, n && n <= MAX_PATH ? wstring(temp) : wstring()}) {
        if (dir.empty()) continue;
        const auto path = dir + name;
        HANDLE out = CreateFileW(path.c_str(), GENERIC_WRITE, FILE_SHARE_READ, nullptr,
                                 CREATE_NEW, FILE_ATTRIBUTE_NORMAL, nullptr);
        if (out == INVALID_HANDLE_VALUE) continue;
        DWORD wrote = 0;
        const DWORD len = static_cast<DWORD>(size - 1);
        const bool ok = WriteFile(out, bytes.data(), len, &wrote, nullptr) && wrote == len;
        CloseHandle(out);
        if (ok) return path;
    }
    return {};
}

static int fail(int id, const wstring& reason, const wstring& action,
                DWORD code = 0, const wstring& detail = {}) {
    if (InterlockedExchange(&state->reported, 1)) return id;
    const LONG step = state->stage;
    const wstring stage = step >= checking && step <= ready ? stages[step] : L"启动";
    wstring summary = L"S" + std::to_wstring(id) + L"  " + reason;
    if (code) summary += L"  (" + hex(code) + L")";
    summary += L"\r\n当前阶段　" + stage;
    const auto path = saveReport(summary + L"\r\n启动耗时　" +
        std::to_wstring(GetTickCount64() - state->start) + L" ms\r\n" +
        action + L"\r\n" + detail);
    const auto message = summary + L"\r\n\r\n" + action + L"\r\n\r\n" +
        (path.empty() ? L"无法写入诊断日志，请截图保存此提示。" :
         L"诊断日志已保存到\r\n" + path + L"\r\n需要反馈时，请附上这份文件。");
    MessageBoxW(nullptr, message.c_str(), L"羊了个助手 · 启动检查",
                MB_OK | MB_ICONERROR | MB_SETFOREGROUND);
    return id;
}

static const wchar_t* checkFile(BCRYPT_ALG_HANDLE alg, const File& file, DWORD& error) {
    HANDLE in = CreateFileW((folder + file.name).c_str(), GENERIC_READ, FILE_SHARE_READ,
                            nullptr, OPEN_EXISTING, FILE_FLAG_SEQUENTIAL_SCAN, nullptr);
    if (in == INVALID_HANDLE_VALUE) {
        error = GetLastError();
        return error == ERROR_FILE_NOT_FOUND || error == ERROR_PATH_NOT_FOUND ?
            L"缺少文件" : L"无法打开文件";
    }
    BCRYPT_HASH_HANDLE hash = nullptr;
    NTSTATUS status = BCryptCreateHash(alg, &hash, nullptr, 0, nullptr, 0, 0);
    BYTE bytes[65536], digest[32];
    while (status >= 0) {
        DWORD count = 0;
        if (!ReadFile(in, bytes, sizeof(bytes), &count, nullptr)) {
            error = GetLastError();
            break;
        }
        if (!count) break;
        status = BCryptHashData(hash, bytes, count, 0);
    }
    CloseHandle(in);
    if (status >= 0 && !error) status = BCryptFinishHash(hash, digest, sizeof(digest), 0);
    if (hash) BCryptDestroyHash(hash);
    if (error) return L"无法读取文件";
    if (status < 0) {
        error = static_cast<DWORD>(status);
        return L"无法校验文件";
    }
    constexpr char digits[] = "0123456789abcdef";
    for (size_t i = 0; i < sizeof(digest); ++i) {
        if (digits[digest[i] >> 4] != file.sha[i * 2] ||
            digits[digest[i] & 15] != file.sha[i * 2 + 1]) return L"文件损坏或版本不符";
    }
    return nullptr;
}

static int verify() {
    BCRYPT_ALG_HANDLE alg = nullptr;
    const auto status = BCryptOpenAlgorithmProvider(&alg, BCRYPT_SHA256_ALGORITHM, nullptr, 0);
    if (status < 0) return fail(11, L"系统无法初始化文件校验。",
        L"请重启 Windows 后再试。", static_cast<DWORD>(status));
    wstring first, details;
    unsigned bad = 0;
    DWORD firstCode = 0;
    for (const auto& file : files) {
        DWORD error = 0;
        const auto issue = checkFile(alg, file, error);
        if (!issue) continue;
        const wstring line = wstring(issue) + L"　" + file.name;
        if (++bad == 1) { first = line; firstCode = error; }
        details += line + (error ? L"  " + hex(error) : L"") + L"\r\n";
    }
    BCryptCloseAlgorithmProvider(alg, 0);
    if (!bad) return 0;
    if (bad > 1) first += L"\r\n共 " + std::to_wstring(bad) + L" 个文件异常。";
    return fail(12, first, L"请将同一版本的 ZIP 完整解压到新文件夹，再启动助手。"
        L"如果文件仍然缺失，请查看安全软件的隔离记录。", firstCode,
        L"SHA-256  检查 " + std::to_wstring(sizeof(files) / sizeof(files[0])) +
        L" 个文件，异常 " + std::to_wstring(bad) + L" 个\r\n" + details);
}

// Best effort for the CRT abort path. A Windows fast-fail can skip every
// in-process handler. The independent observer can still report its exit code.
static void onAbort(int) {
    if (InterlockedExchange(&state->aborted, 1)) return;
    void* frames[24]{};
    const auto count = CaptureStackBackTrace(0, 24, frames, nullptr);
    size_t used = 0;
    for (USHORT i = 0; i < count; ++i) {
        MEMORY_BASIC_INFORMATION info{};
        if (!VirtualQuery(frames[i], &info, sizeof(info)) || info.Type != MEM_IMAGE) continue;
        wchar_t path[512];
        const DWORD n = GetModuleFileNameW(static_cast<HMODULE>(info.AllocationBase), path, 512);
        if (!n || n >= 512) continue;
        const auto p = wcsrchr(path, L'\\');
        const auto offset = reinterpret_cast<uintptr_t>(frames[i]) -
                            reinterpret_cast<uintptr_t>(info.AllocationBase);
        const int len = swprintf(state->stack + used, 3000 - used, L"%.80ls + 0x%llX\r\n",
                                 p ? p + 1 : path, static_cast<unsigned long long>(offset));
        if (len <= 0) break;
        used += static_cast<size_t>(len);
    }
}

// Only the original process opens the app. The observer has a wait/query
// handle to that process and one anonymous page of startup state.
static constexpr DWORD graceMs = 10000, timeoutMs = 20000;
static int observe(HANDLE mapping, HANDLE app) {
    state = static_cast<State*>(MapViewOfFile(mapping, FILE_MAP_WRITE, 0, 0, sizeof(State)));
    if (!state || !state->pid || state->pid != GetProcessId(app)) return 1;
    for (;;) {
        const DWORD wait = WaitForSingleObject(app, 200);
        if (wait == WAIT_FAILED || state->reported || state->closed) return 0;
        if (wait == WAIT_OBJECT_0) {
            DWORD code = 0;
            if (!GetExitCodeProcess(app, &code)) return 1;
            if (!code && state->stage == ready) return 0;
            const auto details = state->aborted ?
                L"SIGABRT\r\n" + wstring(state->stack) : L"";
            return fail(19, L"助手在启动期间意外退出。",
                L"请重新启动助手。若仍然闪退，请保留诊断日志。", code,
                L"Exit code  " + hex(code) + L"\r\n" + details);
        }
        const auto elapsed = GetTickCount64() - state->start;
        if (state->stage == ready) {
            if (elapsed >= graceMs) return 0;
        } else if (elapsed >= timeoutMs) {
            return fail(20, L"启动超过 20 秒，界面仍未就绪。",
                L"助手仍在运行。请稍候，若一直没有响应，请关闭助手后重试。");
        }
    }
}

static bool startObserver() {
    SECURITY_ATTRIBUTES sa{sizeof(sa), nullptr, TRUE};
    HANDLE mapping = CreateFileMappingW(INVALID_HANDLE_VALUE, &sa, PAGE_READWRITE,
                                        0, sizeof(State), nullptr);
    if (!mapping) return false;
    auto shared = static_cast<State*>(MapViewOfFile(mapping, FILE_MAP_WRITE, 0, 0, sizeof(State)));
    HANDLE self = GetCurrentProcess(), app = nullptr;
    bool started = false;
    if (shared && DuplicateHandle(self, self, self, &app,
            SYNCHRONIZE | PROCESS_QUERY_LIMITED_INFORMATION, TRUE, 0)) {
        shared->pid = local.pid;
        shared->start = local.start;
        STARTUPINFOEXW si{};
        si.StartupInfo.cb = sizeof(si);
        SIZE_T bytes = 0;
        InitializeProcThreadAttributeList(nullptr, 1, 0, &bytes);
        std::vector<BYTE> attrs(bytes);
        si.lpAttributeList = reinterpret_cast<LPPROC_THREAD_ATTRIBUTE_LIST>(attrs.data());
        if (InitializeProcThreadAttributeList(si.lpAttributeList, 1, 0, &bytes)) {
            HANDLE allowed[] = {mapping, app};
            if (UpdateProcThreadAttribute(si.lpAttributeList, 0, PROC_THREAD_ATTRIBUTE_HANDLE_LIST,
                                          allowed, sizeof(allowed), nullptr, nullptr)) {
                auto command = L"\"" + exe + L"\" --watch-startup " +
                    std::to_wstring(reinterpret_cast<uintptr_t>(mapping)) + L" " +
                    std::to_wstring(reinterpret_cast<uintptr_t>(app));
                PROCESS_INFORMATION pi{};
                if (CreateProcessW(exe.c_str(), command.data(), nullptr, nullptr, TRUE,
                                   EXTENDED_STARTUPINFO_PRESENT, nullptr, nullptr,
                                   &si.StartupInfo, &pi)) {
                    CloseHandle(pi.hThread);
                    CloseHandle(pi.hProcess);
                    started = true;
                }
            }
            DeleteProcThreadAttributeList(si.lpAttributeList);
        }
        CloseHandle(app);
    }
    CloseHandle(mapping);
    if (started) state = shared;
    else if (shared) UnmapViewOfFile(shared);
    return started;
}

static int run(PWSTR args, int (*launch)(HINSTANCE, int), HINSTANCE instance, int show) {
    local.pid = GetCurrentProcessId();
    local.start = GetTickCount64();
    exe.resize(32768);
    const auto n = GetModuleFileNameW(nullptr, exe.data(), static_cast<DWORD>(exe.size()));
    if (!n || n >= exe.size()) return fail(10, L"无法定位助手目录。",
        L"请将程序完整解压到路径较短的本地文件夹。", GetLastError());
    exe.resize(n);
    folder = exe.substr(0, exe.find_last_of(L'\\') + 1);
    if (wcsncmp(args, L"--watch-startup", 15) == 0) {
        unsigned long long mapping = 0, app = 0;
        if (swscanf(args, L"--watch-startup %llu %llu", &mapping, &app) != 2) return 1;
        return observe(reinterpret_cast<HANDLE>(mapping), reinterpret_cast<HANDLE>(app));
    }
    if (int error = verify()) return error;
    // If policy disallows child processes, retain all synchronous checks.
    if (startObserver()) std::signal(SIGABRT, onAbort);
    return launch(instance, show);
}
} // namespace startup
