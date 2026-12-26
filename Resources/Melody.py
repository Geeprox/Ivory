"""Create a playable vocal and instrumental lead. All input times are in recording seconds."""
from bisect import bisect_left
from collections import defaultdict, Counter
import numpy as np

def steady_grid(grid):
    """Smooth short beat-tracker fluctuations without moving phrase boundaries.
    The decoder's grid has two cells per beat, even on slower passages."""
    if len(grid)<19:return grid
    out=grid.copy()
    beats=grid[::2]
    axis=np.arange(-4,5,dtype=float)
    for i in range(4,len(beats)-4):
        window=beats[i-4:i+5]
        period=np.dot(axis,window-window[4])/np.dot(axis,axis)
        if not .22<=period<=1.45:continue
        residual=window-axis*period
        phase=np.mean(residual)
        # A ritardando, missing beat or tempo transition stays as played.
        if np.max(abs(residual-phase))>min(.044,.085*period):continue
        out[2*i]=phase
    out[1:-1:2]=(out[::2][:-1]+out[::2][1:])*.5
    return out if np.all(np.diff(out)>0) else grid

def corroborate(stem,data):
    """Measure local change in fundamental energy, to reject ringing strings
    triggered again when a neighbouring key or guitar string is played."""
    taps=np.arange(-20,21)
    kernel=np.sinc(.235*taps)*np.hanning(41)
    x=np.convolve(stem,(kernel/kernel.sum()).astype('f'),'same')[::4]
    windows=np.lib.stride_tricks.sliding_window_view(np.pad(x,(2000,4000)),1240)
    hann=np.hanning(1240).astype('f')
    out=[]
    points=data["keys"]+data["instruments"]
    for first in range(0,len(points),192):
        rows=points[first:first+192]
        centers=2000+np.rint([r[0]*11025 for r in rows]).astype(int)
        hz=440*2**((np.array([r[2] for r in rows])-69)/12)
        bins=np.rint(hz[:,None]*np.linspace(.988,1.012,5)*4096/11025).astype(int)
        def measure(offset):
            z=np.abs(np.fft.rfft(windows[centers+offset]*hann,n=4096))
            return np.take_along_axis(z,bins,axis=1).max(axis=1),z[:,27:620].max(axis=1)
        prior,_=measure(-1490)
        now,peak=measure(0)
        rise=np.clip((now-prior)/(.08+peak),-.6,1)
        out.extend(rise.round(3).tolist())
    return out

def mode_fit(data):
    # Soft key prior only resolves genuinely ambiguous semitones.
    hist=np.ones(12)
    for a,b,p,q in data["instruments"]:
        if q>.48:hist[p%12]+=q*q
    for a,b,p,v,r in data["singing"]:
        if r>.5:hist[round(p)%12]+=min(b-a,.45)*4
    major=[0,2,4,5,7,9,11]
    scales=[{(tonic+j)%12 for j in major} for tonic in range(12)]
    return max(scales,key=lambda scale:sum(hist[p] for p in sorted(scale)))

def vocals(data,scale):
    raw=data["singing"]
    if not raw:return []
    ref=max(.004,float(np.percentile([row[3] for row in raw],80)))
    # Distinguish breaths and instrumental bleed from an actual sung entrance.
    voiced=[(a,b,p,v,r) for a,b,p,v,r in raw if 36<p<87 and v>.15*ref and r>.24 and b-a>=.086]
    if len(voiced)<3:return []
    pitches=np.array([p for a,b,p,v,r in voiced])
    shift=12 if np.median(pitches)<64 else 0
    tuning=np.angle(np.exp(2j*np.pi*pitches).mean())/(2*np.pi)
    tuning=np.clip(tuning,-.17,.17)
    result=[]
    for i,(a,b,p,v,r) in enumerate(voiced):
        if 0<i<len(voiced)-1 and voiced[i+1][0]-voiced[i-1][1]<.7:
            l,h=pitches[i-1],pitches[i+1]
            if abs(l-h)<4 and abs(p-(l+h)/2)>10:
                p+=12*round(((l+h)/2-p)/12)
        # Never quantize the whole phrase to a diatonic scale. Preserve chromatic notes.
        key=min(range(int(p)-1,int(p)+3),key=lambda k:abs(k-p+tuning)+.19*(k%12 not in scale))
        neighborhood=pitches[max(0,i-5):i+6]
        if np.median(neighborhood)<66 and key<=73:key+=shift
        if key>88:key-=12
        if key<48:key+=12
        if b-a<.115 and v<.36*ref:continue
        if result and key==result[-1][2] and b-a<.16 and v<.4*ref:continue
        if result and a-result[-1][0]<.117:
            if b-a<result[-1][1]-result[-1][0]:continue
            result.pop()
        result.append((a,b,key,int(np.clip(64+22*v/ref,65,92))))
    return result

