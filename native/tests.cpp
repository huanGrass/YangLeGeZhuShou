#include "tiles.h"
#include "scan_pixels.hpp"
#include "ten_solver.hpp"
#include <algorithm>
#include <iostream>
#include <cmath>
#include <stdexcept>
#include <utility>

using tiles::Board;

void check(bool ok, const char* what) {
    if (!ok) throw std::runtime_error(what);
}

template<class Fill>
void drawBolt(Fill fill,int x,int y,bool block,int upper=0xffef32,int lower=0xffef32){
    for(int i=0;i<50;i++){
        int left=i<=24?19-i*19/24:15-(i-25)*10/24;
        int right=i<=24?25-i*10/24:32-(i-25)*19/24;
        if(block || (i>=22 && i<=27)){left=0;right=32;}
        fill(x-16+left,y-25+i,right-left,1,i<25?upper:lower);
    }
}

// Arbitrary glyphs, deliberately using identical colors and identical areas.
// The centers and sizes of board and tray slots differ.
Board customScan(bool afterPick, bool swapPalette, int special=0, const uint8_t* bank=nullptr, int bytes=0) {
    constexpr int w=640,h=1160;
    std::vector<uint8_t> buf(w*h*4);
    auto fill=[&](int l,int t,int width,int height,int rgb){
        for(int y=t;y<t+height;++y)for(int x=l;x<l+width;++x){
            int i=(y*w+x)*4;
            buf[i]=rgb>>16;buf[i+1]=rgb>>8;buf[i+2]=rgb;buf[i+3]=255;
        }
    };
    const bool wood=(special>=15 && special<=17) || special==31 || special==32;
    if(wood)fill(36,870,568,10,0xc2812d);
    else fill(30,870,580,10,0x6b6660);
    fill(30,880,580,90,wood||special==18?0x965b1b:0x55514d);
    if(special==16)fill(155,916,9,9,0x105e62);
    auto glyph=[&](int x,int y,int r,bool horizontal){
        fill(x-r,y-r,r*2,r*2,0xf6ffcd);
        int a=r*2/3,b=r/4;
        if(!horizontal)std::swap(a,b);
        fill(x-a,y-b,2*a,2*b,swapPalette?0x6032b7:0x105e62);
    };
    // First detected glyph changes after the rightmost tile enters the tray.
    glyph(130,450,28,false);
    glyph(260,450,28,true);
    glyph(390,450,28,false);
    if(afterPick)glyph(79,920,37,true);
    else glyph(520,450,28,true);
    if(special==33 || special==34){
        // First vertical crop has another tile's foot over its top edge.
        // Mode 33 has no second complete copy, mode 34 has one later.
        fill(102,422,56,6,0x72a313);
        fill(362,422,56,56,0);
        if(special==34)glyph(390,600,28,false);
    }else if(special==35){
        // An odd-sized backing has a half-pixel centre in both axes.
        fill(102,422,57,57,0xf6ffcd);
        fill(123,432,15,37,0x105e62);
    }else if(special>=29 && special<=32){
        // A collected lightning has ordinary bright corners. A similarly
        // sized yellow rectangle must remain a normal icon. Test both lips.
        fill(42,883,74,74,0xf6ffcd);
        drawBolt(fill,79,920,special==30 || special==32);
    }else if(special==1){
        fill(229,589,62,62,0xe7b413);
        fill(232,592,56,28,0xd7eeff);
        fill(232,620,56,28,0x91cce4);
        fill(242,613,36,14,0x105e62);
    }else if(special==2 || special==19 || special==20){
        fill(230,590,60,60,special==20?0xf4ffc1:0x35df10);
        if(special==19)fill(230,590,60,34,0x333232);
        if(special==20)fill(266,614,6,1,0xffef32);
        for(int i=0;i<39;i++){
            int left=i<=19?14-i*14/19:11-(i-20)*7/18;
            int right=i<=19?19-i*7/19:24-(i-20)*14/18;
            if(i>=17 && i<=21){left=0;right=24;}
            fill(248+left,601+i,right-left,1,0xffef32);
        }
    }else if(special==3 || special==4){
        // One outside row differs, but the center must remain uniform.
        fill(129,949,60,1,0x222222);
        if(special==4)fill(155,916,9,9,0x105e62);
    }else if(special==5 || special==17){
        glyph(239,920,37,true);
    }else if(special==6){
        // Neutral, asymmetric bars surrounding a coloured playfield.
        for(int y=0;y<h;y++)for(int x=0;x<w;x++){
            int i=4*(y*w+x);
            if(!buf[i+3]){buf[i]=65;buf[i+1]=167;buf[i+2]=143;buf[i+3]=255;}
        }
        std::vector<uint8_t> padded((w+80)*h*4);
        for(int y=0;y<h;++y){
            auto row=padded.data()+4*y*(w+80);
            std::fill_n(row,56*4,255);
            std::copy_n(buf.data()+4*y*w,4*w,row+56*4);
        }
        return tiles::read(padded.data(),w+80,h);
    }else if(special==7 || special==8){
        // The tall stroke divides a bright tile. One top corner has
        // a proven foot in case 7, an unrelated obstruction in case 8.
        fill(200,600,56,56,0xf6ffcd);
        fill(225,600,6,56,0x1457ef);
        glyph(200,567,28,false);
        fill(200,600,26,6,special==7?0x72a313:0x333333);
    }else if(special>=9 && special<=12){
        glyph(320,600,28,true);
        if(special<=10){
            fill(292,572,56,5,special==9?0x72a313:0x44620b);
        }else if(special==11){
            for(int j=0;j<13;j++){
                const int g=140+j*7;
                fill(292,572+j,56,1,(g*245/255<<16)|(g<<8)|(g*205/255));
            }
        }else fill(292,572,56,13,0x333333);
    }else if(special==13 || special==14){
        glyph(320,805,special==13?32:45,true);
    }else if(special>=22 && special<=28){
        // The two icons differ only inside a thin outline. Their ink can
        // match the recoloring tile's backing exactly.
        auto panel=[&](int x,bool marked,bool blue) {
            const int gold=special>=26?0xf2e080:(special>=24?0xf1bc4c:0xe7b413);
            if(marked)fill(x-31,589,62,62,gold);
            // The lighter frame needs all four sides, even when the
            // interior contains the expected colours and both rails.
            if(marked && special==25)fill(x-31,589,3,62,0x444444);
            // A shifted frame can still have 11 hits on a truncated side.
            if(marked && special==27)fill(x-31,589,3,19,0x444444);
            // A narrow phone crop puts the first two sample rows on the rim.
            const int r=marked && special==28?25:28;
            if(r<28)fill(x-28,592,56,56,0x444444);
            fill(x-r,620-r,2*r,r,marked?0xd7eeff:0xf6ffcd);
            fill(x-r,620,2*r,r,marked?0x91cce4:0xf6ffcd);
            fill(x-19,601,38,38,0x174f90);
            fill(x-17,603,34,17,blue?0xd7eeff:0xf6ffcd);
            fill(x-17,620,34,17,blue?0x91cce4:0xf6ffcd);
        };
        panel(130,false,true);
        panel(260,false,false);
        panel(390,true,special!=23);
    }
    if(special==21){
        // An inset below the buttons, a disabled tool, and a cropped fragment.
        fill(75,991,114,76,0x19a2f7);
        fill(75,1075,114,3,0x0d517b);
        fill(109,1010,46,43,0xffc107);
        fill(263,991,114,76,0x0d517b);
        fill(452,991,114,38,0x19a2f7);
    }
    return tiles::read(buf.data(),w,h,bank,bytes);
}

