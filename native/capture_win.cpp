#include "tiles.h"
#define WIN32_LEAN_AND_MEAN
#define NOMINMAX
#include <windows.h>
#include <commdlg.h>
#include <cstring>

namespace {
// A worker isolate can inherit a different DPI context from the runner.
// PrintWindow, client bounds and the hint surface must all use device pixels.
struct ClientPixels {
    using SetDpi=DPI_AWARENESS_CONTEXT (WINAPI*)(DPI_AWARENESS_CONTEXT);
    SetDpi set=reinterpret_cast<SetDpi>(
        GetProcAddress(GetModuleHandleW(L"user32.dll"),"SetThreadDpiAwarenessContext"));
    DPI_AWARENESS_CONTEXT previous=set?set(DPI_AWARENESS_CONTEXT_PER_MONITOR_AWARE_V2):nullptr;
    ~ClientPixels(){if(previous)set(previous);}
};
constexpr wchar_t target[]=L"\u7f8a\u4e86\u4e2a\u7f8a\uff1a\u661f\u7403";
constexpr wchar_t miniTitle[]=L"\u5c0f\u6e38\u620f"; // 小游戏
constexpr wchar_t douyinTitle[]=L"\u6296\u97f3"; // 抖音
constexpr wchar_t douyinClass[]=L"Chrome_WidgetWin_1";

enum class Client { none, named, douyin };
DWORD windowPid(HWND h){
    DWORD pid=0;
    if(h)GetWindowThreadProcessId(h,&pid);
    return pid;
}
Client clientType(HWND h){
    if(!h || !IsWindowVisible(h) || IsIconic(h))return Client::none;
    wchar_t title[64]{},cls[64]{};
    if(!GetWindowTextW(h,title,64))return Client::none;
    if(!lstrcmpW(title,target))return Client::named;
    // Douyin draws the game's name inside a generic mini-game window.
    // Verify its host using window metadata only, including a hidden main
    // window when the client is in the tray. Never capture the main window.
    if(lstrcmpW(title,miniTitle) || !GetClassNameW(h,cls,64) ||
       lstrcmpW(cls,douyinClass))return Client::none;
    const DWORD pid=windowPid(h);
    HWND host=nullptr;
    while(pid && (host=FindWindowExW(nullptr,host,douyinClass,douyinTitle)))
        if(windowPid(host)==pid)return Client::douyin;
    return Client::none;
}
int findClient(HWND& result){
    const HWND active=GetForegroundWindow();
    bool multiple=false;
    for(const auto title:{target,miniTitle}){
        HWND h=nullptr;
        while((h=FindWindowExW(nullptr,h,nullptr,title))){
            if(clientType(h)==Client::none)continue;
            if(h==active){result=h;return 0;}
            if(result)multiple=true;
            result=h;
        }
    }
    // Don't let z-order select a different game while the assistant is active.
    return multiple ? -2 : result ? 0 : -1;
}
bool inFocus(HWND game) {
    HWND active=GetForegroundWindow();
    return active==game || windowPid(active)==GetCurrentProcessId();
}
}
// No hooks or desktop fallback. Pin the client across retries and validation.
API int32_t tile_capture_bound(uint8_t* out,int32_t capacity,int32_t automatic,int64_t* origin) {
    ClientPixels dpi;
    if(origin)origin[0]=origin[1]=0;
    HWND win=nullptr;
    if(int status=findClient(win))return status;
    const auto type=clientType(win);
    const DWORD pid=windowPid(win);
    if(!pid || type==Client::none)return -1;
    if(automatic && !inFocus(win))return -2;
    auto current=[&](){
        return windowPid(win)==pid && clientType(win)==type && (!automatic || inFocus(win));
    };
    const auto started=GetTickCount64();
    const bool foreground=automatic && GetForegroundWindow()==win;
    RECT r{};
    if(IsHungAppWindow(win)||!GetClientRect(win,&r))return -3;
    int w=r.right,h=r.bottom;
    if(!out || w<1||h<1||w>8192||h>8192||int64_t(w)*h*4+8>capacity)return -4;
    HDC dc=CreateCompatibleDC(nullptr);
    if(!dc)return -3;
    BITMAPINFO info{};
    auto& header=info.bmiHeader;
    header.biSize=sizeof(header);
    header.biWidth=w; header.biHeight=-h;
    header.biPlanes=1; header.biBitCount=32; header.biCompression=BI_RGB;
    void* bits=nullptr;
    HBITMAP img=CreateDIBSection(dc,&info,DIB_RGB_COLORS,&bits,nullptr,0);
    if(!img){DeleteDC(dc);return -3;}
    auto prev=SelectObject(dc,img);
    const size_t bytes=size_t(w)*h*4;
    std::memset(bits,0,bytes);
    bool ok=prev && PrintWindow(win,dc,PW_CLIENTONLY|2);
    GdiFlush();
    // Some GDI windows ignore PW_RENDERFULLCONTENT. Retry client-only
    // printing on a blank surface, always using the same target HWND.
    auto pixels=static_cast<const DWORD*>(bits);
    bool blank=true;
    // The title bar can still be drawn above a black or white game surface.
    for(int y=h/5; y<4*h/5 && blank; y+=8)
        for(int x=w/10;x<9*w/10 && blank;x+=8){
            auto rgb=pixels[y*w+x]&0x00ffffff;
            blank=rgb==0||rgb==0x00ffffff;
        }
    if((!ok||blank) && prev && current()){
        std::memset(bits,0,bytes);
        ok=PrintWindow(win,dc,PW_CLIENTONLY);
        GdiFlush();
    }
    RECT after{};
    ok=ok && current() && GetClientRect(win,&after) && after.right==w && after.bottom==h;
    if(ok) {
        auto p=static_cast<const uint8_t*>(bits);
        std::memcpy(out,&w,4); std::memcpy(out+4,&h,4);
        for(int i=0;i<w*h*4;i+=4){
            out[8+i]=p[i+2];out[9+i]=p[i+1];out[10+i]=p[i];out[11+i]=255;
        }
    }
    if(prev) SelectObject(dc,prev);
    DeleteObject(img); DeleteDC(dc);
    if(!ok)return current()?-3:-2;
    // A different game can have the very same host and title. Don't expose
    // such frames to the planner, templates, or screenshot export.
    if(type==Client::douyin && !tiles::hasMiniGameLayout(out+8,w,h)){
        std::memset(out,0,bytes+8);
        return -5;
    }
    if(origin){
        origin[0]=reinterpret_cast<intptr_t>(win);
        origin[1]=foreground && GetForegroundWindow()==win ? int64_t(started) : 0;
    }
    return 0;
}

