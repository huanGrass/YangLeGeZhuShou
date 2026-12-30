#pragma once
#include "ten_opening.hpp"
#include <algorithm>
#include <atomic>
#include <random>
#include <system_error>
#include <thread>

namespace ten {
// Bit k marks a vertical suffix summing to k for the current column span.
// A row above 10 discards all viable suffixes. Only recover the top edge
// and count cells when a suffix actually reaches 10.
inline int enumerate(const Grid& grid,Move* moves){
    int count=0;
    for(int l=0;l<10;++l){
        int sum[16]{},occupied[16]{};
        for(int r=l;r<10;++r){
            unsigned sums=0;
            for(int y=0;y<16;++y){
                const int d=grid[y*10+r];
                sum[y]+=d;
                occupied[y]+=d!=0;
                sums=(sums|1u)<<std::min(sum[y],11);
                if(!(sums&(1u<<10)) || !sum[y])continue;
                int top=y,n=occupied[y],total=sum[y];
                while(total<10){
                    --top;
                    n+=occupied[top];
                    total+=sum[top];
                }
                // Disallow empty borders so every removal occurs just once.
                bool left=false,right=false;
                for(int k=top;k<=y;++k){
                    left|=grid[k*10+l]!=0;
                    right|=grid[k*10+r]!=0;
                }
                if(left && right)
                    moves[count++]={top*10+l,y*10+r,n,(r-l+1)*(y-top+1)};
            }
        }
    }
    return count;
}

// Independent groups can be taken in any order. Prefer the next legal
// rectangle nearest to the previous one, keeping exactly the same score.
inline Route nearby(Grid grid,const Route& route){
    Route ordered{};
    bool used[80]{};
    int x=9,y=15;
    while(ordered.count<route.count){
        int best=-1,distance=10000;
        for(int i=0;i<route.count;++i){
            if(used[i])continue;
            auto m=route.steps[i];
            int dx=m.first%10+m.last%10-x,dy=m.first/10+m.last/10-y;
            int d=dx*dx+dy*dy;
            if(d<distance && possible(grid,m)){distance=d;best=i;}
        }
        if(best<0)return route;
        used[best]=true;
        auto m=route.steps[best];
        x=m.first%10+m.last%10;
        y=m.first/10+m.last/10;
        ordered.take(grid,m);
    }
    return ordered;
}

// Keep a small pool of complete, replayable plans. Rebuild a suffix or a
// neighbourhood of an existing plan. Skipping a removal can only increase
// later rectangle sums, so retain a later move only if it still totals 10.

inline Route search(const Grid& start,int iterations,Clock::time_point deadline,bool alternate,
                    const std::atomic<bool>* reached=nullptr){
    std::minstd_rand rng(alternate?293:173);
    auto random=[&](){return float(rng())/float(rng.max());};
    struct Candidate { Route route; Grid left; };
    std::array<Candidate,8> pool{};
    int size=0,remaining=0;
    for(auto v:start)remaining+=v!=0;
    Move options[55*16];
    for(int trial=0;trial<iterations;++trial){
        // Observe an opening solution after every repair. Amortize the
        // clock read across short trials, including a check after the seed.
        if(trial && ((reached && reached->load(std::memory_order_relaxed)) ||
                     ((trial==1 || trial%8==0) && Clock::now()>=deadline)))break;
        Grid grid=start;
        Route next{};
        if(size && random()<.99f){
            const auto& candidate=pool[random()<.25f ? 0 : rng()%size];
            const auto& seed=candidate.route;
            int prefix=int(seed.count*random()*.92f);
            // Prefer rebuilding near stranded digits. Bound the sampling
            // cost even when almost the entire board is clear.
            int pivot=0;
            for(int i=0;i<12;++i){
                pivot=rng()%160;
                if(candidate.left[pivot])break;
            }
            int x=pivot%10,y=pivot/10,radius=1+rng()%(alternate?3:4);
            bool local=random()<.96f;
            float keep=1-random()*random()*.04f;
            for(int i=0;i<seed.count;++i){
                auto m=seed.steps[i];
                int dx=(m.first%10+m.last%10)-2*x,dy=(m.first/10+m.last/10)-2*y;
                if(local ? dx*dx+dy*dy<4*radius*radius || random()>keep : i>=prefix)continue;
                if(possible(grid,m))next.take(grid,m);
            }
        }
        const float compact=random()*.95f, reward=random()*.4f;
        for(;;){
            int count=enumerate(grid,options);
            if(!count)break;
            int pick=0;
            float best=-1e6f;
            for(int i=0;i<count;++i){
                const auto& m=options[i];
                // Always include a deterministic, high immediate gain baseline.
                float value=trial==0 ? float(m.points*200-m.area) :
                    random()+compact/m.area+reward/m.points;
                // Pairs preserve scarce small digits for other groups. The
                // second search allows more competing triples and shorter repairs.
                if(trial)value+=(alternate?4.f:6.f)/m.points;
                if(value>best){best=value;pick=i;}
            }
            next.take(grid,options[pick]);
        }
        if(!next.count || next.score==remaining)return next;
        int pos=0;
        while(pos<size && !next.better(pool[pos].route))++pos;
        if(pos==int(pool.size()))continue;
        // Different orders often reach the same terminal board. Keep the
        // best representative and leave room to explore other endings.
        int end=0;
        while(end<size && pool[end].left!=grid)++end;
        if(end<pos)continue;
        if(end==size && size<int(pool.size()))++size;
        for(int i=std::min(end,size-1);i>pos;--i)pool[i]=pool[i-1];
        pool[pos]={next,grid};
    }
    return pool[0].route;
}

inline Route solve(const Grid& start,int iterations,int millis){
    return search(start,iterations,Clock::now()+std::chrono::milliseconds(millis),false);
}

// One additional worker at most. Keep the baseline running while an opening
// search tries a high target. On a partial board, spend both lanes on repairs.
inline Route live(const Grid& grid){
    const auto start=Clock::now();
    const int remaining=int(std::count_if(grid.begin(),grid.end(),[](uint8_t v){return v!=0;}));
    const bool full=remaining==int(grid.size());
    const auto stop=start+std::chrono::milliseconds(full?78:65);
    Route alternative{};
    std::atomic<bool> reached{false};
    std::thread worker;
    if(remaining>=24){
        try {
            worker=std::thread([&](){
                if(full)alternative=high::opening(grid,stop);
                if(alternative.score>=high::goal){
                    // The other thread reads the route only after join(). The
                    // flag just lets it stop early. Take any remaining legal moves.
                    reached.store(true,std::memory_order_relaxed);
                    Grid left=grid;
                    for(int j=0;j<alternative.count;j++)Route::clear(left,alternative.steps[j]);
                    Move moves[55*16];
                    while(enumerate(left,moves))alternative.take(left,moves[0]);
                    return;
                }
                if(Clock::now()<stop)alternative=search(grid,4000,stop,true);
            });
        } catch(const std::system_error&){
            // Low thread limits must not prevent a single search.
        }
    }
    const auto first=search(grid,4000,stop,false,&reached);
    if(worker.joinable())worker.join();
    return nearby(grid,alternative.better(first)?alternative:first);
}
}