void tintedLightning() {
    // The Windows capture has a 75 px pitch and a much less saturated green.
    constexpr int w=726,h=1359,x=139,y=428,green=0x81fc4b,grey=0x333232;
    std::vector<uint8_t> pixels(w*h*4,255);
    auto rect=[&](int l,int t,int width,int height,int rgb){
        for(int j=t;j<t+height;++j)for(int i=l;i<l+width;++i){
            auto p=pixels.data()+4*(j*w+i);
            p[0]=rgb>>16;p[1]=rgb>>8;p[2]=rgb;
        }
    };
    rect(0,0,w,h,0x5fa590);
    rect(39,1049,647,10,0x6b6660);
    rect(39,1059,647,100,0x55514d);
    for(int cx:{139,213,288}){
        rect(cx-34,245,69,69,0xf6ffcd);
        rect(cx-17,270,34,18,0x105e62);
    }
    auto field=[&](int color){rect(x-31,y-31,62,62,color);};
    auto scan=[&](bool block=false){
        drawBolt(rect,x,y,block,0xfdfea8,0xfaf258);
        return tiles::read(pixels.data(),w,h);
    };
    auto expect=[&](int charge){
        const auto b=scan();
        check(b.error.empty() && b.cards.size()==4 && b.cards.back().bolt &&
              b.cards.back().timer==charge && b.cards.back().face==0,"tinted lightning charge");
    };
    auto reject=[](const Board& b){
        check(b.error.empty() && b.cards.size()==3,"do not promote a lightning lookalike");
    };
    field(green);
    expect(4);
    for(int n:{1,2,3}){
        field(0x7bf746);
        rect(x-31,y-31,62,31+(2-n)*15,grey);
        expect(n);
    }
    field(green);
    reject(scan(true)); // A yellow block is not a bolt.
    field(0x4c9729); // Covered green.
    reject(scan());
    field(0x81fc99); // Mint artwork.
    reject(scan());
    field(green);
    rect(x,y-31,31,62,grey);
    reject(scan()); // Only one side is green.
    field(green);
    rect(x-31,y,62,31,grey);
    reject(scan()); // Depletion cannot run from the bottom up.
    field(grey);
    rect(x-31,y+27,62,4,green);
    reject(scan()); // A thin green stripe is not a charge.
    rect(x-50,y-50,100,100,green);
    reject(scan()); // The green extends beyond the tile.
    rect(x-50,y-50,100,100,0x5fa590);
    rect(x-34,y-34,69,69,0xf6ffcd);
    field(green);
    const auto ordinary=scan();
    check(ordinary.error.empty() && ordinary.cards.size()==4 && !ordinary.cards.back().bolt &&
          ordinary.cards.back().face>0,"retain a cream-bordered custom icon on green");
}

void trayColors() {
    constexpr int w=640,h=1160;
    for(bool wood:{false,true}){
        std::vector<uint8_t> frame(w*h*4,255);
        auto rect=[&](int x,int y,int width,int height,int rgb){
            for(int j=y;j<y+height;++j)for(int i=x;i<x+width;++i){
                auto p=frame.data()+4*(j*w+i);
                p[0]=rgb>>16;p[1]=rgb>>8;p[2]=rgb;
            }
        };
        rect(0,0,w,h,wood?0xc5fa89:0x41a78f);
        rect(240,90,160,34,0x000000);
        rect(wood?36:30,870,wood?568:580,10,wood?0xc2812d:0x6b6660);
        rect(30,880,580,90,wood?0x975b1c:0x55514d);
        auto tile=[&](int x,int y,int size){
            rect(x-size/2,y-size/2,size,size,0xf6ffcd);
            rect(x-size/4,y-size/8,size/2,size/4,0x105e62);
        };
        for(int x:{130,260,390,520})tile(x,450,56);
        auto scan=[&](int black,int white){
            auto pixels=frame;
            for(size_t i=0;i<pixels.size();i+=4)for(int k=0;k<3;++k)
                pixels[i+k]=uint8_t(black+(pixels[i+k]*(white-black)+127)/255);
            return tiles::read(pixels.data(),w,h);
        };
        const auto emptyTray=frame;
        if(wood){
            rect(86,906,1,1,0xa15b1c);
            auto noisy=scan(0,255);
            check(noisy.error.empty() && noisy.hand.empty(),"isolated noise in the first wooden slot");
            rect(86,906,2,1,0xa15b1c);
            rect(78,920,2,2,0x975b10);
            noisy=scan(0,255);
            check(noisy.error.empty() && noisy.hand.empty() && noisy.cards.size()==4,
                  "small colour errors at both the wooden probe and its reference");
            rect(86,906,9,9,0xa15b1c);
            check(scan(0,255).reason=="rim","keep a nonuniform patch in the wooden slot");
            frame=emptyTray;
            rect(86,906,2,1,0x105e62);
            check(scan(0,255).reason=="rim","a small high contrast mark is not wood noise");
            frame=emptyTray;
            rect(75,916,9,9,0xa15b1c);
            check(scan(0,255).reason=="rim","a patch at the reference point is not noise");
            frame=emptyTray;
            rect(46,886,68,68,0x975b35);
            check(scan(0,255).reason=="rim","a single off-palette brown patch is not a floor");
            rect(30,880,580,90,0x975b35);
            check(scan(0,255).error.empty(),"allow the same slight tint across the wooden floor");
            tile(79,920,74);
            const auto tinted=scan(0,255);
            check(tinted.error.empty() && tinted.hand.size()==1 && tinted.cards.size()==4,
                  "retain cards above a tinted wooden floor");
            frame=emptyTray;
        }else{
            const auto clean=scan(0,255);
            rect(320,870,1,10,0x6b666b);
            rect(477,870,2,10,0x212121);
            check(tiles::serialize(scan(0,255))==tiles::serialize(clean),
                  "a noisy centre column and a short break must not hide the grey rim");
            rect(30,970,580,10,0x6b6660);
            check(tiles::serialize(scan(0,255))==tiles::serialize(clean),
                  "recover the upper rim even when the lower one is intact");
            frame=emptyTray;
            rect(30,870,580,10,0x70676c);
            tile(79,920,74);
            const auto tinted=scan(0,255);
            check(tinted.error.empty() && tinted.hand.size()==1 && tinted.trayY==880 &&
                  tinted.cards.size()==4,"a shifted grey rim still requires a real tray");
            tile(239,920,74);
            check(!scan(0,255).error.empty(),"reject a tray gap after a grey rim retry");
            frame=emptyTray;
            rect(310,870,20,10,0x212121);
            check(scan(0,255).error=="tray","do not bridge a wide break in the grey rim");
            frame=emptyTray;
            rect(30,870,580,10,0x70676c);
            rect(30,880,580,90,0x6ba638);
            check(scan(0,255).error=="tray","do not pair a weak grey strip with a green floor");
            frame=emptyTray;
            rect(30,870,580,10,0x5e5955);
            check(scan(0,255).error=="tray","a weak grey lip needs a darker floor");
            frame=emptyTray;
            rect(30,870,580,10,0x41a78f);
            rect(30,876,580,4,0x70676c);
            check(scan(0,255).error=="tray","a thin remnant of a weak rim is insufficient");
            frame=emptyTray;
        }
        for(int held:{0,1}){
            if(held)tile(79,920,74);
            auto clean=scan(0,255);
            check(clean.error.empty() && clean.hand.size()==size_t(held) &&
                  clean.cards.size()==4,"clean tray reference");
            for(auto [black,white]:{std::pair{26,255},std::pair{36,250},std::pair{0,218}}){
                auto b=scan(black,white);
                check(b.error.empty() && b.trayY==clean.trayY && b.trayWidth==clean.trayWidth &&
                      b.hand==clean.hand && b.cards.size()==clean.cards.size() &&
                      b.patterns.size()==clean.patterns.size(),"adapt to shifted tray colours");
                for(size_t j=0;j<b.cards.size();++j)
                    check(b.cards[j].x==clean.cards[j].x && b.cards[j].face==clean.cards[j].face,
                          "keep tray and board faces aligned");
            }
        }
        auto occupied=frame;
        rect(146,908,25,25,0x105e62);
        check(!scan(26,255).error.empty(),"do not hide an obstruction during calibration");
        frame=occupied;
        tile(239,920,74);
        check(!scan(26,255).error.empty(),"do not accept a gap after calibration");
        frame=emptyTray;
        rect(0,866,w,14,0xa6c37b);
        check(scan(26,255).error=="tray","reject unrelated bands after calibration");
    }
}

