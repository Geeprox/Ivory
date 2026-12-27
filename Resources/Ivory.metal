#include <metal_stdlib>
using namespace metal;
struct Scene {
    float4 eye, side, up, dir, screen, opt;
};
struct Vertex { float4 pos [[position]]; uint id [[flat]]; };
struct Ray { float3 o,d; };
constant float3 gold = float3(1.0,0.689,0.291);
constant float3 ice = float3(0.385,0.716,1.0);
constant float3 pearl = float3(1.0,0.934,0.793);
constant int whites[7]={0,2,4,5,7,9,11};
constant float accidentals[7]={0.41,0.59,0,0.39,0.50,0.61,0};
float hash(float2 p) {
    float3 a=fract(p.xyx*float3(.1031,.103,.0973));
    a+=dot(a,a.yzx+33.33);
    return fract((a.x+a.y)*a.z);
}
float sq(float a) {return a*a;}
float glow(float x,float r) {return 1.0/(1.0+sq(x/r));}
float3 hue(float sign) {return sign<0 ? ice : sign>1.5 ? float3(.45,1.,.73) : gold;}
float3 lightColor(float room) {
    return room<0.5 ? float3(1,.68,.325) : room<1.5 ? float3(1,.855,.659) :
           room<2.5 ? float3(1,.45,.21) : float3(.44,.71,1.);
}
float2 corner(uint i) {
    return float2(i==1||i==2||i==4, i==2||i==4||i==5);
}
vertex Vertex screenVertex(uint v [[vertex_id]]) {
    float2 p=float2((v<<1)&2,v&2);
    return { float4(p*2.-1.,0.,1.),0 };
}
Ray sight(float2 uv,constant Scene &s) {
    return {s.eye.xyz,normalize(s.dir.xyz*s.eye.w+s.side.xyz*((uv.x-.5)*s.side.w)+s.up.xyz*((s.dir.w-uv.y)*s.up.w))};
}

