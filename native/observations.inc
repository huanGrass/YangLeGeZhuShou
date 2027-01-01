// Included inside tiles' image reader. All coordinates stay in the caller's
// image; normalization to a single pitch is done by the session adapter.
bool greenBolt(Color c){
    return c.r>=36&&c.r<=115&&c.g>=190&&c.b<=25;
}
bool rail(Color c){return c.r>=199&&c.g>=146&&c.b<=45;}
// Thin gold strokes can pick up blue from neighbouring pixels after
// downsampling. Verify the sides and blue panel independently.
bool softRail(Color c,int pitch){
    if(c.r>=199 && c.g>=146 && c.b<=120 && c.r-c.b>=110 && c.g-c.b>=78)return true;
    // Faded gold still has considerably less blue than red and green.
    if(c.r>=172 && c.g>=132 && c.b<=158 && c.r-c.b>=70 && c.g-c.b>=52 && c.r+8>=c.g)return true;
    // Narrow frames can blend with their dark outline. Keep the yellow
    // hue and reject the more orange foot when locating the lower edge.
    return pitch<=48 && c.r>=150 && c.g>=108 && c.r>=c.g && c.r-c.g<=58 &&
           c.r-c.b>=78 && c.g-c.b>=60;
}
// A resampled gold stroke may be barely brighter than the outline.
// Use these shades only when the symbol can be independently verified.
bool mutedRail(Color c){
    return c.r>=132 && c.g>=96 && c.r+4>=c.g && c.r-c.g<=62 &&
           c.r-c.b>=70 && c.g-c.b>=54;
}
bool skyBlue(Color c){return c.r>=202 && c.r<=237 && c.g>=227 && c.b>=237;}
enum class FrameCheck { Saturated, Soft, Known };
struct FramePoint {int x,y;};
bool frameRail(Color c,int p,FrameCheck check){
    if(check==FrameCheck::Saturated)return rail(c);
    return softRail(c,p) || (check==FrameCheck::Known && mutedRail(c));
}

// For saturated gold search from outside to avoid yellow artwork. For pale
// frames search from inside so an orange base or the next row cannot pull
// the sample away from the centre of the blue panel.
FramePoint markedCenter(const Image& im,int x,int y,int p,FrameCheck check){
    const bool soft=check!=FrameCheck::Saturated;
    auto distanceToRail=[&](int direction,bool side=false){
        int first=0,last=0;
        const bool halfTop=check==FrameCheck::Known && !side && direction<0;
        const int required=halfTop?6:side?10:12;
        const int nearEdge=p*(side?34:38)/100,farEdge=p*(side?60:56)/100;
        for(int offset=0;offset<=farEdge-nearEdge;++offset){
            const int d=soft?nearEdge+offset:farEdge-offset;
            int hits=0;
            for(int u=-7;u<=7;++u){
                const int along=u*p/20,across=direction*d;
                const auto c=side ? im.get(x+across,y+along) : im.get(x+along,y+across);
                hits+=frameRail(c,p,check);
            }
            if(hits>=required){
                if(!first)first=d;
                last=d;
            }else if(first)break;
        }
        return (first+last)*.5;
    };
    const double below=distanceToRail(1);
    if(check==FrameCheck::Known){
        // The panel is square. Use its measured width to locate the
        // centre even when no part of its top edge is visible.
        if(!below)return {};
        const double left=distanceToRail(-1,true),right=distanceToRail(1,true);
        if(left+right<.84*p || left+right>1.04*p || std::abs(left-right)>.20*p)return {};
        // The bottom run can end a few pixels early on one side.
        if(std::abs(left-right)>1)x+=int(std::round(.5*(right-left+1)));
        const double above=distanceToRail(-1);
        const double height=std::abs(above+below-left-right)<.04*p ? above+below : left+right;
        return {x,int(std::round(y+below+.5-.5*height))};
    }
    const double above=distanceToRail(-1);
    if(!above || !below || above+below<.84*p || above+below>1.04*p ||
       std::abs(above-below)>.13*p)return {};
    return {x,int(std::round(y+.5*(below-above+1)))};
}
// An upper neighbour can hide either half of the top rail. Require a
// green foot across the missing half with bright blue backing just below.
// A single shadow, stray gold pixels or a clipped corner are insufficient.
bool verifiedTop(const Image& im,int x,int y,int p){
    for(int side:{-1,1}){
        int gold=0,feet=0,blue=0;
        for(int u=1;u<=7;++u){
            const int sx=x+side*u*p/20;
            bool railHit=false,sky=false;
            int run=0,longest=0;
            for(int d=p*52/100;d>=p*34/100;--d){
                const auto c=im.get(sx,y-d);
                if(d>=p*42/100 && d<=p/2+1)railHit|=frameRail(c,p,FrameCheck::Known);
                const bool foot=c.b<50 && ((std::abs(c.r-114)<22 && std::abs(c.g-163)<25) ||
                                          (std::abs(c.r-68)<17 && std::abs(c.g-98)<20));
                run=foot?run+1:0;
                longest=max(longest,run);
                if(d<=p*40/100 && skyBlue(c))sky=true;
            }
            gold+=railHit;
            if(longest>=.045*p){++feet;blue+=sky;}
        }
        if(gold<6 && (feet<5 || blue<2))return false;
    }
    return true;
}

bool changeFrame(const Image& im,int x,int y,int p,FrameCheck check=FrameCheck::Saturated){
    const bool soft=check!=FrameCheck::Saturated;
    int sky=0,water=0;
    for(int u=-8;u<=8;u++)for(int v=-8;v<=8;v++){
        auto a=im.get(x+u*p/20,y+v*p/20);
        if(v<0 && skyBlue(a))sky++;
        if(v>0 && a.r>=128&&a.r<=172&&a.g>=189&&a.g<=231&&a.b>=203&&a.b<=243)water++;
    }
    if(sky<8 || water<8)return false;
    for(int edge=0;edge<4;++edge){
        if(edge==1 && check==FrameCheck::Known){
            if(!verifiedTop(im,x,y,p))return false;
            continue;
        }
        int good=0,shiny=0;
        bool startHit=false,endHit=false;
        for(int u=-7;u<=7;u++){
            bool hit=false,lightEdge=false;
            for(int d=4*p/10;d<=p/2+1;++d){
                int h=edge<2?u*p/20:((edge==2)?d:-d);
                int v=edge<2?((edge==0)?d:-d):u*p/20;
                auto a=im.get(x+h,y+v);
                if(soft){hit|=frameRail(a,p,check);continue;}
                if(rail(a) || (edge==1&&a.r>=55&&a.r<=160&&a.g>=79&&a.g<=179&&a.b<=46))hit=true;
                if(a.r>=204&&a.g>=191&&a.b<=149)lightEdge=true;
            }
            good+=hit;shiny+=hit||lightEdge;
            if(hit && u<=-5)startHit=true;
            if(hit && u>=5)endHit=true;
        }
        // Two adjacent tiles can supply the rails of a shifted candidate.
        // Require evidence at both ends of every pale edge.
        if(soft ? (good<11 || !startHit || !endHit) : (good<9 && (good<6 || shiny<11)))return false;
    }
    return true;
}

// Recognize the rule icon by its narrow tips, offset arms and wide middle.
// It is the only image assigned the reserved planner value 17.
bool boltShape(const std::vector<int>& pixels,int stride,int left,int top,int w,int h){
    // Only sample this component. Resampled cream backgrounds can contain
    // detached yellow specks inside the bounding box.
    int count[5]{},sum[5]{},total=int(pixels.size()),rows[]={9,33,50,65,90};
    for(int pixel:pixels){
        int x=pixel%stride-left,y=pixel/stride-top;
        for(int i=0;i<5;i++)if(y==(rows[i]*h+50)/100){count[i]++;sum[i]+=x;}
    }
    if(total<w*h*.23||total>w*h*.53||count[0]>.45*w||count[2]<.69*w||count[4]>.45*w)return false;
    for(int n:count)if(!n)return false;
    auto mean=[&](int i){return double(sum[i])/count[i]/w;};
    return mean(0)>mean(1)+.10 && mean(3)>mean(4)+.10 && mean(1)<.44 && mean(3)>.54;
}
bool depletedBolt(Color c){
    return c.r>=38&&c.r<=70&&std::abs(c.r-c.g)<=8&&std::abs(c.r-c.b)<=8;
}
int boltTimer(const Image& im,int x,int y,int p){
    int rows=0,base=0,spent=0;
    for(int i=-20;i<=20;i++){
        int bright=0,matched=0;
        for(int j:{-40,-37,-34,34,37,40}){
            Color c=im.get(x+j*p/100,y+i*p/50);
            bright+=greenBolt(c)&&c.g>=212;
            spent+=depletedBolt(c);
            matched+=greenBolt(c)||light(c)||(c.r>=235&&c.g>=177&&c.g<=232&&c.b>=60&&c.b<=130);
        }
        rows+=bright>=4;base+=matched;
    }
    // The depleted part is dark grey. Require a visible green charge first.
    if(rows>=3)base+=spent;
    return base<145?-1:(rows*4+20)/41;
}