void customPatterns() {
    // A 20:9 phone with a wooden tray. The old tray-relative crop started
    // at row 344, missing the top row and cutting through the second.
    {
        constexpr int w=576,h=1280;
        std::vector<uint8_t> pixels(w*h*4,255);
        auto rect=[&](int x,int y,int dx,int dy,int rgb){
            for(int j=y;j<y+dy;++j)for(int i=x;i<x+dx;++i){
                auto p=pixels.data()+4*(j*w+i);
                p[0]=rgb>>16;p[1]=rgb>>8;p[2]=rgb;
            }
        };
        rect(0,0,w,h,0xc5fa89);
        rect(27,1034,522,10,0xc2812d);
        rect(20,1044,536,88,0x965b1b);
        for(int y:{55,249,318,491,560,699})for(int x=115;x<470;x+=69){
            rect(x-32,y-32,64,64,0xf6ffcd);
            rect(x-10,y-20,20,40,0x105e62);
        }
        auto b=tiles::read(pixels.data(),w,h);
        check(b.error.empty() && b.cards.size()==30 && b.hand.empty() &&
              b.cards.front().y==249 && b.cards.back().y==699,
              "read all rows on a tall screen without reading header icons");
        check(b.theme.empty() && tiles::serialize(b).find("\"theme\"")==std::string::npos,
              "no diagnostic fields on a playable board");
        rect(27,1034,522,10,0xce8a43);
        rect(20,1044,536,88,0xa0692c);
        b=tiles::read(pixels.data(),w,h);
        check(b.error.empty() && b.cards.size()==30 && b.hand.empty(),
              "wood tray after video color conversion");
        rect(135,1075,12,12,0x105e62);
        check(tiles::read(pixels.data(),w,h).error=="slot",
              "a tinted tray still needs a uniform empty interior");
        rect(27,1034,522,10,0x90cc47);
        rect(20,1044,536,88,0x6ba638);
        b=tiles::read(pixels.data(),w,h);
        check(b.error.empty() && b.trayY==1044 && b.cards.size()==30 && b.hand.empty(),
              "green rim and empty slots after mobile colour conversion");
        rect(27,1034,522,10,0xb0ce72);
        check(tiles::read(pixels.data(),w,h).error=="tray",
              "reject a pale background stripe without green contrast");
        rect(27,1034,522,10,0x9966cc);
        b=tiles::read(pixels.data(),w,h);
        check(b.theme=="rim" && b.error=="tray" && b.cards.empty(),"unfamiliar rim, no actions");
        rect(27,1034,522,10,0xc2812d);
        rect(20,1044,536,88,0x694385);
        b=tiles::read(pixels.data(),w,h);
        check(b.theme=="floor" && b.error=="slot","repeated unfamiliar slot floor");
        rect(20,1044,536,88,0x965b1b);
        for(int y:{249,318,491,560,699})for(int x=115;x<470;x+=69){
            rect(x-32,y-32,64,64,0xddeeff);
            rect(x-10,y-20,20,40,0x105e62);
        }
        b=tiles::read(pixels.data(),w,h);
        check(b.theme=="faces" && b.error=="board" && !tiles::hasGameEvidence(pixels.data(),b),
              "alternate faces cannot grant screenshot access");
        rect(27,1034,522,10,0x9966cc);
        b=tiles::read(pixels.data(),w,h);
        check(b.theme=="rim" && !tiles::hasGameEvidence(pixels.data(),b),"both palettes unknown");
        rect(0,0,w,1034,0xc5fa89);
        check(tiles::read(pixels.data(),w,h).theme.empty(),"a strip alone is not a theme");
    }
    const auto tools=customScan(false,false,21);
    check(tools.buttons[0]==1 && tools.buttons[1]==0,"detect available and dim buttons above an inset");
    const auto& box=tools.buttonRects[0];
    check(std::abs(box[0]-72)<=2 && std::abs(box[1]-988)<=2 &&
          std::abs(box[2]-120)<=2 && std::abs(box[3]-88)<=2 &&
          tools.buttonRects[2][2]==0,"locate whole buttons only");
    check(tiles::serialize(tools).find("\"buttonRects\":[["+std::to_string(box[0])+",")!=std::string::npos,
          "button geometry reaches the overlay");
    for(bool skin:{false,true}){
        auto a=customScan(false,skin), b=customScan(true,skin);
        check(a.error.empty() && b.error.empty(),"custom frame");
        check(a.patterns.size()==2 && b.patterns.size()==2,"two same-color patterns");
        check(a.cards.size()==4 && b.cards.size()==3 && b.hand.size()==1,"geometry");
        check(a.cards[0].face==a.cards[2].face && a.cards[0].face!=a.cards[1].face,"different strokes");
        check(b.hand.front()==b.cards[1].face,"different scale, same icon");
        check(a.cards[0].face!=b.cards[0].face,"local IDs reordered");
        uint8_t ids[2]{};
        constexpr int size=2*sizeof(tiles::Pattern);
        const auto* oldData=reinterpret_cast<const uint8_t*>(a.patterns.data());
        const auto* newData=reinterpret_cast<const uint8_t*>(b.patterns.data());
        check(tile_map_faces(oldData,size,newData,size,ids,2)==2,"map icons");
        check(ids[b.hand.front()-1]==a.cards.back().face,"aligned tray");
        check(ids[b.cards[0].face-1]==a.cards[0].face,"aligned board");
        check(tile_map_faces(oldData,size,newData,size-1,ids,2)==-1,"truncated input");
    }
}
void narrowColorFrame() {
    constexpr int w=400,h=740;
    std::vector<uint8_t> pixels(w*h*4,255);
    auto rect=[&](int x,int y,int width,int height,int rgb){
        for(int j=y;j<y+height;++j)for(int i=x;i<x+width;++i){
            auto* p=pixels.data()+4*(j*w+i);
            p[0]=rgb>>16;p[1]=rgb>>8;p[2]=rgb;
        }
    };
    rect(0,0,w,h,0xc5fa89);
    rect(16,580,368,6,0x7ccd24);
    rect(16,586,368,60,0x5ba617);
    // One plain copy of the symbol directly above the blue panel.
    rect(162,144,37,37,0xf6ffcd);
    rect(168,158,24,8,0x105e62);
    // At a 40 px pitch the thin upper and lower strokes can both be
    // darker than the orange foot. The foot is outside the icon.
    rect(161,183,39,20,0xa5930a);
    rect(161,203,39,20,0xa6760a);
    rect(162,224,37,2,0xeb9000);
    rect(163,186,34,17,0xddf5ff);
    rect(163,203,34,17,0x93d1de);
    rect(168,199,24,8,0x105e62);
    auto scan=[&]{return tiles::read(pixels.data(),w,h);};
    auto b=scan();
    check(b.error.empty() && b.cards.size()==2 && !b.cards[0].marked &&
          b.cards[1].marked && b.cards[1].face==b.cards[0].face &&
          b.cards[1].x==180 && b.cards[1].y==203,
          "center a narrow dim gold frame and match its ordinary copy");
    rect(197,183,3,14,0x444444);
    b=scan();
    check(b.error.empty() && b.cards.size()==1 && !b.cards.front().marked,
          "a clipped dim side and orange foot cannot complete a frame");
}