float3 air(float2 uv,constant Scene &s) {
    float room=s.opt.x,t=s.screen.z;
    float3 l=lightColor(room);
    float2 p=float2(uv.x,uv.y/s.dir.w);
    float3 c=float3(.026,.025,.033)+l*(.008+.043*glow(p.x-.8,.23));
    float beam=p.x-.34*p.y;
    float shaft=glow(beam-.025,.083)+glow(beam-.105,.012)*.22+glow(beam+.02,.008)*.21;
    c+=l*shaft*.34*exp(-p.y*1.65);
    c+=l*float3(.23,.19,.115)*glow(p.x+.03,.29)*glow(p.y,.6);
    if (room==1) {
        float windows=smoothstep(.12,.25,abs(sin(beam*22.0)));
        c+=l*(.15+.36*windows)*smoothstep(.75,.05,p.y);
    } else if (room==2) {
        c+=float3(.25,.032,.02)*(.55+.35*cos(p.x*93.0))*(1.-smoothstep(.05,.74,p.y));
    } else if(room==3) {
        c+=float3(.013,.058,.16)*glow(p.x-.65,.35);
    }
    if(p.y<.66) {
        // Different defocus radii on three bands of distant auditorium lights.
        for(int i=0;i<3;i++) {
            float2 q=(uv+float2(.079*float(i),.1*float(i)))*float2(s.screen.x/s.screen.y,1.)*(7.+3.*float(i));
            float2 id=floor(q);
            float r=hash(id+12);
            float2 offset=fract(q)-.5+.27*(float2(hash(id),hash(id+3))-.5);
            float d=length(offset);
            float radius=.06+r*.147;
            float disc=1.-smoothstep(radius*.58,radius*1.36,d);
            c+=l*(disc*.78+glow(d,radius*1.1)*.34*(1.-smoothstep(.23,.36,d)))*pow(r,4.)*(1.-smoothstep(.10,.54,p.y));
        }
    }
    for(int i=1;i<=2;i++) {
        float2 q=uv*float2(110,65)/float(i)+float2(.18*t,-.26*t);
        float seed=hash(floor(q)+.23);
        float d=length(fract(q)-.25-.48*float2(seed,hash(floor(q)+1.)));
        c+=l*(1.-smoothstep(0.,.051,d))*step(.66,seed)*(.13+shaft*.46);
    }
    return c;
}
struct Hit { float t; float3 p,n,halfSize; int key; bool black; };
constant int cheek = -2;
// A0 and C8 are centred at -23 and 28 in white-key units.
constant float keyCenter = 2.5;
constant float halfSpan = 26.;
constant float blockWidth = 1.85;
void box(thread Hit &h, Ray r,float3 c,float3 extent,float amount,int key,bool black) {
    // Inverse hinge rotation about the rear of each key.
    float angle=amount*(black ? .059:.042);
    float3 o=r.o,d=r.d;
    o.y+=angle*(o.z+2.85); d.y+=angle*d.z;
    o-=c;
    float3 inv=1./select(d,float3(.000001),abs(d)<.000001);
    float3 t=-o*inv,a=abs(inv)*extent;
    float3 nearT=t-a,farT=t+a;
    float z=max(max(nearT.x,nearT.y),nearT.z);
    if(z>min(min(farT.x,farT.y),farT.z)||z<=0.||z>=h.t)return;
    float3 p=o+d*z;
    float bevel=key==cheek ? .105:(black ? .045:.028);
    float3 edge=p-clamp(p,-extent+bevel,extent-bevel);
    float3 n=normalize(edge);
    n.z+=angle*n.y;
    h={z,p,normalize(n),extent,key,black};
}
int midi(int white) {
    int k=white+35;
    return (k/7)*12+whites[k%7];
}
Hit keyboard(Ray ray,constant float4* keys) {
    Hit h={10000.,0.,0.,0.,-1,false};
    float x=ray.o.x-ray.d.x*(ray.o.y/ray.d.y);
    int white=clamp(int(floor(x+.5)),-25,30);
    for(int i=white-1;i<=white+1;i++) {
        int key=midi(i);
        if(key<21||key>108) continue;
        box(h,ray,float3(i,-.369,3.18),float3(.49,.369,3.18),keys[key].x,key,false);
        float shift=accidentals[(i+35)%7];
        if(shift>0 && key<108)
            box(h,ray,float3(float(i)+shift,.135,2.),float3(.275,.405,2.),keys[key+1].x,key+1,true);
    }
    // Key blocks share the keybed's perspective, depth and reflection.
    if(abs(x-keyCenter)>halfSpan-2. && abs(x-keyCenter)<halfSpan+blockWidth+2.) {
        float cx=keyCenter+sign(x-keyCenter)*(halfSpan+.045+.5*blockWidth);
        box(h,ray,float3(cx,-.195,3.34),float3(.5*blockWidth,.645,3.34),0.,cheek,false);
    }
    return h;
}
float handShadow(float3 p,constant float4* bones,float2 strength) {
    float shade=0;
    for(int h=0;h<44;h+=22) {
        if(abs(p.x-bones[h+8].x)>8. || strength[h/22]<.015) continue;
        float weight=strength[h/22];
        float2 diff=p.xz-bones[h+8].xz-float2(.53,.37);
        shade+=weight*.33*exp(-dot(diff,diff)*.24);
        for(int i=h+3;i<h+20;i+=4) {
            float4 pad=bones[i];
            float height=max(0.,pad.y-p.y-pad.w);
            float2 d=p.xz-pad.xz-float2(.19,.22)*height;
            // The broad penumbra recedes on lift. Leave a narrow contact
            // shadow on the key directly beneath a resting finger pad.
            float radius=pad.w*.92+.36*height;
            shade+=weight*.72*exp(-dot(d,d)/sq(radius))/(1.+height*1.9);
            float3 bridge=bones[i-2].xyz-pad.xyz;
            float u=saturate(dot(p.xz-pad.xz,bridge.xz)/max(.001,dot(bridge.xz,bridge.xz)));
            float level=max(0.,height+u*bridge.y);
            float2 projected=p.xz-pad.xz-u*bridge.xz-float2(.22,.18)*level;
            shade+=weight*.29*exp(-dot(projected,projected)/sq(.32+.35*level))/(1.+level*.75);
        }
    }
    return min(.85,shade);
}
float3 keyBlock(Ray r,Hit h,float3 lamp) {
    float3 p=r.o+r.d*h.t;
    float3 v=reflect(r.d,h.n);
    float top=saturate(h.n.y);
    float rim=pow(1.-saturate(dot(h.n,-r.d)),3.);
    float u=abs(p.x-keyCenter)-halfSpan;
    float edge=min(min(u-.045,blockWidth+.045-u),6.68-p.z);
    // Ebonized wood. The broad lid reflection moves with the eye, and
    // the narrow highlight runs around the rolled outer edge.
    float3 color=float3(.049,.039,.036)*(.65+.35*top);
    color+=mix(float3(.50,.61,.77),lamp,.55)*(.062+.20*rim)*glow(v.z+.34,.45);
    color+=lamp*top*(.093*glow(p.z-.42*u-1.05,1.23)+.043*glow(p.z-5.45,.75));
    color+=lamp*(.14*rim+.16*glow(edge-.089,.024)*top);
    color+=lamp*.40*glow(edge-.172,.015)*top;
    color+=lamp*.24*glow(p.y+.47,.016)*(1.-top);
    color+=float3(.55,.65,.78)*.18*glow(v.x+.31,.075);
    return color*mix(.62,1.,smoothstep(0.,.53,p.z));
}
float3 ivory(Ray r,Hit h,constant Scene &s,constant float4 *keys,constant float4 *bones,bool mirror) {
    if(h.key==cheek)return keyBlock(r,h,lightColor(s.opt.x));
    float3 p=r.o+r.d*h.t,n=h.n;
    float4 state=keys[h.key];
    float3 lamp=lightColor(s.opt.x);
    float3 reflectDir=reflect(r.d,n);
    float3 light=normalize(float3(-5.,8.,4.));
    float lightX=p.x-s.opt.y;
    float intensity=.48+.42*glow(lightX+3.8,5.)+.24*glow(lightX-6.,4.);
    float face=clamp(n.y,0.,1.);
    float rim=pow(1.-saturate(dot(n,-r.d)),3.);
    float3 edge=h.halfSize-abs(h.p);
    float glint=glow(reflectDir.x+.43,.044)*glow(reflectDir.z+.58,.21);
    float band=glow(reflectDir.z+.22,.025)+glow(reflectDir.z-.78,.04);
    float grain=(hash(p.xz*float2(630,43))-.5)*.36;
    float3 c;
    if (h.black) {
        c=float3(.026,.024,.026)+(.035+.055*face)*intensity*mix(float3(.78,.82,.9),lamp,.34);
        c+=lamp*(.062*glow(p.z-3.3,.74)+.025*grain);
        // Reflections of the long piano lid and two diffused strip lights.
        float view=saturate(dot(n,-r.d));
        float lacquer=.055+.48*pow(1.-view,4.);
        float3 room=mix(float3(.16,.23,.30),lamp*.48,smoothstep(-.7,.6,reflectDir.x));
        c+=room*lacquer*(.38+.62*glow(reflectDir.z-.2,.66));
        c+=lamp*.37*glint+lamp*band*.69;
        c+=lamp*glow(p.z-1.24-.058*p.x,.29)*.046*face;
        c+=float3(.29,.34,.41)*glow(reflectDir.x-.03,.075)*.31;
        c+=lamp*glow(edge.z-.028,.011)*face*(.39+.28*cos(p.x));
        c+=float3(.7,.82,.99)*glow(edge.x-.033,.009)*.29*face;
        c*=.72+.28*smoothstep(0.,.7,p.z);
        c+=hue(state.z)*state.y*(.42+.85*glow(p.z,.8));
    } else {
        float ao=.57+.43*smoothstep(.002,.087,edge.x);
        int w=int(round(p.x-h.p.x))+35;
        // Only real black neighbours can cast a shadow on the end keys.
        float a=h.key<108 ? accidentals[w%7]:0.;
        float b=h.key>21 ? accidentals[(w-1)%7]:0.;
        float side=min(a>0?a-h.p.x:2.,b>0?1.-b+h.p.x:2.);
        float dist=length(max(float2(0),float2(side-.275,p.z-4.)));
        float shadow=.53+.47*smoothstep(0.,.19,dist);
        shadow*=1.-.31*glow(dist,.56);
        float back=smoothstep(0.,4.8,p.z);
        float3 base=mix(float3(.835,.856,.88),lamp,.45);
        c=base*(.35+.65*face)*(.62+.47*back)*(.66+.46*intensity);
        c+=float3(.104,.085,.059)*glow(p.z-5.48,1.12)*face;
        c+=grain*.027;
        c*=ao*mix(.58,1.,smoothstep(0.,.49,p.z))*shadow;
        c+=lamp*glow(edge.z-.025,.016)*face*.56;
        c+=lamp*(glint*.15+band*.14)+float3(.32,.3,.27)*glow(edge.x-.023,.007)*face;
        float3 glowTint=hue(state.z);
        c=mix(c,c*.32+glowTint*(.85+.32*glow(p.z,1.6)),state.y*.95);
    }
    c+=lamp*(.13*rim+.4*pow(saturate(dot(reflectDir,light)),80.));
    if(!mirror && s.screen.w>0.)c*=1.-handShadow(p,bones,s.opt.zw)*min(1.,s.screen.w*1.2);
    if(!mirror && s.opt.x==1.) c*=.83+.26*smoothstep(-.65,.3,sin(.77*p.x-.6*p.z));
    return c;
}
float3 stage(Ray r,float2 uv,constant Scene &s,constant float4* keys,constant float4* bones) {
    float3 lamp=lightColor(s.opt.x);
    float3 wall=r.o-r.d*(r.o.z/min(-.00001,r.d.z));
    float line=s.dir.w-uv.y;
    float3 ground=r.o-r.d*(r.o.y/r.d.y);
    // In the overhead view use a screen-space vanishing wall beyond the instrument.
    if(s.eye.w>300.)wall.y=line*s.up.w;
    float y=wall.y;
    float3 c=float3(.035,.027,.028);
    if(y>.0 && r.d.z<0.) {
        float edge=line/s.dir.w;
        float x=uv.x;
        if(edge>.52) {
            c=air(uv,s);
            if(x>.73) {
                float lid=.91-sq((x-.73)*3.2)*.35;
                float d=edge-lid;
                if(d<0.)c*=1.-.82*smoothstep(.73,.89,x);
                c+=lamp*smoothstep(.73,.81,x)*(glow(d,.002)*.77+glow(d-.02,.006)*.3);
            }
        } else {
            c=float3(.027,.024,.024)+lamp*(glow(x-.12,.24)*.125+glow(x-.88,.12)*.053);
            if(s.eye.w<300.) {
                Ray reflected={float3(wall.x,wall.y,.001),float3(r.d.xy,-r.d.z)};
                Hit h=keyboard(reflected,keys);
                if(h.key!=-1) c+=ivory(reflected,h,s,keys,bones,true)*.24*exp(-edge*5.1);
            }
            c+=lamp*(.13*glow(x-.15-edge*.27,.09)*edge+.042*glow(edge-.45,.025));
            c+=lamp*glow(edge-.465,.002)*.24;
        }
        c+=lamp*(.2+.5*glow(x-.17,.06)+.53*glow(x-.89,.03))*(glow(edge-.52,.0025)+.46*glow(edge-.48,.002));
        if(y<.19 && abs((s.eye.w>300. ? ground.x:wall.x)-keyCenter)<halfSpan) {
            float fiber=hash(uv*s.screen.xy*float2(.35,1.));
            c=float3(.47,.047,.035)*(.52+fiber*.29)*(.66+.34*sin(y*16.));
        }
    } else {
        float z=ground.z;
        float wood=glow(uv.x-.53,.31);
        c=float3(.019,.018,.021)+lamp*wood*(.034+.041*glow(z-7.6,.31));
        c+=lamp*(.08+.45*wood)*(glow(z-7.66,.018)+.32*glow(z-7.95,.017));
        if(z<6.4 && z>0.) c*=.3;
    }
    if((y<1. || s.eye.w>300.) && ground.z<9. && ground.z> -2. && r.d.y<0.) {
        Hit h=keyboard(r,keys);
        if(h.key!=-1)c=ivory(r,h,s,keys,bones,false);
    }
    return c;
}
fragment float4 piano(Vertex v [[stage_in]],constant Scene &s [[buffer(0)]],constant float4* keys [[buffer(1)]],constant float4* bones [[buffer(2)]]) {
    float2 uv=v.pos.xy/s.screen.xy;
    Ray ray=sight(uv,s);
    float3 c=stage(ray,uv,s,keys,bones);
    // Keys are analytic ray/box intersections on a full-screen triangle:
    // MSAA of triangle coverage alone cannot resolve a key edge. Re-trace
    // the footprint of high-contrast silhouettes and bevel glints only.
    float contrast=length(fwidth(c));
    if(uv.y>.18 && uv.y<.94 && contrast>.105) {
        float3 sum=0.;
        float2 tap=float2(.41,.15);
        for(int i=0;i<4;i++) {
            float2 sub=uv+tap/s.screen.xy;
            sum+=stage(sight(sub,s),sub,s,keys,bones);
            tap=float2(-tap.y,tap.x);
        }
        c=mix(c,sum*.25,.85*smoothstep(.105,.24,contrast));
    }
    c*=1.-.33*smoothstep(.33,.74,length(uv-.5));
    c+=(hash(v.pos.xy)-.5)*.016;
    return float4(c,1.);
}