API int32_t tile_capture(uint8_t* out,int32_t capacity,int32_t automatic) {
    return tile_capture_bound(out,capacity,automatic,nullptr);
}

#include "hint_window.inc"

API int32_t tile_pick(uint8_t* dest,int32_t cap){
    wchar_t path[32768]={};
    OPENFILENAMEW opt{};
    opt.lStructSize=sizeof(opt);
    HWND active=GetForegroundWindow();
    DWORD pid=0;
    if(active)GetWindowThreadProcessId(active,&pid);
    if(pid==GetCurrentProcessId())opt.hwndOwner=active;
    opt.lpstrFilter=L"PNG / JPEG / BMP / WebP\0*.png;*.jpg;*.jpeg;*.bmp;*.webp\0\0";
    opt.lpstrFile=path;
    opt.nMaxFile=32768;
    opt.Flags=OFN_FILEMUSTEXIST|OFN_PATHMUSTEXIST|OFN_NOCHANGEDIR|OFN_DONTADDTORECENT|OFN_EXPLORER;
    if(!GetOpenFileNameW(&opt))return CommDlgExtendedError()?-1:0;
    int n=WideCharToMultiByte(CP_UTF8,0,path,-1,reinterpret_cast<char*>(dest),cap,nullptr,nullptr);
    return n-1;
}