// Some captures lift red and blue in the charge (e.g. #81fc4b). Only
// recover a verified bolt silhouette with a bounded, bottom-filled meter.
int tintedBoltTimer(const Image& im,int x,int y,int p){
    auto green=[](Color c){
        return c.b>25 && c.b<=96 && c.g>=220 && c.g-c.r>=95 &&
               c.r-c.b>=32 && c.r-c.b<=85;
    };
    int rows=0,spent=0,last=-1;
    for(int i=-20;i<=20;++i){
        const int py=y+i*p/50;
        int bright=0,grey=0;
        for(int j:{-36,-30,30,36}){
            const auto c=im.get(x+j*p/100,py);
            bright+=green(c);
            grey+=depletedBolt(c);
        }
        if(bright==4 && !green(im.get(x-p/2,py)) && !green(im.get(x+p/2,py))){
            ++rows;
            last=i;
        }else if(!rows && grey==4)++spent;
    }
    // Allow a few resampled rows at the rim and the grey/green boundary.
    if(rows<6 || rows+spent<36 || last<18)return -1;
    return (rows*4+20)/41;
}
int knownMarkedFace(const Board& b,const Image& im,int x,int y);

bool addSpecial(Board& b,const Image& im,Rect tr,int top,int bottom,int p,
                std::vector<std::pair<int,int>>& lowerRails,std::set<int>& boltFaces){
    auto tileAt=[&](int x,int y){
        return std::find_if(b.cards.begin(),b.cards.end(),[&](const Card& c){
            return std::abs(x-c.x)<.48*p && std::abs(y-c.y)<.48*p;
        });
    };
    auto add=[&](int x,int y,bool marked,int timer,int sampleY){
        if(x<p*.44 || x>im.w-p*.44 || y<top || y>bottom)return true;
        auto hit=tileAt(x,y);
        if(hit!=b.cards.end() && (hit->marked || hit->bolt))return true;
        // After payout the cream backing also passes the ordinary detector.
        // Keep its sample for corner matching, but remember what it represents.
        if(!marked && hit!=b.cards.end() && hit->face)boltFaces.insert(hit->face);
        int f=0;
        if(marked){
            const auto icon=sampleMarked(im,x,sampleY,p);
            f=identify(b,icon);
            if(!f){
                // Nearby samples may confirm a borderline centre match.
                // Never learn from an offset or switch to a distinct symbol.
                f=knownMarkedFace(b,im,x,sampleY);
                if(!f || distance(b.patterns[f-1].data(),icon.data())>=uncertainLimit)return false;
            }
        }
        Card c{x,y,p,f};
        c.marked=marked;c.bolt=!marked;c.timer=timer;
        c.reserve=tr.y-y<.155*tr.w && std::abs(x-im.w/2)<.16*tr.w;
        if(hit!=b.cards.end())*hit=c;
        else b.cards.push_back(c);
        return true;
    };
    // A horizontal gold rail and the blue halves distinguish the recoloring
    // frame from ordinary yellow artwork. Adjacent rows can hide its foot.
    std::vector<std::pair<int,int>> partialFrames,softFrames;
    for(int y=top;y<bottom;++y){
        int start=0,softStart=0,baseStart=0;
        for(int x=0;x<im.w;++x){
            const auto c=im.get(x,y);
            if(!softRail(c,p)){
                const int span=x-softStart;
                if(span>=.74*p && span<1.07*p && start>softStart)
                    softFrames.emplace_back((x+softStart)/2,y+int(std::round(.46*p)));
                softStart=x+1;
                if(!mutedRail(c)){
                    const int width=x-baseStart;
                    if(width>=.74*p && width<1.07*p)
                        lowerRails.emplace_back((x+baseStart)/2,y-int(std::round(.46*p)));
                    baseStart=x+1;
                }
            }
            if(rail(c))continue;
            int length=x-start;
            if(length>=.74*p&&length<1.07*p){
                int cx=(x+start)/2;
                for(double shift:{-.54,-.45,.45}){
                    int cy=y+int(std::round(shift*p));
                    if(!changeFrame(im,cx,cy,p))continue;
                    const int sampleY=markedCenter(im,cx,cy,p,FrameCheck::Saturated).y;
                    if(!sampleY)partialFrames.emplace_back(cx,cy);
                    else if(!add(cx,cy,true,0,sampleY))return false;
                }
            }
            start=x+1;
        }
    }
    // A nearby tile's rail can look like the edge of a partially covered
    // frame. Only consider such candidates after matching complete frames.
    for(auto [x,y]:partialFrames)if(!add(x,y,true,0,y))return false;
    // Never replace a card already found by the standard detector.
    for(const auto& candidate:softFrames){
        const int x=candidate.first;
        const int cy=markedCenter(im,x,candidate.second,p,FrameCheck::Soft).y;
        if(!cy || cy>bottom || !changeFrame(im,x,cy,p,FrameCheck::Soft))continue;
        if(std::any_of(b.cards.begin(),b.cards.end(),[&](const Card& c){
            return std::abs(x-c.x)<.48*p && std::abs(cy-c.y)<.48*p;
        }))continue;
        if(!add(x,cy,true,0,cy))return false;
    }
    auto bolts=components(im,top,min(im.h,tr.y+tr.h),true);
    for(auto box:bolts){
        int x=box.x+int(box.w*.53),y=box.y+int(box.h*.49);
        if(y>=tr.y)continue;
        int s=p;
        for(const auto& c:b.cards)if(c.reserve && std::abs(c.x-x)<.15*p && std::abs(c.y-y)<.15*p){
            s=c.size;
            break;
        }
        if(box.w<.30*s||box.w>.51*s||box.h<.51*s||box.h>.76*s)continue;
        int timer=boltTimer(im,x,y,s);
        // The wider palette must never relabel an existing ordinary tile.
        if(timer<0 && tileAt(x,y)==b.cards.end())timer=tintedBoltTimer(im,x,y,s);
        if(timer>=0&&!add(x,y,false,timer,y))return false;
    }
    return true;
}

// Rounding the thin rim can move the artwork one pixel off centre. If
// the centre misses, require agreement from at least two nearby samples.
// A competing match at any tested offset makes the symbol ambiguous.
int knownMarkedFace(const Board& b,const Image& im,int x,int y){
    int face=0,hits=0;
    for(auto [dx,dy]:{FramePoint{0,0},{-1,0},{1,0},{0,-1},{0,1}}){
        const auto icon=sampleMarked(im,x+dx,y+dy,b.pitch);
        if(!hasDetail(icon))return 0;
        for(int i=0;i<int(b.patterns.size());++i){
            if(distance(b.patterns[i].data(),icon.data())>=sameLimit)continue;
            if(face && face!=i+1)return 0;
            face=i+1;
            ++hits;
        }
        if(!dx && !dy && face)return face;
    }
    return hits>=2?face:0;
}

// Recover only after full faces and saved templates have been aligned.
// Never move a verified tile, promote a covered neighbour or learn a new
// symbol from a partial frame.
void recoverKnownFrames(Board& b,const Image& im,int top,const std::vector<std::pair<int,int>>& lowerRails){
    const int p=b.pitch;
    for(const auto& candidate:lowerRails){
        const auto center=markedCenter(im,candidate.first,candidate.second,p,FrameCheck::Known);
        const int x=center.x,cy=center.y;
        if(x<p/2 || x>im.w-p/2)continue;
        if(cy<top || (b.trayY-cy<.155*b.trayWidth && std::abs(x-im.w/2)<.16*b.trayWidth))continue;
        if(std::any_of(b.cards.begin(),b.cards.end(),[&](const Card& c){
            return std::abs(x-c.x)<.85*p && std::abs(cy-c.y)<.85*p;
        }))continue;
        if(!changeFrame(im,x,cy,p,FrameCheck::Known))continue;
        const int face=knownMarkedFace(b,im,x,cy);
        if(!face)continue;
        b.cards.push_back({x,cy,p,face});
        b.cards.back().marked=true;
    }
}