// At a 56 px pitch, shifting thin strokes by one pixel can put the centre
// sample in the gap between a confident match and a new symbol.
void offsetColorFrame() {
    constexpr int w=560,h=1008,y=448;
    std::vector<uint8_t> pixels(w*h*4,255);
    auto rect=[&](int x,int top,int width,int height,int rgb){
        for(int j=top;j<top+height;++j)for(int i=x;i<x+width;++i){
            auto* p=pixels.data()+4*(j*w+i);
            p[0]=rgb>>16;p[1]=rgb>>8;p[2]=rgb;
        }
    };
    rect(0,0,w,h,0x41a78f);
    rect(28,784,504,9,0x6b6660);
    rect(28,793,504,74,0x55514d);
    auto scan=[&](int spacing,bool marked,int shift){
        rect(114,y-26,52,52,0xf5ffcd);
        rect(254,y-26,52,52,marked?0xe7b413:0xf5ffcd);
        if(marked){
            rect(256,y-24,48,24,0xd7eeff);
            rect(256,y,48,24,0x91cce4);
        }
        for(int cx:{140,280+shift})for(int dx:{-spacing,0,spacing})
            rect(cx+dx-1,y-18,3,36,0);
        return tiles::read(pixels.data(),w,h);
    };
    check(scan(6,false,1).error=="unknown","ordinary icons still require a direct match");
    check(scan(5,true,1).error=="unknown","one matching offset cannot identify a recoloring tile");
    const auto centered=scan(6,true,0);
    check(centered.error.empty() && centered.cards.size()==2 && centered.patterns.size()==1 &&
          centered.cards[0].marked!=centered.cards[1].marked,"one ordinary and one recoloring copy");
    for(int shift:{-1,1})
        check(tiles::serialize(scan(6,true,shift))==tiles::serialize(centered),
              "recover a shifted recoloring glyph without moving the tile or learning another icon");
}

// The green base of a tile in the preceding row can hide half or all
// of the top rail. The gold at the bottom is still two or three pixels wide.
void coveredColorFrames() {
    for(int p:{40,72,104}){
        const int w=10*p,h=18*p,x=5*p,y=8*p;
        std::vector<uint8_t> pixels(w*h*4,255);
        auto rect=[&](int l,int t,int width,int height,int rgb){
            for(int j=t;j<t+height;++j)for(int i=l;i<l+width;++i){
                auto* pixel=pixels.data()+4*(j*w+i);
                pixel[0]=rgb>>16;pixel[1]=rgb>>8;pixel[2]=rgb;
            }
        };
        auto ink=[&](int cx,bool vertical){
            int a=p/4,b=p/10;
            if(vertical)std::swap(a,b);
            rect(cx-a,y-b,2*a,2*b,0x105e62);
        };
        const int side=int(std::round(.923*p)),r=int(std::round(.46*p)),inner=int(.42*p);
        auto plain=[&](bool vertical){
            rect(x-2*p-side/2,y-side/2,side,side,0xf6ffcd);
            ink(x-2*p,vertical);
        };
        auto scan=[&](const tiles::Pattern* ref=nullptr){
            return tiles::read(pixels.data(),w,h,reinterpret_cast<const uint8_t*>(ref),
                               ref?sizeof(*ref):0);
        };
        rect(0,0,w,h,0x41a78f);
        rect(p/2,14*p,9*p,p/6,0x6b6660);
        rect(p/2,14*p+p/6,9*p,p*4/3,0x55514d);
        plain(false);
        rect(x-r,y-r,2*r,r,0xe2d34e);
        rect(x-r,y,2*r,r,0xd8a943);
        rect(x-inner,y-inner,2*inner,inner,0xddf5ff);
        rect(x-inner,y,2*inner,inner,0x93d1de);
        ink(x,false);
        const auto complete=pixels;
        auto cover=[&](int left,int width,int color){
            rect(left,y-p/2,width,p/9,color);
        };
        for(int left:{x-p/2,x}){
            pixels=complete;
            cover(left,p/2,0x44620b);
            const auto b=scan();
            check(b.error.empty() && b.cards.size()==2 && b.cards[1].marked &&
                  std::abs(b.cards[1].x-x)<=1 && std::abs(b.cards[1].y-y)<=1 &&
                  b.cards[0].face==b.cards[1].face && b.patterns.size()==1,
                  "a dim upper neighbour can cover either half of a recoloring frame");
            cover(left,p/2,0x444444);
            check(scan().cards.size()==1,"unexplained missing top edge");
        }
        pixels=complete;
        cover(x-p/2,p,0x72a313);
        const auto b=scan();
        check(b.cards.size()==2 && b.cards[1].marked,"green base over the entire top edge");
        plain(true);
        check(scan().cards.size()==1,"partial frames must not teach new icons");
        const auto known=scan(&b.patterns.front());
        check(known.cards.size()==2 && known.cards[1].marked && known.cards[1].face==2 &&
              known.patterns.size()==2,"recover a symbol visible only in the saved library");
        plain(false);
        const auto covered=pixels;
        // A thin, compressed lower rail stops short on the left. The two
        // vertical rails still locate the symbol at its original centre.
        rect(x-r,y+inner,2*r,r-inner,0x906d19);
        rect(x-r,y+inner,p/10,r-inner,0x444444);
        const auto shortened=scan();
        check(shortened.cards.size()==2 && shortened.cards[1].marked &&
              std::abs(shortened.cards[1].x-x)<=1 && shortened.cards[1].face==b.cards[0].face,
              "recenter a shortened bottom rail using both sides");
        pixels=covered;
        rect(x-r,y-r,r-inner,2*r,0x444444);
        check(scan().cards.size()==1,"a missing side cannot be explained by an upper neighbour");
        pixels=covered;
        rect(x-inner,y-inner,2*inner,inner,0x818f99);
        rect(x-inner,y,2*inner,inner,0x577a89);
        ink(x,false);
        check(scan().cards.size()==1,"a shaded panel with a known glyph stays covered");
    }
}

