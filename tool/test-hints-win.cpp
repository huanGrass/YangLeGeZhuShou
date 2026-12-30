// Run the packaged DLL against synthetic windows on a separate, non-interactive
// desktop. The test never activates, reads or sends input to a real game.
// Link with native/vision.cpp to use the real mini-game layout check.
#define WIN32_LEAN_AND_MEAN
#define NOMINMAX
#include <windows.h>
#include <commdlg.h>
#include <dwmapi.h>
#include <cstring>
#include <cstdio>
#include <cstdint>
#include <string>
#include <vector>
#include "../native/tiles.h"

// An inactive desktop has no foreground window. Run the same renderer in this
// test binary with the active window of the isolated thread as its focus input.
// Nothing is replaced inside the actual DLL or in the operating system.
namespace desktopTest {
static DWORD owner=0;
// The synthetic game and runner live in one process. During manual selection
// model a separate assistant process so the game is eligible for the list.
static DWORD assistant=::GetCurrentProcessId();
static DWORD GetCurrentProcessId(){return assistant;}
// Inject failures in the test copy only. Leave last error unset on retry.
enum class PrintMode { normal, denied, retry, blank };
static PrintMode printMode=PrintMode::normal;
static HANDLE denyAccess(DWORD,BOOL,DWORD){
    SetLastError(ERROR_ACCESS_DENIED);
    return nullptr;
}
static BOOL testPrintWindow(HWND target,HDC dest,UINT flags){
    if(printMode==PrintMode::denied || (printMode==PrintMode::retry && (flags&2))){
        if(flags&2)SetLastError(ERROR_ACCESS_DENIED);
        return FALSE;
    }
    if(printMode==PrintMode::blank)return TRUE;
    return ::PrintWindow(target,dest,flags);
}
static HWND GetForegroundWindow() {
    GUITHREADINFO info{};
    info.cbSize=sizeof(info);
    return GetGUIThreadInfo(owner,&info)?info.hwndActive:nullptr;
}
#define OpenProcess denyAccess
#define PrintWindow testPrintWindow
#include "../native/capture_win.cpp"
#undef PrintWindow
#undef OpenProcess
}

#define CHECK(x) do { if(!(x)){std::fprintf(stderr,"FAILED line %d: %s (%lu)\n",__LINE__,#x,GetLastError());return 1;} } while(0)
static void pump(int ms){
    const auto end=GetTickCount64()+ms;
    do{
        MSG msg;
        while(PeekMessageW(&msg,nullptr,0,0,PM_REMOVE))DispatchMessageW(&msg);
        Sleep(4);
    }while(GetTickCount64()<end);
}

// Simple geometry only. The title of a mini-game stays the same when the
// content changes from the board to a menu or another game.
static bool boardVisible=false;
static LRESULT CALLBACK miniProc(HWND h,UINT msg,WPARAM wp,LPARAM lp){
    if(msg!=WM_PAINT && msg!=WM_PRINT && msg!=WM_PRINTCLIENT)return DefWindowProcW(h,msg,wp,lp);
    PAINTSTRUCT paint{};
    const auto dc=msg==WM_PAINT?BeginPaint(h,&paint):reinterpret_cast<HDC>(wp);
    auto fill=[&](int x,int y,int w,int height,COLORREF rgb){
        RECT area{x,y,x+w,y+height};
        SetDCBrushColor(dc,rgb);
        FillRect(dc,&area,static_cast<HBRUSH>(GetStockObject(DC_BRUSH)));
    };
    fill(0,0,320,550,RGB(65,164,142));
    if(boardVisible){
        fill(16,420,288,5,RGB(194,129,45));
        fill(16,425,288,42,RGB(150,91,27));
        for(int x:{67,160,253})fill(x-25,497,50,46,RGB(35,160,255));
    }
    if(msg==WM_PAINT)EndPaint(h,&paint);
    return 0;
}