def blocks(lead):
    """Keep the singer's rests. Allow instrumental figures between distant phrases."""
    regions=[]
    for a,b,p,v in lead:
        if not regions or a-regions[-1][1]>2.25:regions.append([a-.18,b+.19])
        else:regions[-1][1]=max(b+.19,regions[-1][1])
    return regions

def attacks(data,scale):
    # Independent onsets and frame confidence, grouped by physical attack.
    bp=defaultdict(list)
    events=[]
    for a,b,p,w in data["instruments"]:
        bp[p].append((a,b,w))
    rise=iter(data["rise"])
    for a,b,p,w,v in data["keys"]:
        gain=next(rise)
        if not 34<=p<=90 or v<.31:continue
        agreement=max((s for t,u,s in bp[p] if abs(a-t)<.081),default=0)
        if w<.53 and agreement<.42:continue
        if w<.38 or (w<.74 and b-a<.05 and agreement<.47):continue
        merit=.43*w+.25*v+.23*agreement+.46*gain
        events.append((a,max(a+.16,b),p,merit))
    # Non-piano instruments may contain very few detected hammer attacks.
    strong=defaultdict(list)
    for a,b,p,w in events:
        strong[p].append(a)
    for a,b,p,w in data["instruments"]:
        gain=next(rise)
        if 36<=p<=88 and w>.45 and b-a>.085 and gain>.10 and not any(abs(t-a)<.17 for t in strong[p]):
            events.append((a,b,p,.77*w+.46*gain))
    groups=[]
    for a,b,p,s in sorted(events):
        if not groups or a-groups[-1][0]>.127:groups.append((a,{}))
        chord=groups[-1][1]
        if p not in chord or s>chord[p][1]:chord[p]=(b,min(1.1,s))
    return groups