// Cover three quarters with complete ordinary tiles. All dimensions are
// relative to a half-tile grid, including the custom, asymmetric ink.
enum class Corner { Bolt, PaidBolt, ReserveBolt, Green, YellowBlock, Color, Blue, ColorHalf, BlankHalf, LowerLip, Stacked, BlankUnderRim,
                    InnerStroke, MissingStroke, Seam };
Board cornerScan(Corner kind, int q, int pitch) {
    int w=10*pitch,h=18*pitch,cx=5*pitch,cy=8*pitch;
    std::vector<uint8_t> pixels(w*h*4,255);
    auto rect=[&](int x,int y,int dx,int dy,int rgb){
        for(int j=y;j<y+dy;++j)for(int i=x;i<x+dx;++i){
            int k=(j*w+i)*4;
            pixels[k]=rgb>>16;pixels[k+1]=rgb>>8;pixels[k+2]=rgb;
        }
    };
    rect(0,0,w,h,0x41a88d);
    rect(pitch/2,14*pitch,9*pitch,pitch/6,0x6b6660);
    rect(pitch/2,14*pitch+pitch/6,9*pitch,pitch*4/3,0x55514d);
    int r=int(std::round(.46*pitch));
    const bool edge=kind==Corner::InnerStroke || kind==Corner::MissingStroke || kind==Corner::Seam;
    auto symbol=[&](int x,int y,bool dim){
        if(edge){
            // Only the last two sample rows have colour. The standard
            // central patch misses the inner edge of the stroke.
            const int height=kind==Corner::Seam?pitch/24:pitch/10;
            const int left=q%2?pitch/10:-pitch/10-pitch/5;
            rect(x+left,y-height,pitch/5,height,dim?0x09354a:0x0f587b);
            return;
        }
        int dx=(q%2?1:-1)*pitch/4,dy=(q/2?1:-1)*pitch/4;
        rect(x+dx-pitch/8,y+dy-pitch/8,pitch/4,pitch/4,dim?0x09354a:0x0f587b);
    };
    if(kind==Corner::ColorHalf || kind==Corner::BlankHalf){
        // A blue top half above two distinct selectable blockers. The
        // matching bright copy is on the right. Only the lower half is hidden.
        auto panel=[&](int x,int y,bool dim){
            rect(x-pitch/2,y-pitch/2,pitch,pitch,0x18251f);
            rect(x-r,y-r,2*r,2*r,dim?0x818f99:0xf6ffcd);
        };
        auto glyph=[&](int x,int y,bool dim){
            symbol(x,y,dim);
            rect(x-pitch/4-pitch/8,y-pitch/4,pitch/4,pitch/7,dim?0x09354a:0x0f587b);
        };
        panel(cx,cy,true);
        if(kind==Corner::ColorHalf)glyph(cx,cy,true);
        const int y=cy+pitch/2;
        panel(cx-pitch/2,y,false);
        rect(cx-pitch/2-pitch/6,y-pitch/6,pitch/3,pitch/3,0xb84412);
        panel(cx+pitch/2,y,false);
        glyph(cx+pitch/2,y,false);
        return tiles::read(pixels.data(),w,h);
    }
    const bool stacked=kind==Corner::Stacked || kind==Corner::BlankUnderRim;
    if(kind==Corner::PaidBolt || kind==Corner::ReserveBolt){
        // Both the exposed and shaded copy now have ordinary cream fields.
        // The shaded copy can only be identified from the complete one.
        auto draw=[&](int x,int y,bool shaded){
            rect(x-r,y-r,2*r,2*r,shaded?0x93997b:0xf6ffcd);
            for(int i=0;i<64;++i){
                int l=i<32?24-i*24/31:18-(i-32)*12/31;
                int u=i<32?32-i*12/31:40-(i-32)*24/31;
                if(i>=28 && i<=35){l=0;u=40;}
                rect(x-20+l,y-32+i,u-l,1,shaded?0x998f1e:0xffef32);
            }
        };
        draw(cx,cy,true);
        if(kind==Corner::PaidBolt)draw(2*pitch,cy,false);
        else draw(cx,13*pitch,false);
    }else if(edge){
        rect(cx-r,cy-r,2*r,2*r,0x93997b);
        if(kind!=Corner::MissingStroke)symbol(cx,cy,true);
    }else if(stacked){
        // Two overlapping shaded tiles. The upper tile's lower edge crosses
        // the only exposed quadrant of the lower tile.
        rect(cx-r,cy-r,2*r,2*r,0x93997b);
        if(kind==Corner::Stacked)symbol(cx,cy,true);
        rect(cx-r,cy-pitch/2-r,2*r,2*r,0x93997b);
        symbol(cx,cy-pitch/2,true);
        rect(cx-r,cy,2*r,pitch/10,0x44620b);
    }else if(kind==Corner::LowerLip){
        rect(cx-r,cy-r,2*r,2*r,0x93997b);
        symbol(cx,cy,true);
        rect(cx-r,cy,2*r,pitch/10,0x72a313);
    }else if(kind==Corner::Color||kind==Corner::Blue){
        rect(cx-r,cy-r,2*r,r,0x818f99);
        rect(cx-r,cy,2*r,r,0x577a89);
        if(kind==Corner::Color)symbol(cx,cy,true);
    }else{
        rect(cx-r,cy-r,2*r,2*r,0x2b9909);
        if(kind==Corner::YellowBlock)
            rect(cx-pitch/3,cy-pitch/3,pitch*2/3,pitch*2/3,0x998d22);
        if(kind==Corner::Bolt){
            for(int j=-pitch/3;j<pitch/3;++j){
                const int half=pitch/5-std::abs(j)/2;
                int mid=(j<0?-1:1)*std::abs(j)/5;
                rect(cx+mid-half,cy+j,half*2,1,0x998d22);
            }
        }
    }
    for(int i=0;i<4;++i){
        if(i==q)continue;
        int x=cx+(i%2?1:-1)*pitch/2,y=cy+(i/2?1:-1)*pitch/2;
        if(stacked && i<2)y=cy-pitch;
        rect(x-r,y-r,2*r,2*r,0xf6ffcd);
        symbol(x,y,false);
    }
    return tiles::read(pixels.data(),w,h);
}