static int test(const wchar_t* path){
    desktopTest::ClientPixels physical;
    auto library=LoadLibraryW(path);
    CHECK(library);
    auto capture=reinterpret_cast<int(*)(uint8_t*,int,int,int64_t*)>(GetProcAddress(library,"tile_capture_bound"));
    const auto dllCapture=capture;
    auto show=reinterpret_cast<int(*)(int64_t,int64_t,int,int,const uint8_t*)>(GetProcAddress(library,"tile_hints"));
    auto animate=reinterpret_cast<decltype(&desktopTest::tile_hint_motion)>(GetProcAddress(library,"tile_hint_motion"));
    auto stop=reinterpret_cast<void(*)()>(GetProcAddress(library,"tile_hints_close"));
    auto compact=reinterpret_cast<int(*)(int)>(GetProcAddress(library,"tile_compact"));
    auto windows=reinterpret_cast<decltype(&desktopTest::tile_list_windows)>(GetProcAddress(library,"tile_list_windows"));
    auto selected=reinterpret_cast<decltype(&desktopTest::tile_capture_window)>(GetProcAddress(library,"tile_capture_window"));
    auto source=reinterpret_cast<decltype(&desktopTest::tile_capture_source)>(GetProcAddress(library,"tile_capture_source"));
    auto checked=reinterpret_cast<decltype(&desktopTest::tile_capture_checked)>(GetProcAddress(library,"tile_capture_checked"));
    auto accessProc=reinterpret_cast<decltype(&desktopTest::tile_window_access)>(GetProcAddress(library,"tile_window_access"));
    auto owner=reinterpret_cast<decltype(&desktopTest::tile_window_owner)>(GetProcAddress(library,"tile_window_owner"));
    CHECK(capture && show && stop && compact && animate && windows && selected && source && owner && checked && accessProc &&
          GetProcAddress(library,"tile_hints_window"));
    WNDCLASSW wc{};
    wc.hInstance=GetModuleHandleW(nullptr);
    wc.lpszClassName=L"TileSnapshotPreview";
    wc.lpfnWndProc=DefWindowProcW;
    wc.hbrBackground=CreateSolidBrush(RGB(24,53,77));
    CHECK(RegisterClassW(&wc));
    const wchar_t title[]=L"\u7f8a\u4e86\u4e2a\u7f8a\uff1a\u661f\u7403";
    const wchar_t hints[]=L"TileSnapshot.PositionHints";
    CHECK(!FindWindowW(nullptr,title));
    const int w=320,h=550;
    HWND other=CreateWindowW(wc.lpszClassName,L"Test panel",WS_OVERLAPPEDWINDOW|WS_VISIBLE,
                          10,8,994,710,nullptr,nullptr,wc.hInstance,nullptr);
    HWND game=CreateWindowW(wc.lpszClassName,title,WS_POPUP|WS_VISIBLE,
                          20,30,w,h,nullptr,nullptr,wc.hInstance,nullptr);
    CHECK(game && other);
    SetForegroundWindow(game);pump(80);
    std::vector<uint8_t> before(4*w*h+8),after(before.size());
    int64_t ref[2]{};
    int64_t origin[3]{};
    desktopTest::owner=GetCurrentThreadId();
    CHECK(!source(before.data(),int(before.size()),0,origin,0,0));
    CHECK(origin[0]==reinterpret_cast<intptr_t>(game) && !origin[1]);
    CHECK(origin[2]==GetCurrentProcessId() && owner(origin[0])==origin[2]);
    int32_t access[6]{};
    CHECK(accessProc(origin[0],uint32_t(origin[2]),access)==1);
    CHECK(access[0]>0 && access[0]==access[3] && access[1]==access[4] &&
          (access[1]==0 || access[1]==1) && !access[2] && !access[5]);
    CHECK(!accessProc(origin[0],uint32_t(origin[2]+1),access));
    CHECK(desktopTest::tile_window_access(origin[0],uint32_t(origin[2]),access)==1);
    CHECK(access[0]>0 && !access[2] && access[3]==-1 && access[4]==-1 && access[5]==ERROR_ACCESS_DENIED);
    int64_t info[7]{};
    CHECK(!checked(before.data(),int(before.size()),0,info,0,0));
    CHECK(info[0]==origin[0] && info[2]==origin[2] && !info[3] && info[5]==-2 && info[6]==-1);
    using desktopTest::PrintMode;
    desktopTest::printMode=PrintMode::denied;
    CHECK(desktopTest::tile_capture_checked(after.data(),int(after.size()),0,info,0,0)==-3);
    CHECK(info[0]==origin[0] && info[2]==origin[2] && info[3]==6 && info[5]==5 && info[6]==0);
    CHECK(desktopTest::tile_capture_source(after.data(),int(after.size()),0,origin,0,0)==-3);
    CHECK(!origin[0] && !origin[1] && !origin[2]);
    desktopTest::printMode=PrintMode::retry;
    CHECK(!desktopTest::tile_capture_checked(after.data(),int(after.size()),0,info,0,0));
    CHECK(!info[3] && info[5]==5 && info[6]==-2 && after==before);
    desktopTest::printMode=PrintMode::normal;
    std::puts("PASS real token query, owner validation, PrintWindow denial, no stale error and successful retry");
    if(!GetForegroundWindow()){
        CHECK(capture(before.data(),int(before.size()),1,ref)==-2);
        CHECK(!capture(before.data(),int(before.size()),0,ref));
        CHECK(ref[0]==reinterpret_cast<intptr_t>(game) && !ref[1]);
        CHECK(!show(ref[0],GetTickCount64(),w,h,before.data()+8));
        CHECK(!IsWindowVisible(FindWindowW(hints,nullptr)));
        stop();
        std::puts("PASS actual DLL rejects inactive desktop. Testing with isolated thread focus.");
        capture=desktopTest::tile_capture_bound;
        show=desktopTest::tile_hints;
        animate=desktopTest::tile_hint_motion;
        stop=desktopTest::tile_hints_close;
        compact=desktopTest::tile_compact;
    }
    CHECK(desktopTest::GetForegroundWindow()==game);
    CHECK(!capture(before.data(),int(before.size()),1,ref));
    CHECK(ref[0]==reinterpret_cast<intptr_t>(game) && ref[1]);
    std::vector<uint8_t> marks(w*h*4);
    for(int y=80;y<155;y++)for(int x=80;x<155;x++){
        int i=(y*w+x)*4;
        marks[i]=255;marks[i+1]=210;marks[i+3]=255;
    }
    auto renew=[&](bool draw){
        return show(ref[0],GetTickCount64(),w,h,draw?marks.data():nullptr);
    };
    CHECK(show(ref[0],ref[1],w,h,marks.data())==1);
    pump(80);
    HWND layer=FindWindowW(hints,nullptr);
    CHECK(layer && IsWindowVisible(layer) && desktopTest::GetForegroundWindow()==game);
    std::vector<uint8_t> strip(8*32*32*4,255);
    auto install=[&](int64_t stamp,int left,int bytes){
        return animate(ref[0],stamp,left,80,32,32,8,strip.data(),bytes);
    };
    CHECK(!install(ref[1]-1,80,int(strip.size())));
    CHECK(!install(ref[1],w-16,int(strip.size())));
    CHECK(!install(ref[1],80,int(strip.size())-4));
    CHECK(install(ref[1],80,int(strip.size())));
    pump(310);
    CHECK(IsWindowVisible(layer) && desktopTest::GetForegroundWindow()==game);
    CHECK(renew(false)==1 && !install(ref[1],80,int(strip.size())));
    std::puts("PASS current animation, stale timestamps and patch bounds");
    // The second target replaces the first without hiding the surface. Keep
    // renewing its bitmap through the 800 ms wait and replace it on rescore.
    const auto second=GetTickCount64();
    CHECK(show(ref[0],second,w,h,marks.data())==1);
    CHECK(install(second,165,int(strip.size())));
    for(int tick=0;tick<9;tick++){
        pump(160);
        CHECK(IsWindowVisible(layer));
        CHECK(renew(tick==4)==1 && IsWindowVisible(layer));
    }
    std::puts("PASS second target and pause rescore without a hidden frame");
    const LONG styles=WS_EX_TRANSPARENT|WS_EX_LAYERED|WS_EX_NOACTIVATE|WS_EX_TOOLWINDOW|WS_EX_TOPMOST;
    CHECK((GetWindowLongW(layer,GWL_EXSTYLE)&styles)==styles);
    POINT spot{120,130};
    CHECK(SendMessageW(layer,WM_NCHITTEST,0,MAKELPARAM(spot.x,spot.y))==HTTRANSPARENT);
    CHECK(WindowFromPoint(spot)==game);
    CHECK(!capture(after.data(),int(after.size()),1,ref) && before==after);
    CHECK(renew(false)==1);
    // Reproduce a visible popup *behind* the game on an unchanged board.
    const UINT keep=SWP_NOMOVE|SWP_NOSIZE|SWP_NOACTIVATE;
    CHECK(SetWindowPos(layer,HWND_BOTTOM,0,0,0,0,keep));
    CHECK(IsWindowVisible(layer) && !(GetWindowLongW(layer,GWL_EXSTYLE)&WS_EX_TOPMOST));
    CHECK(renew(false)==1);
    CHECK((GetWindowLongW(layer,GWL_EXSTYLE)&styles)==styles);
    CHECK(ShowWindow(layer,SW_HIDE));
    CHECK(renew(false)==1 && IsWindowVisible(layer));
    CHECK(desktopTest::GetForegroundWindow()==game && WindowFromPoint(spot)==game);
    std::puts("PASS cached frame restores a demoted or hidden hint without stealing focus");
    SetWindowPos(game,nullptr,55,65,0,0,SWP_NOSIZE|SWP_NOZORDER|SWP_NOACTIVATE);
    pump(150);
    RECT rect{};
    CHECK(GetWindowRect(layer,&rect) && rect.left==55 && rect.top==65 &&
          rect.right==55+w && rect.bottom==65+h);
    std::puts("PASS alignment, following, click-through, no activation or capture feedback");
    SetForegroundWindow(other);pump(150);
    CHECK(desktopTest::GetForegroundWindow()==other && !IsWindowVisible(layer));
    CHECK(renew(true)==0);
    CHECK(!capture(after.data(),int(after.size()),1,ref) && !ref[1]);
    RECT original{},small{},restored{};
    GetWindowRect(other,&original);
    CHECK(compact(1));
    GetWindowRect(other,&small);
    CHECK(small.right-small.left<original.right-original.left);
    CHECK(compact(0));
    GetWindowRect(other,&restored);
    CHECK(EqualRect(&original,&restored));
    CHECK(SetWindowPos(other,nullptr,30,25,400,636,SWP_NOZORDER|SWP_NOACTIVATE));
    GetWindowRect(other,&small);
    CHECK(compact(2));
    RECT expanded{};
    GetWindowRect(other,&expanded);
    CHECK(expanded.right-expanded.left>small.right-small.left);
    CHECK(compact(0));
    GetWindowRect(other,&restored);
    CHECK(EqualRect(&small,&restored));
    std::puts("PASS expand preview and return to original dashboard bounds");
    SetForegroundWindow(game);pump(50);
    CHECK(renew(true)==1);
    CHECK((GetWindowLongW(layer,GWL_EXSTYLE)&styles)==styles);
    SetWindowPos(game,nullptr,0,0,w+10,h,SWP_NOMOVE|SWP_NOZORDER|SWP_NOACTIVATE);
    pump(150);
    CHECK(!IsWindowVisible(layer) && !renew(true));
    SetWindowPos(game,nullptr,0,0,w,h,SWP_NOMOVE|SWP_NOZORDER|SWP_NOACTIVATE);
    CHECK(renew(true)==1);
    ShowWindow(game,SW_MINIMIZE);pump(150);
    CHECK(!IsWindowVisible(layer));
    ShowWindow(game,SW_RESTORE);SetForegroundWindow(game);pump(50);
    CHECK(renew(true)==1);
    CHECK(!show(ref[0],GetTickCount64()-3000,w,h,marks.data()));
    CHECK(!IsWindowVisible(layer));
    CHECK(renew(true)==1);
    pump(1350);
    CHECK(!IsWindowVisible(layer));
    std::puts("PASS foreground, resize, minimize, compact and restore, stale frame and timeout");
    // A matching title alone is not enough, even for a Chromium window.
    ShowWindow(game,SW_HIDE);
    wc.lpszClassName=L"Chrome_WidgetWin_1";
    wc.lpfnWndProc=miniProc;
    CHECK(RegisterClassW(&wc));
    HWND mini=CreateWindowW(wc.lpszClassName,L"\u5c0f\u6e38\u620f",WS_POPUP|WS_VISIBLE,
                          40,45,w,h,nullptr,nullptr,wc.hInstance,nullptr);
    CHECK(mini && dllCapture(after.data(),int(after.size()),0,ref)==-1);
    HWND host=CreateWindowW(wc.lpszClassName,L"\u6296\u97f3",WS_POPUP,
                          0,0,w,h,nullptr,nullptr,wc.hInstance,nullptr);
    CHECK(host && dllCapture(after.data(),int(after.size()),0,ref)==-5);
    CHECK(!ref[0] && !ref[1] && !after[8]);
    boardVisible=true;
    CHECK(RedrawWindow(mini,nullptr,nullptr,RDW_INVALIDATE|RDW_UPDATENOW));
    pump(80);
    // Reproduce an unaware worker on a scaled display. Even then the
    // returned buffer must match the physical overlay, without affecting
    // any subsequent work on this thread.
    auto prior=physical.set?physical.set(DPI_AWARENESS_CONTEXT_UNAWARE):nullptr;
    CHECK(!dllCapture(after.data(),int(after.size()),0,ref));
    if(prior){
        auto restored=physical.set(prior);
        CHECK(restored && restored!=prior);
    }
    CHECK(ref[0]==reinterpret_cast<intptr_t>(mini) && !ref[1]);
    int dims[2]{};
    std::memcpy(dims,after.data(),sizeof(dims));
    CHECK(dims[0]==w && dims[1]==h);
    CHECK(after[8]==65 && after[9]==164 && after[10]==142);
    ShowWindow(game,SW_SHOW);
    SetForegroundWindow(mini);pump(60);
    CHECK(!capture(after.data(),int(after.size()),1,ref));
    CHECK(ref[0]==reinterpret_cast<intptr_t>(mini) && ref[1]);
    CHECK(renew(true)==1);
    CHECK(GetWindowRect(layer,&rect) && rect.left==40 && rect.top==45);
    CHECK(WindowFromPoint(spot)==mini);
    SetForegroundWindow(game);pump(120);
    CHECK(!IsWindowVisible(layer) && !renew(true));
    CHECK(!capture(after.data(),int(after.size()),1,ref) && after==before);
    CHECK(ref[0]==reinterpret_cast<intptr_t>(game) && renew(true)==1);
    SetForegroundWindow(other);pump(120);
    CHECK(!IsWindowVisible(layer) && capture(after.data(),int(after.size()),1,ref)==-2);
    SetForegroundWindow(mini);pump(60);
    CHECK(!capture(after.data(),int(after.size()),1,ref) && renew(true)==1);
    CHECK(SetWindowTextW(mini,L"Other window"));pump(120);
    CHECK(!IsWindowVisible(layer) && !renew(true));
    const int64_t picked=reinterpret_cast<intptr_t>(mini);
    const DWORD pid=GetCurrentProcessId();
    desktopTest::WindowEntry entries[16]{};
    const int count=windows(entries,16);
    CHECK(count>=0);
    for(int i=0;i<count && i<16;++i)CHECK(entries[i].pid!=pid);
    CHECK(selected(after.data(),int(after.size()),0,ref,picked,pid)==-6);
    desktopTest::assistant=pid+1;
    auto listed=[&](int64_t handle){
        const int count=desktopTest::tile_list_windows(entries,16);
        for(int i=0;i<count && i<16;++i)if(entries[i].handle==handle)return i;
        return -1;
    };
    const int index=listed(picked);
    CHECK(index>=0 && entries[index].pid==pid && entries[index].width==w && entries[index].height==h);
    CHECK(!lstrcmpW(entries[index].title,L"Other window"));
    CHECK(listed(reinterpret_cast<intptr_t>(host))==-1);
    CHECK(listed(reinterpret_cast<intptr_t>(layer))==-1);
    auto grabPicked=[&](){
        return desktopTest::tile_capture_window(after.data(),int(after.size()),1,ref,picked,pid);
    };
    CHECK(!grabPicked() && ref[0]==picked && ref[1] && after[8]==65);
    CHECK(!desktopTest::tile_capture_source(after.data(),int(after.size()),1,origin,picked,pid));
    CHECK(origin[0]==picked && origin[1] && origin[2]==pid && owner(picked)==pid);
    desktopTest::printMode=PrintMode::denied;
    CHECK(desktopTest::tile_capture_checked(after.data(),int(after.size()),1,info,picked,pid)==-3);
    CHECK(info[0]==picked && info[2]==pid && info[3]==6 && info[5]==5 && info[6]==0);
    desktopTest::printMode=PrintMode::blank;
    CHECK(desktopTest::tile_capture_checked(after.data(),int(after.size()),1,info,picked,pid)==-3);
    CHECK(info[0]==picked && info[2]==pid && info[3]==8 && info[5]==-3 && info[6]==-3 && !after[8]);
    desktopTest::printMode=PrintMode::normal;
    std::puts("PASS selected window failure and blank frame diagnostics without exposing pixels");
    CHECK(desktopTest::tile_hints_window(picked,ref[1],w,h,marks.data(),pid)==1);
    CHECK(desktopTest::tile_hints_window(picked,ref[1],w,h,marks.data(),pid+1)==0);
    CHECK(desktopTest::tile_capture_window(after.data(),int(after.size()),1,ref,picked,pid+1)==-6);
    CHECK(!ref[0] && !ref[1]);
    boardVisible=false;
    CHECK(grabPicked()==-5 && !ref[0] && !ref[1] && !after[8]);
    boardVisible=true;
    CHECK(SetWindowTextW(mini,title));
    CHECK(!grabPicked() && ref[0]==picked);
    CHECK(desktopTest::tile_hints_window(picked,ref[1],w,h,marks.data(),pid)==1);
    SetForegroundWindow(game);pump(100);
    CHECK(grabPicked()==-2 && !IsWindowVisible(FindWindowW(hints,nullptr)));
    ShowWindow(mini,SW_MINIMIZE);pump(80);
    CHECK(listed(picked)==-1 && grabPicked()==-1);
    ShowWindow(mini,SW_RESTORE);SetForegroundWindow(mini);pump(80);
    CHECK(!grabPicked() && ref[0]==picked);
    DestroyWindow(mini);DestroyWindow(host);
    CHECK(!accessProc(picked,pid,access));
    CHECK(checked(after.data(),int(after.size()),0,info,picked,pid)==-6);
    CHECK(!info[0] && !info[2] && !info[3] && info[5]==-1 && info[6]==-1);
    CHECK(!owner(picked) && source(after.data(),int(after.size()),0,origin,picked,pid)==-6);
    CHECK(!origin[0] && !origin[1] && !origin[2]);
    CHECK(grabPicked()==-6 && !ref[0] && !ref[1]);
    desktopTest::assistant=pid;
    if(stop!=desktopTest::tile_hints_close)desktopTest::tile_hints_close();
    std::puts("PASS window list, pinned custom title, layout check, focus, minimize, restore and lost selection");
    SetForegroundWindow(game);pump(60);
    CHECK(!capture(before.data(),int(before.size()),1,ref));
    std::puts("PASS Douyin host, non-board rejection, overlay alignment, focus switch and title change");
    for(int i=0;i<4;i++){
        CHECK(renew(true)==1);
        CHECK(!show(0,0,0,0,nullptr));
        CHECK(!IsWindowVisible(FindWindowW(hints,nullptr)));
        stop();
        CHECK(!FindWindowW(hints,nullptr));
    }
    CHECK(renew(true)==1);
    DestroyWindow(game);pump(150);
    CHECK(!IsWindowVisible(FindWindowW(hints,nullptr)));
    stop();
    DestroyWindow(other);
    FreeLibrary(library);
    std::puts("PASS close, restart and lost client");
    return 0;
}

