// The window belongs to the assistant. Only the Flutter UI isolate calls the
// exported commands. Its own message pump can retire a hint even if capture,
// planning, or the UI is blocked. No ownership or hooks on the game window.
namespace {
constexpr wchar_t hintClass[]=L"TileSnapshot.PositionHints";
constexpr UINT hintFrame=WM_APP+1, hintStop=WM_APP+2, hintMotion=WM_APP+3;
constexpr ULONGLONG maxAge=1100;
struct HintFrame {
    HWND client;
    ULONGLONG sampled;
    int w,h;
    const uint8_t* rgba;
};
// A small filmstrip of the marked tile only. No window capture, scoring or
// calls into Dart take place on the animation timer.
struct Motion {
    HWND client;
    ULONGLONG sampled;
    int x,y,w,h,frames;
    const uint8_t* rgba;
};
struct HintWindow {
    HWND window=nullptr;
    HANDLE ready=nullptr,thread=nullptr;
    HintFrame current{};
    POINT offset{};
    bool shown=false;
    HDC dc=nullptr;
    HBITMAP bitmap=nullptr;
    HGDIOBJ old=nullptr;
    uint8_t* pixels=nullptr;
    int width=0,height=0;
    Motion animation{};
    std::vector<uint8_t> strip;
    ULONGLONG started=0;
    int displayed=0;