struct Strip {double center;bool bolt;};
std::vector<Strip> strips(const Image& im,int x,int y,double unit,int dx,int dy){
    std::vector<Strip> pieces;
    int r=int(std::round(2*unit));
    const int start=int(std::round(3.6*unit)),end=int(std::round(23*unit));
    std::vector<int> kind(end),seam(end);
    int limit=start;
    for(int i=start;i<end;i++){
        int grey=0,green=0,blue=0;
        int px=x+dx*i,py=y+dy*i;
        if(px<0||py<0||px>=im.w||py>=im.h)break;
        for(int j=-r;j<=r;++j){
            Color c=im.get(px+dy*j,py+dx*j);
            grey+=std::abs(c.r-147)<=18&&std::abs(c.g-153)<=18&&std::abs(c.b-123)<=18;
            green+=std::abs(c.r-43)<=20&&std::abs(c.g-153)<=26&&c.b<=22;
            blue+=c.b>62&&c.b-c.r>43&&c.b-c.g>31;
        }
        kind[i]=grey>.67*(2*r+1)?1:green>.67*(2*r+1)?2:0;
        seam[i]=blue>.47*(2*r+1);
        limit=i+1;
    }
    for(int i=start;i<limit;){
        int begin=i,k=kind[i++];
        while(i<limit && kind[i]==k)i++;
        if(!k || i-begin<(k==2?.19:.30)*unit)continue;
        if(k==2&&std::none_of(seam.begin()+i,seam.begin()+min(limit,i+int(std::round(unit))),[](int a){return a;}))continue;
        double center=(begin+i-1)/(2*unit),expected=4.5+pieces.size();
        if(center<expected-.76)continue;
        if(i-begin>1.04*unit||std::abs(center-expected)>.76)break;
        if(!pieces.empty() && std::abs(center-pieces.back().center-1)>=.40)break;
        if((limit-1)/unit<center+.68)return {};
        pieces.push_back({center,k==2});
    }
    return pieces;
}
bool striped(const Image& im,const Card& c) {
    const int p=c.size;
    for(auto [dx,dy]:{std::pair<int,int>{1,0},{-1,0},{0,1},{0,-1}}){
        int begin=-1,previous=-1;
        for(int i=int(.44*p);i<=int(.87*p);i++){
            int hits=0,half=int(p*.29);
            for(int j=-half;j<half;++j){
                auto a=im.get(c.x+i*dx+j*dy,c.y+i*dy+j*dx);
                int tol=im.w<700?15:7;
                hits+=std::abs(a.r-147)<=tol && std::abs(a.g-153)<=tol && std::abs(a.b-123)<=tol;
            }
            if(hits>=1.8*half && i<int(.87*p)){
                if(begin<0)begin=i;
            }else if(begin>=0){
                if(i-begin>=max(2,int(.045*p))){
                    if(previous>=0 && std::abs(begin-previous-p/8.)<max(1.3,p*.025))return true;
                    previous=begin;
                }
                begin=-1;
            }
        }
    }
    return false;
}
int measuredRim(const Image& im,const Card& c,int dx){
    const double unit=c.size/8.;
    const int h=int(std::round(.27*c.size));
    int i=int(c.size*.4),bound=min(int(c.size*2.97),dx>0?im.w-c.x:c.x+1);
    std::vector<double> centers;
    while(i<bound){
        int start=i;
        for(;i<bound;++i){
            int hit=0;
            for(int j=-h;j<h;++j)hit+=dark(im.get(c.x+i*dx,c.y+j));
            if(hit<=1.4*h)break;
        }
        int width=i-start;
        ++i;
        if(width<.30*unit)continue;
        double center=start+(width-1)*.5;
        if(centers.empty() && std::abs(center-4.5*unit)>.43*unit)continue;
        if(width>1.02*unit)return 0;
        if(!centers.empty() && std::abs((center-centers.back())/unit-1)>.28){
            if(center-centers.back()<1.80*unit)return 0;
            break;
        }
        centers.push_back(center);
    }
    if(centers.size()<2 || bound-1<centers.back()+1.25*unit)return 0;
    double residual=0;
    for(size_t j=1;j<centers.size();++j)
        residual+=std::abs((centers[j]-centers[j-1])/unit-1);
    if(residual>.20*(centers.size()-1))return 0;
    return 1+int(centers.size());
}
void stackInfo(const Image& im,Card& c){
    if(c.reserve)return;
    int left=measuredRim(im,c,-1),right=measuredRim(im,c,1);
    if(bool(left)!=bool(right)){
        c.rimCount=left?left:right;
        c.rimDx=left?-1:1;
    }
    c.blind=c.rimCount>0 || striped(im,c);
    if(!c.blind)return;
    using Point=std::pair<int,int>;
    const double unit=c.size/8.;
    int longest=0;
    bool tied=false;
    std::vector<Point> best;
    std::vector<int> bolts;
    for(auto [dx,dy]:{Point{1,0},{-1,0},{0,1},{0,-1}}){
        auto run=strips(im,c.x,c.y,unit,dx,dy);
        if(run.empty())continue;
        int x=int(run.size())*dx,y=int(run.size())*dy;
        int xx=c.x+int(std::round(x*unit)),yy=c.y+int(std::round(y*unit));
        auto a=strips(im,xx,yy,unit,dy,dx),d=strips(im,xx,yy,unit,-dy,-dx);
        if(!a.empty()&&!d.empty())continue;
        int u=a.empty()?-dy:dy,v=a.empty()?-dx:dx;
        int n=int(run.size()),count=n+int(a.size()+d.size());
        if(count<2||count<longest)continue;
        if(count==longest){tied=true;continue;}
        tied=false;longest=count;
        best={{0,0}};bolts.clear();
        run.insert(run.end(),a.begin(),a.end());run.insert(run.end(),d.begin(),d.end());
        for(int i=1;i<=count;++i){
            best.push_back(i<=n?Point{i*dx,i*dy}:Point{x+u*(i-n),y+v*(i-n)});
            if(run[i-1].bolt)bolts.push_back(i+1);
        }
    }
    if(tied||longest<2)return;
    std::ostringstream out;
    out<<"{\"path\":[";
    for(int i=0;i<=longest;++i)out<<(i?",":"")<<"["<<best[i].first<<","<<best[i].second<<"]";
    out<<"],\"remaining\":"<<longest+1<<",\"bolts\":[";
    for(size_t i=0;i<bolts.size();++i)out<<(i?",":"")<<bolts[i];
    out<<"]}";c.stack=out.str();

}


int buttonColor(Color c){
    if(c.r<70&&c.g>130&&c.g<195&&c.b>218)return 1;
    if(c.r<45&&c.g>60&&c.g<103&&c.b>101&&c.b<154)return 0;
    return -1;
}

int button(const Image& im,int k) {
    int bright=0,dim=0;
    int cx=int(im.w*(.21+.29*k));
    for(int x=-10;x<=10;++x)for(int y=0;y<14;++y){
        int color=buttonColor(im.get(cx+x*im.w/140,im.h-(7+y)*im.w/140));
        bright+=color==1;
        dim+=color==0;
    }
    return bright>73?1:dim>73?0:-1;
}

// The phone's bottom inset can move the whole row. Look below the detected
// tray for the wide blue face, excluding the icon, plus badge and shadow.
void locateButton(const Image& im,Rect tr,int k,Board& board){
    const int step=max(1,im.w/320),cx=int(im.w*(.21+.29*k)),span=im.w*12/100;
    const int end=min(im.h,tr.y+im.w*55/100);
    int l=im.w,r=0,t=im.h,b=0,rows=0,bright=0,dim=0;
    for(int y=tr.y+tr.h;y<end;y+=step){
        int x0=im.w,x1=0,on=0,off=0;
        for(int x=cx-span;x<=cx+span;x+=step){
            const int state=buttonColor(im.get(x,y));
            if(state<0)continue;
            x0=min(x0,x);x1=x;on+=state==1;off+=state==0;
        }
        if(x1-x0<.117*im.w || (on+off)*step<.028*im.w)continue;
        // A thin antialiased line below an active button can match the
        // disabled colour. Keep it out of the face bounds.
        if(rows*step>.07*im.w && (bright>dim)!=(on>off))continue;
        l=min(l,x0);r=max(r,x1);t=min(t,y);b=y;
        ++rows;bright+=on;dim+=off;
    }
    const int w=r-l+step,h=b-t+step;
    if(w<.15*im.w || w>.211*im.w || h<.09*im.w || h>.15*im.w ||
       rows*step<.70*h || std::abs((l+r)/2-cx)>.024*im.w ||
       max(bright,dim)<2*min(bright,dim)){
        // Retain the previous state probe for tracking. No outline on a guess.
        board.buttons[k]=button(im,k);
        return;
    }
    const int edge=int(std::round(.005*im.w)),foot=int(std::round(.014*im.w));
    board.buttons[k]=bright>dim?1:0;
    if(t+h+foot<=im.h)
        board.buttonRects[k]={board.left+l-edge,t-edge,w+2*edge,h+edge+foot};
}

// A low-resolution tie is checked against the original pixels, using the
// same 12 x 12 interior of an exposed quarter as the snapshot reader.
using Patch=std::array<int,12*12*3>;
Patch quarter(const Image& im,double x,double y,int size,double shade) {
    Patch out{};
    const double step=size/32.;
    for(int j=0;j<12;++j)for(int i=0;i<12;++i){
        int rgb[3]{};
        for(double dy:{.18,.50,.82})for(double dx:{.18,.50,.82}){
            auto c=im.get(int(x+(i+dx)*step),int(y+(j+dy)*step));
            rgb[0]+=c.r;rgb[1]+=c.g;rgb[2]+=c.b;
        }
        for(int t=0;t<3;t++)out[(j*12+i)*3+t]=int(std::round(rgb[t]*shade/9.));
    }
    return out;
}
struct TemplatePatch { int face,quad;Patch pixels; };
// Identify the *inside* corner of a shaded lightning tile. The green field
// and the yellow stroke have almost equal luminance. A contrast-only gate
// discards these patches. Never infer a tile from green alone.
int shadedBoltQuarter(const Image& im,int right,int bottom,int pitch){
    int green=0,yellow=0,rows=0,cols=0;
    int xs=0,ys=0,x0=16,x1=-1,y0=16,y1=-1;
    for(int y=1;y<15;++y)for(int x=1;x<15;++x){
        const Color c=im.get(right-int(std::round((15.5-x)*pitch/32)),
                             bottom-int(std::round((15.5-y)*pitch/32)));
        if(c.g>=110 && c.g<=167 && c.r>=16 && c.r<=73 && c.b<=26 && c.g-c.r>=72)
            ++green;
        if(c.r<126 || c.r>166 || c.g<115 || c.g>165 || c.b>87 ||
           c.r-c.b<55 || c.g-c.b<46 || std::abs(c.r-c.g)>32)continue;
        ++yellow;xs+=x;ys+=y;
        x0=min(x0,x);x1=max(x1,x);y0=min(y0,y);y1=max(y1,y);
        rows|=1<<y;cols|=1<<x;
    }
    if(green<100 || green+yellow<147 || yellow<7 || yellow>87 ||
       (rows&(rows-1))==0 || (cols&(cols-1))==0)return -1;
    // A solid square can touch both centre lines at some sampling scales.
    // Require a tapered or slanted stroke for broad yellow regions.
    const int width=x1-x0+1,height=y1-y0+1;
    if(width>=5 && height>=5 && yellow*20>=19*width*height)return -1;
    // The symbol is centred. A valid quarter has its stroke near one
    // vertical edge and extending to the horizontal centre of the tile.
    bool left=xs>=10*yellow && x1>=13 && x0>=5;
    bool rightHalf=xs<=5*yellow && x0<=2 && x1<=10;
    bool upper=ys>=9*yellow && y1>=13;
    bool lower=ys<=6*yellow && y0<=2;
    if(!(left||rightHalf) || !(upper||lower))return -1;
    return int(rightHalf)+2*int(lower);
}