vertex Vertex rollVertex(uint v [[vertex_id]],uint i [[instance_id]],constant Scene &s [[buffer(0)]],device const float4* bars [[buffer(1)]]) {
    float4 b=bars[2*i];
    float2 p=mix(float2(b.x-2.7*b.w,b.y-b.w),float2(b.x+2.7*b.w,b.z+1.9*b.w),corner(v));
    return {float4((p/s.screen.xy-.5)*float2(2,-2),0.,1.),i};
}
fragment float4 roll(Vertex v [[stage_in]],constant Scene &s [[buffer(0)]],device const float4* bars [[buffer(1)]]) {
    float4 b=bars[2*v.id], data=bars[2*v.id+1];
    float3 tint=hue(data.x);
    float y=v.pos.y,w=b.w,dy=(b.z-y)/w;
    float2 p=float2(v.pos.x-b.x,y-(b.y+b.z)*.5)/w;
    float radius=min(.26,(b.z-b.y)/w*.38);
    float2 a=abs(p)-float2(.5,(b.z-b.y)/w*.5)+radius;
    float d=min(max(a.x,a.y),0.)+length(max(a,0.))-radius;
    float mask=1.-smoothstep(-1./w,1./w,d);
    float bloom=glow(max(0.,d),.27);
    float dust=hash(floor(v.pos.xy*.86));
    float fall=1.-smoothstep(.0,1.,1.-dy*w/max(1.,b.z-b.y));
    float bevel=glow(d+.042,.035);
    float3 c=tint*(.1+bloom*.18+mask*(.18*abs(p.x)+.1*dust+.17*fall));
    c=mix(c,tint*.7+.29,bevel);
    c+=tint*(.66*glow(dy,.28)*bloom+.17*glow(d+.12,.08)*mask);
    float alpha=mask*.79+bloom*.36+.12*glow(max(0.,d),.7);
    float g=length(float2(p.x*.68,(y-data.w)/w*1.14));
    float flare=data.z*glow(g,.48);
    c+=tint*flare*1.3+.42*flare;
    alpha+=flare*1.8;
    alpha*=.77+data.y*.39;
    return float4(c,saturate(alpha)*abs(data.x)*smoothstep(0.,.115,v.pos.y/s.screen.y));
}

