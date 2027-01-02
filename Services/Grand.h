#pragma once
#include <stdint.h>
#include <notify.h>
static inline void ivoryPostReady(const char *channel) { notify_post(channel); }
typedef struct IvoryPiano IvoryPiano;
// Full contact at 44.1 kHz. Accumulate partial contact in 1/32-frame
// units, separately from elapsed time on the felt/brightness envelopes.
enum { IvoryRecatchFrames = 2205, IvorySeated = 32*IvoryRecatchFrames };
// Only between listening examples, before frame zero of each clip.
enum { IvoryComparisonLead = 1323 };
IvoryPiano *ivoryCreate(void);
int ivoryBuildStrings(IvoryPiano *);
void ivoryPrepare(IvoryPiano *,double sourceA4);
void ivoryDestroy(IvoryPiano *);
int ivorySample(IvoryPiano *,int root,int layer,int pedalled,const int16_t *stereo,int frames);
void ivoryStrike(IvoryPiano *,int id,int pitch,int velocity);
void ivoryLift(IvoryPiano *,int id);
void ivoryDamper(IvoryPiano *,int amount);
void ivoryClick(IvoryPiano *,int accent);
void ivoryAcoustics(IvoryPiano *,int enabled);
void ivoryReset(IvoryPiano *);
typedef struct {
    int32_t frames;
    float gain,damping,cutoff,filter;
    int32_t contact;
} IvoryRelease;
// Additional loss in one partial, sampled at 240 ms intervals after
// an octave overlap. Only the producer examines the recorded layers.
enum { IvoryDecayPoints=6 };
typedef struct { float loss[IvoryDecayPoints]; } IvoryDecay;
typedef struct {
    int32_t frame,id,pitch,velocity;
    int32_t elapsed, keyReleased, attackPedal;
    float connection;
    int32_t returnFrames;
    int32_t singingFrames;
    int32_t bassOverlapFrame;
    // Distinct recent bass strings in the unbroken source pedal.
    int32_t bassNeighbours;
    float attackTrim;
    // Private scheduling outputs, initialized from the recorded voices.
    float partialPole,bassDepth;
    IvoryRelease release;
    IvoryDecay decay;
} IvoryStep;
void ivoryAdvanceRelease(IvoryStep *,int level,int frames);
int ivorySchedule(IvoryPiano *,const IvoryStep *,int count,double speed,int automatic);
int ivoryScheduleComparison(IvoryPiano *,const IvoryStep *,int count);
int ivoryRetime(IvoryPiano *,const IvoryStep *,int count,double speed);
void ivorySpeed(IvoryPiano *,double speed);
void ivoryAutomatic(IvoryPiano *,int automatic);
void ivoryEnd(IvoryPiano *);
void ivoryRender(IvoryPiano *,float *left,float *right,int frames);
