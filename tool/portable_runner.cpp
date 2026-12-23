// Alternative runner for the local x64 build without Visual Studio.
// Uses the public Flutter Windows Embedder API and no desktop plugins.
#define NOMINMAX
#include <windows.h>
#include <flutter_windows.h>
#include <objbase.h>
static FlutterDesktopViewControllerRef controller;
static HWND view;

LRESULT CALLBACK WindowProc(HWND hwnd,UINT msg,WPARAM w,LPARAM l){
    LRESULT result=0;
    if(controller && FlutterDesktopViewControllerHandleTopLevelWindowProc(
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
            view=nullptr;
            if(controller){
                auto old=controller;
                controller=nullptr;
                FlutterDesktopViewControllerDestroy(old);
            }
            PostQuitMessage(0);
            return 0;
    }
    return DefWindowProcW(hwnd,msg,w,l);
}

int WINAPI wWinMain(HINSTANCE instance,HINSTANCE,PWSTR,int show){
    SetProcessDpiAwarenessContext(DPI_AWARENESS_CONTEXT_PER_MONITOR_AWARE_V2);
    CoInitializeEx(nullptr,COINIT_APARTMENTTHREADED);
    WNDCLASSW wc{};
    wc.lpszClassName=L"TileSnapshotPreview";
    wc.lpfnWndProc=WindowProc;
    wc.hInstance=instance;
    wc.hCursor=LoadCursorW(nullptr,MAKEINTRESOURCEW(32512));
    wc.hIcon=LoadIconW(instance,MAKEINTRESOURCEW(101));
    if(!RegisterClassW(&wc))return 1;
    RECT area{};
    SystemParametersInfoW(SPI_GETWORKAREA,0,&area,0);
    int width=MulDiv(400,GetDpiForSystem(),96);
    int height=MulDiv(636,GetDpiForSystem(),96);
    if(width>area.right-area.left-16)width=area.right-area.left-16;
    if(height>area.bottom-area.top-16)height=area.bottom-area.top-16;
    HWND hwnd=CreateWindowW(wc.lpszClassName,
        L"\u7f8a\u4e86\u4e2a\u52a9\u624b  \u00b7  " FLUTTER_VERSION,
        WS_OVERLAPPEDWINDOW|WS_CLIPCHILDREN,(area.left+area.right-width)/2,
        (area.top+area.bottom-height)/2,width,height,nullptr,nullptr,instance,nullptr);
    if(!hwnd)return 2;
    RECT r{};
    GetClientRect(hwnd,&r);
    FlutterDesktopEngineProperties props{};
    props.assets_path=L"data\\flutter_assets";
    props.icu_data_path=L"data\\icudtl.dat";
    props.aot_library_path=L"data\\app.so";
    auto engine=FlutterDesktopEngineCreate(&props);
    if(!engine)return 3;
    controller=FlutterDesktopViewControllerCreate(r.right,r.bottom,engine);
    if(!controller)return 4;
    view=FlutterDesktopViewGetHWND(FlutterDesktopViewControllerGetView(controller));
    SetParent(view,hwnd);
    MoveWindow(view,0,0,r.right,r.bottom,TRUE);
    ShowWindow(hwnd,show);
    FlutterDesktopViewControllerForceRedraw(controller);
    MSG msg;
    while(GetMessageW(&msg,nullptr,0,0)>0){
        TranslateMessage(&msg);
        DispatchMessageW(&msg);
    }
    CoUninitialize();
    return 0;
}
