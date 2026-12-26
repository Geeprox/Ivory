"""Piano note detector. stdin and stdout contain only PCM and model outputs.
Each window has one second of context at both ends. Decode the middle 8 s.
"""
from pathlib import Path
import sys,json
from dataclasses import dataclass
from collections import defaultdict
import numpy as np

def session():
    import onnxruntime as ort
    ort.disable_telemetry_events()
    opts=ort.SessionOptions()
    opts.intra_op_num_threads=4
    opts.inter_op_num_threads=1
    opts.graph_optimization_level=ort.GraphOptimizationLevel.ORT_DISABLE_ALL
    opts.add_session_config_entry("session.intra_op.allow_spinning","0")
    model=Path(sys.prefix).parent/"models/piano_crnn.onnx"
    return ort.InferenceSession(str(model),opts,providers=["CPUExecutionProvider"])

# Windowed sinc, 320 phases. Avoid aliasing upper partials into lower keys.
t=np.arange(-26,27)[None,:]-np.arange(320)[:,None]/320
weights=np.sinc(t*.68)*np.hanning(53)[None,:]
weights=(weights/weights.sum(axis=1,keepdims=True)).astype(np.float32)
indices=np.arange(160000)*441//320
kernel=weights[np.arange(320)*441%320]
def prepare(pcm):
    data=np.lib.stride_tricks.sliding_window_view(np.pad(pcm,26),53)[indices]
    return np.einsum('ijk,jk->ij',data.reshape(-1,320,53),kernel).reshape(1,-1)

def detect(model,pcm):
    obs=model.run(["reg_onset","frame","velocity"],{"audio":prepare(pcm)})
    result=np.stack([a[0,100:900] for a in obs],axis=-1).astype("<f4",copy=False)
    if result.shape!=(800,88,3) or not np.isfinite(result).all():raise ValueError("Invalid piano prediction")
    return result

# Measure attack, prior sustain and the first partials in BOTH independently
# separated signals. This check is in the waveform domain, not another vote
# from the neural model. A candidate needs local evidence even on a repeat.
def features(audio,times,keys):
    windows=np.lib.stride_tricks.sliding_window_view(audio,2200,axis=1)
    index=np.rint((times+1)*22050).astype(int)
    hann=np.hanning(2200).astype(np.float32)
    shifts=np.array([0,12,19,-12,-1,1])
    freq=440*2.**((keys[:,None]+shifts-69)/12)
    bins=np.rint(freq*4096/22050).astype(int)
    bins[bins>=2048]=0
    def measure(delay):
        result=[]
        for i in range(0,len(times),96):
            sel=slice(i,i+96)
            spectra=np.abs(np.fft.rfft(windows[:,index[sel]+delay]*hann,n=4096))
            centers=bins[None,sel,:]
            chunk=np.take_along_axis(spectra,centers,axis=2)
            # A 4k FFT bin is 5.38 Hz. High strings drift across several bins
            # even within a quarter of a semitone; include their stretched peaks.
            for d in range(1,14):
                use=(centers*.0145>=d-.5)&(centers>360)
                for sign in (-1,1):
                    alt=np.take_along_axis(spectra,np.clip(centers+d*sign,0,2048),axis=2)
                    chunk=np.where(use,np.maximum(chunk,alt),chunk)
            chunk[:,bins[sel]==0]=0
            result.append(chunk)
        return 20*np.log10(np.concatenate(result,axis=1)/550+1.e-6)
    before=measure(-2380)
    attack=np.maximum(measure(0),measure(990))
    return attack,attack-before

@dataclass(slots=True)
class Attack:
    time:float
    key:int
    end:float
    weight:float
    answer:bool
    strong:bool
    direct:bool
    lower:bool
    prior:bool
    level:float
    repeated:bool=False
    playable:int=0
    running:bool=False

def unit(x):
    return np.clip(x,0,1)

