"""Cross-check an Ivory --songs run against local stems, never a reference score."""
import argparse
from pathlib import Path
import json
import numpy as np

RATE=22050

def db(x):
    return 20*np.log10(np.maximum(x,1e-8))

def frames(pcm,times,offset):
    # Hann-windowed spectral peaks at the recorded key. Fixed 93 ms
    # integration window, independent of the network frame probabilities.
    idx=np.round((times+offset)*RATE).astype(int)[:,None]+np.arange(2048)
    return np.pad(pcm,(2048,4096))[idx+2048]*np.hanning(2048)

def level(pcm,times,pitch,offset):
    # Sum the first three harmonic bands at a small tuning tolerance.
    hz=440*2.**((pitch-69)/12.)
    x=frames(pcm,times,offset)
    f=np.abs(np.fft.rfft(x,n=4096,axis=1))/512.
    energy=np.zeros(len(times))
    for h in range(1,4):
        bins=np.rint(h*hz*4096/RATE).astype(int)
        peak=f[np.arange(len(times))[:,None],np.clip(bins[:,None]+np.arange(-1,2),1,2048)].max(axis=1)
        energy+=peak**2/h
    return db(np.sqrt(energy))

def analyze(work,index):
    base=work/f"song-{index}"
    tracks=[np.memmap(base.with_suffix(f".{i}.f32"),dtype="<f4",mode="r") for i in range(4)]
    if not base.with_suffix(".json").exists():
        print(index,"no score, confirm NO LINE in --songs output")
        for j in (0,3):
            samples=tracks[j]
            bins=[float(db(np.std(samples[a:a+RATE*10]))) for a in range(0,len(samples),RATE*10)]
            print("Piano",j,"10 s RMS dBFS",[round(x,1) for x in bins],"bins below -80",sum(x < -80 for x in bins))
        return
    raw=json.loads(base.with_suffix(".json").read_text())
    notes=raw["notes"]
    pitch=np.array([r["heard"] for r in notes])
    start=np.array([r["start"] for r in notes])
    v=np.array([r["vocal"] for r in notes])
    basic=np.array([r["basic"] for r in notes])
    post=np.stack([level(pcm,start,pitch,.012) for pcm in tracks])
    rise=post[[0,3]]-np.stack([level(tracks[i],start,pitch,-.100) for i in (0,3)])
    # This is a stricter diagnostic, not a calibrated probability. A repeated
    # note under pedal can be correct even with little new energy.
    # The vocal stem can contain very faint echoes of the piano even
    # in an instrumental intro. Require audible energy and dominance.
    conflict=(post[1]>post[[0,3]].max(axis=0)+3)&(post[1]>-50)
    supported=(rise.min(axis=0)>3)&(post[[0,3]].min(axis=0)>-60)&~conflict
    strong=supported&~(v&(post[1]>-50))
    seconds=raw["duration"]
    density=np.histogram(start,bins=np.arange(0,seconds+10,10))[0]
    gaps=np.diff(np.r_[0,start,seconds])
    k=int(np.argmax(gaps))
    print(raw["name"],"seconds",round(seconds,2),"elapsed",round(raw["elapsed"],1),"tempo",round(raw["tempo"],1))
    print("notes",len(notes),"skipped",raw["skipped"],"vocal onsets",raw["voiceCount"],"matches",v.sum(),
          "vocal stronger",conflict.sum(),"dominant matches",int((v&conflict).sum()),"both attacks",supported.sum(),"basic",basic.sum())
    print("10-second bins",density.tolist(),"active",sum(density>0),"max gap",
          round(gaps[k],2),"from",np.r_[0,start][k])
    print("RMS dBFS",[round(float(db(np.sqrt(np.mean(p**2)))),1) for p in tracks])
    print("source types", {s:sum(r["source"]==s for r in notes) for s in set(r["source"] for r in notes)})
    for a in range(0,int(seconds),30):
        mask=(start>=a)&(start<a+30)
        print("from",a,"s, notes",int(mask.sum()),"both attacks",int((mask&supported).sum()),
              "basic",int((mask&basic).sum()))
    print("first and last",start[0],start[-1],"phrases",len(raw["phrases"]),
          "repeated",sum(p[2] for p in raw["phrases"]))
    def describe(a,b):
        return (a,b,round(float(start[a]),2),round(float(start[b-1]),2),pitch[a:b].tolist(),
                "clear",int(strong[a:b].sum()),"basic",int(basic[a:b].sum()),"vocal",int(v[a:b].sum()))
    if raw["exercise"]:
        print("auto",describe(raw["exercise"][0],raw["exercise"][-1]+1))
    # Distinct pitches in at most one octave. Do not cross long gaps.
    runs=[]
    for a in range(len(notes)-4):
        b=a+5
        while b<=len(notes):
            p=pitch[a:b]
            if (start[b-1]-start[a]>15 or np.max(np.diff(start[a:b]))>1.05
                    or np.ptp(p)>12 or not strong[a:b].all()):break
            if len(np.unique(p))>=3:runs.append((b-a,int(basic[a:b].sum()),-a))
            b+=1
    print("distinct starting positions with 5+ consecutive clear notes",len({a for _,_,a in runs}))
    taken=set()
    for n,_,minus_a in sorted(runs,reverse=True):
        a=-minus_a
        if taken.intersection(range(a,a+n)):continue
        print("window",describe(a,a+n))
        taken.update(range(a-1,a+n+1))
        if len(taken)>42:break
    return raw,strong,basic,conflict

if __name__=="__main__":
    parser=argparse.ArgumentParser(description=__doc__)
    parser.add_argument("work",type=Path)
    parser.add_argument("indices",type=int,nargs="+")
    args=parser.parse_args()
    for i in args.indices:analyze(args.work,i)
