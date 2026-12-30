#pragma once
#include <array>
#include <cstdint>
#include <chrono>

namespace ten {
using Clock=std::chrono::steady_clock;
using Grid = std::array<uint8_t,160>;
struct Move {
    int first, last, points, area;
};
struct Route {
    std::array<Move,80> steps;
    int count=0, score=0, area=0;
    bool better(const Route& other) const {
        if(score!=other.score)return score>other.score;
        if(count!=other.count)return count<other.count;
        return area<other.area;
    }
    static void clear(Grid& grid,Move m){
        for(int y=m.first;y<=m.last;y+=10)
            for(int i=y;i<=y+m.last%10-m.first%10;++i)grid[i]=0;
    }
    void take(Grid& grid,Move m){
        clear(grid,m);
        steps[count++]=m;
        score+=m.points;
        area+=m.area;
    }
};

inline bool possible(const Grid& grid,Move m){
    int sum=0;
    for(int y=m.first;y<=m.last;y+=10)
        for(int i=y;i<=y+m.last%10-m.first%10;++i)sum+=grid[i];
    return sum==10;
}

}
