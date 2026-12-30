#include "tiles.h"
#define WIN32_LEAN_AND_MEAN
#define NOMINMAX
#include <windows.h>
#include <commdlg.h>
#include <dwmapi.h>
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

enum class Client { none, named, douyin, selected };
DWORD windowPid(HWND h){
    DWORD pid=0;
    if(h)GetWindowThreadProcessId(h,&pid);
    return pid;
}
// Three words per process: integrity RID, elevation (0/1), query error.
// Only query the selected window or the exact owner of a failed capture.
// No token contents, account identifiers or process paths leave this call.
void processAccess(HANDLE process, int32_t* out){
    HANDLE token=nullptr;
    if(!OpenProcessToken(process,TOKEN_QUERY,&token)){
        out[2]=int32_t(GetLastError());
        return;
    }
    alignas(TOKEN_MANDATORY_LABEL) BYTE data[sizeof(TOKEN_MANDATORY_LABEL)+SECURITY_MAX_SID_SIZE]{};
    TOKEN_ELEVATION elevation{};
    DWORD bytes=0;
    if(GetTokenInformation(token,TokenIntegrityLevel,data,sizeof(data),&bytes)){
        auto sid=reinterpret_cast<TOKEN_MANDATORY_LABEL*>(data)->Label.Sid;
        if(IsValidSid(sid) && *GetSidSubAuthorityCount(sid)>0)
            out[0]=int32_t(*GetSidSubAuthority(sid,*GetSidSubAuthorityCount(sid)-1));
        else out[2]=ERROR_INVALID_SID;
    }else out[2]=int32_t(GetLastError());
    if(GetTokenInformation(token,TokenElevation,&elevation,sizeof(elevation),&bytes))
        out[1]=elevation.TokenIsElevated?1:0;
    else if(!out[2])out[2]=int32_t(GetLastError());
    CloseHandle(token);
}
// Only enumerate metadata on request. Titles need not be unique or match
// the automatic recognizer. A selection binds the HWND and its owner PID.
struct WindowEntry {
    int64_t handle;
    uint32_t pid;
    int32_t width,height,x,y;
    wchar_t title[256];
};
struct WindowList {
    WindowEntry* entries;
    int capacity,count;
};
bool selectable(HWND h,DWORD pid){
    if(!pid || pid==GetCurrentProcessId() || h==GetShellWindow() ||
       !IsWindowVisible(h) || IsIconic(h) || GetAncestor(h,GA_ROOT)!=h ||
       (GetWindowLongPtrW(h,GWL_EXSTYLE)&(WS_EX_TOOLWINDOW|WS_EX_NOACTIVATE)))return false;
    DWORD cloaked=0;
    return FAILED(DwmGetWindowAttribute(h,DWMWA_CLOAKED,&cloaked,sizeof(cloaked))) || !cloaked;
}
BOOL CALLBACK collectWindow(HWND h,LPARAM data){
    auto& list=*reinterpret_cast<WindowList*>(data);
    const DWORD pid=windowPid(h);
    RECT r{};
    POINT pos{};
    if(!selectable(h,pid) || !GetClientRect(h,&r) || r.right<=0 || r.bottom<=0 ||
       !ClientToScreen(h,&pos))return TRUE;
    if(list.count<list.capacity){
        auto& entry=list.entries[list.count];
        entry={reinterpret_cast<intptr_t>(h),pid,r.right,r.bottom,pos.x,pos.y,{}};
        if(!GetWindowTextW(h,entry.title,256))GetClassNameW(h,entry.title,256);
    }
    list.count++;
    return TRUE;
}
Client clientType(HWND h){
    if(!h || !IsWindowVisible(h) || IsIconic(h))return Client::none;
    wchar_t title[64]{},cls[64]{};
    if(!GetWindowTextW(h,title,64))return Client::none;
    if(!lstrcmpW(title,target))return Client::named;
    // Douyin draws the game's name inside a generic mini-game window.
    // Verify its host using window metadata only, including a hidden main
    // window when the client is in the tray. Never auto-select the main window.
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
API int32_t tile_list_windows(WindowEntry* entries,int32_t capacity){
    if(!entries || capacity<=0)return -1;
    ClientPixels dpi;
    WindowList list{entries,capacity,0};
    return EnumWindows(collectWindow,reinterpret_cast<LPARAM>(&list))?list.count:-1;
}

// The worker can release a closed client's session without enumerating
// windows or needing a visible, foreground client.
API uint32_t tile_window_owner(int64_t handle){
    return windowPid(reinterpret_cast<HWND>(static_cast<intptr_t>(handle)));
}

API int32_t tile_window_access(int64_t handle,uint32_t pid,int32_t* out){
    HWND win=reinterpret_cast<HWND>(static_cast<intptr_t>(handle));
    if(!out || !pid || windowPid(win)!=pid)return 0;
    out[0]=out[1]=out[3]=out[4]=-1;
    out[2]=out[5]=0;
    processAccess(GetCurrentProcess(),out);
    HANDLE game=OpenProcess(PROCESS_QUERY_LIMITED_INFORMATION,FALSE,pid);
    if(game){
        processAccess(game,out+3);
        CloseHandle(game);
    }else out[5]=int32_t(GetLastError());
    return windowPid(win)==pid?1:0;
}

// Return the owner observed during capture, including in automatic mode.
// A later HWND lookup could already refer to a different process.
static int32_t captureSource(uint8_t* out,int32_t capacity,int32_t automatic,
                             int64_t* origin,int64_t handle,uint32_t selectedPid,
                             int64_t* detail) {
    ClientPixels dpi;
    if(origin)origin[0]=origin[1]=origin[2]=0;
    HWND win=reinterpret_cast<HWND>(static_cast<intptr_t>(handle));
    const bool selected=handle || selectedPid;
    if(!selected){
        if(int status=findClient(win))return status;
    }
    const DWORD pid=windowPid(win);
    if(selected && (!pid || pid!=selectedPid || pid==GetCurrentProcessId()))return -6;
    const auto type=selected?Client::selected:clientType(win);
    if(!pid || type==Client::none || (selected && !selectable(win,pid)))return -1;
    if(automatic && !inFocus(win))return -2;
    auto current=[&](){
        return windowPid(win)==pid && (selected?selectable(win,pid):clientType(win)==type)
            && (!automatic || inFocus(win));
    };
    // See CaptureStage in engine.dart. Preserve the original three-word
    // ABI for older callers, which expect a zero origin on any error.
    auto failed=[&](int stage,DWORD error=0){
        if(!current())return -2;
        if(detail){
            origin[0]=reinterpret_cast<intptr_t>(win);
            origin[2]=pid;
            detail[0]=stage;
            detail[1]=error;
        }
        return -3;
    };
    const auto started=GetTickCount64();
    const bool foreground=automatic && GetForegroundWindow()==win;
    RECT r{};
    if(IsHungAppWindow(win))return failed(1);
    if(!GetClientRect(win,&r))return failed(2,GetLastError());
    int w=r.right,h=r.bottom;
    if(selected && (w<300 || h<510))return -4;
    if(!out || w<1||h<1||w>8192||h>8192||int64_t(w)*h*4+8>capacity)return -4;
    HDC dc=CreateCompatibleDC(nullptr);
    if(!dc)return failed(3);
    BITMAPINFO info{};
    auto& header=info.bmiHeader;
    header.biSize=sizeof(header);
    header.biWidth=w; header.biHeight=-h;
    header.biPlanes=1; header.biBitCount=32; header.biCompression=BI_RGB;
    void* bits=nullptr;
    HBITMAP img=CreateDIBSection(dc,&info,DIB_RGB_COLORS,&bits,nullptr,0);
    if(!img){
        const auto error=GetLastError();
        DeleteDC(dc);
        return failed(4,error);
    }
    auto prev=SelectObject(dc,img);
    if(!prev){DeleteObject(img);DeleteDC(dc);return failed(5);}
    const size_t bytes=size_t(w)*h*4;
    // Some GDI windows ignore PW_RENDERFULLCONTENT. Retry client-only
    // printing on a blank surface, always using the same target HWND.
    auto pixels=static_cast<const DWORD*>(bits);
    bool blank=false;
    auto print=[&](UINT flags,int attempt){
        std::memset(bits,0,bytes);
        // PrintWindow need not supply an error. Never attribute a stale
        // GetLastError value or an error from GdiFlush to the target.
        SetLastError(ERROR_SUCCESS);
        const bool ok=PrintWindow(win,dc,flags)!=FALSE;
        const DWORD error=ok?0:GetLastError();
        GdiFlush();
        blank=ok;
        for(int y=h/5; y<4*h/5 && blank; y+=8)
            for(int x=w/10;x<9*w/10 && blank;x+=8){
                auto rgb=pixels[y*w+x]&0x00ffffff;
                blank=rgb==0||rgb==0x00ffffff;
            }
        if(detail)detail[2+attempt]=ok?(blank?-3LL:-2LL):int64_t(error);
        return ok;
    };
    bool ok=print(PW_CLIENTONLY|2,0);
    if((!ok||blank) && current())ok=print(PW_CLIENTONLY,1);
    RECT after{};
    const bool printed=ok;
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
    if(!ok)return failed(printed?7:6);
    // Manual picks and generic mini-game hosts can display unrelated content.
    // Keep it out of the planner, templates, and screenshot export.
    if(type!=Client::named && !tiles::hasMiniGameLayout(out+8,w,h)){
        std::memset(out,0,bytes+8);
        if(detail && blank)return failed(8);
        return -5;
    }
    if(origin){
        origin[0]=reinterpret_cast<intptr_t>(win);
        origin[1]=foreground && GetForegroundWindow()==win ? int64_t(started) : 0;
        origin[2]=pid;
    }
    return 0;
}

// Three origin words plus stage, system error and two PrintWindow results.
API int32_t tile_capture_checked(uint8_t* out,int32_t capacity,int32_t automatic,
                                int64_t* info,int64_t handle,uint32_t selectedPid){
    if(!info)return -4;
    info[3]=info[4]=0;
    info[5]=info[6]=-1;
    return captureSource(out,capacity,automatic,info,handle,selectedPid,info+3);
}

API int32_t tile_capture_source(uint8_t* out,int32_t capacity,int32_t automatic,
                               int64_t* origin,int64_t handle,uint32_t selectedPid){
    return captureSource(out,capacity,automatic,origin,handle,selectedPid,nullptr);
}

// Older callers reserve only two words for the origin.
API int32_t tile_capture_window(uint8_t* out,int32_t capacity,int32_t automatic,
                               int64_t* origin,int64_t handle,uint32_t selectedPid) {
    int64_t source[3]{};
    const auto result=tile_capture_source(out,capacity,automatic,source,handle,selectedPid);
    if(origin){origin[0]=source[0];origin[1]=source[1];}
    return result;
}

API int32_t tile_capture_bound(uint8_t* out,int32_t capacity,int32_t automatic,int64_t* origin) {
    return tile_capture_window(out,capacity,automatic,origin,0,0);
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