    void hide(){
        if(shown)SetWindowPos(window,nullptr,0,0,0,0,SWP_NOZORDER|SWP_NOMOVE|
                               SWP_NOSIZE|SWP_NOACTIVATE|SWP_HIDEWINDOW);
        shown=false;
        KillTimer(window,1);
    }
    bool locate(const HintFrame& frame,POINT& dst){
        RECT rect{};
        dst={};
        HWND game=frame.client;
        return game && frame.sampled && GetTickCount64()-frame.sampled<=maxAge &&
            GetForegroundWindow()==game && clientType(game)!=Client::none &&
            GetClientRect(game,&rect) && rect.right==frame.w && rect.bottom==frame.h &&
            ClientToScreen(game,&dst);
    }
    void releaseSurface(){
        animation={};
        if(old)SelectObject(dc,old);
        if(bitmap)DeleteObject(bitmap);
        if(dc)DeleteDC(dc);
        dc=nullptr;bitmap=nullptr;old=nullptr;pixels=nullptr;
        width=height=0;
    }
    bool prepare(int w,int h){
        if(pixels && w==width && h==height)return true;
        releaseSurface();
        dc=CreateCompatibleDC(nullptr);
        if(!dc)return false;
        BITMAPINFO info{};
        auto& b=info.bmiHeader;
        b.biSize=sizeof(b); b.biWidth=w; b.biHeight=-h;
        b.biPlanes=1; b.biBitCount=32; b.biCompression=BI_RGB;
        void* bits=nullptr;
        bitmap=CreateDIBSection(dc,&info,DIB_RGB_COLORS,&bits,nullptr,0);
        old=bitmap?SelectObject(dc,bitmap):nullptr;
        if(!old || !bits){releaseSurface();return false;}
        pixels=static_cast<uint8_t*>(bits);
        width=w;height=h;
        return true;
    }
    static void convert(uint8_t* out,const uint8_t* rgba,size_t length){
        // Flutter and Windows use premultiplied alpha with opposite R/B order.
        for(size_t i=0;i<length;i+=4){
            out[i]=rgba[i+2];out[i+1]=rgba[i+1];
            out[i+2]=rgba[i];out[i+3]=rgba[i+3];
        }
    }
    bool upload(POINT dst,const RECT* dirty=nullptr){
        SIZE size{width,height};
        POINT src{};
        BLENDFUNCTION blend{AC_SRC_OVER,0,255,AC_SRC_ALPHA};
        UPDATELAYEREDWINDOWINFO u{};
        u.cbSize=sizeof(u);u.pptDst=&dst;u.psize=&size;u.hdcSrc=dc;
        u.pptSrc=&src;u.pblend=&blend;u.dwFlags=ULW_ALPHA;u.prcDirty=dirty;
        return UpdateLayeredWindowIndirect(window,&u)!=0;
    }
    bool draw(const HintFrame& f,POINT dst){
        animation={};
        if(!prepare(f.w,f.h))return false;
        convert(pixels,f.rgba,size_t(width)*height*4);
        return upload(dst);
    }
    bool install(const Motion& a){
        POINT dst{};
        if(!shown || !pixels || a.client!=current.client || a.sampled!=current.sampled ||
           !locate(current,dst) || a.x<0 || a.y<0 || a.w>width-a.x || a.h>height-a.y)return false;
        const size_t length=size_t(a.w)*a.h*a.frames*4;
        try{strip.resize(length);}catch(...){return false;}
        convert(strip.data(),a.rgba,length);
        animation=a;animation.rgba=nullptr;
        started=GetTickCount64();displayed=0;
        return true;
    }
    void animate(){
        const auto& a=animation;
        if(!a.frames || !pixels)return;
        const auto elapsed=(GetTickCount64()-started)%1920;
        const int frame=int(elapsed*a.frames/1920);
        if(displayed==frame)return;
        // Restore all pixels of the patch, including transparent ones. This
        // clears old arrow tips without touching adjacent scores or the game.
        const int stride=8*a.w;
        const auto first=strip.data()+4*((frame/8)*a.h*stride+(frame%8)*a.w);
        for(int row=0;row<a.h;row++)
            std::memcpy(pixels+4*((a.y+row)*width+a.x),first+4*row*stride,4*a.w);
        RECT patch{a.x,a.y,a.x+a.w,a.y+a.h};
        if(upload(offset,&patch))displayed=frame;
        else animation={}; // A failed partial update leaves a usable static hint.
    }
    bool above(HWND game) const {
        if(!IsWindowVisible(window))return false;
        // A successful SetWindowPos and WS_VISIBLE alone don't guarantee
        // that a background process's popup is actually above the game.
        auto top=[](HWND h){return (GetWindowLongPtrW(h,GWL_EXSTYLE)&WS_EX_TOPMOST)!=0;};
        const bool pinned=top(window);
        if(pinned!=top(game))return pinned;
        // Same band (e.g. the game is pinned too). Bound the walk in case
        // other processes change their window order while we check.
        HWND h=game;
        for(int i=0;i<256 && (h=GetWindow(h,GW_HWNDPREV))!=nullptr;i++)
            if(h==window)return true;
        return false;
    }
    // 1 displayed, 0 stale or hidden, -1 rendering failure, -2 occluded.
    int present(const HintFrame* f){
        POINT dst{};
        if(!f || !locate(*f,dst) ||
           (!f->rgba && (f->client!=current.client || f->w!=current.w || f->h!=current.h))){
            hide(); current={}; animation={}; return 0;
        }
        if(f->rgba && !draw(*f,dst)){hide();current={};return -1;}
        current=*f;
        current.rgba=nullptr;
        if(!locate(current,dst)){hide();current={};return 0;}
        // A cached bitmap still needs its stacking order checked on renewal.
        if(!shown || dst.x!=offset.x || dst.y!=offset.y || !above(current.client)){
            if(!SetWindowPos(window,HWND_TOPMOST,dst.x,dst.y,0,0,
                             SWP_NOSIZE|SWP_NOACTIVATE|SWP_NOOWNERZORDER|SWP_SHOWWINDOW)){
                hide();current={};return -1;
            }
            offset=dst;
            shown=true;
            if(!locate(current,dst)){hide();current={};return 0;}
            if(!above(current.client)){hide();return -2;}
        }
        if(!SetTimer(window,1,40,nullptr)){hide();current={};return -1;}
        return 1;
    }
    static LRESULT CALLBACK proc(HWND win,UINT msg,WPARAM w,LPARAM l){
        auto self=reinterpret_cast<HintWindow*>(GetWindowLongPtrW(win,GWLP_USERDATA));
        if(msg==WM_NCCREATE){
            auto args=reinterpret_cast<CREATESTRUCTW*>(l);
            SetWindowLongPtrW(win,GWLP_USERDATA,reinterpret_cast<LONG_PTR>(args->lpCreateParams));
        }
        if(self)switch(msg){
            case WM_NCHITTEST:return HTTRANSPARENT;
            case WM_MOUSEACTIVATE:return MA_NOACTIVATE;
            case WM_CLOSE:return 0;
            case hintFrame:return self->present(reinterpret_cast<const HintFrame*>(l));
            case hintMotion:return l && self->install(*reinterpret_cast<const Motion*>(l));
            case WM_TIMER:{
                POINT dst{};
                if(!self->locate(self->current,dst)){
                    self->hide();
                }else if(self->shown && (dst.x!=self->offset.x || dst.y!=self->offset.y)){
                    if(SetWindowPos(win,nullptr,dst.x,dst.y,0,0,SWP_NOSIZE|SWP_NOACTIVATE|SWP_NOZORDER))
                        self->offset=dst;
                    else self->hide();
                }
                if(self->shown)self->animate();
                return 0;
            }
            case hintStop:DestroyWindow(win);return 0;
            case WM_DESTROY:self->releaseSurface();PostQuitMessage(0);return 0;
        }
        return DefWindowProcW(win,msg,w,l);
    }
    static DWORD WINAPI pump(void* data){
        ClientPixels dpi;
        auto self=static_cast<HintWindow*>(data);
        WNDCLASSW wc{};
        wc.hInstance=GetModuleHandleW(nullptr);
        wc.lpfnWndProc=proc;
        wc.lpszClassName=hintClass;
        ATOM atom=RegisterClassW(&wc);
        if(atom)self->window=CreateWindowExW(
            WS_EX_TOPMOST|WS_EX_LAYERED|WS_EX_TRANSPARENT|WS_EX_NOACTIVATE|WS_EX_TOOLWINDOW,
            hintClass,L"",WS_POPUP,0,0,1,1,nullptr,nullptr,wc.hInstance,self);
        SetEvent(self->ready);
        if(self->window){
            MSG msg{};
            while(GetMessageW(&msg,nullptr,0,0)>0)DispatchMessageW(&msg);
        }
        if(atom)UnregisterClassW(hintClass,wc.hInstance);
        return 0;
    }
    bool start(){
        if(window)return true;
        ready=CreateEventW(nullptr,TRUE,FALSE,nullptr);
        if(!ready)return false;
        thread=CreateThread(nullptr,0,pump,this,0,nullptr);
        if(thread)WaitForSingleObject(ready,INFINITE);
        CloseHandle(ready); ready=nullptr;
        if(!window)stop();
        return window!=nullptr;
    }
    void stop(){
        if(window)SendMessageW(window,hintStop,0,0);
        if(thread){WaitForSingleObject(thread,INFINITE);CloseHandle(thread);}
        *this={};
    }
} hints;
}