// Normalize only the blue backing of a dim, rotating tile for comparison
// against the player's own icons. Keep the raw match for ordinary tiles.
bool shadedFrame(Color c) {
    return c.r>=72 && c.r<=143 && c.g>=106 && c.g<=157 &&
           c.b>=116 && c.b<=163 && c.b-c.r>=9 && c.b+3>=c.g;
}

std::vector<TemplatePatch> referenceCorners(const Board& b,const Image& im){
    std::vector<TemplatePatch> refs;
    std::set<int> saved;
    for(auto group:{&b.cards,&b.slots})for(auto& c:*group){
        if(c.bolt||c.marked||!saved.insert(c.face).second)continue;
        for(int q=0;q<4;q++){
            auto img=quarter(im,c.x+(q%2*16-14)*c.size/32.,c.y+(q/2*16-14)*c.size/32.,c.size,.60);
            refs.push_back({c.face,q,img});
        }
    }
    return refs;
}
// A single straight strip along a border may come from a neighbour.
// Require ink in more than one row and column.
struct CornerInk {
    int count=0,rows=0,cols=0;
    void add(int x,int y,double signal,int contrast=30){
        if(signal<=3*contrast*contrast)return;
        ++count;rows|=1<<y;cols|=1<<x;
    }
    bool detailed(int minimum=4)const{
        return count>=minimum && (rows&(rows-1)) && (cols&(cols-1));
    }
};
// A nearly blank quarter can match a patch of background on any tile.
// Require variation within the template, not just a low matching error.
bool informativeCorner(const Pattern& ref,int quad,int start){
    double variance=0;
    const int count=6*(7-start);
    for(int c=0;c<3;++c){
        double sum=0,squares=0;
        for(int y=start;y<=6;++y)for(int x=1;x<=6;++x){
            const double v=.60*ref[((quad/2*8+y)*16+quad%2*8+x)*3+c];
            sum+=v;squares+=v*v;
        }
        variance+=squares/count-(sum/count)*(sum/count);
    }
    if(variance<3*10*10)return false;
    CornerInk ink;
    for(int y=start;y<=6;++y)for(int x=1;x<=6;++x){
        auto c=ref.data()+((quad/2*8+y)*16+quad%2*8+x)*3;
        const double r=c[0]*.60-147,g=c[1]*.60-153,b=c[2]*.60-123;
        ink.add(x,y,r*r+g*g+b*b,18);
    }
    return ink.detailed();
}
// A covered tile casts a darker green foot than a selectable tile.
// Check for a narrow band across the cell, with an edge on both sides
// vertically. An isolated green detail in a custom icon is insufficient.
bool dimFootAbove(const Image& im,int cx,int top,int pitch){
    auto line=[&](double dy){
        int count=0;
        const int y=top+int(std::round(dy*pitch));
        for(int k=-4;k<=4;k++){
            const auto c=im.get(cx+int(std::round(k*.04*pitch)),y);
            count+=std::abs(c.r-68)<17 && std::abs(c.g-98)<20 && c.b<35;
        }
        return count;
    };
    return line(.045)>=8 && (line(.025)>=7 || line(.065)>=7) &&
           line(-.04)<=3 && line(.13)<=3;
}
// Some icons leave the middle of a quadrant empty. Include the strip
// nearest the tile centre but exclude the outer border. A uniform patch
// or a straight seam alone cannot establish an identity or orientation.
struct EdgeFit {
    double best=99,second=99;
    int face=0,quad=0,support=0;
    bool distinct(bool trimLip)const{
        if(!face)return false;
        // A covered edge can leave just three ink cells in an L-shape.
        // Require an even closer match and a larger lead over alternatives.
        if(support==3 && trimLip && quad>=2)return best<=7 && second-best>=9;
        if(support<4 || best>8)return false;
        return second-best>=6 || (support>=6 && second-best>=5 && second>2*best);
    }
};
EdgeFit innerEdge(const Board& b,const Image& im,double right,double bottom,double unit,bool trimLip){
    EdgeFit fit;
    const double step=.86*unit/8.;
    constexpr int area=7*7*3;
    constexpr int bg[]={147,153,123};
    for(int q=0;q<4;++q){
        const int sx=1+7*(q%2),sy=1+7*(q/2);
        const int cut=(trimLip && q>=2)?2:0;
        std::array<double,maxPatterns> costs;
        std::array<int,maxPatterns> evidence{};
        costs.fill(99);
        for(double dx:{-.25,0.,.25})for(double dy:{-.25,0.,.25}){
            std::array<double,area> patch;
            int k=0;
            CornerInk ink;
            for(int y=sy+cut;y<sy+7;++y)for(int x=sx;x<sx+7;++x){
                const double rx=right-(q%2)*unit+(x-7.5+dx)*step;
                const double ry=bottom-(q/2)*unit+(y-7.5+dy)*step;
                int sum[3]{};
                for(double u:{-.375,-.125,.125,.375})for(double v:{-.375,-.125,.125,.375}){
                    const auto c=im.get(int(rx+u*step),int(ry+v*step));
                    sum[0]+=c.r;sum[1]+=c.g;sum[2]+=c.b;
                }
                double signal=0;
                for(int t=0;t<3;++t){
                    const double value=sum[t]/16.;
                    patch[k++]=value;
                    const double d=value-bg[t];
                    signal+=d*d;
                }
                ink.add(x,y,signal);
            }
            for(size_t id=0;id<b.patterns.size();++id){
                const auto& ref=b.patterns[id];
                double error=0;
                k=0;
                for(int y=sy+cut;y<sy+7;++y)for(int x=sx;x<sx+7;++x)for(int t=0;t<3;++t){
                    const double d=patch[k++]-ref[(16*y+x)*3+t]*.60;
                    error+=d*d;
                }
                const double rms=std::sqrt(error/k);
                if(rms<costs[id]){
                    costs[id]=rms;
                    evidence[id]=ink.detailed(3)?ink.count:0;
                }
            }
        }
        for(int id=0;id<int(b.patterns.size());++id){
            if(costs[id]<fit.best){
                fit.second=fit.best;fit.best=costs[id];fit.face=id+1;fit.quad=q;
                fit.support=evidence[id];
            }else fit.second=min(fit.second,costs[id]);
        }
    }
    return fit;
}
struct CornerFit {
    int id=-1,q=-1;
    double cost=99,other=99,signal=0,peak=0;
    int edge=0;double raw=99;double fresh=-1;
    bool valid() const{return (raw<=14 && (other-cost>=.85 || (fresh>=0 && fresh<7)) && signal>=3.5 && edge>=2 && raw<signal*.46) ||
            (raw<17 && edge>=3 && fresh>=0 && (fresh<6 || (fresh<6.8 && signal>40)) && signal>=18);}
    bool strong() const{return signal>=3.5 && edge>=2 && ((fresh>=0 && fresh<7 && raw<13) ||
            (raw<=12.25 && (other-cost>=1.65 || (raw<7.5 && other-cost>=.85 && peak<27)) &&
             raw<signal*.38 && (peak<45 || (other-cost>=10 && raw<signal*.2)) ));}
};

