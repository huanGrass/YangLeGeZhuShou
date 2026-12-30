#include "tiles.h"
#include <cstdlib>
#include <cstring>
#include <sstream>

namespace tiles {
std::string serialize(const Board& b,bool offBoard) {
    std::ostringstream out;
    out<<"{\"error\":\""<<b.error<<"\",\"w\":"<<b.width<<",\"h\":"<<b.height
       <<",\"offBoard\":"<<(offBoard?"true":"false")
       <<",\"trayY\":"<<b.trayY<<",\"hand\":[";
    const auto list=[&](const std::vector<int>& v){
        for(size_t i=0;i<v.size();i++) out<<(i?",":"")<<v[i];
    };
    list(b.hand);
    out<<"],\"slots\":[";
    for(size_t i=0;i<b.slots.size();i++){
        const auto& c=b.slots[i];
        out<<(i?",":"")<<"["<<c.x<<","<<c.y<<","<<c.size<<"]";
    }
    // Compact fixed-width samples. The session aligns them with learned face IDs.
    out<<"],\"patterns\":\"";
    constexpr char hex[]="0123456789abcdef";
    for(const auto& pattern:b.patterns)
        for(auto v:pattern) out<<hex[v>>4]<<hex[v&15];
    out<<"\",\"centered\":[";
    bool firstCenter=true;
    for(size_t i=0;i<b.patterns.size();++i)if(b.quality[i]==SampleQuality::clear){
        out<<(firstCenter?"":",")<<i+1;
        firstCenter=false;
    }
    out<<"],\"cards\":[";
    for(size_t i=0;i<b.cards.size();i++){
        const auto& c=b.cards[i];
        out<<(i?",":"")<<"["<<c.x<<","<<c.y<<","<<c.size<<","<<c.face<<","<<0<<"]";
    }
    out<<"],\"left\":"<<b.left<<",\"playWidth\":"<<b.playWidth
       <<",\"trayWidth\":"<<b.trayWidth<<",\"limited\":"<<(b.limited?"true":"false")
       <<",\"failedSlot\":"<<b.failedSlot<<",\"reason\":\""<<b.reason<<"\""
       <<",\"found\":"<<b.found<<",\"filled\":"<<b.filled
       <<",\"pitch\":"<<b.pitch<<",\"buttons\":["<<b.buttons[0]<<","<<b.buttons[1]<<","<<b.buttons[2]
       <<"],\"buttonRects\":[";
    for(size_t k=0;k<b.buttonRects.size();++k){
        const auto& r=b.buttonRects[k];
        out<<(k?",":"")<<"["<<r[0]<<","<<r[1]<<","<<r[2]<<","<<r[3]<<"]";
    }
    out<<"],\"boltSlots\":[";
    for(size_t i=0;i<b.slots.size();++i)out<<(i?",":"")<<b.slots[i].bolt;
    out<<"],\"observed\":[";
    bool first=true;
    auto emit=[&](const Card& c){
        if(!first)out<<",";
        first=false;
        out<<"{\"x\":"<<c.x<<",\"y\":"<<c.y<<",\"face\":"<<c.face
           <<",\"parents\":[";
        list(c.parents);
        out<<"],\"reserve\":"<<(c.reserve?"true":"false")<<",\"blind\":"<<(c.blind?"true":"false")
           <<",\"marked\":"<<(c.marked?"true":"false");
        if(c.bolt)out<<",\"gold\":"<<c.timer;
        if(c.rimCount)out<<",\"rim\":{\"count\":"<<c.rimCount<<",\"dx\":"<<c.rimDx<<",\"confidence\":0.9}";
        if(!c.stack.empty())out<<",\"stack\":"<<c.stack;
        out<<"}";
    };
    for(auto& c:b.cards)emit(c);
    for(auto& c:b.hidden)emit(c);
    out<<"],\"unlinked\":[";
    first=true;
    for(auto& c:b.unlinked)emit(c);
    out<<"]";
    if(!b.theme.empty())out<<",\"theme\":\""<<b.theme<<"\"";
    out<<",\"order\":[";
    out<<"]}";
    return out.str();
}
}
uint8_t* tile_alloc(int32_t size){
    if(size<1 || size>96000000) return nullptr;
    return static_cast<uint8_t*>(std::malloc(size));
}
void tile_free(void* p){std::free(p);}
char* tile_scan(const uint8_t* rgba,int32_t w,int32_t h){
    return tile_scan_known(rgba,w,h,nullptr,0);
}
char* tile_scan_known(const uint8_t* rgba,int32_t w,int32_t h,const uint8_t* bank,int32_t bytes){
    try {
        auto b=tiles::read(rgba,w,h,bank,bytes);
        // The stateful rollout chooses the move after symbol alignment.
        // Preserve the original diagnostic for offline scans. Only the live
        // monitor treats a missing board without game features as waiting.
        const bool scene=(b.error=="tray" || b.error=="board" || b.error=="blank" || !b.theme.empty())
                         && !tiles::hasGameEvidence(rgba,b);
        auto s=tiles::serialize(b,scene);
        auto result=static_cast<char*>(std::malloc(s.size()+1));
        if(result) std::memcpy(result,s.c_str(),s.size()+1);
        return result;
    } catch (...) {return nullptr;}
}