def arrange(data,grid,pop):
    scale=mode_fit(data)
    singing=vocals(data,scale)
    regions=blocks(singing)
    ends=[r[1] for r in regions]
    def song(t):
        i=bisect_left(ends,t)
        return i<len(ends) and regions[i][0]<=t
    def on_grid(t):
        i=min(len(grid)-1,max(1,bisect_left(grid,t)))
        positions=[grid[i-1],(grid[i]+grid[i-1])/2,grid[i]]
        target=min(positions,key=lambda a:abs(a-t))
        return max(0,float(target if abs(target-t)<.049 else t))
    groups=attacks(data,scale)
    lead=[];lower=[]
    for a,b,p,v in singing:
        lead.append((on_grid(a),b,p,v))
    # Recover hooks and broken chords in their original register. Preserve
    # recurring notes unless both attacks are inside one physical keystroke.
    last=None
    for j,(a,group) in enumerate(groups):
        if song(a):continue
        near=[p for t,notes in groups[max(0,j-12):j+13] if abs(a-t)<2.4 for p,(b,w) in notes.items() if w>.5]
        center=np.percentile(near,88) if near else 64
        divide=min(67,max(46,center-7 if center>=67 else center-12))
        if last is None:divide=min(61,divide)
        t=on_grid(a)
        candidates=[]
        for p,(b,w) in group.items():
            if p<divide:
                if w>.60:lower.append((t,min(b,t+1.02),p,46+int(w*14)))
                continue
            if w<.52:continue
            # A much stronger lower octave often generates false harmonics.
            if p-12 in group and group[p-12][1]>w+.19:continue
            if last and t-last[0]<.31 and last[2]-p>=8 and w<.7 and len(group)>2:continue
            rank=w+.01*(p-center)+.04*(p%12 in scale)
            if last and t-last[0]<.72:
                gap=t-last[0]
                if gap<.126:continue
                if gap<.26 and p==last[2] and w<.78:continue
                if gap<.34 and abs(p-last[2])>11:continue
                rank-=max(abs(p-last[2])-6,0)*.018
                if p==last[2] and len(group)>1:rank-=.20
            candidates.append((rank,t,max(t+.16,b),p,round(56+30*w)))
        if candidates:
            _,t,end,p,v=max(candidates)
            if last and t-last[0]<.46 and v<73 and p==last[2]:continue
            last=(t,end,p,v)
            lead.append(last)
    # Pop2Piano supplies sparse fills only where no clear lead was heard.
    occupied=sorted(a for a,_,_,_ in lead)
    for i,keys in pop[0].items():
        t=grid[i]
        if song(t) or t<0 or (occupied and t<occupied[0]):continue
        j=bisect_left(occupied,t)
        if (j and t-occupied[j-1]<1.18) or (j<len(occupied) and occupied[j]-t<.65):continue
        p=max(keys)
        if 48<=p<=84:lead.append((float(t),float(grid[keys[p]]),p,68))
    lead.sort()
    # Keep the measured bass register and root changes, using the learned
    # accompaniment when no bass is present. Never put fills in vocal rests.
    bass=data["bass"]
    threshold=max(1.,np.percentile([v for p,v in bass],82)*.095)
    def get_bass(t):
        index=round(t*10)
        segment=bass[max(0,index):index+3]
        keys=[p for p,v in segment if v>=threshold]
        if not keys:return None
        p,count=Counter(keys).most_common(1)[0]
        if count<2:return None
        return p+12 if p<34 else p
    previous=-10
    root=None
    for i in range(0,len(grid)-1,2):
        t=float(grid[i])
        if t<0 or t>=len(bass)/10:continue
        p=get_bass(t)
        if p is None:continue
        if p!=root or t-previous>=1.25:
            lower.append((t,t+min(1.45,(grid[i+2]-t)*2.15) if i+2<len(grid) else t+.6,p,57))
            root=p;previous=t
    for i,keys in pop[1].items():
        a=float(grid[i])
        if not song(a) or a<0:continue
        bass_root=get_bass(a)
        for p,b in keys.items():
            if bass_root is None or (3<=(p-bass_root)%12<=9 and p<=57):
                lower.append((a,float(grid[b]),p,51))
    return finish(lead,lower)

def finish(lead,lower):
    right=[]
    for a,b,k,v in lead:
        if right and a-right[-1][0]<.108:continue
        if right and abs(k-right[-1][2])>=13 and a-right[-1][0]<.36:
            k+=12 if k<right[-1][2] else -12
        right.append((a,max(a+.12,min(a+2.8,b)),k,v))
    result=[]
    for i,(a,b,k,v) in enumerate(right):
        if i+1<len(right):
            c=right[i+1][0]
            if c-b<.095:b=c
            b=min(b,c-.018)
        result.append((a,b,k,v))
    if not result:return [],[]
    starts=[r[0] for r in result]
    bass=[]
    for a,b,k,v in sorted(lower,key=lambda x:(x[0],x[2])):
        i=bisect_left(starts,a)
        for j in [i-1,i]:
            if 0<=j<len(result) and abs(starts[j]-a)<.075:a=starts[j]
        if bass and a-bass[-1][0]<.265:continue
        b=min(b,a+1.4)
        for start,end,p,_ in result[max(0,i-2):i+16]:
            if start>b+.07:break
            if end>a-.035 and p-k<5:
                b=min(b,start-.065)
        if b-a<.12:continue
        if bass:
            t,u,p,w=bass[-1]
            if k==p and a-t<.67:
                if u>=a-.08:bass[-1]=(t,b,k,w)
                continue
            if abs(p-k)>12 and a-t<.48:continue
            bass[-1]=(t,min(u,a-.033),p,w)
        bass.append((a,b,k,v))
    return result,bass