void hiddenSpecials() {
    for(auto kind:{Corner::PaidBolt,Corner::ReserveBolt}){
        const auto b=cornerScan(kind,0,100);
        check(b.error.empty() && b.cards.size()==4,"cream lightning surface");
        check(std::count_if(b.cards.begin(),b.cards.end(),[&](const auto& c){
            return c.bolt && c.timer==0 && c.reserve==(kind==Corner::ReserveBolt);
        })==1,"untimed lightning location");
        check(b.hidden.size()==1 && b.hidden[0].bolt && b.hidden[0].timer==0 &&
              b.hidden[0].face==0 && b.hidden[0].parents.size()==3,
              "cream lightning corner cannot become an ordinary sample");
    }
    for(int pitch:{64,90,108}){
        const auto b=cornerScan(Corner::ColorHalf,1,pitch);
        check(b.cards.size()==2 && b.hidden.size()==1 && b.hidden[0].face==b.cards[1].face &&
              b.hidden[0].parents==std::vector<int>{0,1},"outlined blue half behind two blockers");
        check(cornerScan(Corner::BlankHalf,1,pitch).hidden.empty(),"a blue half alone supplies no face");
    }
    for(int pitch:{48,56,64,72,82,88,90,92,96,100,106,112,118})for(int q=0;q<4;++q){
        if(q<2){
            auto corner=cornerScan(Corner::InnerStroke,q,pitch);
            check(corner.cards.size()==3 && corner.hidden.size()==1 &&
                  corner.hidden[0].face==corner.cards[0].face &&
                  corner.hidden[0].parents.size()==3,"corner with ink only on inner edge");
            for(auto kind:{Corner::MissingStroke,Corner::Seam})
                check(cornerScan(kind,q,pitch).hidden.empty(),"blank edge and straight seam rejected");
        }
        if(q>=2){
            const auto b=cornerScan(Corner::LowerLip,q,pitch);
            check(b.cards.size()==3 && b.hidden.size()==1 &&
                  b.hidden.front().face==b.cards.front().face && b.hidden.front().parents.size()==3,
                  "lower corner under the green rim of a bright tile");
            for(auto kind:{Corner::Stacked,Corner::BlankUnderRim}){
                const auto s=cornerScan(kind,q,pitch);
                check(s.error.empty() && s.cards.size()==3,"stacked occluders stay selectable");
                check(s.hidden.size()==(kind==Corner::Stacked?2u:1u),"shaded rim alone cannot supply an icon");
                if(kind==Corner::Stacked){
                    const auto& lower=s.hidden.back();
                    check(lower.face==s.cards.front().face && std::abs(lower.y-8*pitch)<=1 &&
                          std::find(lower.parents.begin(),lower.parents.end(),3)!=lower.parents.end(),
                          "only the bottom corner visible below a shaded parent");
                }
            }
        }
        for(auto kind:{Corner::Bolt,Corner::Color,Corner::Green,Corner::YellowBlock,Corner::Blue}){
            auto b=cornerScan(kind,q,pitch);
            check(b.error.empty() && b.cards.size()==3,"occluders remain selectable");
            if(kind!=Corner::Bolt && kind!=Corner::Color){
                check(b.hidden.empty(),"insufficient special evidence");
                continue;
            }
            check(b.hidden.size()==1,"one exposed quadrant");
            auto& h=b.hidden[0];
            check(h.parents.size()==3 && !h.reserve && h.timer==0,"covered card has no timer");
            if(kind==Corner::Bolt)
                check(h.bolt && h.face==0 && tiles::serialize(b).find("\"gold\":0")!=std::string::npos,"covered lightning");
            else check(!h.bolt && h.face==b.cards[0].face,"custom face on blue background");
        }
    }
}
static void ignoreNumberGrid(){
    // This sparse grid used to be accepted as a second game, even in a
    // generic mini-game host. It must stay outside both capture paths.
    constexpr int w=650,h=1120;
    std::vector<uint8_t> pixels(w*h*4,255);
    auto fill=[&](int x,int y,int width,int height,int color){
        for(int row=y;row<y+height;row++)for(int col=x;col<x+width;col++){
            auto p=&pixels[(row*w+col)*4];
            p[0]=color>>16;p[1]=color>>8;p[2]=color;
        }
    };
    fill(0,0,w,h,0x47ba82);
    fill(62,146,525,825,0xd99540);
    for(int i:{0,159}){
        int x=100+50*(i%10),y=184+50*(i/10);
        fill(x-18,y-18,37,37,0xfdfbee);
        fill(x-5,y-8,12,3,0);
        for(int j=3;j<16;++j)fill(x+3-int(std::round((j-3)*7./12)),y-8+j,4,1,0);
    }
    const auto b=tiles::read(pixels.data(),w,h);
    check(!b.error.empty() && b.cards.empty() && b.theme.empty() &&
          !tiles::hasGameEvidence(pixels.data(),b),"ignore number grid on Android");
    check(!tiles::hasMiniGameLayout(pixels.data(),w,h),"ignore number grid in generic windows");
    auto raw=tile_scan(pixels.data(),w,h);
    check(raw!=nullptr,"number grid scan");
    const std::string json(raw);
    tile_free(raw);
    check(json.find("\"offBoard\":true")!=std::string::npos,"wait for tiles in named windows");
}

