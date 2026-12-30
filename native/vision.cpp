#include "tiles.h"
#include <algorithm>
#include <cmath>
#include <array>
#include <utility>
#include <map>
#include <set>
#include <sstream>
namespace tiles {
namespace {
using std::min; using std::max;
struct Color { int r,g,b; };
int contrast(Color a,Color b){
    return max({std::abs(a.r-b.r),std::abs(a.g-b.g),std::abs(a.b-b.b)});
}
constexpr Color greyLip{107,102,96};
struct Image {
    const uint8_t* p; int w,h;
    Color get(int x,int y)const{
        auto i=4*(std::clamp(y,0,h-1)*w+std::clamp(x,0,w-1));
        return {p[i],p[i+1],p[i+2]};
    }
};
struct Rect { int x,y,w,h; };
// Only trim a plain black/white side rail that ends in the coloured
// playfield. Keep source pixel coordinates for rendering and hit testing.
int rail(const Image& im,int direction){
    int x=direction==1?0:im.w-1;
    auto base=im.get(x,im.h/2);
    if(base.r>15 && base.r<240)return 0;
    for(int n=0;n<=im.w/5;++n,x+=direction){
        int solid=0,color=0;
        for(int j=0;j<40;++j){
            auto c=im.get(x,im.h*(10+j*2)/100);
            solid+=max({std::abs(c.r-base.r),std::abs(c.g-base.r),std::abs(c.b-base.r)})<=6;
            auto next=im.get(x+direction*3,im.h*(10+j*2)/100);
            color+=max({next.r,next.g,next.b})-min({next.r,next.g,next.b})>=32;
        }
        if(solid<39)return n>=2 && color>=24?n:0;
    }
    return 0;
}
// Some video captures contain studio-range RGB. Require both endpoint
// peaks and the absence of full-range samples before expanding it.
struct Levels {bool blank,limited;};
Levels levels(const Image& im,int left,int w){
    int low=0,high=0,outside=0,content=0;
    for(int j=0;j<64;++j)for(int i=0;i<48;++i){
        auto c=im.get(left+(2*i+1)*w/96,im.h*(20+j)/100);
        content+=max({c.r,c.g,c.b})>22 && min({c.r,c.g,c.b})<233;
        for(int v:{c.r,c.g,c.b}){
            low+=v>=15&&v<=17;
            high+=v>=234&&v<=236;
            outside+=v<12||v>239;
        }
    }
    return {content<4,low>=8&&high>70&&outside==0};
}
bool light(Color p){
    return p.r>=227 && p.g>=237 && p.b>=187 && p.b<=223;
}
bool dark(Color p){
    return std::abs(p.r-147)<=13 && std::abs(p.g-153)<=13 && std::abs(p.b-123)<=13;
}
int lip(Color p){
    if(contrast(p,greyLip)<10) return 1;
    if(std::abs(p.r-124)<23 && std::abs(p.g-205)<23 && std::abs(p.b-36)<23) return 2;
    // Screen/video conversion can lift the blue channel on the wooden skin.
    // Keep the long centered rim and the contrast between green and blue.
    if(std::abs(p.r-194)<18 && std::abs(p.g-129)<16 && p.b>=32 &&
       (p.b<=58 || (p.b<=70 && p.g-p.b>=60))) return 3;
    return 0;
}
bool greyFloor(Color p){
    return contrast(p,{85,81,77})<13;
}
bool woodFloor(Color p,int margin=0){
    return p.r>=136-margin && p.r<=168+margin && p.g>=78-margin &&
           p.g<=111+margin && p.b>=15-margin && p.b<=50+margin;
}
bool empty(Color p,bool wood){
    // Brown is also common in icons. Only test this palette below a wooden rim.
    if(wood)return woodFloor(p);
    return greyFloor(p)
        || (p.r>=25 && p.r<=150 && p.g>=115 && p.g<=225 && p.b<=65
            && p.g-p.r>=46 && p.g-p.b>=90)
        || (p.r>238 && p.g>210 && p.b>135 && p.b<210);
}
// Use the upper rim, not the height of the screenshot. This tolerates
// different status bars, app controls and horizontal margins.
struct RimSpan { int kind,left,right; };
template<class Measure>
Rect trayFromRows(const Image& im,double minHeight,Measure measure) {
    int start=-1,kind=0,longest=0;
    for(int y=im.h*56/100;y<im.h*89/100;y++) {
        const auto [k,a,b]=measure(y);
        if(b-a<.69*im.w || b-a>.98*im.w || std::abs(a+b-im.w)>.06*im.w || k!=kind) {
            if(start>=0 && y-start>=im.w*minHeight && y-start<im.w*.028) {
                // Wooden posts shorten the visible lip without narrowing the cells.
                int width=int(std::round(longest*(kind==3?.987:kind==1?.968:.97)));
                if(y+width/7 < im.h) return {(im.w-width)/2,y,width,width/7};
            }
            start=-1;kind=k;longest=0;
        }
        if(b-a>=.69*im.w && b-a<.98*im.w && std::abs(a+b-im.w)<=.06*im.w){
            if(start<0)start=y;
            longest=max(longest,b-a);
        }
    }
    return {};
}
template<class Rim>
Rect findTray(const Image& im,Rim classify) {
    return trayFromRows(im,.005,[&](int y){
        int k=classify(im.get(im.w/2,y));
        int a=im.w/2,b=a;
        if(k){
            while(a>0 && classify(im.get(a-1,y))==k)--a;
            while(b<im.w && classify(im.get(b,y))==k)++b;
        }
        return RimSpan{k,a,b};
    });
}

// A few converted pixels can split every row at the same column. Only
// bridge short holes, and count them against a budget for the entire row.
Rect noisyGreyTray(const Image& im,int tolerance){
    const int mid=im.w/2,limit=max(2,im.w/300);
    // A partial strip just above an animating card is not enough evidence
    // when the colour or continuity of the strip is already uncertain.
    return trayFromRows(im,.01,[&](int y){
        int missing=0;
        auto edge=[&](int start,int step){
            int last=start-step,run=0,solid=0;
            for(int x=start;x>=0 && x<im.w;x+=step){
                const auto c=im.get(x,y);
                if(contrast(c,greyLip)<=tolerance &&
                   max({c.r,c.g,c.b})-min({c.r,c.g,c.b})<=20){
                    missing+=run;
                    run=0;
                    // An isolated grey speck beyond an edge cannot widen a slot.
                    if(++solid>=3)last=x;
                }else{
                    solid=0;
                    if(++run>limit)break;
                }
            }
            return last;
        };
        const int a=edge(mid-1,-1),b=edge(mid,1)+1;
        return missing<=im.w/80 ? RimSpan{1,a,b} : RimSpan{};
    });
}

// Empty slots below a weak grey candidate must have a grey floor, even
// though the regular slot reader also accepts green and cream backgrounds.
bool greySlots(const Image& im,Rect tr,int filled){
    for(int i=filled;i<7;++i){
        const int x=tr.x+(2*i+1)*tr.w/14,y=tr.y+tr.h/2;
        int hits=0,darker=0;
        for(int a:{-1,0,1})for(int b:{-1,0,1}){
            const int px=x+a*tr.h/4;
            const auto floor=im.get(px,y+b*tr.h/4),rim=im.get(px,tr.y-2);
            hits+=greyFloor(floor);
            darker+=rim.r+rim.g+rim.b>=floor.r+floor.g+floor.b+30;
        }
        if(hits<8 || darker<6)return false;
    }
    return true;
}

Rect tray(const Image& im) {
    const Rect original=findTray(im,lip);
    if(original.w)return original;
    // Some phone captures lift red and blue on the lime rim. Retry only
    // with a green-dominant strip, keeping the same geometry and slot checks.
    return findTray(im,[](Color c){
        return c.r>=105 && c.r<=162 && c.g>=178 && c.g<=226 && c.b<=102 &&
               c.g-c.r>=38 && c.g-c.b>=91 && c.r-c.b>=35 ? 2 : 0;
    });
}

// Estimate a shared black/white range from the game, excluding system bars
// and side margins. Trim 0.1% at each end so a few clipped pixels do not
// mask a lifted black point. A single curve preserves the relative colours.
using ToneCurve=std::array<uint8_t,256>;
bool estimateCurve(const Image& im,ToneCurve& curve){
    std::array<int,256> bins{};
    constexpr int n=128;
    for(int j=0;j<n;++j)for(int i=0;i<n;++i){
        auto c=im.get(im.w*(n+8*i)/(10*n),im.h*(n+14*j)/(16*n));
        ++bins[c.r];++bins[c.g];++bins[c.b];
    }
    constexpr int trim=3*n*n/1000;
    int low=0,high=255;
    for(int count=0;count+bins[low]<=trim;++low)count+=bins[low];
    for(int count=0;count+bins[high]<=trim;--high)count+=bins[high];
    // Do not stretch a low-contrast menu or amplify rounding noise.
    if(low>48 || high<207 || high-low<180 || (low<=4 && high>=251))return false;
    for(int i=0;i<256;++i)
        curve[i]=uint8_t(std::clamp(((i-low)*255+(high-low)/2)/(high-low),0,255));
    return true;
}

// Recheck the whole interior, including the space between probes. A
// single reference pixel may itself be part of a small compression block.
bool quietWoodFloor(const Image& im,Rect tr,int slot,int x,int y){
    const int s=tr.h;
    std::array<int,9> r,g,b;
    int i=0;
    for(int j=-1;j<=1;++j)for(int k=-1;k<=1;++k){
        const auto c=im.get(x+k*s/5,y+j*s/5);
        r[i]=c.r;g[i]=c.g;b[i]=c.b;++i;
    }
    auto median=[](auto& a){std::nth_element(a.begin(),a.begin()+4,a.end());return a[4];};
    const Color ref{median(r),median(g),median(b)};
    // A systematic colour shift must repeat in another slot. A single
    // brown patch outside the normal palette could be an obscured icon.
    if(!woodFloor(ref)){
        if(!woodFloor(ref,5))return false;
        const int otherX=tr.x+(slot==6?11:13)*tr.w/14;
        int matches=0;
        for(int j=-1;j<=1;++j)for(int k=-1;k<=1;++k)
            matches+=contrast(ref,im.get(otherX+k*s/4,y+j*s/4))<=6;
        if(matches<8)return false;
    }
    const int radius=3*s/11+1,side=2*radius+1;
    const int budget=std::clamp(side*side/200,6,24);
    int outliers=0;
    for(int j=-radius;j<=radius;++j)for(int k=-radius;k<=radius;++k){
        const auto c=im.get(x+k,y+j);
        const int diff=contrast(c,ref);
        if(diff>20 || (diff>9 && ++outliers>budget))return false;
    }
    return true;
}

// The tray lip rounds independently of the icons. On narrow windows even
// two pixels shift the 16x16 patch by a cell. Measure the cream perimeter,
// but never follow a floating icon into an adjacent slot.
Rect centerSlot(const Image& im,int& x,int& y,int size){
    int radius=int(std::round(.52*size)),minHits=max(3,size/9);
    int l=radius,r=-radius,t=radius,b=-radius;
    for(int i=-radius;i<radius;++i){
        int row=0,col=0;
        for(int j=-radius;j<radius;++j){
            row+=light(im.get(x+j,y+i));col+=light(im.get(x+i,y+j));
        }
        // Stop at the separating line, even if the next card starts
        // inside the search band because of integer rounding.
        if(row>=minHits){
            if(i<0 || b>=i-1 || b<.36*size){t=min(t,i);b=i;}
        }else if(i<-.36*size){t=radius;b=-radius;}
        if(col>=minHits){
            if(i<0 || r>=i-1 || r<.36*size){l=min(l,i);r=i;}
        }else if(i<-.36*size){l=radius;r=-radius;}
    }
    if(r-l+1<.84*size || b-t+1<.84*size || r-l+1>1.01*size || b-t+1>1.01*size)return {};
    int dx=int(std::round((r+l+1)*.5)),dy=int(std::round((b+t+1)*.5));
    if(max(std::abs(dx),std::abs(dy))>.08*size)return {};
    Rect box{x+l,y+t,r-l+1,b-t+1};
    x+=dx;y+=dy;
    return box;
}

// Sample the interior by area. Tray and board use different tile sizes.
// Retain spatial information so e.g. two glyphs of the same color stay distinct.
Pattern sample(const Image& im, double x, double y, int size, int visibleTop=0) {
    Pattern p{};
    constexpr int n = patternSide;
    const double step = .86 * size / n;
    for(int row=0; row<n; ++row) for(int col=0; col<n; ++col) {
        double left = x + (col - n/2)*step, top = y + (row - n/2)*step;
        double rgb[3]{};
        for(int j=int(std::floor(top)); j<top+step; ++j) {
            double dy = min(top+step, j+1.) - max(top, double(j));
            for(int i=int(std::floor(left)); i<left+step; ++i) {
                double area = dy * (min(left+step, i+1.) - max(left, double(i)));
                // A verified upper tile's green foot is outside this face.
                auto c=j<visibleTop ? Color{245,255,205} : im.get(i,j);
                rgb[0]+=area*c.r; rgb[1]+=area*c.g; rgb[2]+=area*c.b;
            }
        }
        for(int k=0;k<3;++k)
            p[(row*n+col)*3+k]=uint8_t(std::round(rgb[k]/(step*step)));
    }
    return p;
}

// Only for confirmed recoloring frames. Remove the blue background from
// the outside in, before 16x16 sampling can blur a thin outline into it.
// A blue region enclosed by the artwork belongs to the icon.
Pattern sampleMarked(const Image& im,int x,int y,int size) {
    const int radius=int(std::ceil(.43*size)),side=2*radius;
    const int rim=max(1,int(std::round(.04*size)));
    std::vector<uint8_t> pixels(side*side*4);
    std::vector<int> edge;
    edge.reserve(side*side);
    for(int j=0;j<side;++j)for(int i=0;i<side;++i){
        auto c=im.get(x-radius+i,y-radius+j);
        const int k=j*side+i;
        auto* p=pixels.data()+4*k;
        p[0]=c.r;p[1]=c.g;p[2]=c.b;
        // Use the spare alpha channel as a visitation mask.
        if(c.r>=127 && c.r<=237 && c.g>=183 && c.b>=196){
            if(i<rim || j<rim || i>=side-rim || j>=side-rim)edge.push_back(k);
            else p[3]=1;
        }
    }
    auto visit=[&](int k){
        auto& unvisited=pixels[4*k+3];
        if(unvisited){unvisited=0;edge.push_back(k);}
    };
    // On small resampled frames the whole seed strip can land on the
    // border. Try one more ring only when no blue background was reached.
    if(edge.empty() && rim<3){
        const int far=side-1-rim;
        for(int i=rim;i<=far;++i){
            visit(rim*side+i);visit(far*side+i);
            visit(i*side+rim);visit(i*side+far);
        }
    }
    for(size_t i=0;i<edge.size();++i){
        const int k=edge[i];
        auto* p=pixels.data()+4*k;
        p[0]=245;p[1]=255;p[2]=205;
        if(k%side)visit(k-1);
        if(k%side!=side-1)visit(k+1);
        if(k>=side)visit(k-side);
        if(k<side*(side-1))visit(k+side);
    }
    auto icon=sample({pixels.data(),side,side},radius,radius,size);
    // Keep the same neutral outer ring as previously learned templates.
    for(int j=0;j<patternSide;++j)for(int i=0;i<patternSide;++i){
        if(i && j && i<patternSide-1 && j<patternSide-1)continue;
        auto* p=icon.data()+3*(j*patternSide+i);
        p[0]=245;p[1]=255;p[2]=205;
    }
    return icon;
}

bool hasDetail(const Pattern& p) {
    for(int k=0;k<3;++k){
        double sum=0, sq=0;
        for(size_t i=k; i<p.size(); i+=3){ sum+=p[i]; sq+=p[i]*p[i]; }
        constexpr int n=patternSide*patternSide;
        if(sq/n-(sum/n)*(sum/n)>9*9)return true;
    }
    return false;
}

// Compare RGB structure at the nominal center and one cell either side.
// Use a grey zone between a confident match and a distinct new pattern.
constexpr int sameLimit=21*21;
constexpr int uncertainLimit=28*28;
int distance(const uint8_t* a, const uint8_t* b) {
    constexpr int n=patternSide, count=(n-2)*(n-2)*3;
    int best=uncertainLimit*count;
    for(int dy:{0,-1,1}) for(int dx:{0,-1,1}) {
        int error=0;
        for(int row=1;row<n-1 && error<best;++row){
            int start=(row*n+1)*3;
            int offset=(dy*n+dx)*3;
            for(int i=start;i<start+(n-2)*3;++i){
                int d=a[i]-b[i+offset];
                error+=d*d;
            }
        }
        best=min(error,best);
        if(best==0)return 0;
    }
    // When the source is narrow, a one-pixel rounding error can move the
    // stroke by half a sample. Align both patches symmetrically to avoid
    // smoothing one glyph more than the other. Compare at most 8 offsets.
    if(best>=sameLimit*count){
        for(int dy=-1;dy<=1;++dy) for(int dx=-1;dx<=1;++dx){
            if(dx==0 && dy==0)continue;
            int error=0;
            for(int row=1;row<n-1 && error<best;++row){
                const int start=(row*n+1)*3;
                for(int i=start;i<start+(n-2)*3;++i){
                    int d=3*(a[i]-b[i]) + a[i+3*(dy*n+dx)] - b[i-3*(dy*n+dx)];
                    error+=(d*d)/16;
                }
            }
            best=min(error,best);
        }
    }
    // Revisit close calls at half-cell increments in both axes. Use
    // symmetric bilinear sampling so neither patch alone gets blurred.
    if(best>=sameLimit*count && best<uncertainLimit*count){
        for(int dy=-2;dy<=2;++dy)for(int dx=-2;dx<=2;++dx){
            const int ax=std::abs(dx),ay=std::abs(dy);
            const int sx=dx<0?-3:3,sy=dy<0?-3*n:3*n;
            int error=0;
            for(int row=1;row<n-1 && error<best;++row){
                int start=(row*n+1)*3;
                for(int i=start;i<start+(n-2)*3;++i){
                    const int d=(4-ax)*(4-ay)*(a[i]-b[i])
                        +ax*(4-ay)*(a[i+sx]-b[i-sx])
                        +(4-ax)*ay*(a[i+sy]-b[i-sy])
                        +ax*ay*(a[i+sx+sy]-b[i-sx-sy]);
                    error+=d*d/256;
                }
            }
            best=min(error,best);
        }
    }
    if(best>=sameLimit*count && best<uncertainLimit*count){
        // Look for a global colour change as well as a different contour.
        // A one-pixel shift changes the high-frequency edges but hardly
        // changes the mean of a complete icon on a flat background.
        int delta[3]{};
        for(int i=0;i<n*n*3;++i)delta[i%3]+=a[i]-b[i];
        double bias=0;
        for(int d:delta)bias+=double(d)*d;
        if(bias>3.*n*n*n*n*7*7 || (best>26*26*count && bias>3.*n*n*n*n*5*5))return uncertainLimit;
    }
    return best/count;
}

bool creamTone(Color c){
    return c.g>=120 && std::abs(c.r*255-c.g*245)<12*255 &&
           std::abs(c.b*255-c.g*205)<12*255;
}
// Once a fading banner has been verified, estimate illumination on both
// edges of each affected row. Leave rows with conflicting margins alone.
void compensateShade(Pattern& icon,const Image& im,int x,int y,int size){
    for(int row=0;row<4;++row){
        const int sy=int(y+(row-7.5)*.86*size/16.);
        int levels[2]={};
        for(int side=0;side<2;++side)for(int k:{35,37,39,41}){
            auto c=im.get(x+(side?1:-1)*int(std::round(size*k*.01)),sy);
            if(creamTone(c))levels[side]=max(levels[side],c.g);
        }
        const int level=(levels[0]+levels[1])/2;
        if(level<120 || level>=250 || std::abs(levels[0]-levels[1])>12)continue;
        for(int i=row*48;i<(row+1)*48;++i)
            icon[i]=uint8_t(min(255,(icon[i]*255+level/2)/level));
    }
}
// Never substitute the nearest known icon for an uncertain match.
int identify(Board& board, const Pattern& icon, SampleQuality quality=SampleQuality::unverified) {
    if(!hasDetail(icon))return 0;
    int best=uncertainLimit, second=uncertainLimit, id=0;
    for(size_t i=0;i<board.patterns.size();++i){
        const auto& ref=board.patterns[i];
        int cost=distance(ref.data(), icon.data());
        if(cost<best){ second=best;best=cost;id=int(i)+1; }
        else second=min(second,cost);
    }
    if(best<sameLimit && second>=sameLimit){
        // A clean copy later in the same frame can supersede a covered one.
        if(quality>board.quality[id-1]){
            board.patterns[id-1]=icon;
            board.quality[id-1]=quality;
        }
        return id;
    }
    if(best<uncertainLimit || board.patterns.size()>=maxPatterns)return 0;
    board.quality[board.patterns.size()]=quality;
    board.patterns.push_back(icon);
    return int(board.patterns.size());
}
bool boltShape(const std::vector<int>& pixels,int stride,int left,int top,int w,int h);
template<bool anyLight=false>
std::vector<Rect> components(const Image& im,int top,int bottom,bool bolt=false){
    int w=im.w, h=bottom-top;
    std::vector<uint8_t> mask(w*h);
    for(int y=1;y<h-1;++y)for(int x=1;x<w-1;++x)
        {
            auto c=im.get(x,top+y);
            // Resampling blends the cream border with the outlines on small scales.
            if constexpr(anyLight)
                mask[y*w+x]=min({c.r,c.g,c.b})>=170 && max({c.r,c.g,c.b})>=222;
            else
                mask[y*w+x]=bolt?(c.r>=235&&c.g>=215&&c.b>=18&&c.b<=175):light(c)||(w<600 && c.r>=211 && c.g>=222 && c.b>=163 && c.b<=229);
        }
    std::vector<int> q;
    std::vector<Rect> out;
    for(int p=0;p<w*h;++p){
        if(!mask[p])continue;
        mask[p]=0;q.clear();q.push_back(p);
        int l=w,r=0,a=h,b=0;
        for(size_t k=0;k<q.size();k++){
            int z=q[k],x=z%w,y=z/w;
            l=min(l,x);r=max(r,x);a=min(a,y);b=max(b,y);
            for(int i : {z-w,z+w,z-1,z+1}) if(mask[i]){mask[i]=0;q.push_back(i);}
        }
        // On very narrow images a large glyph can interrupt both side
        // borders. Keep shorter pieces only for the square check below.
        const double minHeight=!bolt?.020:.046;
        if(q.size()>.00024*w*w && b-a>minHeight*w &&
           (!bolt || boltShape(q,w,l,a,r+1-l,b+1-a)))
            out.push_back({l,a+top,r+1-l,b+1-a});
    }
    return out;
}

bool fourCorners(const Image& im,Rect rc,int leftDrop=0,int rightDrop=0){
    int side=max(2,rc.w/10),inset=rc.w/21;
    for(int dy:{0,1})for(int dx:{0,1}){
        int hits=0;
        for(int i=0;i<side;++i)for(int j=0;j<side;++j)
            hits+=light(im.get(rc.x+(dx?rc.w-1-inset-i:i+inset),
                               rc.y+(dy?rc.h-1-inset-j:j+inset+(dx?rightDrop:leftDrop))));
        if(hits<side*side*.43)return false;
    }
    return true;
}

// Measure the card backing, never the centre of mass of asymmetric artwork.
// Keep fractional pixel centres for the crop without moving any click targets.
int ordinaryFace(Board& board,const Image& im,Rect box,int x,int y,int size,
                 bool faded=false,int visibleTop=0){
    const bool square=box.w>=.87*size && box.w<=size &&
        std::abs(box.w-box.h)<=max(1,int(.035*size));
    const bool measured=square && !faded && (visibleTop || fourCorners(im,box));
    auto quality=SampleQuality::unverified;
    if(measured)quality=visibleTop ? SampleQuality::restored : SampleQuality::clear;
    auto icon=measured ? sample(im,box.x+box.w*.5,box.y+box.h*.5,size,visibleTop)
                       : sample(im,x,y,size);
    if(faded)compensateShade(icon,im,x,y,size);
    return identify(board,icon,quality);
}

// A card above can hide the upper rim. A progress message can shade it
// instead. The cream component then ends at the correct row but its centre
// is too low. Only restore the square when both side margins agree.
bool restoreTop(const Image& im,Rect& p,int pitch){
    const int loss=p.w-p.h;
    if(p.w<.85*pitch || p.w>1.01*pitch || loss<.045*pitch || loss>.26*pitch)
        return false;
    int feet=0,fades=0;
    for(int side:{-1,1}){
        int lipLines=0,shadeLines=0;
        for(int k=6;k<=12;k+=2){
            const int x=p.x+p.w/2+side*int(std::round(p.w*(.5-k*.01)));
            int green=0,cream=0,low=256,high=0;
            for(int y=p.y-loss;y<p.y;++y){
                auto c=im.get(x,y);
                green+=(std::abs(c.r-114)<22 && std::abs(c.g-163)<25 && c.b<50) ||
                       (std::abs(c.r-68)<17 && std::abs(c.g-98)<20 && c.b<35);
                if(creamTone(c)){
                    ++cream;
                    low=min(low,c.g);high=max(high,c.g);
                }
            }
            lipLines+=green>=.40*loss;
            // The remaining rectangle can start inside the icon. Check the
            // narrow margins and both lower corners instead of the icon.
            const auto below=im.get(x,p.y+pitch/20);
            shadeLines+=cream>=.70*loss && high-low>=30 &&
                        (light(below) || (im.w<600 && creamTone(below) && below.g>=222)) &&
                        light(im.get(x,p.y+p.h-pitch/14));
        }
        feet+=lipLines>=2;
        fades+=shadeLines>=2;
    }
    if(fades!=2 && !(feet==2 && loss<=.13*pitch && fourCorners(im,p)))return false;
    p.y-=loss;
    p.h=p.w;
    return fades==2;
}
// Neighboring tiles a row above can cover one or both top corners.
// Require the actual green foot and cream immediately below each foot.
bool splitCorners(const Image& im,Rect pair,int pitch,const std::vector<Rect>& parts){
    if(fourCorners(im,pair))return true;
    int drops[2]={};
    for(bool right:{false,true}){
        const int x=right?pair.x+pair.w:pair.x;
        bool neighbor=false;
        for(const auto& p:parts)if(p.w>.78*pitch && p.w<1.06*pitch &&
            p.h>.76*pitch && p.h<1.06*pitch &&
            (std::abs(p.x+p.w/2-x)<.32*pitch || std::abs(p.x-pair.x)<.08*pitch) &&
            std::abs(p.y+p.h/2+pitch-pair.y-pair.h/2)<.10*pitch)neighbor=true;
        const int drop=int(std::round(.1*pitch));
        int evidence=0;
        for(int k=1;k<=3;++k){
            int cx=x+(right?-1:1)*k*pitch/10;
            int green=0,dim=0;
            for(int y=pair.y-2;y<pair.y+drop;++y){
                auto c=im.get(cx,y);
                green+=std::abs(c.r-114)<22 && std::abs(c.g-163)<25 && c.b<50;
                dim+=std::abs(c.r-68)<17 && std::abs(c.g-98)<20 && c.b<35;
            }
            // A covered neighbor has a dimmer foot and no bright component.
            auto above=im.get(cx,pair.y-2*drop);
            bool shaded=dark(above)||(std::abs(above.r-124)<13 &&
                std::abs(above.g-130)<13 && std::abs(above.b-100)<13);
            evidence+=(neighbor && green>=drop*.45) || (shaded && dim>=drop*.45) ||
                (dim>=drop*.65 && light(im.get(cx,pair.y+drop+1)));
        }
        if(evidence>=2)drops[right]=drop;
    }
    return (drops[0]||drops[1]) && fourCorners(im,pair,drops[0],drops[1]);
}
#include "observations.inc"
bool boardFeatures(const Image& im,bool hasTray,bool requireLayout){
    int tools=0;
    for(int k=0;k<3;k++)tools+=button(im,k)>=0;
    if(hasTray && tools>=2)return true;
    if(requireLayout && !hasTray && tools<2)return false;
    // A missing tray can itself be the error. Look for intact tile faces.
    const int needed=hasTray || tools>=2 ? 2 : 4;
    int faces=0;
    for(const auto& p:components(im,im.h/10,im.h*8/10)){
        if(p.w<im.w*.055 || p.w>im.w*.14 || std::abs(p.w-p.h)>.13*p.w)continue;
        if(fourCorners(im,p) && ++faces>=needed)return true;
    }
    return false;
}

// Failure-only probe. Require both a long, centred tray with a repeating
// slot floor and several square, illustrated faces. Never accept a guessed
// layout for play or use it to relax hasGameEvidence's privacy check.
bool repeatedFloor(const Image& im,Rect tr,bool unknown){
    const auto rim=im.get(im.w/2,tr.y-1);
    const auto reference=im.get(tr.x+tr.w*13/14,tr.y+tr.h/2);
    if(contrast(reference,rim)<20 || (unknown && empty(reference,lip(rim)==3)))return false;
    int flat=0;
    for(int i=0;i<7;i++){
        const int x=tr.x+(2*i+1)*tr.w/14,y=tr.y+tr.h/2;
        int matches=0;
        for(int a:{-1,0,1})for(int b:{-1,0,1})
            matches+=contrast(reference,im.get(x+a*tr.h/4,y+b*tr.h/4))<18;
        flat+=matches>=8;
    }
    return flat>=4;
}
Rect alternateTray(const Image& im){
    const int w=im.w;
    for(int y=im.h*56/100;y<im.h*89/100;y++){
        const Color rim=im.get(w/2,y);
        if(lip(rim) || contrast(rim,im.get(w/2,y-1))<18)continue;
        int end=y;
        while(end-y<.03*w && contrast(im.get(w/2,end),rim)<14)end++;
        if(end-y<.005*w || end-y>.028*w)continue;
        int l=w/2,r=l,mid=(y+end)/2;
        while(l>0 && contrast(im.get(l-1,mid),rim)<15)--l;
        while(r<w && contrast(im.get(r,mid),rim)<15)++r;
        if(r-l<.69*w || r-l>.98*w || std::abs(l+r-w)>.06*w)continue;
        Rect tr{l,end,r-l,(r-l)/7};
        if(end+tr.h<im.h && repeatedFloor(im,tr,false))return tr;
    }
    return {};
}
std::string themeHint(const Image& im,Rect tr,const Board& b){
    if(b.error=="tray")tr=alternateTray(im);
    else if(b.error=="slot" && b.reason=="rim"){
        if(!repeatedFloor(im,tr,true))return {};
    }else if(b.error!="board" || b.found)return {};
    if(!tr.w)return {};
    // A toolbar or a lone row of app icons is insufficient. Require matching
    // sizes across at least two rows and contrast inside the candidate cards.
    int firstY=-1,side=0,faces=0,unfamiliar=0,tools=0;
    for(int k=0;k<3;k++)tools+=button(im,k)>=0;
    bool rows=false;
    for(auto p:components<true>(im,im.h/10,tr.y)){
        if(p.w<im.w*.065 || p.w>im.w*.13 || std::abs(p.h-p.w)>.12*p.w ||
           (side && std::abs(side-p.w)>.14*side))continue;
        const int d=p.w/7;
        auto base=im.get(p.x+d,p.y+d);
        int corners=0,detail=0;
        for(int x:{d,p.w-d})for(int y:{d,p.h-d})
            corners+=contrast(base,im.get(p.x+x,p.y+y))<24;
        for(int x=2;x<=6;x++)for(int y=2;y<=6;y++)
            detail+=contrast(base,im.get(p.x+p.w*x/8,p.y+p.h*y/8))>=42;
        if(corners<4 || detail<3)continue;
        if(!side){side=p.w;firstY=p.y;}
        rows|=p.y-firstY>side*.8;
        faces++;
        unfamiliar+=!light(base);
    }
    if(!rows || faces<(tools>=2?4:6))return {};
    if(b.error=="board")return unfamiliar>=4?"faces":"";
    return b.error=="slot"?"floor":"rim";
}
}

// Android may be sharing a different application. A failed scan alone
// never qualifies a frame for the "save screenshot" action.
bool hasGameEvidence(const uint8_t* pixels,const Board& b){
    if(!pixels || b.error=="blank" || b.width<300 || b.height<510)return false;
    if(!b.cards.empty() || (b.trayWidth>0 && (b.found>0 || b.filled>0)))return true;
    return boardFeatures({pixels,b.width,b.height},b.trayWidth>0,false);
}

// A generic mini-game host must show two independent parts of the board.
// Allow a damaged tray or missing controls if intact tiles corroborate it.
bool hasMiniGameLayout(const uint8_t* pixels,int w,int h){
    if(!pixels || w<300 || h<510)return false;
    const Image im{pixels,w,h};
    return boardFeatures(im,tray(im).w>0,true);
}

static Board readBoard(Board b,const Image& im,Rect tr,const uint8_t* bank,int bytes){
    const int w=im.w,h=im.h;
    auto fail=[&](const char* code,const char* reason=""){
        b.error=code;b.reason=reason;b.found=int(b.cards.size());b.filled=int(b.hand.size());
        b.cards.clear();b.hand.clear();b.patterns.clear();b.slots.clear();return b;
    };
    if(!tr.w)return fail("tray");
    b.trayWidth=tr.w;
    b.trayY=tr.y;
    const bool wood=lip(im.get(w/2,tr.y-1))==3;
    bool gap=false;
    std::array<int,maxPatterns+1> counts{};
    // The lightning icon may have a complete cream card border in the tray.
    // Detect its actual shape independently of the border, once for all slots.
    const auto trayBolts=components(im,tr.y,tr.y+tr.h,true);
    for(int i=0;i<7;i++){
        int x=tr.x+int((i+.5)*tr.w/7),y=tr.y+tr.h/2,s=tr.h;
        const auto box=centerSlot(im,x,y,s);
        int flat=0,rim=0,inner=0,spread=0,warm=0;
        const auto center=im.get(x,y);
        for(int j=-4;j<=4;j++)for(int k=-4;k<=4;k++){
            auto c=im.get(x+k*s/11,y+j*s/11);
            flat+=empty(c,wood);
            if(wood)warm+=woodFloor(c,5);
            if(std::abs(k)<4 && std::abs(j)<4){
                inner+=empty(c,wood);
                spread=max({spread,std::abs(c.r-center.r),std::abs(c.g-center.g),std::abs(c.b-center.b)});
            }
            if(std::abs(k)==4&&std::abs(j)==4 && (light(c)||
                light(im.get(x+k*s/10,y+j*s/10))))rim++;
        }
        // A compressed lip may move the outer row of probes into the rim.
        // Only forgive it with a uniform interior and no bright card corners.
        if((!wood && flat>=78) || (!rim && flat>=70 && inner==49 && spread<=9)){gap=true;continue;}
        bool bolt=false;
        for(auto shape:trayBolts)if(std::abs(shape.x+shape.w/2-x)<.1*s &&
            (rim<3 || std::abs(shape.y+shape.h/2-y)<.15*s) &&
            shape.w>.30*s && shape.w<.52*s && shape.h>.50*s && shape.h<.78*s)bolt=true;
        if(wood && !rim && !bolt && warm>=70 && quietWoodFloor(im,tr,i,x,y)){
            gap=true;
            continue;
        }
        int f=ordinaryFace(b,im,box,x,y,s);
        if(gap||(rim<3&&!bolt)||!f||++counts[f]>2){
            b.failedSlot=i+1;
            return fail("slot",gap?"gap":rim<3&&!bolt?"rim":!f?"icon":"triple");
        }
        b.hand.push_back(f);
        b.slots.push_back({x,y,s,f});b.slots.back().bolt=bolt;
    }
    // On tall phones the tray stays near the bottom, but the rows of tiles
    // move up. Use the same header exclusion as boardFeatures. A cut through
    // even part of a top tile can silently discard an entire row.
    const int top=h/10,bottom=tr.y-int(.04*tr.w);
    auto parts=components(im,top,bottom);
    if(parts.size()>512)return fail("motion");
    std::vector<int> spans;
    for(auto p:parts) if(p.w>.065*tr.w && p.w<.135*tr.w && std::abs(p.h-p.w)<.115*p.w)spans.push_back(p.w);
    if(spans.empty() && parts.size()<=128){
        for(auto t:parts)for(auto u:parts){
            if(t.w<.083*w || t.w>.101*w || t.h>.69*t.w || u.h>.69*t.w)continue;
            if(std::abs(u.x-t.x)<.04*t.w && std::abs(t.w-u.w)<.04*t.w &&
                std::abs(u.y+u.h-t.y-t.w)<.09*t.w && u.y>t.y)spans.push_back(t.w);
        }
    }
    if(spans.empty())spans.push_back(int(tr.w*.10));
    std::sort(spans.begin(),spans.end());
    int pitch=int(std::round(spans[spans.size()/2]/.923));
    // At very small scales the one-pixel rounding of the measured border
    // can shift every icon. Stabilize only a corroborated ten-column pitch.
    if(w<600 && std::abs(pitch-w/10.)<=1.1 && std::abs(w/10.-std::round(w/10.))<.4)
        pitch=int(std::round(w/10.));
    b.pitch=pitch;
    std::vector<Rect> blocks=parts;
    // Wide artwork can reach both side borders, separating the cream
    // surround into a top and bottom even on large screens. Restore only
    // aligned pieces with the footprint and corners of a single tile.
    for(const auto& upper:parts) {
        if(upper.w<.84*pitch || upper.w>1.02*pitch || upper.h>.72*pitch)continue;
        for(const auto& lower:parts) {
            if(lower.h>.72*pitch || lower.y<=upper.y ||
               std::abs(lower.x-upper.x)>.033*pitch ||
               std::abs(lower.w-upper.w)>.04*pitch)continue;
            int gap=lower.y-upper.y-upper.h;
            int h=lower.y+lower.h-upper.y;
            if(gap<-.06*pitch || gap>.24*pitch || std::abs(h-upper.w)>.12*pitch)continue;
            Rect box{upper.x,upper.y,upper.w,h};
            if(!splitCorners(im,box,pitch,parts)){
                Rect nominal{upper.x,upper.y+h-upper.w,upper.w,upper.w};
                if(!splitCorners(im,nominal,pitch,parts))continue;
                box=nominal;
            }
            bool exists=false;
            for(const auto& old:blocks)if(old.h>.74*pitch && std::abs(old.x-box.x)<.2*pitch &&
                std::abs(old.y-box.y)<.2*pitch)exists=true;
            if(!exists)blocks.push_back(box);
        }
    }
    // Small images can lose the narrow side borders. Restore a split square
    // only if the corners are bright or covered by a verified upper rim.
    if(pitch<48)for(auto p:parts){
        if(p.w<.82*pitch || p.w>pitch || p.h<.40*pitch || p.h>.74*pitch)continue;
        for(int y:{p.y,p.y+p.h-p.w}){
            Rect box{p.x,y,p.w,p.w};
            if(!splitCorners(im,box,pitch,parts)){
                if(pitch>44 || y==p.y)continue;
                box.y-=1;
                if(!splitCorners(im,box,pitch,parts))continue;
            }
            bool exists=false;
            for(auto a:blocks)
                if(a.h>.75*pitch && std::abs(a.x-box.x)<.22*pitch &&
                   std::abs(a.y+a.h/2-box.y-box.h/2)<.70*pitch)exists=true;
            if(!exists)blocks.push_back(box);
        }
    }
    // A tall foreground icon may split its bright background into two halves.
    for(auto a:parts)for(auto d:parts){
        int gapWidth=d.x-a.x-a.w;
        if(a.w<.22*pitch||a.w>.63*pitch||d.w<.22*pitch||d.w>.63*pitch
           ||gapWidth<-.15*pitch||gapWidth>.18*pitch||std::abs(a.y-d.y)>.12*pitch
           ||std::abs(a.y+a.h-d.y-d.h)>.06*pitch)continue;
        int topY=min(a.y,d.y);
        Rect pair{a.x,topY,d.x+d.w-a.x,max(a.y+a.h,d.y+d.h)-topY};
        if(pair.w<.84*pitch||pair.w>1.01*pitch||std::abs(pair.w-pair.h)>.10*pitch)continue;
        bool seam=false;
        for(int x=a.x+a.w;x<d.x;++x){
            int n=0;
            for(int y=topY;y<topY+pair.h;++y){
                auto c=im.get(x,y);n+=max({c.r,c.g,c.b})<105;
            }
            if(n>pair.h*.78)seam=true;
        }
        if(!seam&&splitCorners(im,pair,pitch,parts))blocks.push_back(pair);
    }
    for(auto p:blocks){
        const int visibleTop=p.y;
        const bool faded=restoreTop(im,p,pitch);
        if(std::abs(p.w-p.h)>.13*pitch || p.w<.78*pitch || p.h<.74*pitch)continue;
        int x=p.x+p.w/2,y=p.y+p.h/2;
        if(pitch<=48 && p.h<p.w && p.w>=.87*pitch && p.w<1.02*pitch){
            int rim=0;
            for(int j=-2;j<=2;j++){
                auto a=im.get(x+j*pitch/7,p.y-2);
                rim+=a.r<150&&a.g>=75&&a.g<190&&a.b<55;
            }
            if(rim>=3)y=p.y+p.h-int(std::round(.47*pitch));
        }
        bool reserve=tr.y-y<.155*tr.w && std::abs(x-w/2)<.16*tr.w;
        if(p.w>1.07*pitch && !reserve){
            if(p.w<1.48*pitch && fourCorners(im,p))return fail("motion");
            continue;
        }
        int size=reserve?int(p.w/.923):pitch;
        // A flying tile grows while passing through the reserve band.
        // A stationary reserve face fits inside one tray slot.
        if(reserve && size>1.05*tr.h && size>1.07*pitch)return fail("motion");
        auto f=ordinaryFace(b,im,p,x,y,size,faded,p.y<visibleTop && !faded ? visibleTop : 0);
        if(!f)return fail("unknown");
        for(auto c:b.cards)if(std::abs(c.x-x)<.70*pitch && std::abs(c.y-y)<.70*pitch)return fail("motion");
        b.cards.push_back({x,y,size,f});b.cards.back().reserve=reserve;
    }
    std::vector<std::pair<int,int>> lowerRails;
    std::set<int> boltFaces;
    for(const auto& c:b.slots)if(c.bolt)boltFaces.insert(c.face);
    if(!addSpecial(b,im,tr,top,bottom,pitch,lowerRails,boltFaces))return fail("unknown");
    // Match visible and tray icons independently first. A previously learned
    // icon can then identify a quarter when no complete copy remains in view.
    constexpr int stride=sizeof(Pattern);
    if(bytes<0 || bytes>16*stride || bytes%stride || (bytes && !bank))return fail("patterns");
    for(int off=0;off<bytes && b.patterns.size()<maxPatterns;off+=stride){
        auto ref=bank+off;
        if(std::any_of(b.patterns.begin(),b.patterns.end(),[&](const Pattern& icon){
            return distance(icon.data(),ref)<uncertainLimit;
        }))continue;
        Pattern icon;
        std::copy_n(ref,stride,icon.begin());
        if(hasDetail(icon))b.patterns.push_back(icon);
    }
    recoverKnownFrames(b,im,top,lowerRails);
    if(b.cards.empty()||b.cards.size()>110)return fail("board");
    std::sort(b.cards.begin(),b.cards.end(),[](const Card& a,const Card& c){
        return a.y==c.y?a.x<c.x:a.y<c.y;
    });
    for(auto& c:b.cards)stackInfo(im,c);
    for(int k=0;k<3;++k)locateButton(im,tr,k,b);
    // Keep current full icons for display and ID mapping. If an aligned
    // bank sample exists, use it as a second observation of the same face.
    auto display=b.patterns;
    for(auto& p:b.patterns){
        const uint8_t* ref=nullptr;
        for(int off=0;off<bytes;off+=stride){
            if(distance(p.data(),bank+off)>=sameLimit)continue;
            if(ref){ref=nullptr;break;}
            ref=bank+off;
        }
        if(ref)for(size_t i=0;i<p.size();++i)p[i]=ref[i];
    }
    readCorners(b,im,top,bottom,display,bank,bytes);
    // A shaded copy can match a full tile on the board, in reserve or in
    // the tray. Never export its temporary sample ID as an ordinary face.
    for(auto group:{&b.hidden,&b.unlinked})for(auto& c:*group)if(boltFaces.count(c.face)){
        c.face=0;
        c.bolt=true;
    }
    b.patterns=std::move(display);
    for(auto group:{&b.slots,&b.cards,&b.hidden,&b.unlinked})for(auto& c:*group)c.x+=b.left;
    return b;
}

Board read(const uint8_t* rgba,int sourceWidth,int h,const uint8_t* bank,int bytes){
    Board b;b.width=sourceWidth;b.height=h;b.playWidth=sourceWidth;
    auto fail=[&](const char* code){b.error=code;return b;};
    if(!rgba || sourceWidth<300 || h<510 || int64_t(sourceWidth)*h>24000000)return fail("size");
    Image im{rgba,sourceWidth,h};
    b.left=rail(im,1);
    int w=b.playWidth=sourceWidth-b.left-rail(im,-1);
    if(w<300 || h<1.32*w || h>2.65*w)return fail("size");
    auto range=levels(im,b.left,w);
    if(range.blank)return fail("blank");
    b.limited=range.limited;
    std::vector<uint8_t> normalized;
    if(w!=sourceWidth || b.limited){
        normalized.resize(w*h*4);
        for(int y=0;y<h;++y)
            std::copy_n(rgba+4*(y*sourceWidth+b.left),4*w,normalized.data()+4*y*w);
        if(b.limited)for(size_t i=0;i<normalized.size();i+=4)for(int k=0;k<3;++k)
            normalized[i+k]=uint8_t(std::clamp(((int(normalized[i+k])-16)*255+109)/219,0,255));
        im={normalized.data(),w,h};
    }
    const Rect tr=tray(im);
    auto original=readBoard(b,im,tr,bank,bytes);
    if(original.error.empty())return original;
    // Keep the first failure unless a full retry succeeds. A missed grey
    // lip can leave the lower edge as the first continuous band instead.
    auto recoverOrDiagnose=[&](){
        if(!tr.w || (original.reason=="rim" && !original.filled && lip(im.get(w/2,tr.y-1))==1)){
            // Prefer the usual edge colours for precise geometry. Widen
            // the palette only if bridging the missing pixels wasn't enough.
            Rect grey=noisyGreyTray(im,9);
            if(!grey.w || (tr.w && grey.y>=tr.y))grey=noisyGreyTray(im,15);
            const int dy=tr.y-grey.y;
            if(grey.w && (!tr.w || (std::abs(grey.w-tr.w)<=.08*w &&
                                   dy>.75*grey.h && dy<1.35*grey.h))){
                auto recovered=readBoard(b,im,grey,bank,bytes);
                if(recovered.error.empty() && greySlots(im,grey,int(recovered.hand.size())))return recovered;
            }
        }
        original.theme=themeHint(im,tr,original);
        return std::move(original);
    };
    if(original.error!="tray" && original.reason!="rim")return recoverOrDiagnose();

    // Retry only a missing tray or an unconfirmed edge. Verify the long
    // centred strip before copying a full frame, including on non-game apps.
    ToneCurve curve;
    if(!estimateCurve(im,curve))return recoverOrDiagnose();
    auto correctedLip=[&](Color c){
        int kind=lip({curve[c.r],curve[c.g],curve[c.b]});
        return kind==1 || kind==3 ? kind : 0;
    };
    const Rect retry=findTray(im,correctedLip);
    if(!retry.w)return recoverOrDiagnose();
    if(tr.w){
        const int kind=correctedLip(im.get(w/2,retry.y-1));
        if(lip(im.get(w/2,tr.y-1))!=kind || std::abs(retry.w-tr.w)>.08*w)return recoverOrDiagnose();
        // On a washed-out grey tray the floor below a held card can look
        // like a second lip. Only move up one slot if no card was read.
        const int dy=tr.y-retry.y;
        const bool floor=kind==1 && !original.filled && dy>.75*retry.h && dy<1.35*retry.h;
        if(!floor && std::abs(dy)>.02*w)return recoverOrDiagnose();
    }

    // Use the same colours for occupied slots, board icons and template
    // matching. Keep the caller's pixels and the first failure intact.
    std::vector<uint8_t> adjusted(im.p,im.p+w*h*4);
    for(size_t i=0;i<adjusted.size();i+=4)for(int k=0;k<3;++k)
        adjusted[i+k]=curve[adjusted[i+k]];
    auto corrected=readBoard(b,{adjusted.data(),w,h},retry,bank,bytes);
    if(!corrected.error.empty() || int(corrected.hand.size())<original.filled)return recoverOrDiagnose();
    return corrected;
}
}