API int32_t tile_hints(int64_t client,int64_t sampled,int32_t w,int32_t h,const uint8_t* rgba){
    if(!client){
        if(hints.window)SendMessageW(hints.window,hintFrame,0,0);
        return 0;
    }
    if(w<=0 || h<=0 || w>8192 || h>8192 || int64_t(w)*h>12*1024*1024)return -1;
    if(!hints.start())return -1;
    HintFrame frame{reinterpret_cast<HWND>(static_cast<intptr_t>(client)),
                    static_cast<ULONGLONG>(sampled),w,h,rgba};
    return static_cast<int>(SendMessageW(hints.window,hintFrame,0,reinterpret_cast<LPARAM>(&frame)));
}
API int32_t tile_hint_motion(int64_t client,int64_t sampled,int32_t x,int32_t y,
        int32_t w,int32_t h,int32_t frames,const uint8_t* rgba,int32_t length){
    if(!hints.window || !rgba || w<=0 || h<=0 || w>8192 || h>8192 ||
       frames<8 || frames>48 || frames%8 || int64_t(w)*h*frames*4!=length ||
       length>32*1024*1024)return 0;
    Motion motion{reinterpret_cast<HWND>(static_cast<intptr_t>(client)),
                  static_cast<ULONGLONG>(sampled),x,y,w,h,frames,rgba};
    return int(SendMessageW(hints.window,hintMotion,0,reinterpret_cast<LPARAM>(&motion)));
}
API void tile_hints_close(){hints.stop();}

// Resize only our own foreground runner, in response to an explicit user action.
API int32_t tile_compact(int32_t on){
    static HWND panel=nullptr;
    static WINDOWPLACEMENT prior{};
    if(!on){
        if(!panel)return 1;
        if(!SetWindowPlacement(panel,&prior))return 0;
        panel=nullptr;
        return 1;
    }
    HWND win=GetForegroundWindow();
    DWORD pid=0;
    GetWindowThreadProcessId(win,&pid);
    wchar_t name[80]{};
    if(!win || pid!=GetCurrentProcessId() || !GetClassNameW(win,name,80) ||
       (lstrcmpW(name,L"TileSnapshotPreview") && lstrcmpW(name,L"FLUTTER_RUNNER_WIN32_WINDOW")))return 0;
    if(panel)return win==panel;
    prior.length=sizeof(prior);
    MONITORINFO mi{};
    mi.cbSize=sizeof(mi);
    if(!GetWindowPlacement(win,&prior) ||
       !GetMonitorInfoW(MonitorFromWindow(win,MONITOR_DEFAULTTONEAREST),&mi))return 0;
    RECT r{};
    if(!GetWindowRect(win,&r))return 0;
    using DpiFn=UINT(WINAPI*)(HWND);
    auto dpiFn=reinterpret_cast<DpiFn>(GetProcAddress(GetModuleHandleW(L"user32.dll"),"GetDpiForWindow"));
    int dpi=dpiFn?int(dpiFn(win)):96;
    auto area=mi.rcWork;
    // Mode 2 expands the statistics window. Mode 1 is the older compact action.
    int w=MulDiv(on==2?1020:388,dpi,96),h=MulDiv(on==2?830:626,dpi,96);
    if(w>area.right-area.left)w=area.right-area.left;
    if(h>area.bottom-area.top)h=area.bottom-area.top;
    int x=r.right-w,y=r.top;
    if(x>area.right-w)x=area.right-w;
    if(x<area.left)x=area.left;
    if(y>area.bottom-h)y=area.bottom-h;
    if(y<area.top)y=area.top;
    if(IsZoomed(win))ShowWindow(win,SW_RESTORE);
    if(!SetWindowPos(win,nullptr,x,y,w,h,SWP_NOACTIVATE|SWP_NOZORDER)){
        SetWindowPlacement(win,&prior);return 0;
    }
    panel=win;
    return 1;
}
