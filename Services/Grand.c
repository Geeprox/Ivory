#include "Grand.h"
#include <stdatomic.h>
#include <stdlib.h>
#include <string.h>
#include <math.h>

// One producer (PianoAudio's serial queue) and one consumer (the Core Audio
// render thread). The render path never allocates, takes locks or calls Swift.
enum { voices=96, bankSize=480, capacity=4096, board=5, modes=board+88,
       feltEdge=44, lightTouch=52,
       bassKeys=60-21, quantum=256, maxSteps=16384, actionSeed=281511 };
typedef struct {float c,s,x,y,pan,loss;} Resonance;
// Only the unison response to a bass key's own pedal recording is
// duplicated. Keep it separate from the motion caused by other strings.
typedef struct {float x,y,input[quantum];} PedalUnison;
typedef struct { int root,layer,pedalled,frames; int16_t *pcm; float trim,alignment,fall,late; } Sample;
typedef struct {
    const Sample *sample,*other;
    double phase,increment;
    float first,second;
    double position,step;
    float gain, damping, cutoff, filter, lpL,lpR;
    float hammer, bloom, connection, carry, late, power, transfer, attackTrim, shoulder;
    float bassOverlap, bassDepth, partialPole, partial[4], felt;
    int id, pitch, lifted, age, stopped, releaseAgeFrames, returnFrames, restruck, resumed;
    int previewStep, contact, pressure;
    IvoryDecay decay;
} Voice;
typedef struct {
    int kind,id,pitch,velocity,elapsed,keyReleased,attackPedal;
    float connection;
    int ticket,returnFrames,singingFrames,bassOverlapFrame,comparison;
    float attackTrim, partialPole, bassDepth;
    IvoryRelease release;
    IvoryDecay decay;
} Event;
struct IvoryPiano {
    Sample bank[bankSize];
    int count,damper,click,dryLayers;
    float tickFrequency;
    Resonance strings[modes];
    PedalUnison unison[bassKeys];
    float mechanism,low,high,damperNoise,wood;
    uint32_t seed;
    int bypass;
    Voice active[voices];
    Event events[capacity];
    _Atomic uint32_t read,write,overflow;
    IvoryStep timeline[3][maxSteps];
    _Atomic int owner[3];
    int current,cursor,countSteps,automatic;
    double clock,speed,tuning;
};
IvoryPiano *ivoryCreate(void) {
    IvoryPiano *p=calloc(1,sizeof(IvoryPiano));
    if(!p)return NULL;
    p->seed=actionSeed;
    p->tuning=1.;
    p->current=-1;
    // Short, wide soundboard modes and longer, narrow speaking strings.
    const float body[board]={98.5f,153.4f,269.1f,424.2f,711.6f};
    for(int j=0;j<modes;j++){
        int pitch=21+j-board;
        float hz=j<board?body[j]:440.f*exp2f((pitch-69)/12.f);
        float a=hz*(6.283185307f/44100);
        float decay=j<board ? 0.0014f+j*0.00041f:0.000047f+0.0000008f*(pitch-21);
        p->strings[j]=(Resonance){.s=sinf(a),.c=cosf(a),.loss=decay,
                                  .pan=j<board?(j%2?0.12f:-0.12f):0.005f*(pitch-68)};
    }
    return p;
}
static void clearResonance(IvoryPiano *p) {
    for(int i=0;i<modes;i++)p->strings[i].x=p->strings[i].y=0;
    for(int i=0;i<bassKeys;i++)p->unison[i].x=p->unison[i].y=0;
}

// Track the part of a string mode driven by its own recorded sustain,
// using exactly the same phase, loss and pedal travel as the full mode.
// Bound only that return above -52 dBFS (modal peak, before master gain).
// Leave cancelling motion alone and never subtract past its projection.
static inline float duplicate(PedalUnison *u,float input,float cs,float sn,float drive,
                              float x,float y){
    float next=cs*u->x-sn*u->y+drive*input;
    u->y=cs*u->y+sn*u->x;
    u->x=next;
    float power=u->x*u->x+u->y*u->y;
    const float limit=6.31e-6f;
    if(power<=limit)return 0;
    float projection=fminf(1,fmaxf(0,(x*u->x+y*u->y)/power));
    return projection*u->x*(1-sqrtf(limit/power));
}