int wmain(int argc,wchar_t** argv){
    CHECK(argc>=2);
    if(argc==3){
        wchar_t name[100]{};
        DWORD bytes=0;
        CHECK(GetUserObjectInformationW(GetThreadDesktop(GetCurrentThreadId()),UOI_NAME,name,sizeof(name),&bytes));
        CHECK(std::wstring(name)==argv[2] && std::wstring(name).find(L"TileHintsTest-")==0);
        return test(argv[1]);
    }
    auto name=L"TileHintsTest-"+std::to_wstring(GetCurrentProcessId());
    HDESK desk=CreateDesktopW(name.c_str(),nullptr,nullptr,0,GENERIC_ALL,nullptr);
    CHECK(desk);
    STARTUPINFOW si{};
    si.cb=sizeof(si);
    si.lpDesktop=name.data();
    PROCESS_INFORMATION pi{};
    std::wstring args=L"\""+std::wstring(argv[0])+L"\" \""+argv[1]+L"\" "+name;
    CHECK(CreateProcessW(nullptr,args.data(),nullptr,nullptr,TRUE,0,nullptr,nullptr,&si,&pi));
    CHECK(WaitForSingleObject(pi.hProcess,18000)==WAIT_OBJECT_0);
    DWORD exitCode;
    CHECK(GetExitCodeProcess(pi.hProcess,&exitCode));
    CloseHandle(pi.hThread);CloseHandle(pi.hProcess);CloseDesktop(desk);
    return int(exitCode);
}