struct CornerModel {
    // Pack the seven inner rows and columns together. Keep four
    // orientations separate so a match identifies the tile centre too.
    using Patch=std::array<float,148>;
    const Board& b;
    const Image& im;
    double unit;
    std::array<std::vector<Patch>,4> refs;
    CornerModel(const Board& board,const Image& image,double u):b(board),im(image),unit(u){
        for(int q=0;q<4;++q)for(const auto& ref:b.patterns){
            auto& dst=refs[q].emplace_back();
            int k=0;
            for(int y=1+(q/2)*7;y<8+(q/2)*7;y++)
                for(int x=1+(q%2)*7;x<8+(q%2)*7;x++)for(int t=0;t<3;t++)
                    dst[k++]=.60f*ref[(y*16+x)*3+t];
        }
    }
    // The same background must be used for the initial comparison, the
    // subpixel refinement and the check against a bright copy on screen.
    Color pixel(int x,int y,bool normalize)const{
        const auto c=im.get(x,y);
        return normalize && shadedFrame(c)?Color{147,153,123}:c;
    }
    int side(double right,double bottom,int dx)const{
        int count=0;
        for(int k=2;k<=8;++k){
            int y=int(bottom-unit*k/10.);
            bool found=false;
            int l=int(right-(dx?0:unit));
            for(int d=-int(.095*unit);d<=int(.095*unit);++d){
                auto c=im.get(l+d,y);
                if((c.r<86 && c.g<97 && c.b<73) ||
                       (unit<28 && c.r<109 && c.g<116 && c.b<92)){found=true;break;}
            }
            count+=found;
        }
        return count;
    }
    // Confirm borderline hits using the original pixels of a bright tile
    // of the same size. Exclude the top lip and retain the inner stroke.
    double checkFull(int face,int q,double x,double y,bool trim,bool normalize) const {
        for(const auto& c:b.cards)if(c.face==face && !c.bolt && !c.reserve && !c.marked){
            double score=1e8;
            const int first=q>=2 && trim?4:0;
            int ax=int(std::round(x)),ay=int(std::round(y));
            // Upper fragments may be crossed by the foot of the tile above.
            int end=q<2?9:11;
            int den=3*(end-first)*11;
            for(int dy=-3;dy<=3;dy++)for(int dx=-3;dx<=3;dx++){
                double sum=0;
                for(int j=first;j<end && sum<score;++j)for(int i=0;i<11;++i){
                    int u=int(std::floor((q%2?1:-1)*(i+.5)*unit*.079));
                    int v=int(std::floor((q/2?1:-1)*(j+.5)*unit*.079));
                    auto a=pixel(ax+u,ay+v,normalize),b=im.get(c.x+dx+u,c.y+dy+v);
                    double r=a.r-.6*b.r,g=a.g-.6*b.g,l=a.b-.6*b.b;
                    sum+=r*r+g*g+l*l;
                }
                score=min(score,sum);
            }
            return std::sqrt(score/den);
        }
        return -1;
    }
    // Recheck an uncertain corner with the same fractional pixel weights
    // used when learning a full tile. Using the image integral avoids
    // resampling every template or touching pixels behind the occluder.
    void refine(CornerFit& fit,double right,double bottom,bool trim,bool normalize)const{
        const int q=fit.q, skip=q>=2 && trim?3:0;
        if(unit>84 || unit<12)return;
        const double step=.86*unit/8;
        const double x=right-(q%2?unit:0),y=bottom-(q/2?unit:0);
        const double left=std::round(x)-(q%2?0:7)*step,top=std::round(y)-(q/2?0:7)*step+skip*step;
        const int x0=int(std::floor(left))-4,y0=int(std::floor(top))-4;
        const int w=10+int(7*step),h=10+int((7-skip)*step);
        int integral[76][76][3];
        for(int i=0;i<=w;i++)for(int t=0;t<3;t++)integral[0][i][t]=0;
        for(int j=0;j<h;j++){
            int running[3]{};
            for(int t=0;t<3;t++)integral[j+1][0][t]=0;
            for(int i=0;i<w;i++){
                auto c=pixel(x0+i,y0+j,normalize);
                running[0]+=c.r;running[1]+=c.g;running[2]+=c.b;
                for(int t=0;t<3;t++)integral[j+1][i+1][t]=integral[j][i+1][t]+running[t];
            }
        }
        auto vertex=[&](double x,double y,double* rgb){
            int i=int(x),j=int(y);double a=x-i,b=y-j;
            for(int t=0;t<3;t++)
                rgb[t]=((1-a)*integral[j][i][t]+a*integral[j][i+1][t])*(1-b)
                      +((1-a)*integral[j+1][i][t]+a*integral[j+1][i+1][t])*b;
        };
        const float* ref=refs[q][fit.id-1].data()+21*skip;
        int count=(7-skip)*21;
        const double denominator=1/(step*step),penalty=fit.cost-fit.raw;
        double low=fit.raw*fit.raw*count;
        for(int dy:{0,1,-1,2,-2})for(int dx:{0,1,-1,2,-2}){
            double last[8][3],total=0,peak=0;
            int index=0;
            for(int j=0;j<=7-skip && total<low;j++){
                double prior[3]{};
                for(int i=0;i<=7;i++){
                    double value[3];
                    vertex(left-x0+i*step+dx,top-y0+j*step+dy,value);
                    double square=0;
                    for(int k=0;k<3;k++){
                        if(j){
                            const double u=value[k]-last[i][k];
                            if(i){
                                double e=(u-prior[k])*denominator-ref[index++];
                                square+=e*e;
                            }
                            prior[k]=u;
                        }
                        last[i][k]=value[k];
                    }
                    total+=square;peak=max(peak,square);
                }
            }
            if(total<low){
                low=total;
                fit.raw=std::sqrt(total/count);fit.cost=fit.raw+penalty;fit.peak=std::sqrt(peak/3.);
                if(fit.raw<1.)return;
            }
        }
    }

    CornerFit match(double right,double bottom,bool trim,bool normalize=false)const{
        CornerFit best;
        const int edges[]={side(right,bottom,0),side(right,bottom,1)};
        const double step=.86*unit/8.;
        // A neighbouring tile can put an outline just outside this cell.
        // Only the outer edge of the measured tile has ink on the inside.
        double strength[2]{};
        for(int side=0;side<2;++side){
            for(int k=2;k<=7;++k){
                int y=int(bottom-unit*k/10.);
                double boundary=right-(side?0:unit);
                double level=255;
                for(double dx:{.014,.032,.046}){
                    auto c=im.get(int(boundary+(side?-1:1)*dx*unit),y);
                    level=min(level,(c.r+c.g+c.b)/3.);
                }
                strength[side]+=max(0.,125-level)/6;
            }
        }
        for(int q=0;q<4;q++){
            if(edges[q%2]<2)continue;
            // Sample the exposed cell once at subpixel resolution. Overlapping
            // box averages share the same pixels for all templates and shifts.
            const int cut=(q>=2 && trim)?3:0;
            const int n=(7-cut)*21;
            const double left=right-(q%2 ? unit:7*step);
            const double top=bottom-(q/2 ? unit:7*step)+cut*step;
            constexpr int S=34;
            int sq[S+1][S+1][3];
            for(int x=0;x<=S;x++)for(int t=0;t<3;t++)sq[0][x][t]=0;
            for(int y=0;y<S-cut*4;y++){
                int py=int(top+(y-2.5)*step*.25);
                int sum[]={0,0,0};
                for(int t=0;t<3;t++)sq[y+1][0][t]=0;
                for(int x=0;x<S;x++){
                    auto c=pixel(int(left+(x-2.5)*step*.25),py,normalize);
                    sum[0]+=c.r;sum[1]+=c.g;sum[2]+=c.b;
                    for(int t=0;t<3;t++)sq[y+1][x+1][t]=sq[y][x+1][t]+sum[t];
                }
            }
            std::array<float,maxPatterns> cost;cost.fill(1e9);
            std::array<int,maxPatterns> sx{},sy{};
            auto extract=[&](int x,int y,Patch& p){
                int z=0;
                for(int j=y;j<y+4*(7-cut);j+=4)for(int i=x;i<x+28;i+=4)
                    for(int t=0;t<3;t++)p[z++]=(sq[j+4][i+4][t]+sq[j][i][t]-sq[j][i+4][t]-sq[j+4][i][t])*.0625f;
            };
            auto compare=[&](const Patch& p,int x,int y,int id){
                const float* ref=refs[q][id].data()+21*cut;
                float v[4]{};
                for(int z=0;z<n-3;z+=4)for(int t=0;t<4;t++){
                    float d=p[z+t]-ref[z+t];v[t]+=d*d;
                }
                float sum=(v[0]+v[1])+(v[2]+v[3]);
                for(int z=n/4*4;z<n;z++){
                    float d=p[z]-ref[z];sum+=d*d;
                }
                if(sum<cost[id]){cost[id]=sum;sx[id]=x;sy[id]=y;}
            };
            Patch patch;
            for(int y:{1,3,5})for(int x:{1,3,5}){
                extract(x,y,patch);
                for(int id=0;id<int(b.patterns.size());id++)compare(patch,x,y,id);
            }
            for(int id=0;id<int(b.patterns.size());id++){
                if(cost[id]>28*28*n)continue;
                const int u=sx[id],v=sy[id];
                for(int dy=-1;dy<=1;dy++)for(int dx=-1;dx<=1;dx++){
                    if(!dx&&!dy)continue;
                    extract(u+dx,v+dy,patch);
                    compare(patch,u+dx,v+dy,id);
                }
                double raw=std::sqrt(cost[id]/n),rms=raw;
                if(strength[1-q%2]>strength[q%2]+26)rms+=min(5.,(strength[1-q%2]-strength[q%2])*.075);
                if(rms>=best.cost){best.other=min(best.other,rms);continue;}
                extract(sx[id],sy[id],patch);
                double power=0,peak=0;
                const int bg[]={147,153,123};
                const float* ref=refs[q][id].data()+21*cut;
                for(int z=0;z<n;z+=3){
                    double high=0;
                    for(int t=0;t<3;t++){
                        float e=patch[z+t]-bg[t];
                        power+=e*e;
                        float d=patch[z+t]-ref[z+t];
                        high+=d*d;
                    }
                    peak=max(peak,high);
                }
                best={id+1,q,rms,best.cost,std::sqrt(power/n),std::sqrt(peak/3.),edges[q%2],raw};
            }
        }
        if(best.id>0 && best.raw>5.2 && best.raw<18)refine(best,right,bottom,trim,normalize);
        if(best.id>0 && best.raw<19 && (best.raw>5.0 || best.other-best.cost<4 || best.raw>best.signal*.23)){
            best.fresh=checkFull(best.id,best.q,right-best.q%2*unit,bottom-best.q/2*unit,trim,normalize);
        }
        return best;
    }
};