static void resonate(IvoryPiano *p,float *l,float *r,int frames,float *const *wet) {
    if(p->bypass)return;
    uint8_t open[128]={0};
    for(int j=0;j<voices;j++){
        Voice *v=p->active+j;
        if(v->sample && !v->lifted && !v->stopped && (unsigned)v->pitch<128)open[v->pitch]=1;
    }
    // All modes still receive the original mix. A unison correction must
    // never feed back into the board, the sampled voice or a neighbour.
    float input[quantum];
    for(int i=0;i<frames;i++)input[i]=(l[i]+r[i])*0.5f;
    // A shallow lift can graze large excursions before it reaches the
    // much smaller sympathetic motion. Keep the board path independent.
    float travel=p->damper<=feltEdge ? p->damper/64.f:
        fminf(1,(feltEdge+(64.f-feltEdge)*(p->damper-feltEdge)/(lightTouch-feltEdge))/64.f);
    for(int j=0;j<modes;j++){
        int index=j-board,key=21+index;
        float raised=(key>=90 || open[key])?1:travel*travel;
        Resonance *mode=p->strings+j;
        float loss=mode->loss+(j<board?0:0.0026f*(1-raised));
        float drive=j<board?loss*0.11f:0.000019f*raised;
        float x=mode->x,y=mode->y,cs=(1-loss)*mode->c,sn=(1-loss)*mode->s;
        PedalUnison *u=(unsigned)index<bassKeys ? p->unison+index:NULL;
        const float *same=u ? wet[index]:NULL;
        if(u && !same && u->x==0 && u->y==0)u=NULL;
        if(!u && drive==0 && x==0 && y==0)continue;
        for(int i=0;i<frames;i++){
            float next=cs*x-sn*y+drive*input[i];
            y=cs*y+sn*x;x=next;
            float out=u ? x-duplicate(u,same?same[i]:0,cs,sn,drive,x,y):x;
            l[i]+=out*(1-mode->pan);r[i]+=out*(1+mode->pan);
        }
        if(u){
            if(fabsf(u->x)<1.e-18f)u->x=0;
            if(fabsf(u->y)<1.e-18f)u->y=0;
        }
        mode->x=fabsf(x)>1.e-18f?x:0;mode->y=fabsf(y)>1.e-18f?y:0;
    }
}
static float action(IvoryPiano *p) {
    if(p->bypass || p->mechanism+p->damperNoise<0.000001f)return 0;
    p->seed=p->seed*1664525u+1013904223u;
    float noise=(float)(int32_t)p->seed/2147483648.f;
    p->high+=0.21f*(noise-p->high);
    p->low+=0.052f*(p->high-p->low);
    p->wood+=0.022f*(p->low-p->wood);
    p->mechanism*=0.9964f;p->damperNoise*=0.9988f;
    return (p->high-p->low)*p->mechanism+(p->low-p->wood)*p->damperNoise;
}
void ivoryDestroy(IvoryPiano *p) {
    if (!p) return;
    for(int i=0;i<p->count;i++) free(p->bank[i].pcm);
    free(p);
}
int ivorySample(IvoryPiano *p,int root,int layer,int pedalled,const int16_t *stereo,int frames) {
    if(!p || !stereo || frames<2 || frames>44100*60 || p->count>=bankSize) return 0;
    int16_t *copy=malloc(4*(size_t)frames);
    if(!copy) return 0;
    memcpy(copy,stereo,4*(size_t)frames);
    // Apple packs attacks at independent gains. Measure stereo energy once
    // at load time so switching zones or pedal banks doesn't erase a note.
    double energy=0;
    int n=frames<8820?frames:8820;
    for(int i=0;i<n*2;i++){
        double x=copy[i]/32768.;
        energy+=x*x;
    }
    double rms=sqrt(energy/(2*n));
    float trim=fminf(4.5f,fmaxf(.36f,powf(.165f/fmax(.004,rms),.86f)));
    Sample *added=&p->bank[p->count++];
    // Measure how quickly this particular take loses energy. Some treble
    // samples decay much faster than their neighbours even with the key
    // held. Never compensate an absent tail or amplify the noise floor.
    float fall=0;
    if(frames>=24255 && rms>.004) {
        double body=0;
        for(int i=11025*2;i<24255*2;i++){
            double x=copy[i]/32768.;
            body+=x*x;
        }
        body=sqrt(body/(2*(24255-11025)));
        if(body>.0005) fall=fmin(1.,fmax(0.,(20*log10(rms/body)-5.0)/11.0));
    }
    // A second measurement catches a different failure: a healthy attack
    // and middle, but a rapidly vanishing upper string on a sustained key.
    float late=0;
    if(frames>=41895 && rms>.004 && root>=60) {
        double energy=0;
        for(int i=28665*2;i<41895*2;i++){
            double x=copy[i]/32768.;
            energy+=x*x;
        }
        double tail=sqrt(energy/(2*(41895-28665)));
        if(tail>.001) {
            double loss=20*log10(rms/tail);
            late=fmin(1.14,fmax(0.,(loss-9.)/8.));
            // A pedal take can lose over 22 dB in 800 ms. A fixed
            // ceiling masked the difference between these notes and
            // ordinary treble decay. Recover at most another 3 dB of
            // the recorded tail, smoothly, only while it still rings.
            late+=0.86*fmin(1.,fmax(0.,(loss-18.)/5.));
        }
    }
    *added=(Sample){root,layer,pedalled,frames,copy,trim,0,fall,late};
    if(!pedalled && layer>=p->dryLayers)p->dryLayers=layer+1;
    return 1;
}
// Self-contained modal piano. Build in RAM on the control queue, never on
// the audio thread. Two polarizations have different decay and tuning. The
// strike point suppresses some partials and a stiffer wire sharpens them.
// No sound bank, user recording or reference spectrum is read here.
int ivoryBuildStrings(IvoryPiano *p) {
    if (!p || p->count) return 0;
    for (int key=21; key<=108; key+=3) {
        double hz=440.*exp2((key-69)/12.);
        double stiffness=.000095+.00023*exp((38.-key)/9.)+.0003*exp((key-87.)/10.);
        double decay=.44+.67*pow(hz/440.,.80);
        int frames=(int)(44100*fmin(12.,8.4/decay+1.));
        float *a=calloc(frames*2,sizeof(float)),*b=calloc(frames*2,sizeof(float));
        int16_t *pcm=malloc(frames*4);
        if(!a || !b || !pcm){free(a);free(b);free(pcm);return 0;}
        for(int n=1;n<=45;n++) {
            double f=hz*n*sqrt((1+stiffness*n*n)/(1+stiffness));
            if(f>15800.)break;
            double node=sin(3.141592653589793*n*(.132-.018*(key-21)/87.));
            double g=node/pow(n,.76)/(1+f*f/11500000.);
            g*=fmin(1.,f/130.)*(.9+.1*cos(.019*f));
            double focus=1./(1.+.48*(n-1)*(n-1)+f*f/10800000.);
            double dark=g*focus,bright=g*(1-focus);
            // The central string carries the tail. Detuned neighbours
            // and upper modes descend faster into it after the hammer blow.
            for(int lane=-1;lane<=1;lane++) {
                double rate=decay*(lane ? 3.65:1)+.58*(n-1)+.081*(n-1)*(n-1);
                double phase=1.25*sin(n*1.426)+lane*.32;
                double ang=6.283185307179586*f*(1+lane*(.00062+.18/(hz+100.)))/44100.;
                double attenuation=exp(-rate/44100.);
                double cs=cos(ang)*attenuation,sn=sin(ang)*attenuation;
                double x=cos(phase),y=sin(phase);
                double spread=.19*(key-60)/48.+lane*.32;
                double level=lane ? .25:.50;
                float dl=dark*level*(1-spread),dr=dark*level*(1+spread);
                float bl=bright*level*(1-spread),br=bright*level*(1+spread);
                int stop=(int)fmin(frames,44100*10./rate);
                for(int j=0;j<stop;j++){
                    float s=(float)y;
                    a[2*j]+=dl*s;a[2*j+1]+=dr*s;
                    b[2*j]+=bl*s;b[2*j+1]+=br*s;
                    double next=x*cs-y*sn;y=x*sn+y*cs;x=next;
                }
            }
        }
        // Short filtered felt impulse in the instrument, independent of
        // the mechanical damper and key-return noises in the mixer.
        uint32_t seed=18321u+key;
        float high=0,low=0;
        for (int j=0;j<3600;j++){
            seed=1664525u*seed+1013904223u;
            high+=.23f*((seed>>8)/8388608.f-1.f-high);
            low+=.041f*(high-low);
            float thud=.16f*(high-low)*expf(-j/530.f);
            a[2*j]+=thud;a[2*j+1]+=thud;
        }
        for(int layer=0;layer<3;layer++) {
            float top=.065f+.14f*layer;
            float peak=0;
            for(int i=0;i<frames*2;i++)peak=fmaxf(peak,fabsf(a[i]+b[i]*top));
            float norm=30000.f/fmaxf(.0001f,peak);
            for(int j=0;j<frames;j++){
                float env=fminf(1.f,fminf((frames-j)/8820.f,j/(245.f-layer*71.f)));
                for(int k=2*j;k<2*j+2;k++)
                    pcm[k]=(int16_t)lrintf((a[k]+b[k]*top)*norm*env);
            }
            if(!ivorySample(p,key,layer,0,pcm,frames)){free(a);free(b);free(pcm);return 0;}
        }
        free(a);free(b);free(pcm);
    }
    ivoryPrepare(p,440);
    return p->count;
}
// Align only the attacks. The consolidated instrument has one identical
// decay for all dynamics of each key. Inverting entire takes for a negative
// initial correlation cancels those decays when two layers overlap.
static float correlation(const Sample *a,const Sample *b,int lag){
    int n=a->frames<b->frames?a->frames:b->frames;
    if(n>8820)n=8820;
    double xy=0,xx=0,yy=0;
    for(int k=180;k<n-180;k+=4){
        for(int c=0;c<2;c++) {
            double x=a->pcm[2*k+c],y=b->pcm[2*(k+lag)+c];
            xy+=x*y;xx+=x*x;yy+=y*y;
        }
    }
    return (float)(xy/sqrt(fmax(1.,xx*yy)));
}
// Called once before publishing the bank. Limit the alignment to 3.5 ms,
// then taper back to the original sample positions before the shared tail.
void ivoryPrepare(IvoryPiano *p,double sourceA4){
    if(sourceA4>=415 && sourceA4<=466)p->tuning=440./sourceA4;
    for(int layer=1;layer<p->dryLayers;layer++)for(int j=0;j<p->count;j++){
        Sample *b=&p->bank[j];
        if(b->layer!=layer || b->frames<8820)continue;
        for(int i=0;i<p->count;i++){
            Sample *a=&p->bank[i];
            if(a->root!=b->root || a->pedalled!=b->pedalled || a->layer+1!=layer)continue;
            int range=(int)fminf(154,ceilf(0.56f*44100.f/(440*exp2f((b->root-69)/12.f))));
            float best=-2;int shift=0;
            for(int lag=-range;lag<=range;lag++){
                float score=correlation(a,b,lag)-0.00055f*abs(lag);
                if(score>best){best=score;shift=lag;}
            }
            int last=b->frames-2<110250?b->frames-2:110250;
            if(shift)for(int k=0;k<last;k++){
                int f=shift>0?k:last-1-k;
                float u=fmaxf(0,(f-6615.f)/(last-6615.f));
                float pos=f+shift*(1-u*u*(3-2*u));
                int index=(int)floorf(pos);
                for(int c=0;c<2;c++){
                    int16_t x=index<0?0:b->pcm[2*index+c];
                    int16_t y=index<0?0:b->pcm[2*index+2+c];
                    float ramp=fminf(1,f/88.f);
                    b->pcm[2*f+c]=(int16_t)lrintf((x+(y-x)*(pos-index))*ramp);
                }
            }
            b->alignment=fmaxf(0,correlation(a,b,0));
            break;
        }
    }
}
static int post(IvoryPiano *p,Event e) {
    uint32_t w=atomic_load_explicit(&p->write,memory_order_relaxed);
    uint32_t r=atomic_load_explicit(&p->read,memory_order_acquire);
    if(w-r>=capacity){ atomic_store(&p->overflow,1);return 0; }
    p->events[w%capacity]=e;
    atomic_store_explicit(&p->write,w+1,memory_order_release);
    return 1;
}
static void voiceAttacks(const IvoryPiano *,IvoryStep *,int,double,int);
// Single producer. A positive ticket can be superseded until the renderer
// claims it (-1). A ticket outlives every older event still in the ring.
static int enqueueTimeline(IvoryPiano *p,const IvoryStep *steps,int count,double speed,int automatic,int retime,int comparison) {
    if(!steps || count<=0 || count>maxSteps || !(speed>=.05 && speed<=5))return 0;
    for(int i=0;i<count;i++) if(steps[i].frame<0 || (i && steps[i].frame<steps[i-1].frame))return 0;
    int ticket=1+(int)(atomic_load_explicit(&p->write,memory_order_relaxed)%(capacity*2));
    for(int pass=0;pass<6;pass++) {
        int i=pass%3,prior=atomic_load(&p->owner[i]);
        // A tempo edit must never take ownership from a pending seek
        // or the currently audible score.
        if(retime && prior>0)continue;
        if(prior<0 || !atomic_compare_exchange_strong(&p->owner[i],&prior,ticket))continue;
        memcpy(p->timeline[i],steps,count*sizeof(IvoryStep));
        voiceAttacks(p,p->timeline[i],count,speed,automatic);
        Event replacement={.kind=retime?11:7,.id=i,.pitch=count,.velocity=(int)round(speed*100000)*(automatic?1:-1),
                           .ticket=ticket,.comparison=comparison};
        if(post(p,replacement))return 1;
        atomic_store(&p->owner[i],0);
        return 0;
    }
    return 0;
}
int ivorySchedule(IvoryPiano *p,const IvoryStep *steps,int count,double speed,int automatic) {
    return enqueueTimeline(p,steps,count,speed,automatic,0,0);
}
int ivoryScheduleComparison(IvoryPiano *p,const IvoryStep *steps,int count) {
    return enqueueTimeline(p,steps,count,1,1,0,1);
}
int ivoryRetime(IvoryPiano *p,const IvoryStep *steps,int count,double speed) {
    return enqueueTimeline(p,steps,count,speed,1,1,0);
}
void ivorySpeed(IvoryPiano *p,double speed){if(speed>=.05 && speed<=5)post(p,(Event){8,0,0,(int)round(speed*100000)});}
void ivoryAutomatic(IvoryPiano *p,int automatic){post(p,(Event){9,0,0,automatic});}
void ivoryEnd(IvoryPiano *p){post(p,(Event){10,0,0,0});}
void ivoryStrike(IvoryPiano *p,int id,int pitch,int v) {post(p,(Event){1,id,pitch,v});}
void ivoryLift(IvoryPiano *p,int id) {post(p,(Event){2,id,0,0});}
void ivoryDamper(IvoryPiano *p,int v) {post(p,(Event){3,0,0,v});}
void ivoryClick(IvoryPiano *p,int accent) {post(p,(Event){5,0,0,accent});}
void ivoryReset(IvoryPiano *p) {post(p,(Event){4,0,0,0});}
void ivoryAcoustics(IvoryPiano *p,int enabled){post(p,(Event){6,0,0,enabled});}
// Model a finite clearance between felt and string. At the top of a
// fractional release, longer strings can still touch the felt while the
// treble is free. These are virtual travel units, not a hardware CC curve.
static inline int stringTravel(int pedal,int pitch) {
    if(pedal<=feltEdge || pedal>=64 || pitch<=45)return pedal;
    int clearance=pitch>=57 ? lightTouch:64-(pitch-45);
    if(pedal>=clearance)return 64;
    return feltEdge+(pedal-feltEdge)*(64-feltEdge)/(clearance-feltEdge);
}
static inline int feltPressure(int pedal) {
    return pedal>=64 ? 0:pedal<=32 ? 32:64-pedal;
}
static inline void advanceContact(Voice *v,int frames) {
    if(v->damping>=1 || frames<=0)return;
    v->releaseAgeFrames+=frames;
    if(v->contact<IvorySeated && v->pressure>0){
        int remaining=IvorySeated-v->contact;
        int advance=frames>IvorySeated ? IvorySeated:frames*v->pressure;
        v->contact+=advance>remaining ? remaining:advance;
    }
}
static void damping(Voice *v,int pedal) {
    pedal=stringTravel(pedal,v->pitch);
    float open=(float)pedal/64;
    // A closing damper takes the bright partials first. More felt area
    // contacts a wound string. Ease the spectral loss on a slow return
    // and at partial pedal depth, without changing the fundamental T60.
    float bass=fminf(1,fmaxf(0,(76-v->pitch)/36.f));
    float contact=(.042f+.069f*bass)*(1-.6f*v->connection);
    float cutoff=.38f+open*.60f-contact*(1-open)*(1-open);
    if(!v->stopped && !v->restruck && v->contact>=IvorySeated &&
       (pedal>=64 || (pedal>0 && cutoff>v->cutoff)))return;
    v->returnFrames=0;
    // Dampers touch the strings after key release. Partial travel shortens
    // the decay and progressively absorbs the upper harmonics.
    if(v->stopped) {v->damping=0.992f;return;}
    // On the same string the new hammer takes over the residual vibration.
    // A second full-length copy beats against the first, so a few samples
    // of timing drift turn into several dB of spurious accent. Transfer the
    // old attack over ~11 ms (one time constant); the new take, other keys
    // and soundboard keep ringing. Pedal changes cannot undo this transfer.
    if(v->restruck) {v->damping=0.998f;v->cutoff=0.32f;return;}
    if(!v->lifted || v->pitch>=90) {v->damping=1;v->cutoff=1;return;}
    if(pedal>=64) {
        // A quick catch can still sustain a ringing note. Once the damper
        // has seated, the next pedal must not reopen every previous tail.
        v->damping=1;v->cutoff=1;v->releaseAgeFrames=0;v->contact=0;
        return;
    }
    // The upper part of the damper travel brushes rather than seats.
    // Never reset contact on a fractional move or restore lost energy.
    v->pressure=feltPressure(pedal);
    float seconds=(0.85f-0.006f*(v->pitch-60))*(1+3.8f*open*open);
    // A gentle key return closes the damper more gradually. There is no
    // deferred note-off, and the pedal cannot revive a settled string.
    seconds*=1+0.29f*v->connection;
    v->damping=expf(-6.907755f/(44100*seconds));
    v->cutoff=cutoff;
}
static inline float feltRate(const Voice *v){
    if(v->stopped || v->restruck || v->damping>=1)return .005f;
    return .0022f-.00115f*v->connection;
}
static float touchConnection(int velocity,float connection){
    float gentle=fminf(1,fmaxf(0,(116-velocity)/56.f));
    return fminf(1,fmaxf(0,connection))*(.6f+.4f*gentle);
}
static void dispatch(IvoryPiano *p,Event e) {
    if(e.kind==11){
        if(!atomic_compare_exchange_strong(&p->owner[e.id],&e.ticket,-1))return;
        // Swift changes only releases beyond the lookahead. Preserve
        // the sample clock, live voices, pedal and the consumed prefix.
        p->speed=e.velocity/100000.;
        int ok=p->current>=0 && p->countSteps==e.pitch;
        if(ok && p->cursor>0) {
            IvoryStep a=p->timeline[p->current][p->cursor-1],b=p->timeline[e.id][p->cursor-1];
            ok=a.frame==b.frame && a.id==b.id && a.velocity==b.velocity;
        }
        if(ok && p->cursor<p->countSteps)
            ok=p->timeline[e.id][p->cursor].frame>=p->clock-1;
        if(ok) {
            atomic_store(&p->owner[p->current],0);
            p->current=e.id;
        } else atomic_store(&p->owner[e.id],0);
        return;
    }
    if(e.kind==7 || e.kind==4 || e.kind==10) {
        if(p->current>=0)atomic_store(&p->owner[p->current],0);
        p->current=-1;
        if(e.kind==7){
            if(!atomic_compare_exchange_strong(&p->owner[e.id],&e.ticket,-1))return;
            // Only a claimed A/B clip owns the transition. Let the previous
            // voices take the normal soft stop before starting its clock.
            if(e.comparison)dispatch(p,(Event){4});
            p->clock=e.comparison ? -IvoryComparisonLead:0;
            p->cursor=0;p->current=e.id;p->countSteps=e.pitch;
            p->speed=abs(e.velocity)/100000.;p->automatic=e.velocity>0;return;
        }
        if(e.kind==10){
            for(int i=0;i<voices;i++) {
                Voice *v=p->active+i;
                if(v->sample && v->id>=0){v->lifted=1;damping(v,0);}
            }
            return;
        }
    }
    if(e.kind==8){p->speed=e.velocity/100000.;return;}
    if(e.kind==9){p->automatic=e.velocity;return;}
    if(e.kind==5){p->click=1544;p->tickFrequency=e.velocity ? 0.232f:0.174f;return;}
    if(e.kind==6 && p->bypass==!e.velocity)return;
    if(e.kind==6 || e.kind==4) {
        if(e.kind==6)p->bypass=!e.velocity;
        p->click=0;p->mechanism=p->damperNoise=p->low=p->high=p->wood=0;
        clearResonance(p);
        if(e.kind==6)return;
    }
    // Only a movement through the seated range makes a full stop sound.
    if(e.kind==3 && (p->damper>feltEdge)!=(e.velocity>feltEdge))
        p->damperNoise=fminf(0.012f,p->damperNoise+(e.velocity>feltEdge?0.0024f:0.0052f));
    if(e.kind==3 || e.kind==4) p->damper=e.kind==4 ? 0:e.velocity;
    Voice *slot=NULL;
    float quietest=INFINITY,residual=0;
    for(int i=0;i<voices;i++) {
        Voice *v=p->active+i;
        if(!v->sample) {slot=v;quietest=-1;continue;}
        if(e.kind==4 || (e.kind==1 && e.id==v->id && !v->lifted)) v->stopped=1;
        int lift=e.kind==2 && e.id==v->id && !v->lifted;
        if(lift) {
            v->lifted=1;
            p->mechanism=fminf(0.017f,p->mechanism+0.0055f*v->gain/(1+v->age/88200.f));
        }
        if(e.kind>=3 || (e.kind==2 && e.id==v->id) || v->stopped) damping(v,p->damper);
        if(lift && e.returnFrames>0 && !p->damper && !v->stopped && v->pitch<90)
            v->returnFrames=(int)round(fmin(0.081*44100,e.returnFrames/p->speed));
        if(e.kind==1 && v->pitch==e.pitch && v->lifted && !v->stopped) {
            if(!v->restruck && !e.elapsed)residual=fmaxf(residual,v->power);
            // A key still travelling back cannot defer a new hammer strike.
            v->returnFrames=0;v->restruck=1;damping(v,p->damper);
        }
        float importance=(v->lifted ? 1.0f:8.0f)*v->gain/(1+v->age/44100.f);
        if(importance<quietest){slot=v;quietest=importance;}
    }
    if(e.kind!=1 || !slot) return;
    // Equal power velocity interpolation. One logical voice owns both
    // streams, including releases, stealing, pedal and repeated attacks.
    int wet=e.elapsed && p->automatic ? e.attackPedal:p->damper>=64;
    int c5=p->dryLayers==16;
    int four=p->dryLayers==4 && !wet;
    int layer=four ? (e.velocity<59 ? 0:e.velocity<86 ? 1:2) : (e.velocity<73 ? 0:1);
    float mix=four ? (e.velocity-32-layer*27)/27.f:(e.velocity-33-layer*40)/40.f;
    if(c5){
        // One continuous keyboard, even through a pedal change. The C5 has
        // sixteen dry strikes per root and uses the shared physical damper.
        static const int centers[16]={14,22,29,35,41,47,52,58,64,71,78,85,93,102,113,124};
        wet=0;
        layer=0;
        while(layer<14 && e.velocity>centers[layer+1])++layer;
        mix=(float)(e.velocity-centers[layer])/(centers[layer+1]-centers[layer]);
    }
    mix=fminf(1,fmaxf(0,mix));
    const Sample *best[2]={NULL,NULL};
    int penalty[2]={999,999};
    for(int i=0;i<p->count;i++){
        const Sample *s=p->bank+i;
        for(int j=0;j<2;j++) {
            int d=abs(e.pitch-s->root)+7*abs(layer+j-s->layer)+10*(s->pedalled!=wet);
            if(d<penalty[j]){penalty[j]=d;best[j]=s;}
        }
    }
    if(!best[0] || !best[1])return;
    if(best[0]==best[1])mix=0;
    float strength=powf(e.velocity/100.0f,1.28f);
    // Separate touch colour from loudness. The close-miked bank loses
    // body quickly above middle C. Preserve fortissimo attacks and let
    // quieter strokes open up after the hammer has left the string.
    float upper=fminf(1,fmaxf(0,(e.pitch-49)/27.f));
    float gentle=fminf(1,fmaxf(0,(116-e.velocity)/56.f));
    float connected=touchConnection(e.velocity,e.connection);
    float carry=connected*upper*(best[0]->fall*(1-mix)+best[1]->fall*mix);
    float late=fminf(1,connected*2.1f)*upper*(best[0]->late*(1-mix)+best[1]->late*mix);
    float corr=best[0]->root==best[1]->root && best[0]->pedalled==best[1]->pedalled ?
               best[1]->alignment:0;
    float align=1.f/sqrtf(1.f+corr*sinf(mix*3.14159265f));
    float first=cosf(mix*1.57079633f)*best[0]->trim*align;
    float second=sinf(mix*1.57079633f)*best[1]->trim*align;
    *slot=(Voice){.sample=best[0],.other=best[1],.id=e.id,.pitch=e.pitch,.gain=0.69f*strength,
                  .connection=connected,.carry=carry,.late=late,.hammer=0.10f+0.18f*gentle+0.15f*connected,
                  .bloom=0.05f+upper*(0.19f+0.10f*gentle)+0.12f*connected,
                  .first=first,.second=second,.increment=p->tuning*exp2((e.pitch-best[1]->root)/12.0),
                  .step=p->tuning*exp2((e.pitch-best[0]->root)/12.0),.damping=1,.cutoff=1,.filter=1};
    if(c5){
        // Close mics accentuate the hammer. Ease the transient on joined
        // notes and support just the measured early/late loss of each take.
        // Keep detached strikes distinct and don't loop or extend a sample.
        slot->gain*=1.14f;
        slot->hammer=.11f+.086f*gentle+.18f*connected;
        slot->bloom=.046f+.168f*upper+.212f*connected;
        slot->carry*=1.08f;
        slot->late*=.83f;
    }
    // Carry some measured string energy into the new attack, without
    // copying its phase. Limit reinforcement to 1.6 dB even if a soft
    // note follows a loud one. Never feed a transfer back into itself.
    if(residual>0){
        float rms=.165f*slot->gain*(1-slot->hammer);
        slot->transfer=sqrtf(1+fminf(.44f,.60f*residual/(rms*rms+1e-9f)))-1;
    }
    slot->attackTrim=e.attackTrim;
    if(e.singingFrames>0){
        // On a repeated, sustained melody note let residual vibration
        // support the body instead of creating a second hammer accent.
        float hold=fminf(1,fmaxf(0,(e.singingFrames-22050)/22050.f))*connected;
        slot->transfer*=1-.31f*hold;
        float fall=fminf(1,slot->late+carry);
        slot->late+=.36f*hold*fall;
        // A forte stroke needs its body too. A fixed boost here favours
        // soft pedal samples and reduces contrast across long phrases.
        slot->bloom+=(.024f+.041f*fminf(1,strength))*connected*fall;
        // Let projecting high notes sit back without changing the ratio
        // between the hammer and the singing tail of a sustained note.
        float treble=fminf(1,fmaxf(0,(e.pitch-81)/8.f));
        float projection=fminf(1,fmaxf(0,(e.velocity-64)/24.f));
        slot->gain*=1-.18f*treble*projection;
        // Projected legato on the four-layer bank can select a much
        // brighter hammer sample. Ease that transient only. Keep player
        // strikes and written accents unchanged.
        if(p->automatic && p->dryLayers==4 && e.connection>0){
            slot->felt=.54f*fminf(1,fmaxf(0,(e.velocity-56)/24.f));
            // Fill only the gap between the hammer and the existing late
            // compensation. Use the recorded fall of both selected layers.
            float loss=best[0]->fall*(1-mix)+best[1]->fall*mix;
            float high=fminf(1,fmaxf(0,(e.pitch-71)/10.f));
            slot->shoulder=.15f*connected*high*gentle*fmaxf(0,(loss-.42f)/.58f)*(1-hold);
            slot->late+=.12f*hold*high*loss;
        }
    }
    if(e.bassOverlapFrame>0 && p->automatic){
        slot->bassOverlap=e.bassOverlapFrame/p->speed;
        slot->bassDepth=e.bassDepth;
        slot->partialPole=e.partialPole;
        slot->decay=e.decay;
    }
    if(e.elapsed>0){
        double samples=e.elapsed/p->speed;
        slot->position=samples*slot->step;
        slot->phase=samples*slot->increment;
        slot->lifted=e.keyReleased;
        slot->resumed=1;
        if(slot->lifted && e.release.damping>0 && p->automatic) {
            slot->gain*=e.release.gain;
            slot->releaseAgeFrames=e.release.frames;
            slot->contact=e.release.contact;
            slot->pressure=feltPressure(stringTravel(p->damper,slot->pitch));
            slot->damping=e.release.damping;
            slot->cutoff=e.release.cutoff;
            slot->filter=e.release.filter;
        }
    }
}
static void playStep(IvoryPiano *p,IvoryStep step){
    if(step.id>=0){
        if(!step.keyReleased || p->automatic)
            dispatch(p,(Event){step.velocity?1:2,step.id,step.pitch,step.velocity,
                              step.elapsed,step.keyReleased,step.attackPedal,step.connection,
                              .returnFrames=step.returnFrames,.singingFrames=step.singingFrames,
                              .bassOverlapFrame=step.bassOverlapFrame,
                              .attackTrim=step.attackTrim,.partialPole=step.partialPole,
                              .bassDepth=step.bassDepth,.release=step.release,.decay=step.decay});
    } else if(p->automatic)dispatch(p,(Event){3,0,0,step.velocity});
}
// Four-point interpolation keeps the attack spectrum stable as keys are
// transposed across a sample zone. Replicate the two edge samples.
static inline float sampleAt(const Sample *s,int i,float u,int channel) {
    const int16_t *a=s->pcm+2*i+channel;
    float y0=i?a[-2]:a[0],y1=a[0],y2=a[2],y3=i+2<s->frames?a[4]:a[2];
    return y1+0.5f*u*((y2-y0)+u*((2*y0-5*y1+4*y2-y3)+u*(3*(y1-y2)+y3-y0)));
}
static inline int signalAt(const Voice *v,double position,double phase,float *left,float *right){
    const Sample *s=v->sample;
    int j=(int)position;
    int k=(int)phase;
    int aLive=j+1<s->frames && v->first>0.00001f,bLive=k+1<v->other->frames && v->second>0.00001f;
    if((!aLive && !bLive) || v->gain<0.000035f)return 0;
    float x=0,y=0;
    if(aLive){
        float u=(float)(position-j);
        x=sampleAt(s,j,u,0)*v->first;
        y=sampleAt(s,j,u,1)*v->first;
    }
    if(bLive){
        float u=(float)(phase-k);
        x+=sampleAt(v->other,k,u,0)*v->second;
        y+=sampleAt(v->other,k,u,1)*v->second;
    }
    *left=x;*right=y;
    return 1;
}
static inline float envelope(const Voice *v,float samples){
    float a=fminf(1,samples*(1.f/17640.f)*(1+0.34f*v->connection));
    float body=a*a*(3-2*a);
    float gain=v->gain*((1-v->hammer)+(v->hammer+v->bloom)*body);
    if(v->shoulder>0 && samples>4410 && samples<35280){
        float t=fminf(1,fminf((samples-4410)/8820.f,(35280-samples)/17640.f));
        gain*=1+v->shoulder*t*t*(3-2*t);
    }
    if(v->carry>0 && samples<72765.f){
        float ramp=fminf(1,(72765.f-samples)/41013.f);
        gain*=1+0.67f*v->carry*body*ramp*ramp*(3-2*ramp);
    }
    if(v->late>0 && samples>14553.f && samples<88200.f){
        float rise=fminf(1,(samples-14553.f)/20286.f);
        float fade=fminf(1,(88200.f-samples)/41454.f);
        gain*=1+v->late*rise*rise*(3-2*rise)*fade*fade*(3-2*fade);
    }
    // Keep the held string and isolated pedal tails intact. After another
    // bass enters, ease only the released layer back into the room. Using
    // sample age keeps playback, sparse attack preview and seeks in sync.
    if(v->bassDepth>0 && !v->partialPole && v->lifted && samples>v->bassOverlap){
        float t=(samples-v->bassOverlap)*(1.f/4410.f);
        gain*=1-v->bassDepth*(t*t/(1+t*t));
    }
    return gain/32768.f;
}
// A trim only voices this attack. Return continuously to the original
// sample body, keeping energy measurements for future restrikes independent.
static inline float attack(const Voice *v,float samples){
    float scale=1;
    if(v->transfer>0 && samples<11025.f){
        float t=samples/11025.f;
        scale+=v->transfer*(1-t*t*(3-2*t));
    }
    if(v->attackTrim && samples<8379.f){
        float t=fmaxf(0,(samples-3969.f)/4410.f);
        scale*=1+v->attackTrim*(1-t*t*(3-2*t));
    }
    return scale;
}
// Producer only. Sparse preview of the actual selected layers and the
// strings still ringing under the next chord. Share dispatch and envelopes
// with playback, but never touch live voices or allocate on the audio thread.
static float previewLoss(const Voice *v,int frames){
    if(v->damping>=1 || !frames)return 1;
    int contact=v->releaseAgeFrames-v->returnFrames;
    int duration=frames+(contact<0?contact:0);
    if(duration<=0)return 1;
    // Approximate the moving felt by its midpoint during the seating ramp.
    float travel=3175.f+1640.f*v->connection;
    float start=fmaxf(0,contact),seat=fminf(duration,fmaxf(0,travel-start));
    float phase=(start+.5f*seat)/travel;
    if(v->returnFrames>0)phase*=1-.75f*v->connection*(1-phase);
    float weighted=v->restruck || v->stopped ? duration:duration-.88f*seat*(1-phase);
    return powf(v->damping,weighted);
}
void ivoryAdvanceRelease(IvoryStep *s,int level,int frames){
    IvoryRelease r=s->release;
    if(!r.damping)r=(IvoryRelease){.gain=1,.damping=1,.cutoff=1,.filter=1};
    Voice v={.pitch=s->pitch,.lifted=1,.releaseAgeFrames=r.frames,
             .connection=touchConnection(s->velocity,s->connection),
             .damping=r.damping,.cutoff=r.cutoff,.contact=r.contact};
    damping(&v,level);
    r.gain*=previewLoss(&v,frames);
    advanceContact(&v,frames);
    r.frames=v.releaseAgeFrames;
    r.contact=v.contact;
    r.filter=v.cutoff+(r.filter-v.cutoff)*powf(1-feltRate(&v),frames);
    r.cutoff=v.cutoff;
    r.damping=v.damping;
    s->release=r;
}
static void previewAdvance(IvoryPiano *p,int frames){
    for(int j=0;j<voices;j++){
        Voice *v=p->active+j;
        if(!v->sample)continue;
        if(frames>3*44100-v->age){v->sample=NULL;continue;}
        v->gain*=previewLoss(v,frames);
        if(v->gain<.000035f){v->sample=NULL;continue;}
        advanceContact(v,frames);
        v->position+=frames*v->step;
        v->phase+=frames*v->increment;
        v->age+=frames;
    }
}
static float previewLevel(const IvoryPiano *p){
    // Stratified offsets avoid phase-locking to a particular piano key.
    enum { n=144 };
    float left[n]={0},right[n]={0};
    for(int j=0;j<voices;j++){
        const Voice *v=p->active+j;
        if(!v->sample || v->gain<.003f)continue;
        float loss=previewLoss(v,2570);
        for(int i=0;i<n;i++){
            int offset=640+28*i+(i*13%29);
            float x,y;
            if(!signalAt(v,v->position+v->step*offset,v->phase+v->increment*offset,&x,&y))break;
            float age=(float)(v->position/v->step)+offset;
            float gain=loss*envelope(v,age)*attack(v,age);
            left[i]+=x*gain;right[i]+=y*gain;
        }
    }
    float power=0;
    for(int i=0;i<n;i++)power+=left[i]*left[i]+right[i]*right[i];
    return 10*log10f(1.e-12f+power/(2*n));
}
static float residualPower(const Voice *v){
    float sum=0;
    int count=0;
    for(int f=0;f<1764 && f<=v->age;f+=31){
        float x,y;
        if(!signalAt(v,v->position-v->step*f,v->phase-v->increment*f,&x,&y))continue;
        float gain=envelope(v,(float)(v->position/v->step)-f);
        sum+=(x*x+y*y)*gain*gain;
        count++;
    }
    return count?sum/(2*count):0;
}
// At 44.1 kHz this gives a bandwidth of about 12 Hz. Use the same
// coefficient to place the pole and to normalize the pass band.
static const float partialWidth=.00085f;
// Measure the same partial in four windows, separately for each channel.
// Keep the complex amplitudes so opposite phases cancel before deciding
// whether any intervention is warranted. Producer queue only.
typedef struct {float lr,li,rr,ri;} Pressure;
static float cross(Pressure a,Pressure b){
    return a.lr*b.lr+a.li*b.li+a.rr*b.rr+a.ri*b.ri;
}
static int project(const Voice *v,float offset,float cs,float sn,Pressure *p,float *total){
    float re=1,im=0;
    for(int i=0;i<128;i++){
        float x,y,t=offset+i*27;
        if(!signalAt(v,v->position+t*v->step,v->phase+t*v->increment,&x,&y))return 0;
        float g=envelope(v,(float)(v->position/v->step)+t);
        x*=g;y*=g;
        p->lr+=x*re;p->li+=x*im;p->rr+=y*re;p->ri+=y*im;
        if(total)*total+=x*x+y*y;
        float next=re*cs-im*sn;im=im*cs+re*sn;re=next;
    }
    return 1;
}
static void sharedPartial(const IvoryPiano *p,const Voice *a,const Voice *b,IvoryStep *s){
    float root=440*exp2f((a->pitch-69)/12.f),other=440*exp2f((b->pitch-69)/12.f);
    float hz=0;
    for(int h=2;h<=6 && h*root<360;h++){
        float f=h*root,g=roundf(f/other)*other;
        if(fabsf(f-g)<1.5f){hz=.5f*(f+g);break;}
    }
    if(!hz)return;
    float lag=fmaxf(0,(float)(a->position/a->step)-a->bassOverlap);
    if(b->position/b->step+1<lag)return;
    float aa=0,bb=0,ab=0,total=0;
    float omega=6.283185307f*hz/44100;
    float cs=cosf(omega*27),sn=sinf(omega*27);
    Pressure old[4]={0},fresh[4]={0};
    for(int j=0;j<4;j++){
        float t=2205+j*4410-lag;
        if(!project(a,t,cs,sn,old+j,&total) || !project(b,t,cs,sn,fresh+j,&total))return;
        aa+=cross(old[j],old[j]);
        bb+=cross(fresh[j],fresh[j]);
        ab+=cross(old[j],fresh[j]);
    }
    // Skip unrelated, quiet, or out-of-phase pairs. For two pressures A
    // and B, solve |gA+B|² = |A|² + |B|². Leave the new strike intact.
    if(ab<=0 || ab<.04f*64*total)return;
    // An octave can complete an arpeggio whose first bass string is
    // still sounding under the pedal. Include its *remaining* pressure,
    // without applying another filter to that string or to the new key.
    float earlier=0,otherCoupling=0;
    if(b->pitch-a->pitch==12){
        for(int i=0;i<voices;i++){
            const Voice *v=p->active+i;
            if(!v->sample || !v->lifted || v->pitch>=a->pitch || v->restruck ||
               v->stopped || v->damping<1 || v->position/v->step<=a->position/a->step)continue;
            float fundamental=440*exp2f((v->pitch-69)/12.f),n=roundf(hz/fundamental);
            if(n>6 || fabsf(hz-n*fundamental)>=1.5f)continue;
            float scale=v->partialPole ? 1-v->bassDepth:1;
            for(int j=0;j<4;j++){
                Pressure tail={0};
                if(project(v,2205+j*4410-lag,cs,sn,&tail,NULL)){
                    earlier+=scale*cross(old[j],tail);
                    otherCoupling+=scale*cross(fresh[j],tail);
                }
            }
        }
    }
    float k=ab/aa;
    // The four-layer bank can leave a projecting bass overtone beneath
    // the next key. Allow extra headroom only for a strong, positively
    // correlated partial, never on the new attack or the old fundamental.
    // Four 128-point stereo projections. A quiet old string (-39 dBFS
    // or less) can still provide important support under a held melody.
    float power=aa/(4.f*128*128);
    float focus=p->dryLayers==4 ? fminf(1,ab/(.12f*64*total))*
        fminf(1,fmaxf(0,(power-.000126f)/.000125f)):0;
    float limit=.55f+.24f*focus;
    // An octave doubles a fundamental. Other coincidences between
    // upper partials are less exposed and need a firmer threshold.
    float threshold=b->pitch-a->pitch==12 ? 0:.095f*(1-focus);
    float weight=fminf(1,fmaxf(0,(ab/(aa+bb)-threshold)/(.195f-.075f*focus-threshold)));
    // A repeat already damped the earlier take of the same key. Discount
    // the inherited power (1 + transfer)^2 - 1 before treating another tail.
    weight*=1-b->transfer*(2+b->transfer);
    // A strong second strike can mask the same overtone in the tail.
    // Share its energy budget in proportion to the coherent component.
    float shared=focus*fminf(1,ab/sqrtf(aa*bb)*2);
    float depth=weight*fminf(limit,1+k-sqrtf(1+k*k-.65f*shared));
    if(earlier>0){
        // For a third pressure C, solve |gA+B+C|² = |A|²+|B|²+|C|².
        // Cap B·C by A·C so the old key cannot absorb an unrelated
        // pair's excess. Fade toward this estimate for a quiet tail.
        float collision=fminf(earlier,fmaxf(0,otherCoupling));
        float pressure=(ab+earlier)/aa;
        float goal=1+pressure-sqrtf(fmaxf(0,1+pressure*pressure-2*collision/aa-.65f*shared));
        float confidence=fminf(1,earlier/(.04f*(aa+bb)));
        depth+=confidence*fmaxf(0,fminf(limit,goal)-depth);
    }
    if(depth>s->bassDepth){
        s->bassDepth=depth;
        s->partialPole=2*cosf(omega)*(1-partialWidth);
    }
}
static float unit(float x){return fminf(1,fmaxf(0,x));}
enum { decayStride=10584, attackGuard=4410 }; // 240 and 100 ms at 44.1 kHz
// In some layers a bass second harmonic outlasts its own fundamental.
// A static cut based on the first attack either misses the later beat
// or suppresses the entire tail. Measure the actual transposed stereo
// voices as the octave settles. Use absolute sample ages even on seeks.
static void octaveDecay(const Voice *a,const Voice *b,IvoryStep *s,
                        const IvoryStep *next,int remaining,double rate){
    float hz=880*exp2f((a->pitch-69)/12.f);
    if(hz>=360 || a->bassOverlap<=0)return;
    float omega=6.283185307f*hz/44100;
    float pole=2*cosf(omega)*(1-partialWidth);
    if(s->partialPole && fabsf(s->partialPole-pole)>1.e-6f)return;
    float lag=fmaxf(0,(float)(a->position/a->step)-a->bassOverlap);
    if(b->position/b->step+1<lag)return;
    // A new strike replaces the measured layer and phase. End this
    // prediction at a retake or damper contact. A key-up by itself
    // leaves the sample ringing under the pedal.
    int64_t origin=(int64_t)s->frame+s->bassOverlapFrame-s->elapsed;
    double until=(IvoryDecayPoints+1)*decayStride;
    for(int i=0;i<remaining;i++){
        const IvoryStep *e=next+i;
        double time=(e->frame-origin)/rate;
        if(time>=until)break;
        if(e->id<0 ? e->velocity<64:e->velocity && (e->pitch==a->pitch || e->pitch==b->pitch)){
            until=time;
            break;
        }
    }
    float cs=cosf(omega*27),sn=sinf(omega*27);
    float lowC=cosf(omega*13.5f),lowS=sinf(omega*13.5f);
    for(int j=0;j<IvoryDecayPoints;j++){
        // Only use complete windows inside the lifetime of this pair.
        if((j+1)*decayStride+5243>=until)break;
        float aa=0,bb=0,ab=0,base=0,energy=0;
        for(int k=0;k<3;k++){
            Pressure x={0},y={0},root={0};
            float offset=(j+1)*decayStride+(k-1)*(decayStride/3)-1714-lag;
            if(!project(a,offset,cs,sn,&x,&energy) ||
               !project(a,offset,lowC,lowS,&root,NULL) ||
               !project(b,offset,cs,sn,&y,NULL))return;
            aa+=cross(x,x);bb+=cross(y,y);ab+=cross(x,y);base+=cross(root,root);
        }
        // A 128-point complex projection has power |X|² / 128²
        // averaged over both stereo channels. Never fill in a cancellation.
        if(aa<=base || energy<=0 || ab<=0 || bb<=0)continue;
        float power=fminf(aa,bb)/(3.f*128*128);
        float dominant=unit((aa/(64*energy)-.42f)/.29f)*unit(1-base/aa);
        float audible=unit((power-.000063f)/.00019f); // fade in from -42 to -36 dBFS
        float reinforcement=unit((ab/sqrtf(aa*bb)-.04f)/.18f);
        float loss=.56f*dominant*audible*reinforcement;
        if(loss>0){
            s->decay.loss[j]=loss;
            s->partialPole=pole;
        }
    }
}
static void checkBass(IvoryPiano *p,IvoryStep *steps,int next,int countSteps){
    for(int i=0;i<voices;i++){
        Voice *v=p->active+i;
        if(!v->sample || !v->previewStep || !v->lifted || v->position/v->step+1<v->bassOverlap)continue;
        IvoryStep *s=&steps[v->previewStep-1];
        int count=0;
        Voice *octave=NULL;
        v->previewStep=0;
        if(p->damper<64 || v->restruck || v->stopped || v->damping<1)continue;
        for(int j=0;j<voices;j++){
            Voice *b=p->active+j;
            if(!b->sample || b->pitch==v->pitch || b->restruck || b->stopped || b->damping<1)continue;
            // Near-silent background keys must not turn a sparse pedal
            // into a dense one. Ignore tails already below -62 dBFS.
            if(b->pitch<60 && b->gain>.04f && (b->age<2205 || residualPower(b)>6.31e-7f))count++;
            if(b->pitch<=v->pitch || b->pitch>65)continue;
            // Seeking past both key-ups still restores the two pedalled
            // strings. Match the original overlap, not any earlier tail.
            if(b->lifted && !(v->resumed && b->resumed &&
                fabs(v->position/v->step-v->bassOverlap-b->position/b->step)<=1))continue;
            sharedPartial(p,v,b,s);
            if(b->pitch==v->pitch+12)octave=b;
        }
        if(count>=6 || s->bassNeighbours>=6){
            s->partialPole=0;
            s->bassDepth=.50f*fminf(1,fmaxf(0,(56-v->pitch)/8.f));
        } else if(p->dryLayers==4 && octave){
            octaveDecay(v,octave,s,steps+next,countSteps-next,p->speed);
        }
        v->partialPole=s->partialPole;
        v->bassDepth=s->bassDepth;
    }
}
typedef struct {int begin,end,lead;float level,db;int heldByPedal,ringingBass;} AttackGroup;
// Estimate how much of a light pedal return is exposed between these
// two attacks. A held note, a deep change or a simultaneous key release
// must not turn this into a general attack compressor.
static float brushContact(const IvoryStep *steps,const AttackGroup *a,const AttackGroup *b,double rate){
    if(!a->ringingBass || !a->heldByPedal)return 0;
    float pressure=0;
    for(int j=a->end;j+1<b->begin;j++){
        const IvoryStep *s=steps+j;
        if(s->id>=0 || s->velocity<lightTouch || s->velocity>=64)return 0;
        pressure+=(64-s->velocity)*(s[1].frame-s->frame);
        if(s[1].id<0 && s[1].velocity>=64)
            return unit(pressure/(float)(rate*IvorySeated));
    }
    return 0;
}
static int ringingBass(const IvoryPiano *p){
    if(!p->automatic || p->damper<64)return 0;
    for(int i=0;i<voices;i++){
        const Voice *v=p->active+i;
        if(v->sample && v->lifted && v->pitch<56 && v->damping==1 &&
           !v->restruck && !v->stopped && residualPower(v)>6.31e-7f)return 1;
    }
    return 0;
}
static int connectedPair(IvoryStep x,IvoryStep y,const AttackGroup *a,const AttackGroup *b){
    int gap=y.frame-x.frame;
    if(gap<4851 || gap>=29988 || x.connection<=0 || a->level<=-54 || b->level<=-54)return 0;
    // A finger may already have moved to the next grip while the
    // pedal still carries the old key. Keep genuinely short strokes short.
    return x.singingFrames>=.42f*gap && (gap-x.singingFrames<6615 || a->heldByPedal);
}
// Keep soft responses intact. Apply the stronger compensation gradually
// as the touch enters the brighter velocity layers.
static float projectedTouch(int velocity){
    return fminf(1,fmaxf(0,(velocity-48)/24.f));
}
static void voiceAttacks(const IvoryPiano *instrument,IvoryStep *steps,int count,double rate,int automatic){
    int any=0,hasBassOverlap=0;
    for(int i=0;i<count;i++){
        if(steps[i].singingFrames>0 || steps[i].bassOverlapFrame>0)any=1;
        if(steps[i].bassOverlapFrame>0)hasBassOverlap=1;
        steps[i].attackTrim=steps[i].partialPole=steps[i].bassDepth=0;
        steps[i].decay=(IvoryDecay){0};
    }
    if(!any || !instrument->count)return;
    IvoryPiano *p=calloc(1,sizeof *p+count*sizeof(AttackGroup));
    if(!p)return;
    p->count=instrument->count;
    memcpy(p->bank,instrument->bank,sizeof(Sample)*p->count);
    p->dryLayers=instrument->dryLayers;
    p->tuning=instrument->tuning;
    p->speed=rate;p->automatic=automatic;
    AttackGroup *groups=(AttackGroup *)(p+1);
    int size=0;
    for(int i=0,k;i<count;i=k){
        if(i)previewAdvance(p,(int)fmin(4*44100,round((steps[i].frame-steps[i-1].frame)/rate)));
        int lead=-1;
        int previousRinging=0;
        for(k=i;k<count && steps[k].frame==steps[i].frame;k++){
            IvoryStep s=steps[k];
            if(s.id>=0 && s.velocity && !s.elapsed){
                if(s.singingFrames>0)lead=k;
                for(int j=0;j<voices;j++){
                    Voice *v=p->active+j;
                    if(size && s.singingFrames>0 && p->damper>=64 && v->sample &&
                       v->id==steps[groups[size-1].lead].id && v->lifted && v->damping==1 &&
                       !v->restruck && !v->stopped)previousRinging=1;
                    if(v->sample && v->pitch==s.pitch && v->lifted && !v->restruck)
                        v->power=residualPower(v);
                }
            }
            playStep(p,s);
            if(s.bassOverlapFrame>0){
                for(int j=0;j<voices;j++){
                    Voice *v=p->active+j;
                    if(v->sample && v->id==s.id && v->pitch<56 && automatic)v->previewStep=k+1;
                }
            }
        }
        checkBass(p,steps,k,count);
        if(lead<0)continue;
        if(size)groups[size-1].heldByPedal=previousRinging;
        // A low melody on its own has no accompaniment to balance.
        groups[size++]=(AttackGroup){i,k,lead,previewLevel(p),0,0,hasBassOverlap && ringingBass(p)};
    }
    for(int i=1;i<size;i++){
        AttackGroup *a=groups+i-1,*b=groups+i;
        IvoryStep x=steps[a->lead],y=steps[b->lead];
        // Correct local excess in opposite directions. Leave room
        // for a written accent and never bridge a rest or staccato.
        if(x.connection<=.35f || !connectedPair(x,y,a,b))continue;
        float loud=projectedTouch((x.velocity+y.velocity)/2);
        float margin=.78f-.06f*loud+.034f*abs(y.velocity-x.velocity);
        // Smooth connected notes at similar touch on the four-layer
        // keyboard. Leave a velocity accent its full margin.
        if(p->dryLayers==4)margin-=.19f*fmaxf(0,1-abs(y.velocity-x.velocity)/8.f);
        float jump=b->level-a->level;
        float excess=fmaxf(0,fabsf(jump)-margin);
        float correction=(.44f+.05f*loud)*excess+(.15f+.02f*loud)*fmaxf(0,excess-1);
        // A changing pedal tail can make a connected attack stand out.
        // Ease only excess contrast, never compress the ringing bass.
        if(a->ringingBass || b->ringingBass){
            correction+=.025f*excess;
            // During a supported half-change the bass floor is moving.
            // Use a small part of the existing attack margin to keep
            // the next connected note from popping out or falling away.
            correction+=fminf(.075f,.12f*brushContact(steps,a,b,rate)*excess);
            // The sampled bass tail changes the apparent contrast
            // between close, equally voiced melody notes. Compensate
            // only within a connected pair and preserve written accents.
            if(p->dryLayers==4)correction+=.05f*excess*unit(1-abs(x.velocity-y.velocity)/8.f);
        }
        float db=copysignf(fminf(1.4f,correction),jump);
        a->db+=db;b->db-=db;
    }
    // A correction against one chord can make its other neighbour worse.
    // Project adjacent trims back inside the original contrast, working
    // both ways so a repeated key cannot inherit an isolated accent.
    for(int pass=0;pass<2;pass++)for(int j=1;j<size;j++){
        int i=pass?size-j:j;
        AttackGroup *a=groups+i-1,*b=groups+i;
        IvoryStep x=steps[a->lead],y=steps[b->lead];
        int connected=connectedPair(x,y,a,b);
        // A chord's trim must not add an accent on a repeated key across
        // a short gap. Preserve the original contrast when the pedal is up.
        int repeat=y.pitch==x.pitch && x.connection>.35f && y.frame-x.frame<29988 &&
                   y.frame-x.frame>=4851 && abs(x.velocity-y.velocity)<=6;
        if(!connected && !repeat)continue;
        float d=b->level-a->level;
        float limit=fabsf(d);
        if(y.pitch==x.pitch && (connected || a->heldByPedal)){
            float weight=.53f+.06f*projectedTouch(x.velocity);
            if(p->dryLayers==4)weight+=.14f;
            if(a->ringingBass || b->ringingBass)weight+=.03f;
            limit-=weight*fmaxf(0,limit-.55f);
        }
        float target=d+b->db-a->db;
        float adjustment=copysignf(.5f*fmaxf(0,fabsf(target)-limit),target);
        a->db+=adjustment;b->db-=adjustment;
    }
    for(int i=0;i<size;i++){
        AttackGroup g=groups[i];
        float db=fmaxf(-1.55f,fminf(1.55f,g.db));
        // Preserve an exposed pickup from silence. A held destination
        // must also not acquire a transient boost at the expense of its tail.
        int keys=0;
        for(int j=g.begin;j<g.end;j++)if(steps[j].id>=0 && steps[j].velocity)keys++;
        int pickup=keys==1 && !i;
        if(pickup || steps[g.lead].singingFrames>28665)db=fminf(0,db);
        for(int j=g.begin;j<g.end;j++){
            IvoryStep *s=steps+j;
            if(s->id>=0 && s->velocity && !s->elapsed)s->attackTrim=exp2f(db/6.0206f)-1;
        }
    }
    free(p); // the PCM is borrowed from the prepared, immutable bank
}
// A narrow bandpass with unity gain at the shared partial. Per-string
// state keeps the fundamental, the rest of the chord and the room intact.
static inline float relieve(float in,float *z,float pole,float amount){
    float band=partialWidth*in+z[0];
    z[0]=pole*band+z[1];
    z[1]=-partialWidth*in-(1-2*partialWidth)*band;
    return in-amount*band;
}
static inline float decayAt(const IvoryDecay *curve,float elapsed){
    if(elapsed<=attackGuard || elapsed>=(IvoryDecayPoints+1)*decayStride)return 0;
    float t=elapsed*(1.f/decayStride);
    int n=(int)t;
    float a=n ? curve->loss[n-1]:0;
    float b=n<IvoryDecayPoints ? curve->loss[n]:0;
    float u=n ? t-n:(elapsed-attackGuard)*(1.f/(decayStride-attackGuard));
    return a+(b-a)*u*u*(3-2*u);
}
static void renderSpan(IvoryPiano *p,float *l,float *r,int frames) {
    float *wet[bassKeys]={0};
    memset(l,0,frames*sizeof(float));memset(r,0,frames*sizeof(float));
    for(int i=0;i<voices;i++) {
        Voice *v=p->active+i;
        const Sample *s=v->sample;
        if(!s)continue;
        float rate=feltRate(v);
        // Inspect the actual layers, not the current pedal position. A
        // later pedal catch does not turn a dry strike into a pedal take.
        float *same=NULL;
        int key=v->pitch-21;
        if(!p->bypass && (unsigned)key<bassKeys && s->pedalled && v->other->pedalled){
            if(!wet[key]){
                wet[key]=p->unison[key].input;
                memset(wet[key],0,frames*sizeof(float));
            }
            same=wet[key];
        }
        for(int f=0;f<frames;f++) {
            float x,y;
            if(!signalAt(v,v->position,v->phase,&x,&y)){v->sample=NULL;break;}
            v->phase+=v->increment;
            int contact=v->releaseAgeFrames-v->returnFrames;
            if(contact>=0) v->filter+=rate*(v->cutoff-v->filter);
            // Absolute string time keeps a resumed key past its hammer attack.
            float samples=(float)(v->position/v->step);
            float touch=v->filter;
            if(v->felt>0 && samples<22050){
                float t=fminf(1,(22050-samples)*(1.f/11025.f));
                touch*=1-v->felt*t*t*(3-2*t);
            }
            v->lpL+=touch*(x-v->lpL);
            v->lpR+=touch*(y-v->lpR);
            float gain=envelope(v,samples)*fminf(1,v->age/(v->resumed?352.f:48.f));
            float left=v->lpL*gain,right=v->lpR*gain;
            if(v->partialPole && v->lifted && samples>v->bassOverlap){
                float t=(samples-v->bassOverlap)*(1.f/2205.f);
                float amount=v->bassDepth*(t*t/(1+t*t));
                amount+=(1-amount)*decayAt(&v->decay,samples-v->bassOverlap);
                left=relieve(left,v->partial,v->partialPole,amount);
                right=relieve(right,v->partial+2,v->partialPole,amount);
            }
            // Stereo power, smoothed over roughly 30 ms. Keep this on
            // the voice so the result is independent of render block size.
            v->power+=.00075f*(.5f*(left*left+right*right)-v->power);
            float onset=attack(v,samples);
            l[f]+=left*onset;r[f]+=right*onset;
            // Keep the hammer transient out of the sustain estimate. Fade
            // in the measured drive from 50 to 150 ms, once per strike.
            if(same)same[f]+=unit((v->age-2205.f)/4410.f)*.5f*(left*onset+right*onset);
            // A returning damper takes time to seat. Limit this to
            // ordinary key/pedal releases. A stop must always be fast.
            float loss=1-v->damping;
            float travel=3175.f+v->connection*1640.f;
            if(contact<0) loss=0;
            else if(!v->stopped && !v->restruck && contact<travel) {
                float phase=contact/travel;
                // A moving key has a lighter initial felt contact than
                // an abrupt pedal lift. Only interpolate within the
                // seating interval. Never extend the pedal catch window.
                if(v->returnFrames>0) phase*=1-0.75f*v->connection*(1-phase);
                loss*=0.12f+0.88f*phase;
            }
            v->gain*=1-loss;
            advanceContact(v,1);
            v->position+=v->step;
            v->age++;
        }
    }
    resonate(p,l,r,frames,wet);
    for(int i=0;i<frames;i++){
        float release=action(p);l[i]+=release;r[i]+=release;
        if(p->click>0){
            int age=1544-p->click--;
            float tick=0.106f*sinf(p->tickFrequency*age)*expf(-age*0.0044f);
            l[i]+=tick;r[i]+=tick;
        }
        l[i]=l[i]/sqrtf(1+0.6f*l[i]*l[i]);
        r[i]=r[i]/sqrtf(1+0.6f*r[i]*r[i]);
    }
}
void ivoryRender(IvoryPiano *p,float *l,float *r,int frames) {
    uint32_t at=atomic_load_explicit(&p->read,memory_order_relaxed);
    uint32_t end=atomic_load_explicit(&p->write,memory_order_acquire);
    int overflow=atomic_exchange(&p->overflow,0);
    while(at!=end) {
        Event e=p->events[at++%capacity];
        if(!overflow)dispatch(p,e);
        else if(e.kind==7 || e.kind==11)atomic_compare_exchange_strong(&p->owner[e.id],&e.ticket,0);
    }
    if(overflow)dispatch(p,(Event){4,0,0,0});
    atomic_store_explicit(&p->read,at,memory_order_release);
    int pos=0;
    while(pos<frames){
        int size=frames-pos<quantum ? frames-pos:quantum;
        if(p->current>=0 && p->cursor<p->countSteps){
            if(p->clock<0){
                if(size > -p->clock)size=(int)-p->clock;
                renderSpan(p,l+pos,r+pos,size);
                pos+=size;p->clock+=size;
                if(p->clock==0){
                    // Reset only between examples, never at normal score
                    // boundaries. Identical strokes now get identical noise.
                    for(int i=0;i<voices;i++)if(p->active[i].stopped)p->active[i].sample=NULL;
                    clearResonance(p);
                    p->seed=actionSeed;
                }
                continue;
            }
            IvoryStep step=p->timeline[p->current][p->cursor];
            double remaining=(step.frame-p->clock)/p->speed;
            if(remaining<.5) {
                playStep(p,step);
                p->cursor++;
                continue;
            }
            if(remaining<size)size=(int)round(remaining);
            p->clock+=size*p->speed;
        }
        renderSpan(p,l+pos,r+pos,size);
        pos+=size;
    }
}