def observations(audio,pred,offset,guide,duration):
    # Join local maxima across inference block boundaries via the same
    # onset clustering used for competing notes. Do not snap times to a grid.
    on=pred[:,:,0]
    prev=np.pad(on[:-1],((1,0),(0,0)))
    after=np.pad(on[1:],((0,1),(0,0)))
    i,j=np.where((on>=.36)&(on>prev)&(on>=after))
    measured=len(i)
    # Basic Pitch can recover a quiet melody note in a chord when the
    # piano-specific net reports only the bass. It still needs two attacks.
    extra=[]
    for t,p in guide:
        if not offset<=t<offset+8:continue
        frame=min(799,round((t-offset)*100))
        if not np.any((j==p-21)&(abs(i-frame)<7)):extra.append((frame,p-21))
    if extra:
        ii,jj=np.array(extra,dtype=int).T
        i=np.r_[i,ii];j=np.r_[j,jj]
    if not len(i):return []
    from_net=np.arange(len(i))<measured
    times=i*.01
    keys=j+21
    prior=np.zeros(len(i),dtype=bool)
    for t,p in guide:
        if offset-.07<=t<offset+8.07:prior|=(keys==p)&(abs(times+offset-t)<.068)
    strength=on[i,j]
    velocity=pred[i,j,2]
    frames=np.maximum.reduce([pred[np.minimum(799,i+d),j,1] for d in (1,3,6,9)])
    level,rise=features(audio,times,keys)
    first,second,voice,band=level
    clean=second[:,0]-np.maximum(voice[:,0]-3,band[:,0]-5)
    # Take the fundamental or a strong partial, never an arbitrary partial
    # with no new energy at the fundamental frequency.
    def signal(v,g):
        return np.maximum.reduce((v[:,0],v[:,1]-6,v[:,2]-8)),np.maximum(g[:,0],
            np.where((v[:,0]>-48)&(g[:,0]>0),np.minimum(15,g[:,1]-4),-20))
    a,ag=signal(first,rise[0])
    b,bg=signal(second,rise[1])
    local=second[:,0]-np.maximum(second[:,4],second[:,5])
    # Estimate a noise-relative floor over a window. Don't normalize silent
    # stems into pitched audio. The two separators have different gain.
    top=float(np.percentile(second[:,0],90))
    floor=max(-63,min(-42,top-26))
    corroborated=(a>floor-4)&(ag>3.5)&(first[:,0]>floor-8)
    clear=(b>floor)&(bg>4)&((local>0)|(keys<56)|(bg>12))
    singing=(voice[:,0]>second[:,0]+3)&(voice[:,0]>first[:,0]+3)
    blocked=singing&((bg<8)|(strength<.78)|((a<floor)&(clean < -9)))
    answer=(from_net&(strength>=.53)&(frames>.42)&(velocity>.22)&(b>floor-6))
    blocked|=singing&(voice[:,0]>second[:,0]+13)&(first[:,0]<floor+3)
    # The first estimate is reasonably clean for bright attacks but can
    # carry echoes or speech. Only let it add a note with a matching second
    # onset and a locally resolved fundamental, never on a grid alone.
    fallback=prior&corroborated&clear&(ag>5)&(bg>5)&(local>1)&(b>floor+5)
    strong=answer&(strength>=.77)&(frames>.72)&clear
    direct=corroborated|(prior&(a>floor-1)&(ag>2))
    supported=~blocked&(answer|fallback)&(bg>0)&(clear|direct|(strength>.82))
    low=np.maximum(first[:,3],second[:,3])
    lower=((first[:,3]>floor+2)&(rise[0,:,3]>5)|(second[:,3]>floor+2)&(rise[1,:,3]>5))&(low>b-14)
    w=.31*unit((strength-.4)/.52)+.10*unit((frames-.32)/.57)+.08*unit((velocity-.22)/.4)
    w+=.16*unit((bg-1)/16)+.12*unit((b-floor)/20)+.06*unit((clean+5)/16)
    w+=.10*direct+.08*prior+.05*unit(local/9)
    w=np.maximum(w,np.where(fallback,.76+.08*unit((ag+bg-20)/30),0))
    result=[]
    for h in np.flatnonzero(supported):
        t=float(times[h]+offset)
        if t>=duration-.025:continue
        k=int(keys[h])
        f=pred[i[h]:i[h]+100,j[h],1]
        release=np.flatnonzero(f[7:]<.28)
        length=(7+int(release[0]))*.01 if len(release) else max(.15,len(f)*.01)
        if not from_net[h]:length=.18
        result.append(Attack(t,k,min(duration,t+length),float(w[h]),bool(answer[h]),bool(strong[h]),
                             bool(direct[h]),bool(lower[h]),bool(prior[h]),float(b[h])))
    return result


def motif(pool,step,phase):
    # Match exact pitches in the surrounding figure at *any* distance.
    # A repetition at the same grid position alone is insufficient.
    hits=defaultdict(set)
    for n in pool:
        slot=(n.time-phase)/step
        if abs(slot-round(slot))<.24 and n.weight>=.71 and (n.strong or n.direct):
            hits[round(slot)].add(n.key)
    figures=defaultdict(list)
    for slot,notes in hits.items():
        for key in notes:
            neighbours={(d,p) for d in range(-4,5) if d for p in hits.get(slot+d,())}
            figures[key].append((slot,neighbours))
    certified=set()
    for key,items in figures.items():
        for index,(slot,left) in enumerate(items):
            if len(left)<2:continue
            for other,right in items[:index]:
                if abs(slot-other)<5:continue
                if len({d for d,p in left&right})>=2:
                    certified.add((slot,key))
                    certified.add((other,key))
    for n in pool:
        slot=(n.time-phase)/step
        n.repeated=abs(slot-round(slot))<.24 and (round(slot),n.key) in certified