// Offline algorithm checks only. The application has no solver entry point.
static void offlineTenTests(){
    // The three across the top would strand 9, 6, 5. All three columns work.
    ten::Grid trap{};
    trap[0]=1;trap[1]=4;trap[2]=5;
    trap[10]=9;trap[11]=6;trap[12]=5;
    check(ten::solve(trap,1,100).score==3,"greedy counterexample");
    check(ten::solve(trap,64,100).score==6,"search preserves all pairs");
    ten::Grid gaps{};
    gaps[0]=1;gaps[159]=9;
    ten::Move moves[55*16];
    check(ten::enumerate(gaps,moves)==1 && moves[0].points==2 &&
          moves[0].area==160,"count cells, not area");
    gaps[4]=1;
    check(ten::enumerate(gaps,moves)==1 && moves[0].first==4,
          "cannot skip a number in the middle of a rectangle");
    gaps.fill(0);
    gaps[9]=4;gaps[10]=6;gaps[19]=1;
    check(ten::enumerate(gaps,moves)==0,"no row wrap");
    check(ten::live(gaps).count==0,"zero score without a move");
    gaps.fill(5);
    check(ten::live(gaps).count==80,"maximum route length");

    // Digits only. The opening search must find its own witness, without a
    // replay or the random-repair fallback. Time the release build separately.
    const std::string openingDigits =
        "4714318762" "1618438153" "5729866612" "4113619447"
        "9567118658" "5618196254" "9492663227" "9319136716"
        "5583738849" "3362878431" "1325685581" "9524841917"
        "4329478647" "8732239985" "6668367997" "5532366346";
    ten::Grid opening{};
    for(int i=0;i<160;i++)opening[i]=uint8_t(openingDigits[i]-'0');
    check(!ten::high::opening(opening,ten::Clock::now()).count,"expired opening budget");
    const auto witness=ten::high::opening(opening,ten::Clock::now()+std::chrono::seconds(5));
    check(witness.score>=139,"high score from opening digits");
    int erased=0;
    for(int i=0;i<witness.count;i++){
        const auto& m=witness.steps[i];
        int total=0;
        for(int k=0;k<160;k++){
            if(k/10<m.first/10||k/10>m.last/10||k%10<m.first%10||k%10>m.last%10)continue;
            total+=opening[k];
            erased+=opening[k]!=0;
            opening[k]=0;
        }
        check(total==10,"independent replay of high score");
    }
    check(erased==witness.score,"opening score counts every erased digit exactly once");
    check(!ten::high::opening(opening,ten::Clock::now()+std::chrono::seconds(1)).count,
          "partial boards stay on the repair path");

    // Check the compressed search against brute force for varied empty cells.
    std::minstd_rand rng(73);
    for(int trial=0;trial<28;++trial){
        ten::Grid board;
        for(auto& d:board)d=rng()%5>trial%5 ? uint8_t(1+rng()%9) : 0;
        int count=ten::enumerate(board,moves),expected=0;
        for(int a=0;a<160;++a)for(int b=a;b<160;++b){
            if(b%10<a%10)continue;
            int sum=0,n=0,edges=0;
            for(int i=a;i<=b;i++){
                if(i%10<a%10 || i%10>b%10 || !board[i])continue;
                sum+=board[i];++n;
                if(i/10==a/10)edges|=1;
                if(i/10==b/10)edges|=2;
                if(i%10==a%10)edges|=4;
                if(i%10==b%10)edges|=8;
            }
            if(sum!=10 || edges!=15)continue;
            ++expected;
            check(std::any_of(moves,moves+count,[&](ten::Move m){
                return m.first==a && m.last==b && m.points==n;
            }),"missing legal rectangle");
        }
        check(count==expected,"duplicate or invalid rectangle");
        // Pool replacement, local repairs and the final reordering must
        // preserve the exact cells scored, including on sparse endgames.
        // Exercise both racing searches on several boards without testing
        // wall-clock times or requiring a particular winner.
        auto route=trial<3 ? ten::live(board) : ten::nearby(board,ten::solve(board,128,100));
        auto before=std::count(board.begin(),board.end(),0);
        for(int j=0;j<route.count;++j){
            const auto& move=route.steps[j];
            check(ten::possible(board,move),"invalid repaired rectangle");
            for(int i=move.first;i<=move.last;++i)
                if(i%10>=move.first%10 && i%10<=move.last%10)board[i]=0;
        }
        check(std::count(board.begin(),board.end(),0)-before==route.score,
              "repaired route score matches actual removals");
        check(!ten::enumerate(board,moves),"repaired route finishes the board");
    }
}

void projectionBlur() {
    // A soft colourful field above a green strip can still trigger a
    // first-slot error. The sharp strip and system chrome are outside the
    // playfield and must not be treated as sharp artwork.
    for (int w : {360, 664, 900}) {
        const int h = w * 1954 / 900;
        std::vector<uint8_t> pixels(w*h*4, 255);
        auto paint = [&](int top, int bottom, int inset, int color) {
            for (int y=top; y<bottom; ++y) for (int x=inset; x<w-inset; ++x) {
                auto p=pixels.data()+4*(y*w+x);
                p[0]=color>>16; p[1]=color>>8; p[2]=color;
            }
        };
        const int rim=h*87/100;
        paint(0,h,0,0xc5fa89);
        paint(rim,rim+w/70,w/20,0x7ccd24);
        auto blurred=[&]{return tiles::blurredProjection(pixels.data(),w,h);};
        check(!blurred(),"uniform projection with a strip is not blur");
        auto artwork=[&](int top,int bottom,bool sharp){
            for(int y=top;y<bottom;++y)for(int x=w/8;x<w*7/8;++x){
                auto p=pixels.data()+4*(y*w+x);
                const double signal=std::sin(x*56.0/w)*std::cos(y*52.0/w);
                p[0]=sharp?(signal>0?204:36):int(120+84*signal);
                p[1]=156;p[2]=240-p[0];
            }
        };
        artwork(h/5,h*3/10,false);
        check(!blurred(),"one blurred patch is insufficient");
        artwork(h/5,h*7/10,false);
        const auto failed=tiles::read(pixels.data(),w,h);
        check(failed.error=="slot" && failed.failedSlot==1 && failed.reason=="rim" && blurred(),
              "projection blur takes precedence over a misleading tray failure");
        artwork(h/5,h*7/10,true);
        check(!blurred(),"a sharp playfield with a damaged tray retains its local diagnosis");
    }
}

void projectionPixels() {
    std::vector<uint8_t> packed;
    // Last row ends at its last pixel. Padding must never become artwork.
    const uint8_t small[] = {0,10,20,255, 40,50,60,255, 99,99,99,99,
                             80,90,100,255, 120,130,140,255};
    check(tiles::scanPixels(small,19,2,2,12,2,2,packed)==nullptr,"short plane");
    check(tiles::scanPixels(small,20,2,2,7,2,2,packed)==nullptr,"short stride");
    check(tiles::scanPixels(small,8,2,1,8,2,1,packed)==small,"packed plane without scaling");
    auto pixels=tiles::scanPixels(small,20,2,2,12,2,2,packed);
    check(pixels && pixels[8]==80 && pixels[14]==140,"remove padding only");
    pixels=tiles::scanPixels(small,20,2,2,12,1,1,packed);
    check(pixels && pixels[0]==60 && pixels[1]==70 && pixels[2]==80 && pixels[3]==255,
          "interpolate four channels at pixel centres");

    // A cropped or incorrectly strided read misses the right and bottom edges.
    constexpr int w=1440,h=3200,stride=w*4+64;
    std::vector<uint8_t> plane((h-1)*stride+w*4,0);
    for(int y:{0,1,h-2,h-1})for(int x:{0,1,w-2,w-1}){
        auto corner=plane.data()+y*stride+x*4;
        corner[0]=x>1?210:10;
        corner[1]=y>1?220:20;
        corner[3]=255;
    }
    pixels=tiles::scanPixels(plane.data(),plane.size(),w,h,stride,900,2000,packed);
    check(pixels && packed.size()==900*2000*4,"full size Android plane");
    for(int y:{0,1999})for(int x:{0,899}){
        auto corner=pixels+(y*900+x)*4;
        check(corner[0]==(x?210:10) && corner[1]==(y?220:20) && corner[3]==255,
              "all four corners survive scaling");
    }
    check(plane[(h-1)*stride+(w-1)*4]==210,"source plane retained");
}