void readCorners(Board& b,const Image& im,int top,int bottom,std::vector<Pattern>& display,const uint8_t* bank,int bytes){
    // A visible quarter must match both a face and the orientation of the
    // quarter. Use only the exposed pixels. Never promote a covered card.
    using Key=std::pair<int,int>;
    const int p=b.pitch;
    // Fit the half-tile grid to the visible centres. Rounding the pitch
    // first can move a distant quarter several pixels off the board grid.
    double unit=p*.5;
    const auto center=[](const Card& c,bool vertical){return vertical?c.y:c.x;};
    auto phase=[&](bool vertical){
        double si=0,co=0;
        for(const auto& c:b.cards)if(!c.reserve && !c.blind){
            double t=center(c,vertical)*6.283185307179586/unit;
            si+=std::sin(t);co+=std::cos(t);
        }
        return unit*std::atan2(si,co)/6.283185307179586;
    };
    double ox=phase(false),oy=phase(true);
    for(int pass=0;pass<2;++pass){
        double num=0,den=0;
        for(bool vertical:{false,true}){
            double sx=0,sy=0,sxx=0,sxy=0;
            int n=0;
            for(const auto& c:b.cards)if(!c.reserve && !c.blind){
                const double y=center(c,vertical),o=vertical?oy:ox;
                const double x=std::round((y-o)/unit);
                if(std::abs(y-o-x*unit)>.19*unit)continue;
                ++n;sx+=x;sy+=y;sxx+=x*x;sxy+=x*y;
            }
            if(n>=4){num+=sxy-sx*sy/n;den+=sxx-sx*sx/n;}
        }
        if(den<60 || std::abs(num/den-p*.5)>std::min(1.2,p*.022))break;
        unit=num/den;
        ox=phase(false);oy=phase(true);
    }
    // When the board confirms a ten-tile width, constrain the pitch
    // instead of amplifying a one-pixel centre bias towards the edges.
    if(std::abs(unit-im.w/20.)<.24){
        unit=im.w/20.;
        ox=phase(false);oy=phase(true);
        if(std::abs(ox)<=(std::abs(unit-std::round(unit))<.02?1.25:.95))ox=0;
    }
    // With a small resampled pitch the two edges can land on
    // different pixel columns. Use the pixel centre for the x phase.
    const bool resampled=unit<28 && std::abs(unit-im.w/20.)<.001 &&
                         std::abs(unit-std::round(unit))>.04;
    if(resampled && ox!=0)ox+=.5;
    auto X=[&](int i){return int(std::round(ox+i*unit));};
    auto Y=[&](int j){return int(std::round(oy+j*unit));};
    auto refs=referenceCorners(b,im);
    // The same quarters are compared at many positions and offsets.
    // Pack each row once instead of gathering separated pixels every time.
    using Center=std::array<float,108>;
    std::array<std::vector<Center>,4> centers;
    for(int q=0;q<4;++q)for(const auto& ref:b.patterns){
        auto& dst=centers[q].emplace_back();
        int k=0;
        for(int y=1;y<=6;y++)for(int x=1;x<=6;x++)for(int t=0;t<3;t++)
            dst[k++]=.60f*ref[((q/2*8+y)*16+q%2*8+x)*3+t];
    }
    std::map<Key,int> owner;
    for(int i=0;i<int(b.cards.size());++i){
        auto& c=b.cards[i];
        if(c.reserve)continue;
        int a=int(std::round((c.x-ox)/unit)),d=int(std::round((c.y-oy)/unit));
        for(int u=0;u<2;++u)for(int v=0;v<2;++v)owner[{a+u,d+v}]=i;
    }
    std::set<int> stored;
    for(int i=0;i<int(b.patterns.size());++i)
        for(int off=0;off<bytes;off+=sizeof(Pattern))
            if(std::equal(b.patterns[i].begin(),b.patterns[i].end(),bank+off))stored.insert(i+1);
    bool outlined=false;
    for(const auto& c:b.cards)if(!c.reserve&&!c.bolt&&!c.marked){
        int outline=0;
        for(int y=-3;y<=3;++y){
            bool edge=false;
            for(int x=int(.46*p);x<=int(.51*p+.5);x++){
                auto px=im.get(c.x+x,c.y+y*p/10);
                edge|=px.r<100 && px.g<105 && px.b<80;
            }
            outline+=edge;
        }
        if(outline>=5){outlined=true;break;}
    }
    std::map<Key,Key> occluder;

    if(outlined){
        std::set<int> done;
        for(const auto& c:b.cards){
            if(c.marked||c.bolt||c.reserve||c.blind||!c.face||done.count(c.face))continue;
            int x=X(int(std::round((c.x-ox)/unit))),y=Y(int(std::round((c.y-oy)/unit)));
            if(max(std::abs(x-c.x),std::abs(y-c.y))>.065*p)continue;
            // Overlap can push the measured centre down. Prefer the upper
            // estimate only when the grid is halfway between two pixels.
            if(c.y<y && std::abs(oy+std::round((c.y-oy)/unit)*unit-c.y)<(resampled?.70:.56))y=c.y;
            auto ref=sample(im,x,y,int(std::round(2*unit)));
            auto& face=display[c.face-1];
            const bool inHand=std::find(b.hand.begin(),b.hand.end(),c.face)!=b.hand.end();
            const bool aligned=std::abs(unit-im.w/20.)<.001 && (!inHand || (x==c.x && y==c.y));
            if(!aligned && distance(ref.data(),face.data())>=sameLimit)continue;
            done.insert(c.face);
            bool learned=false;
            for(int off=0;off<bytes;off+=sizeof(Pattern))
                learned|=distance(face.data(),bank+off)<sameLimit;
            if(!learned)b.patterns[c.face-1]=ref;
            // A blind-stack face may be the first complete example seen.
            // The grid position of an ordinary copy gives a better centre.
            if(b.quality[c.face-1]==SampleQuality::unverified && !learned &&
               (aligned || distance(ref.data(),face.data())<18*18))face=ref;
        }
    }
    // With no ordinary copy available, a stack face can also teach
    // the gallery. A strip offsets its centre in eighths of a tile.
    if(outlined && std::abs(unit-im.w/20.)<.001){
        std::set<int> present;
        auto split=[&](const Card& c){
            double h=(c.x-ox)/unit;
            return c.blind || std::abs(h-std::round(h))>.15;
        };
        for(const auto& c:b.cards)if(!split(c))present.insert(c.face);
        for(const auto& c:b.cards){
            if(!split(c) || c.bolt || !c.face || c.marked || c.reserve ||
               b.quality[c.face-1]!=SampleQuality::unverified ||
               present.count(c.face) || stored.count(c.face) ||
               std::find(b.hand.begin(),b.hand.end(),c.face)!=b.hand.end())continue;
            auto snap=[&](int u,double o){
                const double t=(u-o)/unit;
                const double k=std::abs(t-std::round(t))<.095?std::round(t):std::round(t*4)/4;
                return int(std::round(o+k*unit));
            };
            int x=snap(c.x,ox),y=snap(c.y,oy);
            if(std::max(std::abs(x-c.x),std::abs(y-c.y))>.052*p)continue;
            auto icon=sample(im,x,y,int(std::round(unit*2)));
            if(hasDetail(icon))display[c.face-1]=icon;
        }
    }
    CornerModel model(b,im,unit);
    std::set<Key> measured;
    std::map<Key,CornerFit> detail;
    struct Hit{int id;double value;Key cell;};
    std::map<Key,std::vector<Hit>> hits;
    for(int j=int(top/unit);Y(j)<bottom;++j)for(int i=1;X(i)<im.w;++i){
        if(owner.count({i,j}))continue;
        int cx=int(ox+(i-.5)*unit),cy=int(oy+(j-.5)*unit);
        if(cx<unit || cx>im.w-unit || cy<top || cy>bottom)continue;
        bool visible=true;
        int hi=0,lo=255,field=0,blue=0,background=0;
        for(int a=-2;a<=2;a++)for(int d=-2;d<=2;d++){
            Color c=im.get(cx+a*p/15,cy+d*p/15);
            int lum=max({c.r,c.g,c.b});
            if(lum>182)visible=false;
            field+=c.g>105 && c.g-c.r>62 && c.b<32;
            blue+=shadedFrame(c);
            background+=dark(c);
            hi=max(hi,lum);lo=min(lo,lum);
        }
        if(!visible)continue;
        if(field>=8){
            int quad=shadedBoltQuarter(im,X(i),Y(j),p);
            if(quad>=0){
                hits[{i-quad%2,j-quad/2}].push_back({0,0,{i,j}});
                continue;
            }
        }
        const bool brightAbove=owner.count({i,j-1})!=0;
        const bool dimAbove=blue<5 && !brightAbove && dimFootAbove(im,cx,Y(j-1),p);
        const bool trimLip=blue<5 && (brightAbove || dimAbove);
        if(outlined && b.patterns.size()){
            int green=0;
            for(int x=-4;x<=4;x++){
                auto c=im.get(cx+x*p/25,int(oy+(j-1)*unit+.06*p));
                green+=c.r<143 && c.g-c.r>16 && c.b<45;
            }
            const bool trim=trimLip || brightAbove || green>=7 || dimFootAbove(im,cx,Y(j-1),p);
            auto fit=model.match(ox+i*unit,oy+j*unit,trim);
            // An outlined rotating tile can pass the first raw match and
            // still lose both quarters to the consistency checks below.
            // Retry before accepting the raw hit or skipping the blue pass.
            if(blue>=5 && (!fit.strong() || fit.raw>6.5)){
                const auto panel=model.match(ox+i*unit,oy+j*unit,trim,true);
                if(panel.strong() && panel.cost+3<fit.cost &&
                   (!fit.valid() || (panel.id==fit.id && panel.q==fit.q)))fit=panel;
            }
            const bool faint=stored.count(fit.id) && fit.signal>3. && fit.edge>=5 &&
                fit.raw<.8 && fit.other-fit.cost>12 && fit.raw<fit.signal*.24;
            if(fit.id>0 && (fit.valid() || faint)){
                Key location={i-fit.q%2,j-fit.q/2};
                hits[location].push_back({fit.id,fit.raw,{i,j}});
                measured.insert(location);
                detail[{i,j}]=fit;
            }
            if(blue<10 || fit.valid() || faint)continue;
        }
        auto edgeMatch=[&](){
            return innerEdge(b,im,ox+i*unit,oy+j*unit,unit,trimLip);
        };
        if(hi-lo<27 && blue<5){
            if(background>=10){
                const auto e=edgeMatch();
                if(e.distinct(trimLip))hits[{i-e.quad%2,j-e.quad/2}].push_back({e.face,e.best,{i,j}});
            }
            continue;
        }
        // Sample each offset once, independently of the number of learned
        // icons. A second, stricter pass can remove the shaded blue backing.
        const double step=.86*unit/8.;
        // Average a denser grid on the narrow strip below a shaded rim.
        // Use the same sampling density for all four candidate orientations.
        constexpr double fine[]={-.375,-.125,.125,.375};
        constexpr double normal[]={-.23,.23};
        const double* offsets=dimAbove?fine:normal;
        const int count=dimAbove?4:2;
        const double weight=1./(count*count);
        auto match=[&](bool normalize){
            struct Fit { double best=99,second=99; int which=-1,q=-1; } fit;
            const int radius=normalize?1:2;
            const double shift=normalize ? .42 : .36;
            for(int quad=0;quad<4;++quad){
                int sx=quad%2*8,sy=quad/2*8;
                // A tile covering the upper half can project a green
                // foot into the first row of a lower quarter.
                const int start=sy && trimLip ? 2 : 1;
                const int channels=(7-start)*6*3;
                std::array<double,maxPatterns> costs;
                costs.fill(99.*99.*channels);
                for(int u=-radius;u<=radius;++u)for(int v=-radius;v<=radius;++v){
                    Center patch;
                    int backing=0,ink=0,k=0;
                    for(int m=start;m<=6;++m)for(int n=1;n<=6;++n){
                        double rx=ox+(i-quad%2)*unit+(sx+n-7.5+u*shift)*step;
                        double ry=oy+(j-quad/2)*unit+(sy+m-7.5+v*shift)*step;
                        int rgb[3]{};
                        for(int ix=0;ix<count;++ix)for(int iy=0;iy<count;++iy){
                            Color c=im.get(int(rx+offsets[ix]*step),int(ry+offsets[iy]*step));
                            if(normalize){
                                if(shadedFrame(c)){c={147,153,123};++backing;}
                                else if(min({c.r,c.g,c.b})<74)++ink;
                            }
                            rgb[0]+=c.r;rgb[1]+=c.g;rgb[2]+=c.b;
                        }
                        for(int value:rgb)patch[k++]=float(value*weight);
                    }
                    if(normalize && (backing<27 || ink<18))continue;
                    for(size_t id=0;id<b.patterns.size();++id){
                        const float* ref=centers[quad][id].data()+(start-1)*18;
                        // Independent sums are vectorizable without fast-math.
                        float sums[4]{};
                        for(int z=0;z<channels-3;z+=4)for(int t=0;t<4;t++){
                            const float e=patch[z+t]-ref[z+t];
                            sums[t]+=e*e;
                        }
                        float sum=(sums[0]+sums[1])+(sums[2]+sums[3]);
                        for(int z=channels/4*4;z<channels;++z){
                            const float e=patch[z]-ref[z];
                            sum+=e*e;
                        }
                        costs[id]=min(costs[id],double(sum));
                    }
                }
                for(int id=0;id<int(b.patterns.size());++id){
                    double cost=std::sqrt(costs[id]/channels);
                    if(cost<fit.best){
                        fit.second=fit.best;fit.best=cost;fit.which=id;fit.q=quad;
                    }else fit.second=min(fit.second,cost);
                }
            }
            return fit;
        };
        auto [best,second,which,q]=match(false);
        bool verifiedBlue=false;
        if(blue>=5 && (best>19 || second-best<3.8)){
            auto [low,other,face,part]=match(true);
            if(face>=0 && low<=16 && other-low>=5 && low+3<best){
                which=face;q=part;best=low;second=other;verifiedBlue=true;
            }
        }
        // With a sparse reference set the true icon can be absent. Use
        // stricter RMS limits until at least 15 of 16 faces are represented.
        const double centreError=best;
        const int centreFace=which+1,centreQuad=q;
        const bool broad=b.patterns.size()>=15;
        // The blue backing was independently checked for ink and contrast.
        const double cutoff=broad ? 17. : (verifiedBlue ? 16. : 14.);
        if((best>cutoff || second-best<3.8) && best<33 && !refs.empty()){
            std::vector<int> errors(refs.size(),int(1e8));
            for(int dy=-2;dy<=2;dy++)for(int dx=-2;dx<=2;dx++){
                auto src=quarter(im,X(i)+(-14+dx)*p/32.,Y(j)+(-14+dy)*p/32.,p,1.);
                for(size_t t=0;t<refs.size();t++){
                    int sum=0;
                    for(size_t l=0;l<src.size();++l){
                        int diff=src[l]-refs[t].pixels[l];
                        sum+=diff*diff;
                    }
                    errors[t]=min(errors[t],sum);
                }
            }
            double low=99,other=99;
            int idx=-1;
            for(size_t t=0;t<refs.size();++t){
                double v=std::sqrt(errors[t]/432.);
                if(v<low){other=low;low=v;idx=int(t);}else other=min(other,v);
            }
            // A one-quarter observation with three visible occluders can be
            // verified in both sample grids, even with downsampled contours.
            bool corroborated=false;
            if(idx>=0 && which+1==refs[idx].face && q==refs[idx].quad &&
                low<=26 && other-low>=6 && best<=30 && second-best>=4){
                std::set<int> covering;
                for(int u=0;u<2;++u)for(int v=0;v<2;++v){
                    auto it=owner.find({i-q%2+u,j-q/2+v});
                    if(it!=owner.end())covering.insert(it->second);
                }
                corroborated=covering.size()==3;
            }
            const bool agreement=idx>=0 && which+1==refs[idx].face && q==refs[idx].quad &&
                best<=19 && low<=21 && second-best>=5 && other-low>=5;
            if(idx>=0 && (corroborated || (broad && agreement) || (low<=cutoff && other-low>=4))){
                which=refs[idx].face-1;q=refs[idx].quad;best=min(cutoff,low);second=other;
            }
        }
        if(which<0 || best>cutoff || second-best<3.8 ||
           !informativeCorner(b.patterns[which],q,q>=2 && trimLip ? 2 : 1)){
            if(blue<5){
                const auto e=edgeMatch();
                // Even when the centre is ambiguous, the edge can
                // distinguish the same candidate from its runner-up.
                const bool agree=e.face==centreFace && e.quad==centreQuad &&
                    centreError<=18 && e.support>=4 && e.best<=12 && e.second-e.best>=6;
                if(agree || (background>=10 && e.distinct(trimLip)))
                    hits[{i-e.quad%2,j-e.quad/2}].push_back({e.face,e.best,{i,j}});
            }
            continue;
        }
        // A weak central match can be a different, absent icon. Check the
        // inner strokes as well, even if a second coarse crop agrees.
        // Removing the upper lip leaves less evidence. With a mostly
        // plain background a similar silhouette can otherwise win by
        // default when the actual icon has not been learned yet.
        const bool sparseStrip=trimLip && background>=16;
        if(!verifiedBlue && centreError>(sparseStrip?10.:12.)){
            const auto e=edgeMatch();
            if(e.face!=which+1 || e.quad!=q || e.best>(sparseStrip?16.:22.) ||
               (e.best>20 && e.second-e.best<8))continue;
        }
        Key pos={i-q%2,j-q/2};
        hits[pos].push_back({which+1,best,{i,j}});
    }
    std::map<Key,int> faces,known;
    std::map<Key,double> confidence;
    for(auto& [site,parts]:hits){
        int id=parts[0].id;
        if(std::any_of(parts.begin(),parts.end(),[&](auto& h){return h.id!=id;})){
            // A similar, nearly blank corner should not outvote a clear
            // high-contrast fragment of the same geometric tile.
            if(!measured.count(site))continue;
            auto best=std::max_element(parts.begin(),parts.end(),[&](auto& u,auto& v){
                return detail[u.cell].signal<detail[v.cell].signal;
            });
            auto f=detail[best->cell];
            if(f.signal<40 || f.raw>7 || !f.strong() || std::any_of(parts.begin(),parts.end(),[&](auto& h){
                return h.id!=best->id && detail[h.cell].signal>21;
            }))continue;
            id=best->id;
            parts.erase(std::remove_if(parts.begin(),parts.end(),[&](auto& h){return h.id!=id;}),parts.end());
        }
        if(parts.size()==1 && parts.front().value>19)continue;
        if(measured.count(site)){
            double best=1e6;
            for(const auto& h:parts)best=min(best,h.value);
            if(parts.size()==1){
                const auto& f=detail[parts[0].cell];
                if(!f.strong() && !(stored.count(id) && f.raw<.8 && f.signal>3 && f.other-f.cost>12 && f.edge>=5) && !(f.fresh>=0 && (f.fresh<6 || (f.fresh<6.8 && f.signal>40)) && f.signal>18))continue;
                if(!stored.count(id) && f.signal<25 && f.raw>6.5 && f.fresh>6.5)continue;
                if(f.fresh>12 && f.other-f.cost<1.75)continue;
                if(f.fresh>18 && f.raw>10 && f.raw>f.signal*.2)continue;
                if(f.fresh>9 && f.raw>8 && f.raw>f.signal*.17 &&
                   !(stored.count(id) && f.other-f.cost>9 && f.peak<31 && f.raw<12))continue;
                if(f.fresh<0 && f.raw>9.5 && (f.raw>f.signal*.205 || f.raw>10.7) &&
                   !(stored.count(id) && f.peak<27 && f.raw<10.7 && f.other-f.cost>9))continue;
            }
            int unknown=0;
            for(int u=0;u<2;u++)for(int z=0;z<2;z++){
                Key cell={site.first+u,site.second+z};
                unknown+=!owner.count(cell) && !detail.count(cell);
            }
            // Weak fragments on their own cannot explain a second exposed
            // quadrant. Require a close pixel match or corroboration.
            bool precise=false;
            double signal=0,margin=99;
            for(const auto& h:parts){
                const auto& f=detail[h.cell];
                precise|=f.fresh>=0 && f.fresh<6.5;
                signal=max(signal,f.signal);
                margin=min(margin,f.other-f.cost);
            }
            if(unknown && parts.size()==1 && best>6.4 && detail[parts[0].cell].fresh>7. &&
               !(stored.count(id) && best<7 && margin>15))continue;
            if(unknown && parts.size()==1 && !(stored.count(id) && precise && signal>25) && (signal<24 || best>8.5 || best>signal*.24) &&
               !(stored.count(id) && margin>6 && (best<2.0 || (signal>=15 && best<5) ||
                 (margin>16 && signal>=45 && best<9.5 && detail[parts[0].cell].peak<19))))continue;
            if(parts.size()>=2 && !precise){
                if(best>12 && (best>signal*.24 || margin<9))continue;
                if(parts.size()==2 && best>6.5){
                    if(!stored.count(id) || unknown)continue;
                    // Two plausible fragments can still be the shared base of
                    // two different icons. When a same-scale copy is visible
                    // verify both halves against its original pixels.
                    if(std::abs(unit-std::round(unit))<.02 &&
                        std::all_of(parts.begin(),parts.end(),[&](const Hit& h){
                            return detail[h.cell].fresh>7;
                        }))continue;
                }
                if(parts.size()==2 && best>8 && best>signal*.28 &&
                   !(stored.count(id) && margin>6 && best<12))continue;
            }
            confidence[site]=best;
        }else if(outlined && id && (parts.size()==1 || (parts.size()==2 && parts[0].value>=8 && parts[1].value>=8))){
            double evidence=0;
            int supported=0;
            const double limit=b.patterns.size()>=15 ? 15.5 : 10.;
            for(const Hit& part:parts){
                const auto [i,j]=part.cell;
                const int q=(i-site.first)+2*(j-site.second);
                const int cx=int(ox+(i-.5)*unit);
                const bool trim=owner.count({i,j-1}) || dimFootAbove(im,cx,Y(j-1),p);
                const bool low=trim && q>=2;
                const auto& ref=b.patterns[id-1];
                int backing=0;
                for(int dx=-2;dx<=2;dx++)for(int dy=-2;dy<=2;dy++)
                    backing+=shadedFrame(im.get(cx+dx*p/15,int(oy+(j-.5)*unit)+dy*p/15));
                if(backing>=5){supported++;continue;}
                if(parts.size()==1){
                    int vertical=0;
                    for(int h=3;h<=8;h++){
                        int y=Y(site.second)+(q<2?-1:1)*int(std::round(p*h*.05));
                        bool edge=false;
                        for(int a=int(.44*p);a<=int(.54*p+.5);a++){
                            auto c=im.get(X(site.first)+(q%2?1:-1)*a,y);
                            edge|=c.r<100 && c.g<105 && c.b<80;
                        }
                        vertical+=edge;
                    }
                    if(vertical<3){
                        // Borderless rendering still has a sharp transition to
                        // the playfield. No transition means a mirrored patch.
                        int edge=0;
                        for(int h=3;h<=8;h++){
                            int y=Y(site.second)+(q<2?-1:1)*int(std::round(p*h*.05));
                            auto outer=im.get(X(site.first)+(q%2?1:-1)*int(.52*p+.5),y);
                            auto inner=im.get(X(site.first)+(q%2?1:-1)*int(.43*p+.5),y);
                            edge+=outer.g-outer.r>=55 && dark(inner);
                        }
                        if(edge<4)break;
                    }
                }
                const double step=.86*unit/8.;
                double fit=1e9;
                const int start=low?2:0;
                const int sx=1+7*(q%2),sy=1+7*(q/2);
                for(int u:{0,-1,1,-2,2})for(int v:{0,-1,1,-2,2}){
                    if(fit<5.)break;
                    double total=0,signal=0,highest=0;
                    for(int y=sy+start;y<sy+7;y++)for(int x=sx;x<sx+7;x++){
                        double rx=ox+site.first*unit+(x-7.5+.25*u)*step;
                        double ry=oy+site.second*unit+(y-7.5+.25*v)*step;
                        int rgb[3]{};
                        for(double dx:{-.333,0.,.333})for(double dy:{-.333,0.,.333}){
                            auto c=im.get(int(rx+dx*step),int(ry+dy*step));
                            rgb[0]+=c.r;rgb[1]+=c.g;rgb[2]+=c.b;
                        }
                        double sq=0;
                        for(int t=0;t<3;t++){
                            const double d=rgb[t]/9.-.60*ref[(16*y+x)*3+t];
                            sq+=d*d;
                            double u0=rgb[t]/9.-(t==0?147:t==1?153:123);
                            signal+=u0*u0;
                        }
                        total+=sq;highest=max(highest,sq);
                    }
                    const double rms=std::sqrt(total/((7-start)*7*3));
                    const double contrast=std::sqrt(signal/((7-start)*7*3));
                    const double quality=max({rms*max(1.,limit/12.),rms*36./max(contrast,5.),std::sqrt(highest/3.)*.24});
                    fit=min(fit,quality);
                }
                evidence+=fit;
                if(fit<=limit)supported++;
            }
            if(!supported || evidence>(limit+1.)*parts.size())continue;
            confidence[site]=evidence/parts.size();
        }
        faces[site]=id;
        for(auto& h:parts)occluder[h.cell]=site;
    }
    std::set<Key> sent;
    bool partial=false;
    for(size_t pass=0;pass<=faces.size() && b.hidden.size()<96;++pass){
        bool added=false;
        for(auto [site,id]:faces){
            if(known.count(site))continue;
            auto [i,j]=site;
            std::set<int> parents;
            bool resolved=true, outside=false;int openCells=0;
            for(int dx=0;dx<2;++dx)for(int dy=0;dy<2;++dy){
                Key cell={i+dx,j+dy};
                if(owner.count(cell))parents.insert(owner[cell]);
                else if(occluder.count(cell)&&occluder[cell]!=site){
                    if(known.count(occluder[cell]))parents.insert(known[occluder[cell]]);
                    else resolved=false;
                }else if(!occluder.count(cell)){
                    ++openCells;
                    int cx=int(ox+(cell.first-.5)*unit),cy=int(oy+(cell.second-.5)*unit);
                    auto m=im.get(cx,cy);
                    int flat=0;
                    for(int dy=-1;dy<=1;dy++)for(int dx=-1;dx<=1;dx++){
                        auto c=im.get(cx+dx*p/7,cy+dy*p/7);
                        flat+=std::abs(c.r-m.r)+std::abs(c.g-m.g)+std::abs(c.b-m.b)<8;
                    }
                    outside|=flat==9 && !dark(m);
                }
            }
            if(outlined && id && openCells && hits.at(site).size()==1 && confidence.at(site)>9.)continue;
            if((outlined && outside)||parents.empty()||b.hidden.size()>=96)continue;
            // A missing template can break one of two independent paths
            // to a visible tile. Keep a corroborated leaf only after all
            // complete paths have resolved. Never use it as a new parent.
            if(partial){
                const auto& matches=hits.at(site);
                if(matches.size()<2 || !id || std::any_of(matches.begin(),matches.end(),
                    [](const Hit& h){return h.value>11;}))continue;
            }else{
                if(!resolved)continue;
                known[site]=int(b.cards.size()+b.hidden.size());
            }
            Card c{X(i),Y(j),p,id};
            // Reserved marker, not a library index. Only a fully
            // exposed bolt can carry a running timer.
            c.bolt=id==0;
            c.parents.assign(parents.begin(),parents.end());
            sent.insert(site);b.hidden.push_back(c);added=true;
        }
        if(partial)break;
        if(!added)partial=true;
    }

    for(const auto& [site,id]:faces){
        if(!id || sent.count(site) || !measured.count(site))continue;
        auto [i,j]=site;
        const auto& parts=hits.at(site);
        bool field=false;
        for(int u=0;u<=1;u++)for(int z=0;z<=1;z++){
            int cx=int(ox+(i+u-.5)*unit),cy=int(oy+(j+z-.5)*unit);
            auto m=im.get(cx,cy);
            int flat=0;
            for(int dy=-1;dy<=1;dy++)for(int dx=-1;dx<=1;dx++){
                auto c=im.get(cx+dx*p/7,cy+dy*p/7);
                flat+=std::abs(c.r-m.r)+std::abs(c.g-m.g)+std::abs(c.b-m.b)<8;
            }
            field|=flat==9 && !dark(m);
        }
        if(field)continue;
        if(parts.size()>3)continue;
        b.unlinked.push_back(Card{X(i),Y(j),p,id});
    }
}
