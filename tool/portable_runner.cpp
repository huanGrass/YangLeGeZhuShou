// Windows release runner. Do not import Flutter at process load time:
// missing dependencies must be diagnosed before calling into the engine.
#ifndef NOMINMAX
#define NOMINMAX
#endif
#include <windows.h>
#include <flutter_windows.h>
#include <objbase.h>
#include "startup_guard.h"

// Resolve only the public functions used by this runner.
#define FLUTTER_API(X) \
    X(FlutterDesktopEngineCreate) \
    X(FlutterDesktopEngineSetNextFrameCallback) \
    X(FlutterDesktopViewControllerCreate) \
    X(FlutterDesktopViewControllerDestroy) \
    X(FlutterDesktopViewControllerForceRedraw) \
    X(FlutterDesktopViewControllerGetView) \
    X(FlutterDesktopViewControllerHandleTopLevelWindowProc) \
    X(FlutterDesktopViewGetHWND)

namespace api {
#define DECLARE(name) static decltype(&::name) name;
FLUTTER_API(DECLARE)
#undef DECLARE
static bool resolve(HMODULE lib) {
#define LOAD(name) if (!(name = reinterpret_cast<decltype(name)>(GetProcAddress(lib, #name)))) return false;
    FLUTTER_API(LOAD)
#undef LOAD
    return true;
}
}
#undef FLUTTER_API

static FlutterDesktopViewControllerRef controller;
static HWND view;

LRESULT CALLBACK WindowProc(HWND hwnd,UINT msg,WPARAM w,LPARAM l){
    LRESULT result=0;
    if(controller && api::FlutterDesktopViewControllerHandleTopLevelWindowProc(
            controller,hwnd,msg,w,l,&result)) return result;
    switch(msg){
        case WM_SIZE:
            if(view)MoveWindow(view,0,0,LOWORD(l),HIWORD(l),TRUE);
            return 0;
        case WM_SETFOCUS:
            if(view)SetFocus(view);
            return 0;
        case WM_DPICHANGED:{
            const RECT& r=*reinterpret_cast<RECT*>(l);
            SetWindowPos(hwnd,nullptr,r.left,r.top,r.right-r.left,r.bottom-r.top,
                         SWP_NOZORDER|SWP_NOACTIVATE);
            return 0;
        }
        case WM_GETMINMAXINFO:{
            auto info=reinterpret_cast<MINMAXINFO*>(l);
            info->ptMinTrackSize={370,570};
            return 0;
        }
        case WM_DESTROY:
            InterlockedExchange(&startup::state->closed, 1);
            view=nullptr;
            if(controller){
                auto old=controller;
                controller=nullptr;
                api::FlutterDesktopViewControllerDestroy(old);
            }
            PostQuitMessage(0);
            return 0;
    }
    return DefWindowProcW(hwnd,msg,w,l);
}