int main() {
    projectionPixels();
    projectionBlur();
    ignoreNumberGrid();
    offlineTenTests();
    tintedLightning();
    narrowColorFrame();
    offsetColorFrame();
    coveredColorFrames();
    hiddenSpecials();
    customPatterns();
    trayColors();
    for(bool held:{false,true}){
        auto wood=customScan(held,false,15);
        check(wood.error.empty() && wood.trayY==880 && wood.hand.size()==size_t(held)
              && wood.cards.size()==(held?3:4),"wooden tray and occupied first slot");
    }
    check(customScan(true,false,16).error=="slot","wooden slot with a nonuniform centre");
    check(customScan(true,false,17).reason=="gap","wooden tray with a gap");
    check(customScan(false,false,18).error=="slot","brown overlay without wooden lip");
    auto padded=customScan(true,false,6);
    check(padded.left==56 && padded.playWidth==640 && padded.width==720 &&
          padded.cards.size()==3 && padded.cards[0].x==186 && padded.slots.size()==1 &&
          padded.slots[0].x==135,"side margins and original coordinates");
    auto shifted=customScan(true,false,3);
    check(shifted.error.empty() && shifted.hand.size()==1,"empty slot edge");
    auto occupied=customScan(true,false,4);
    check(occupied.error=="slot" && occupied.failedSlot==2 && occupied.cards.empty(),
          "reject nonuniform interior");
    auto gap=customScan(true,false,5);
    check(gap.error=="slot" && gap.reason=="gap" && gap.failedSlot==3 &&
          gap.filled==1 && gap.hand.empty(),"gap diagnostics without partial advice");
    check(customScan(false,false,7).cards.size()==6,"recover under verified lip");
    check(customScan(false,false,8).cards.size()==5,"unverified obstruction");
    for(int mode:{9,10,11}){
        const auto b=customScan(false,false,mode);
        check(b.error.empty() && b.cards.size()==5 &&
              std::abs(b.cards.back().y-600)<=1 && b.cards.back().face==b.cards[1].face,
              "align icons under an upper rim or fading shadow");
    }
    check(customScan(false,false,12).cards.size()==4,"unrelated banner stays excluded");
    const auto clear=customScan(false,false);
    for(int mode:{33,34}){
        auto covered=customScan(false,false,mode);
        check(covered.error.empty() && covered.patterns.size()==2 &&
              covered.cards[0].y==450 && std::equal(covered.patterns[1].begin(),
                covered.patterns[1].end(),clear.patterns[0].begin(),
                [](int a,int b){return std::abs(a-b)<=1;}),
              "an upper foot does not shift the sample or leave a green stripe");
        check(covered.quality[1]==(mode==33?tiles::SampleQuality::restored:tiles::SampleQuality::clear) &&
              (mode==33 || covered.patterns[1]==clear.patterns[0]),
              "only a complete copy can update the gallery, even if seen second");
        const auto json=tiles::serialize(covered);
        check(json.find(mode==33?"\"centered\":[1]":"\"centered\":[1,2]")!=std::string::npos,
              "export measured IDs without promoting a restored crop");
    }
    const auto odd=customScan(false,false,35);
    check(odd.error.empty() && odd.patterns.size()==2 && odd.cards[0].x==130 &&
          odd.cards[0].y==450,"fractional sample centre preserves click coordinates");
    const auto& pixels=odd.patterns[0];
    for(size_t i=0;i<pixels.size();i+=3)
        check(pixels[i]==pixels[pixels.size()-3-i],"centre both axes of an odd-sized backing");
    const auto reserve=customScan(false,false,13);
    check(reserve.cards.size()==5 && reserve.cards.back().reserve,"stationary reserve");
    check(customScan(false,false,14).error=="motion","flying tile in reserve area");
    auto rotating=customScan(false,false,1);
    check(rotating.cards.size()==5 && rotating.cards.back().marked,"recoloring frame");
    for(int mode:{22,23,24,26,28}){
        const auto colored=customScan(false,false,mode);
        int blue=0,plain=0,marked=0;
        for(const auto& c:colored.cards){
            if(c.marked)marked=c.face;
            else if(c.y==620 && c.x==130)blue=c.face;
            else if(c.y==620 && c.x==260)plain=c.face;
        }
        check(colored.error.empty() && colored.cards.size()==7 && marked && blue && plain,
              "recognize recoloring tile with enclosed light blue");
        check(blue!=plain && marked==(mode==23?plain:blue) && colored.patterns.size()==4,
              "keep blue artwork distinct from the backing");
    }
    for(int mode:{25,27}){
        const auto incomplete=customScan(false,false,mode);
        check(incomplete.error.empty() && incomplete.cards.size()==6 &&
              std::none_of(incomplete.cards.begin(),incomplete.cards.end(),[](const auto& c){return c.marked;}),
              "ignore an incomplete pale gold frame");
    }
    auto bolt=customScan(false,false,2);
    check(bolt.cards.size()==5 && bolt.cards.back().bolt && bolt.cards.back().timer==4,
          "lightning charge");
    auto timed=customScan(false,false,19);
    check(timed.cards.size()==5 && timed.cards.back().bolt && timed.cards.back().timer==2,
          "partly depleted lightning charge");
    auto pale=customScan(false,false,20);
    check(pale.cards.size()==5 && pale.cards.back().bolt,"lightning on cream with detached specks");
    for(int mode:{29,30,31,32}){
        auto tray=customScan(false,false,mode);
        check(tray.error.empty() && tray.hand.size()==1 && tray.slots.size()==1,
              "recognize full-border yellow tray tile");
        check(tray.slots.front().bolt==(mode==29 || mode==31),
              "full-border lightning versus ordinary yellow icon");
    }
    auto sample=customScan(false,false);
    auto first=reinterpret_cast<const uint8_t*>(sample.patterns.data());
    auto withBank=customScan(false,true,0,first,2*sizeof(tiles::Pattern));
    check(withBank.cards.size()==4 && withBank.patterns.size()==4,"extra references available for hidden tiles");
    check(customScan(false,false,0,first,1).error=="patterns","partial reference rejected");
    check(tiles::read(nullptr, 900, 1681).error == "size", "null buffer");
    check(tile_alloc(-1) == nullptr, "negative size");
    check(tile_alloc(96000001) == nullptr, "over limit");
    std::cout << "Native guards and pattern recognition passed\n";
}