def scales(pool):
    # A smooth run can be a tuplet inside a very regular song. Detect the
    # *observed* chain of attacks instead of discarding notes between beats.
    used=set()
    keep=set()
    for direction in (-1,1):
        chain={}
        for i,n in enumerate(pool):
            if not n.answer or not (n.strong or n.direct) or n.weight<.61:continue
            best=[i]
            for j in range(i-1,-1,-1):
                gap=n.time-pool[j].time
                if gap>.205:break
                if j not in chain or gap<.055 or (n.key-pool[j].key)*direction not in (1,2):continue
                q=chain[j]
                if len(q)>1:
                    dt=pool[j].time-pool[q[-2]].time
                    if not .60<gap/dt<1.65:continue
                if len(q)>=len(best):best=q+[i]
            chain[i]=best
        for q in sorted(chain.values(),key=len,reverse=True):
            if len(q)<5 or any(x in used for x in q):continue
            dt=(pool[q[-1]].time-pool[q[0]].time)/(len(q)-1)
            if dt>=.147 or sum(pool[x].direct for x in q)<2 or sum(pool[x].strong for x in q)<3:continue
            used.update(q)
            # Sample a playable skeleton including both ends.
            steps=max(1,int((len(q)-1)*dt/.19))
            keep.update(q[round(i*(len(q)-1)/steps)] for i in range(steps+1))
    return {id(pool[i]) for i in keep},{id(pool[i]) for i in used}

def choose(pool,step,phase,regular):
    if not pool:return [],0
    pool.sort(key=lambda x:(x.time,x.key))
    reliable=[n for n in pool if n.weight>.76 and n.strong]
    # Unmetered performances retain their own timing.
    regular=regular and len(reliable)>=12 and sum(abs((n.time-phase)/step-round((n.time-phase)/step))<.24
          for n in reliable)>.69*len(reliable)
    if regular:motif(pool,step,phase)
    outline,run=scales(pool)
    groups=[]
    for n in pool:
        if not groups or n.time-groups[-1][0].time>=.092:groups.append([])
        groups[-1].append(n)
    rows=[]
    skipped=0
    for group in groups:
        row=[]
        for n in group:
            if id(n) in outline:
                n.running=True
                row.append((n,n.weight+.80))
                continue
            if id(n) in run:continue
            slot=(n.time-phase)/step
            off=abs(slot-round(slot))
            dual=n.direct and (n.strong or n.prior or n.answer)
            stable=n.repeated and n.strong
            if regular and off>.22 and not (dual and n.prior and n.weight>.90):continue
            if not ((dual and n.weight>.78 and (n.prior or n.strong)) or stable and n.weight>.69):continue
            if regular and not n.prior and not (n.strong and (n.repeated or n.weight>.88)):continue
            # When the second partial and a supported fundamental coexist,
            # prefer the lower reading, not the brighter partial.
            partial=any(a.key==n.key-12 and ((n.lower and a.weight>=.70) or
                    (a.direct and a.strong and a.weight>.80 and
                     not any(x.strong and x.key%12!=n.key%12 for x in group))) for a in group)
            merit=n.weight+.06*n.prior+.05*n.repeated-.26*partial
            if regular:merit-=.35*off
            if n.key>82 and n.lower:merit-=.16
            if n.key<55:merit-=.13
            row.append((n,merit))
        if row:rows.append(row)
        elif max(n.weight for n in group)>.64:skipped+=1
    if not rows:return [],skipped
    # Monophonic Viterbi path. Never require a fill through a weak beat.
    back=[]
    scores=[]
    for i,row in enumerate(rows):
        parents=[];updated=[]
        highest=max(n.key for n,_ in row)
        for n,weight in row:
            # Doubling at the octave is not evidence that an upper voice
            # has started. Only give the top-voice bonus in a real chord.
            reward=weight
            if any(p.key%12!=n.key%12 for p,_ in row):
                reward-=min(.24,max(0,highest-n.key)*.016)
            if i==0:score,j=0,0
            else:
                def transition(p):
                    gap=n.time-p.time
                    leap=max(0,abs(p.key-n.key)-4)
                    return min(.26,leap*.018)*max(0,1-gap)+(.08 if n.key==p.key and gap<.26 else 0)
                score,j=max((scores[k]-transition(p),k) for k,(p,_) in enumerate(rows[i-1]))
            updated.append(score+reward)
            parents.append(j)
        back.append(parents)
        scores=updated
    k=int(np.argmax(scores))
    path=[]
    for i in range(len(rows)-1,-1,-1):
        path.append(rows[i][k][0])
        k=back[i][k]
    path.reverse()
    line=[]
    for n in path:
        if line and n.time-line[-1].time<.115:
            skipped+=1
            if n.weight>line[-1].weight:line[-1]=n
            continue
        line.append(n)
    # Don't turn isolated leaks into lessons.
    if len(line)>3:
        kept=[n for i,n in enumerate(line) if (i and n.time-line[i-1].time<1.35)
              or (i+1<len(line) and line[i+1].time-n.time<1.35) or (n.strong and n.direct and n.weight>.85)]
        skipped+=len(line)-len(kept)
        line=kept
    if len(line)>24:
        center=np.median([n.key for n in line])
        kept=[]
        for i,n in enumerate(line):
            # A very fast run can produce two competing melodies. Follow
            # the sustained register instead of alternating hands each hit.
            others=[a for a in line[max(0,i-8):i+9] if a is not n and abs(a.time-n.time)<2.]
            if id(n) in outline:
                kept.append(n);continue
            if n.key<center-10 and not n.prior and not (n.strong and n.direct and n.weight>.89 and
                any(abs(a.key-n.key)<=5 and abs(a.time-n.time)<.60 for a in others)):
                if any(a.key>n.key+10 for a in others) and sum(a.repeated and a.key>=center-6 for a in others)<5:continue
            if kept and n.key==kept[-1].key and n.time-kept[-1].time<.40 and not n.prior and not n.repeated and n.weight<.87:continue
            prev=line[i-1] if i else None
            nxt=line[i+1] if i+1<len(line) else None
            if prev and nxt and min(abs(prev.key-n.key),abs(nxt.key-n.key))>10 and max(n.time-prev.time,nxt.time-n.time)<.39 and abs(prev.key-nxt.key)<6: continue
            if n.key>center+22 and not n.prior and any(abs(z.time-n.time)<.35 and abs(z.key-n.key)<2 for z in others) and not any(abs(z.time-n.time)<.50 and 2<=abs(z.key-n.key)<=9 for z in others):continue
            kept.append(n)
        skipped+=len(line)-len(kept)
        line=kept
    return line,skipped

