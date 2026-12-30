// Number-grid recognition. The wood frame stays fixed as cells disappear.
// Use both the orange board and the surrounding green field before reading
// any digits. A generic mini-game window can also contain unrelated apps.
bool tenWood(Color c){
    return c.r>=174 && c.r<=248 && c.g>=105 && c.g<=183 &&
        c.r-c.g>=44 && c.r-c.g<=96 && c.g-c.b>=56 && c.g-c.b<=115;
}

bool tenLayout(const Image& im,Rect& bounds){
    const int step=max(1,im.w/360);
    // Reject other screens cheaply before calculating the two projections.
    int wood=0,grass=0;
    for(int y=0;y<48;++y)for(int x=0;x<32;++x){
        auto p=im.get((x*2+1)*im.w/64,(y*2+1)*im.h/96);
        wood+=tenWood(p);
        grass+=p.g>110 && p.g-p.r>57 && p.g-p.b>24 && p.b>75;
    }
    if(wood<120 || grass<28)return false;
    std::vector<int> xs(im.w),ys(im.h);
    for(int y=0;y<im.h;y+=step)for(int x=0;x<im.w;x+=step)
        if(tenWood(im.get(x,y))){++xs[x];++ys[y];}
    auto span=[&](const std::vector<int>& v,int threshold){
        int lo=-1,hi=0,start=0,last=-im.w;
        for(int i=0;i<int(v.size());i+=step){
            if(v[i]<threshold)continue;
            if(i-last>im.w/34)start=i;
            last=i;
            if(i-start>hi-lo){lo=start;hi=i;}
        }
        return std::make_pair(lo,hi+step-lo);
    };
    auto [x,w]=span(xs,im.h/step/9);
    auto [y,h]=span(ys,im.w/step/8);
    if(w<im.w*.62 || w<265 || h<w*1.52 || h>w*1.61 ||
       std::abs(2*x+w-im.w)>im.w*.15 || y<w*.06)return false;
    // The bevel projects about a quarter of a cell beyond each edge.
    double unit=(w+h)/27.;
    bounds={int(std::round(x+w*.5-5*unit)),int(std::round(y+h*.5-8*unit)),
            int(std::round(unit*10)),int(std::round(unit*16))};
    return true;
}

int tenDigit(const Image& im,int cx,int cy,double unit){
    int left=im.w,right=0,top=im.h,bottom=0,orange=0,light=0,samples=0;
    const int rx=int(unit*.235),ry=int(unit*.26);
    for(int y=cy-ry;y<=cy+ry;++y)for(int x=cx-rx;x<=cx+rx;++x){
        auto c=im.get(x,y);
        ++samples;
        orange+=tenWood(c);
        light+=c.g>207 && c.b>177 && c.r>210;
        if(max({c.r,c.g,c.b})<132){
            left=min(left,x);right=max(right,x);top=min(top,y);bottom=max(bottom,y);
        }
    }
    if(orange>samples*.94 && left==im.w)return 0;
    int w=right-left+1,h=bottom-top+1;
    if(light<samples*.46 || w<unit*.11 || w>unit*.34 || h<unit*.24 || h>unit*.44 ||
       std::abs(left+right-2*cx)>unit*.21 || std::abs(top+bottom-2*cy)>unit*.22)return -1;

    // Normalized ink densities, five columns by seven rows, digits 1..9.
    static constexpr const char* density[]={
        "47930249300293002930029301394188887","48871532860007600393028503871178888",
        "37872231770028503893000584316837873","00691039911859157291887971129200181",
        "29886282103965125377000495317737872","16885582228633198586850485716816872",
        "88898112840067001830039100481004700","27772671665827528892841779515837873",
        "37871861769404968589033582228558861"};
    // At a 9–12 pixel cap height, edge antialiasing occupies most stems.
    static constexpr const char* small[]={
        "46830258400384003840038402485267876","47762433760017600384037513773278776",
        "46763333760137504784012675326757773","01572038832768357473776862238400262",
        "37765473215865234477000585337757763","15775473337743188576761485735715774",
        "66787223750057102740038300472004710","26763573664746537784752677525747774",
        "36762763668515857578134682337647762"};
    // Integrate pixel coverage, including fractional bins on narrow windows.
    double bins[35]{};
    for(int y=0;y<h;++y)for(int x=0;x<w;++x){
        double ink=9.*(1-im.get(left+x,top+y).g/250.)/(w*h);
        for(int r=y*7/h;r*h<(y+1)*7;++r){
            int dy=min((r+1)*h,(y+1)*7)-max(r*h,y*7);
            for(int c=x*5/w;c*w<(x+1)*5;++c){
                int dx=min((c+1)*w,(x+1)*5)-max(c*w,x*5);
                bins[r*5+c]+=ink*dx*dy;
            }
        }
    }
    int digit=0;
    double best=1e6,second=1e6;
    for(int d=0;d<9;++d){
        double dist=0;
        for(int i=0;i<35;++i){
            double delta=bins[i]-((h<=13?small:density)[d][i]-'0');
            dist+=delta*delta;
        }
        if(dist<best){second=best;best=dist;digit=d+1;}
        else second=min(second,dist);
    }
    return best<165 && best<second*.85 ? digit : -1;
}

bool readTen(const Image& im,Board& board){
    Rect bounds;
    if(!tenLayout(im,bounds))return false;
    std::string digits;
    for(int r=0;r<16;++r)for(int c=0;c<10;++c){
        int value=tenDigit(im,bounds.x+(2*c+1)*bounds.w/20,
                            bounds.y+(2*r+1)*bounds.h/32,bounds.w/10.);
        if(value<0)return false; // unknown is never a zero
        digits+=char('0'+value);
    }
    if(digits.find_first_not_of('0')==std::string::npos)return false;
    board.ten=std::move(digits);
    board.tenBounds={bounds.x+board.left,bounds.y,bounds.w,bounds.h};
    return true;
}