static int launchAssistant(HINSTANCE instance,int show){
    using startup::fail;
    constexpr auto reinstall=L"请将同一版本的 ZIP 完整解压到新文件夹，再启动助手。";
    constexpr auto retry=L"请重启助手。若仍无法打开，请保留诊断日志。";
    const auto load=[](const wchar_t* file) {
        return LoadLibraryExW((startup::folder + file).c_str(), nullptr,
            LOAD_LIBRARY_SEARCH_DLL_LOAD_DIR | LOAD_LIBRARY_SEARCH_SYSTEM32);
    };
    startup::mark(startup::tiles);
    if(!load(L"tiles.dll"))return fail(13,L"无法加载 tiles.dll 或它的依赖。",reinstall,GetLastError());
    startup::mark(startup::flutter);
    const auto dll=load(L"flutter_windows.dll");
    if(!dll)return fail(13,L"无法加载 flutter_windows.dll 或它的依赖。",reinstall,GetLastError());
    if(!api::resolve(dll))return fail(13,L"界面组件缺少必要的函数。",reinstall,GetLastError());
    startup::mark(startup::window);
    SetProcessDpiAwarenessContext(DPI_AWARENESS_CONTEXT_PER_MONITOR_AWARE_V2);
    const HRESULT com=CoInitializeEx(nullptr,COINIT_APARTMENTTHREADED);
    if(FAILED(com))return fail(14,L"Windows 窗口组件初始化失败。",retry,static_cast<DWORD>(com));
    WNDCLASSW wc{};
    wc.lpszClassName=L"TileSnapshotPreview";
    wc.lpfnWndProc=WindowProc;
    wc.hInstance=instance;
    wc.hCursor=LoadCursorW(nullptr,MAKEINTRESOURCEW(32512));
    wc.hIcon=LoadIconW(instance,MAKEINTRESOURCEW(101));
    if(!RegisterClassW(&wc))return fail(14,L"无法注册助手窗口。",retry,GetLastError());
    RECT area{};
    if(!SystemParametersInfoW(SPI_GETWORKAREA,0,&area,0))
        return fail(14,L"无法获取桌面显示区域。",retry,GetLastError());
    int width=MulDiv(400,GetDpiForSystem(),96);
    int height=MulDiv(636,GetDpiForSystem(),96);
    if(width>area.right-area.left-16)width=area.right-area.left-16;
    if(height>area.bottom-area.top-16)height=area.bottom-area.top-16;
    HWND hwnd=CreateWindowW(wc.lpszClassName,
        L"\u7f8a\u4e86\u4e2a\u52a9\u624b  \u00b7  " FLUTTER_VERSION,
        WS_OVERLAPPEDWINDOW|WS_CLIPCHILDREN,(area.left+area.right-width)/2,
        (area.top+area.bottom-height)/2,width,height,nullptr,nullptr,instance,nullptr);
    if(!hwnd)return fail(14,L"无法创建助手主窗口。",retry,GetLastError());
    RECT r{};
    if(!GetClientRect(hwnd,&r))return fail(14,L"无法获取主窗口尺寸。",retry,GetLastError());
    startup::mark(startup::engine);
    FlutterDesktopEngineProperties props{};
    props.assets_path=L"data\\flutter_assets";
    props.icu_data_path=L"data\\icudtl.dat";
    props.aot_library_path=L"data\\app.so";
    auto engine=api::FlutterDesktopEngineCreate(&props);
    if(!engine)return fail(15,L"Flutter 引擎初始化失败。",retry);
    startup::mark(startup::controller);
    controller=api::FlutterDesktopViewControllerCreate(r.right,r.bottom,engine);
    if(!controller)return fail(16,L"无法创建 Flutter 界面。",retry);
    startup::mark(startup::view);
    const auto flutterView=api::FlutterDesktopViewControllerGetView(controller);
    view=flutterView ? api::FlutterDesktopViewGetHWND(flutterView) : nullptr;
    if(!view)return fail(17,L"无法获取界面窗口。",retry);
    SetLastError(ERROR_SUCCESS);
    if(!SetParent(view,hwnd) && GetLastError()!=ERROR_SUCCESS)
        return fail(17,L"无法将界面连接到主窗口。",retry,GetLastError());
    if(!MoveWindow(view,0,0,r.right,r.bottom,TRUE))
        return fail(17,L"无法设置界面大小。",retry,GetLastError());
    startup::mark(startup::frame);
    api::FlutterDesktopEngineSetNextFrameCallback(engine,[](void*){
        startup::mark(startup::ready);
    },nullptr);
    ShowWindow(hwnd,show);
    api::FlutterDesktopViewControllerForceRedraw(controller);
    MSG msg;
    BOOL result;
    while((result=GetMessageW(&msg,nullptr,0,0))>0){
        TranslateMessage(&msg);
        DispatchMessageW(&msg);
    }
    if(result<0)return fail(18,L"Windows 窗口消息循环异常。",retry,GetLastError());
    CoUninitialize();
    return 0;
}

int WINAPI wWinMain(HINSTANCE instance,HINSTANCE,PWSTR args,int show){
    return startup::run(args,launchAssistant,instance,show);
}