// A fresh scan may enumerate the same icons in a different order. Require
// a unique one-to-one visual match before crediting changes across frames.
int32_t tile_map_faces(const uint8_t* prior, int32_t priorBytes,
                       const uint8_t* current, int32_t currentBytes,
                       uint8_t* mapping, int32_t capacity) {
    constexpr int stride=sizeof(tiles::Pattern);
    if(!prior || !current || !mapping || priorBytes<=0 || currentBytes<=0 ||
       priorBytes%stride || currentBytes%stride ||
       priorBytes>tiles::maxPatterns*stride || currentBytes>tiles::maxPatterns*stride ||
       capacity<currentBytes/stride)return -1;
    const int oldCount=priorBytes/stride, count=currentBytes/stride;
    std::array<bool, tiles::maxPatterns> used{};
    for(int i=0;i<count;++i){
        int best=tiles::uncertainLimit, second=tiles::uncertainLimit, idx=-1;
        for(int j=0;j<oldCount;++j){
            int cost=tiles::distance(prior+j*stride,current+i*stride);
            if(cost<best){second=best;best=cost;idx=j;}
            else second=std::min(second,cost);
        }
        if(idx<0){mapping[i]=uint8_t(oldCount+i+1);continue;}
        if(best>=tiles::sameLimit || second<tiles::sameLimit || used[idx])return 0;
        used[idx]=true;
        mapping[i]=uint8_t(idx+1);
    }
    return count;
}