def register(line):
    # Only simplify *whole* distant treble replies. An isolated high tone,
    # a scale crossing the boundary or a piece written high stays intact.
    if not line:return
    center=float(np.median([n.key for n in line]))
    ceiling=max(84,center+10)
    runs=[]
    for n in line:
        n.playable=n.key
        if not runs or n.time-runs[-1][-1].time>.69 or abs(n.key-runs[-1][-1].key)>10 or (n.key>=ceiling)!=(runs[-1][-1].key>=ceiling):
            runs.append([])
        runs[-1].append(n)
    for group in runs:
        if any(n.running for n in group):continue
        if len(group)<2 or min(n.key for n in group)<ceiling:continue
        if max(n.key for n in group)-min(n.key for n in group)>10:continue
        for n in group:n.playable=n.key-12


def process():
    header=json.loads(sys.stdin.buffer.readline())
    model=session()
    guide=header["guide"]
    duration=header["count"]/22050
    pool=[]
    cursor=0
    for start in range(0,header["count"],176400):
        packet=sys.stdin.buffer.read(220500*4*4)
        if len(packet)!=220500*4*4:raise EOFError("Incomplete audio block")
        audio=np.frombuffer(packet,dtype="<f4").reshape(4,220500)
        t=start/22050
        while cursor<len(guide) and guide[cursor][0]<t-.07:cursor+=1
        end=cursor
        while end<len(guide) and guide[end][0]<t+8.07:end+=1
        pred=detect(model,audio[1])
        pool.extend(observations(audio,pred,t,guide[cursor:end],duration))
        sys.stdout.buffer.write(b"+")
        sys.stdout.buffer.flush()
    line,skipped=choose(pool,header["step"],header["phase"],header["regular"])
    register(line)
    notes=[]
    for n in line:
        # A voiced lower fundamental on the first path and an independent
        # attack at that pitch can explain a bright upper partial. Otherwise
        # the high pitch remains in the transcription even in compact mode.
        concert=n.key
        if n.lower and n.playable!=n.key and any(k==n.playable and abs(t-n.time)<.07 for t,k in guide):
            concert=n.playable
        notes.append(dict(at=n.time,end=n.end,key=n.playable,recorded=concert,level=n.level,
                          direct=n.direct,repeated=n.repeated,run=n.running))
    sys.stdout.buffer.write(json.dumps(dict(notes=notes,skipped=skipped),allow_nan=False).encode())
    sys.stdout.buffer.flush()

if __name__=="__main__":process()