struct LegendVertex {
    float4 pos [[position]];
    float2 uv, local, halfSize;
    float scale, kind, side, opacity;
};
vertex LegendVertex legendVertex(uint v [[vertex_id]],uint i [[instance_id]],
                                constant Scene &s [[buffer(0)]],device const float4 *items [[buffer(1)]]) {
    float4 box=items[i*3],glyph=items[i*3+1],info=items[i*3+2];
    float2 local=(corner(v)*2.-1.)*(box.zw+1.);
    float2 ndc=((box.xy+local)/s.screen.xy-.5)*float2(2,-2);
    return {float4(ndc,0.,1.),glyph.xy+local*2./glyph.z,local,box.zw,glyph.z,glyph.w,info.x,info.y};
}
fragment float4 legendInk(LegendVertex v [[stage_in]],texture2d<float> atlas [[texture(0)]]) {
    constexpr sampler ink(coord::pixel,address::clamp_to_zero,filter::linear);
    float glyph=atlas.sample(ink,v.uv).r;
    bool small=v.kind<.5, digit=v.kind>1.5;
    float radius=small ? v.halfSize.y*.57:v.halfSize.y;
    float2 q=abs(v.local)-v.halfSize+radius;
    float d=min(max(q.x,q.y),0.)+length(max(q,0.))-radius;
    float mask=1.-smoothstep(-.68,.68,d);
    float3 paper=v.side<0 ? float3(.63,.85,1.):v.side>0 ? float3(1.,.84,.55):float3(1.);
    float3 base=small ? float3(.035,.030,.028):paper;
    if(digit)base=mix(base,float3(.05),smoothstep(-1.8*v.scale-.6,-1.8*v.scale+.6,d));
    float coverage=small ? (v.side==0. ? .56:.71):.98;
    float alpha=mix(coverage,1.,glyph);
    float3 color=mix(base*coverage,small ? mix(paper,float3(1.),.6):float3(.028),glyph);
    return float4(color/alpha,alpha*mask*v.opacity);
}

struct Skin { float4 p,n,weights; uint4 joints; };
struct Joint { float4 real, dual; };
float3 rotated(float4 q,float3 v) {
    return v+2.*cross(q.xyz,cross(q.xyz,v)+q.w*v);
}
struct HandVertex { float4 pos [[position, invariant]];float3 p,normal; float side,pressure; };
vertex HandVertex skinVertex(uint v [[vertex_id]],uint instance [[instance_id]],constant Scene &s [[buffer(0)]],
                    device const Skin *mesh [[buffer(1)]],constant Joint *mat [[buffer(2)]],constant float *lit [[buffer(3)]]) {
    if((instance==0 ? s.opt.z:s.opt.w)<.001) return {float4(0.,0.,2.,1.),0.,0.,0.,0.};
    Skin vert=mesh[v];
    uint4 j=vert.joints+instance*17;
    // Choose a common hemisphere. Both depth and colour passes must use
    // exactly the same transform, including at the thumb saddle joint.
    float4 anchor=mat[j.x].real;
    float4 q=anchor*vert.weights.x,d=mat[j.x].dual*vert.weights.x;
    for (int k=1;k<4;k++) {
        Joint joint=mat[j[k]];
        float w=dot(anchor,joint.real)<0. ? -vert.weights[k]:vert.weights[k];
        q+=w*joint.real;
        d+=w*joint.dual;
    }
    float inv=rsqrt(max(1.e-8,dot(q,q)));
    q*=inv;d*=inv;
    float3 shift=2.*(q.w*d.xyz-d.w*q.xyz+cross(q.xyz,d.xyz));
    float3 mirror=float3(instance==0 ? -1.:1.,1.,1.);
    float3 p=(rotated(q,vert.p.xyz)+shift)*mirror;
    float3 rel=p-s.eye.xyz;
    float w=dot(rel,s.dir.xyz);
    float x=dot(rel,s.side.xyz)*s.eye.w*2./s.side.w;
    float y=dot(rel,s.up.xyz)*s.eye.w*2./s.up.w+(1.-2.*s.dir.w)*w;
    float pressure=dot(vert.weights,float4(lit[j.x],lit[j.y],lit[j.z],lit[j.w]));
    return {float4(x,y,w*(w/(s.eye.w+32.)),w),p,rotated(q,vert.n.xyz)*mirror,mirror.x,pressure};
}
fragment float4 hands(HandVertex v [[stage_in]],constant Scene &s [[buffer(0)]],
                      constant float4 *bones [[buffer(2)]],constant float *lit [[buffer(3)]]) {
    float3 p=v.p,n=normalize(v.normal);
    float3 ray=normalize(p-s.eye.xyz);
    float3 rd=reflect(ray,n);
    float3 tint=v.side<0 ? ice:gold;
    float3 sun=lightColor(s.opt.x);
    float fres=pow(1.-saturate(dot(n,-ray)),2.05);
    float hemi=saturate(.5+.5*n.y);
    float diffuse=saturate(dot(n,normalize(float3(-.64,.71,-.31))));
    float strip=glow(rd.x+.46,.13)*glow(rd.z+.13,.91);
    float softbox=glow(rd.z+.79,.16)*(.35+.65*glow(rd.x,.58));
    float rim=glow(rd.z-.43,.027)*.63+glow(rd.y-.16,.027)*.72;
    float spark=pow(saturate(dot(rd,normalize(float3(.55,.72,.28)))),24.);
    float inner=glow(n.y+.22*n.x-.7,.094);
    float occ=0.;
    int base=v.side<0 ? 0:22;
    for(int i=base+1;i<base+20;i+=4) {
        float3 delta=bones[i].xyz-p;
        float dd=max(.01,dot(delta,delta));
        occ+=saturate(dot(n,delta)*rsqrt(dd))/(1.+dd*2.3);
    }
    float facing=1.-min(.47,occ*.79);
    float transmission=pow(saturate(dot(-n,normalize(float3(-.75,.45,-.32)))),2.);
    // Satin graphite in two temperatures, with a coloured rim. Reserve
    // the bright enamel for the skin of the finger actually loading the key.
    float3 body=v.side<0 ? float3(.32,.425,.535):float3(.50,.415,.335);
    float press=smoothstep(.28,.84,v.pressure);
    float3 enamel=v.side<0 ? float3(.21,.775,1.):float3(1.,.64,.16);
    float3 c=mix(body,enamel,press)*(.16+.54*diffuse+.32*hemi+.028*inner)*facing;
    float rimWeight=mix(.36,1.,max(press,smoothstep(.4,2.4,p.y)));
    c+=mix(tint,pearl,.36)*(.08*softbox+.072*strip+.034*rim+fres*.45*rimWeight);
    c+=mix(sun,pearl,.64)*(.047*glow(rd.x-.67,.16)+.18*spark);
    c+=pearl*(fres*fres*.23*rimWeight+.04*pow(strip,3.));
    c+=tint*(.046*glow(p.y,.76)+.078*transmission);
    // Preserve the knuckle shading on illuminated fingers.
    c+=enamel*press*(.20+.065*hemi)+.055*press*press;
    c+=tint*.075*smoothstep(.02,.25,v.pressure);
    float peak=max(c.x,max(c.y,c.z));
    c/=1.+.68*max(0.,peak-.92);
    float alpha=saturate(s.screen.w*(1.075+press*.22))*(v.side<0 ? s.opt.z:s.opt.w);
    float thumb=lit[v.side<0 ? 16:33];
    if(thumb>.01 && v.pressure<.15) {
        int start=v.side<0 ? 0:22;
        float dst=10.;
        for(int i=1;i<=2;i++){
            float3 a=bones[start+i].xyz-p,b=bones[start+i+1].xyz-p;
            float3 h=a-ray*dot(a,ray),segment=b-a;
            float3 d=segment-ray*dot(segment,ray);
            float k=saturate(-dot(h,d)/max(.00001,dot(d,d)));
            if(dot(a+segment*k,ray)>.42) dst=min(dst,length(h+d*k));
        }
        float mask=1.-smoothstep(.29,.40,dst);
        c=mix(c,.91*enamel+.17*pearl,thumb*mask);
        c+=pearl*glow(dst-.335,.038)*thumb*.6;
        alpha*=1.-.32*mask*thumb;
    }
    alpha*=1.-smoothstep(13.5,17.1,p.z);
    return float4(c,alpha);
}
