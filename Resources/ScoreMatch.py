"""Offline alignment between a recording and a local, labelled MIDI arrangement."""
from pathlib import Path
from bisect import bisect_right, bisect_left
import struct
import zipfile
import numpy as np
import mido

FPS = 50

class Reference:
    """Retain source note and tempo positions in seconds until final MIDI encoding."""
    def __init__(self, path):
        self.path = path
        if isinstance(path,bytes):
            import io
            if len(path)>2_000_000:raise ValueError("Score too large")
            file=mido.MidiFile(file=io.BytesIO(path),clip=True)
        else:
            if path.is_symlink() or path.stat().st_size>2_000_000:
                raise ValueError("Expected a local score")
            file = mido.MidiFile(path, clip=True)
        if file.type==2 or file.ticks_per_beat<=0:
            raise ValueError("Expected a common beat clock")
        self.ppq = file.ticks_per_beat
        self.tempo = {0:500000}
        for track in file.tracks:
            t = 0
            for msg in track:
                t += msg.time
                if msg.type=="set_tempo" and msg.tempo>0:
                    self.tempo[t]=msg.tempo
        self.ticks = sorted(self.tempo)
        self.seconds = [0.]
        for a,b in zip(self.ticks,self.ticks[1:]):
            self.seconds.append(self.seconds[-1]+(b-a)*self.tempo[a]/self.ppq/1e6)
        self.parts = {}
        self.damper = []
        for tr in file.tracks:
            t=0
            pending={}
            notes=[]
            for msg in tr:
                t+=msg.time
                if (tr.name.strip().upper()=="PIANO" and msg.type=="control_change"
                        and msg.control==64):
                    self.damper.append((self.sec(t),msg.value>=64))
                if msg.type not in ("note_on","note_off") or msg.channel==9:continue
                slot=(msg.channel,msg.note)
                attack=msg.type=="note_on" and msg.velocity
                if slot in pending:
                    start,v=pending.pop(slot)
                    if t>start and 21<=msg.note<=108:
                        notes.append((self.sec(start),self.sec(t),msg.note,v))
                if attack:pending[slot]=(t,msg.velocity)
            if notes:self.parts[tr.name.strip().upper()]=sorted(notes)
        self.session={"01 PORCELAIN INK","07 GRAND INK","08 TREBLE INK"}.issubset(self.parts)
        if self.session:
            self.theme=self.parts["01 PORCELAIN INK"]
            self.fill=self.parts["08 TREBLE INK"]
            self.piano=self.parts["07 GRAND INK"]
        else:
            self.theme=self.parts["MELODY"]
            self.fill=self.parts.get("BRIDGE",[])
            self.piano=self.parts["PIANO"]
        self.duration=max(b for a,b,p,v in self.theme+self.fill+self.piano)
        if not 12<self.duration<750:raise ValueError("Invalid score length")

    def sec(self,t):
        i=bisect_right(self.ticks,t)-1
        return self.seconds[i]+(t-self.ticks[i])*self.tempo[self.ticks[i]]/self.ppq/1e6

def fingerprint(pcm):
    """Octave-independent pitched energy and transient strength on a 20 ms clock."""
    from scipy.signal import resample_poly
    from scipy.ndimage import gaussian_filter1d
    x=resample_poly(pcm,1,4)
    windows=np.lib.stride_tricks.sliding_window_view(np.pad(x,882),1764)[::2]
    samples=np.arange(0,len(x),220.5).astype(int)//2
    hann=np.hanning(1764).astype('f')
    hz=np.fft.rfftfreq(2048,1/11025)
    valid=(hz>72)&(hz<1380)
    semis=69+12*np.log2(hz[valid]/440)
    weights=np.maximum(0,1-np.abs((semis[:,None]-np.arange(12)+6)%12-6)*1.4).astype('f')
    weights/=np.maximum(1,weights.sum(axis=0))
    chroma=[]; flux=[]
    prev=np.zeros(len(hz))
    for j in range(0,len(samples),256):
        block=windows[samples[j:j+256]]*hann
        mag=np.abs(np.fft.rfft(block,n=2048))
        peak=mag[:,valid].max(axis=1,keepdims=True)
        chroma.append((mag[:,valid]/(.003+peak))**.8 @ weights)
        y=np.log1p(8*mag)
        flux.append(np.maximum(0,np.diff(y,axis=0,prepend=prev[None,:])).mean(axis=1))
        prev=y[-1]
    c=np.vstack(chroma)
    c-=c.mean(axis=1,keepdims=True)
    c/=np.maximum(np.linalg.norm(c,axis=1,keepdims=True),.012)
    f=np.concatenate(flux)
    f=np.clip(f/(np.percentile(f,92)+1e-6),0,1.5)
    f=gaussian_filter1d(f,.9)-gaussian_filter1d(f,6)
    return c,f

def landmarks(ref):
    """Combine notes sounding at each score time into a soft harmonic template."""
    limit=int(np.ceil(ref.duration*FPS))+1
    target=np.zeros((limit,12),np.float32)
    trig=np.zeros(limit)
    for notes,weight in [(ref.piano,.55),(ref.fill,.72),(ref.theme,1.2)]:
        for a,b,k,v in notes:
            i=round(a*FPS)
            end=min(limit,i+max(5,round(min(b-a,.65)*FPS)))
            target[i:end,k%12]+=weight
            trig[i]=min(1.6,trig[i]+weight)
    target-=target.mean(axis=1,keepdims=True)
    target/=np.maximum(np.linalg.norm(target,axis=1,keepdims=True),.1)
    return target,trig

def offsets(feature,ref,begin,end,lags):
    c,f=feature
    target,trig=ref
    ids=np.arange(max(0,begin),min(end,len(target)),3)
    ids=ids[np.linalg.norm(target[ids],axis=1)>.1]
    on=np.flatnonzero(trig[begin:end])+begin
    if len(ids)<35 or len(on)<6:return None
    def read(x,i):
        idx=i[:,None]+lags[None,:]
        return np.where((idx>=0)&(idx<len(x)),x[np.clip(idx,0,len(x)-1)],0)
    a=sum((read(c[:,j],ids)*target[ids,j,None]).mean(axis=0) for j in range(12))
    b=np.average(read(f,on),axis=0,weights=trig[on])
    return a,b

def align(feature,reference):
    """Use broad agreement across the recording, never a title or a single hook."""
    score=landmarks(reference)
    lags=np.arange(-3*FPS,3*FPS+1)
    rows=[]
    span=FPS*16
    for start in range(0,len(score[0]),span):
        pair=offsets(feature,score,start,start+span,lags)
        if pair is not None:rows.append(pair)
    if len(rows)<2:return None
    chroma,attack=np.array(rows).transpose(1,0,2)
    evidence=chroma+.47*attack
    coarse=int(np.argmax(np.median(evidence,axis=0)))
    winners=np.argmax(evidence,axis=1)
    consistent=(np.abs(winners-coarse)<=4)&(chroma[:,coarse]>.27)
    if np.mean(consistent)<.64 or np.median(chroma[:,coarse])<.36:return None
    if np.median(attack[:,coarse])<.085:return None
    # Local maxima at a subdivision away are common in repeating ostinatos.
    # Keep the written tempo map and use one robust phase for all voices.
    mid=np.median(evidence[consistent],axis=0)
    if not 0<coarse<len(lags)-1:return None
    l,m,r=mid[coarse-1:coarse+2]
    delta=np.clip(.5*(r-l)/max(.0001,2*m-l-r),-.5,.5)
    # Flux peaks on the rising flank of the centered Hann window.
    shift=float((lags[coarse]+delta)/FPS+.026)
    if min(reference.theme[0][0],reference.piano[0][0],
           reference.fill[0][0] if reference.fill else np.inf)+shift<-.05:return None
    if reference.duration+shift>len(feature[0])/FPS+.25:return None
    return shift, float(np.median(chroma[:,coarse])),int(consistent.sum()),len(rows)

def personal_candidates(folder,title):
    """The recording's title is never a path or sufficient evidence of a match."""
    def key(s):
        return "".join(c for c in s.casefold() if c.isalnum())
    hint=key(title.split(" - ")[-1])
    archive=folder/"Ivory-Personal-POP909.zip"
    if not hint or not archive.is_file() or archive.is_symlink():return
    try:
        if archive.stat().st_size>256*1024**2:return
        with zipfile.ZipFile(archive) as library:
            if library.comment!=b"Ivory private POP909 v1":return
            for row in (folder/"POP909.tsv").read_text(encoding="utf-8").splitlines():
                code,name,artist=row.split("\t")
                if len(code)!=3 or not code.isdecimal():continue
                if hint not in (key(name),key(artist+name),key(name+artist)):continue
                try:
                    member=library.getinfo(code+".mid")
                    if 14<member.file_size<=2_000_000:
                        yield library.read(member)
                except (KeyError,RuntimeError,zipfile.BadZipFile):
                    continue
    except (OSError,ValueError,zipfile.BadZipFile):
        return

def default_paths(title=""):
    folder=Path(__file__).resolve().parent
    root=folder.parents[2] if folder.parent.name=="Contents" else folder.parent
    library=root/"SheetMusic"
    for sub in (library,library/"POP909"):
        if sub.is_dir() and not sub.is_symlink():
            try:
                for p in sorted(sub.iterdir()):
                    if p.suffix.lower() in {".mid",".midi"} and not p.is_symlink() and p.is_file():yield p
            except OSError:
                continue
    # Probe only an explicitly named export. Never enumerate the user's DAW
    # projects as a side effect of importing a recording.
    stem=title.split(" - ")[-1].strip()
    if stem and Path(stem).name==stem and len(stem.encode())<=245:
        for suffix in (".mid",".midi"):
            export=Path.home()/"Music/GarageBand"/(stem+suffix)
            if not export.is_symlink() and export.is_file():yield export
    yield from personal_candidates(folder,title)

def match(pcm,paths=None):
    duration=len(pcm)/44100
    if duration<24:return None
    feature=None
    results=[]
    seen=set()
    for path in default_paths() if paths is None else paths:
        try:
            ref=Reference(path)
            if not -3<=duration-ref.duration<=max(8,duration*.045):continue
            # The same MIDI can exist beside the app and in its personal
            # archive. It must not compete with itself in the ambiguity test.
            identity=(tuple(ref.theme),tuple(ref.fill),tuple(ref.piano))
            if identity in seen:continue
            seen.add(identity)
            if feature is None:feature=fingerprint(pcm)
            fit=align(feature,ref)
            if fit:results.append((ref,fit))
        except (ValueError,LookupError,ZeroDivisionError,EOFError,OSError,OverflowError,TypeError,struct.error):
            # An unreadable optional reference cannot block an audio import.
            continue
    results.sort(key=lambda x:x[1][1],reverse=True)
    if len(results)>1 and results[0][1][1]-results[1][1][1]<.035:return None
    return results[0] if results else None

def chords(events,width=.064):
    group=[]
    for e in events:
        if group and e[0]-group[0][0]>width:
            yield group
            group=[]
        group.append(e)
    if group:yield group

def top(group):
    return max(group,key=lambda n:(n[2],n[3]))

def lead_sheet(ref):
    # A strict priority order keeps sung rests silent while letting BRIDGE
    # carry entire instrumental sections. Never fill individual syllable gaps.
    melody=[top(group) for group in chords(ref.theme)]
    ends=[]
    for t,end,k,v in melody:
        if not ends or t>ends[-1][1]+2.5:ends.append([t-.16,end+.16])
        else:ends[-1][1]=max(end+.16,ends[-1][1])
    line=melody[:]
    answers=[top(group) for group in chords(ref.fill)]
    for t,end,k,v in answers:
        if any(left<=t<=right for left,right in ends):continue
        line.append((t,end,k,v))
    # Recover complete short instrumental replies in a sung rest, but
    # never replace a syllable or bridge an expressive pause with a stray note.
    for prev,nxt in zip(melody,melody[1:]):
        gap=nxt[0]-prev[1]
        if not .82<=gap<=2.66:continue
        reply=[n for n in answers if n[0]>=prev[1]+.065 and n[0]<=nxt[0]-.19]
        if len(reply)>=2 and max(abs(a[2]-b[2]) for a,b in zip(reply,reply[1:]))<=10:
            line.extend((a,min(b,nxt[0]-.06),p,round(v*.77)) for a,b,p,v in reply)
    return sorted(line),ref.piano

def session_parts(ref):
    # There is no sung MELODY track in the local multitrack project. Follow
    # the pitched intro, then the two piano tracks. Never turn rap into keys.
    entrance=ref.piano[0][0]
    low=list(ref.parts.get("09 LOW STRINGS INLAY",[]))
    upper=[]
    for note in ref.theme:
        t,end,key,velocity=note
        if t>=entrance-.1 or end-t<.09:continue
        if upper and t-upper[-1][0]<.123 and key<=upper[-1][2]-5:
            low.append(note)
        else:upper.append(note)
    for n in ref.parts.get("02 ARCO INK",[]):
        if n[0]<entrance and not any(abs(n[0]-e[0])<.22 for e in low):
            low.append((n[0],n[1],n[2]-12,n[3]))
    for n in ref.parts.get("14 HARP INK",[]):
        if n[0]<entrance and not any(abs(n[0]-e[0])<.15 for e in upper):
            upper.append(n)
    # Keep one simultaneous part per hand. A high octave echo in Treble
    # doubles the main piano figure and should not replace its attacks.
    grand=[]
    for group in chords(ref.piano,.083):
        bottom=min(group,key=lambda n:n[2])
        if bottom[2]<61:low.append(bottom)
        note=top(group)
        if note[2]>=60:grand.append(note)
    anchors=[n[0] for n in grand]
    echoes=[top(group) for group in chords(ref.fill,.082)]
    for i,(a,b,k,v) in enumerate(echoes):
        j=bisect_left(anchors,a)
        near=min(range(max(0,j-1),min(len(anchors),j+1)),key=lambda x:abs(anchors[x]-a),default=None)
        distance=abs(a-anchors[near]) if near is not None else 10
        # Finish an established treble figure before changing voices.
        # A simultaneously struck inner note belongs to the accompaniment.
        if distance<.074 and i>=2 and k>=67:
            prev,prev2=echoes[i-1],echoes[i-2]
            old=grand[near]
            if (max(a-prev[0],prev[0]-prev2[0])<.29 and
                    abs(prev[2]-k)<=5 and abs(old[2]-prev[2])>=8 and k-old[2]>=5):
                grand[near]=(a,b,k,v)
                if old[2]<=64:low.append(old)
        if distance<.14:continue
        if k>86:k-=12
        grand.append((a,b,k,v))
    # Move a single pickup into the left hand before a wide treble entry.
    # Leave the register of the complete high phrase intact.
    grand.sort()
    for i,n in enumerate(grand):
        adjacent=grand[max(0,i-1):i+2]
        if n[2]<=64 and any(t[2]-n[2]>12 and abs(t[0]-n[0])<.38 for t in adjacent):
            low.append(n)
        else:upper.append(n)
    # The bass part marks the syncopations under the piano responses.
    for n in ref.parts.get("12 BASS SNAP",[]):
        if n[0]>=entrance and not any(abs(n[0]-a)<.29 for a,b,k,v in low):
            low.append(n)
    return fit_register([top(g) for g in chords(sorted(upper),.103)],entrance),sorted(low)

def fit_register(line,entrance):
    """Optimise a joined phrase, including the approach to a treble echo.
    Octave changes cost more inside a fast figure than at a breath."""
    costs={0:0}
    back=[]
    for i,(a,b,p,v) in enumerate(line):
        choices=[0] if a<entrance else [j for j in (-12,0,12) if 58<=p+j<=89]
        previous=line[i-1] if i else line[0]
        gap=a-previous[0]
        def movement(old,new):
            if gap>=.46:return 0.
            reach=abs(previous[2]+old-p-new)
            return ((old!=new)*1.1 + max(0,reach-9)**2*.09 +
                    (reach>12 and gap<.36)*14)
        parents={}
        for j in choices or [0]:
            parents[j]=min(costs,key=lambda k:costs[k]+movement(k,j))
        costs={j:costs[k]+movement(k,j)+.44*(j!=0) for j,k in parents.items()}
        back.append(parents)
    j=min(costs,key=costs.get)
    result=[]
    for (a,b,p,v),prev in zip(reversed(line),reversed(back)):
        result.append((a,b,p+j,v))
        j=prev[j]
    return result[::-1]

def phrase_touch(part,lead):
    """Map the written dynamics into a graded two-hand touch, preserving
    timing. Give phrase entrances room, soften replies and weak pickups."""
    if not part:return []
    velocities=[n[3] for n in part]
    low,mid,high=np.percentile(velocities,[10,50,90])
    span=max(high-low,15)
    result=[]
    for i,(a,b,p,v) in enumerate(part):
        prev=part[i-1] if i else None
        nxt=part[i+1] if i+1<len(part) else None
        entrance=not prev or a-prev[1]>.33
        short=nxt and nxt[0]-a<.255
        if lead:
            dynamic=81+np.clip((v-mid)/span,-.78,.78)*16
            if entrance:dynamic+=4
            if short:dynamic-=3
            if prev and prev[2]==p and a-prev[0]<.29:dynamic-=2
            if b-a>.53:dynamic+=3
            if nxt and nxt[0]-b>.34 and b-a<.36:dynamic-=4
            velocity=int(np.clip(round(dynamic),65,96))
        else:
            root=entrance or (prev and p<prev[2]-4) or b-a>.7
            dynamic=49+np.clip((v-mid)/span,-.7,.7)*11+(5 if root else -2)
            velocity=int(np.clip(round(dynamic),39,60))
        result.append((a,b,p,velocity))
    return result

def sustain_vowels(line,pcm):
    """Recover sung sustain between written notes without moving the pulse.
    Test two consecutive windows in the gap against the same pitch and octave
    in the note body. A rest, pitch change or masked note must stay intact."""
    if pcm is None:return line
    window=np.hanning(4096).astype('f')
    def support(time,key):
        center=round(time*44100)
        if center<2048 or center+2048>len(pcm):return 0.
        mag=abs(np.fft.rfft(pcm[center-2048:center+2048]*window,16384))
        hz=440*2**((key-69)/12)*16384/44100
        # A male vocal is often written one octave above the recorded line.
        bins=hz*np.array([.5,1,1.5,2,2.5,3])[:,None]*2**(np.array([-.16,-.08,0,.08,.16])[None,:])
        profile=mag[np.clip(np.rint(bins).astype(int),1,len(mag)-1)]
        peaks=profile[:,2]
        above=peaks-1.4*np.mean(profile[:,[0,1,3,4]],axis=1)
        if np.sum(above>0)<2:return 0.
        return float(np.maximum(above,0).sum())
    out=[]
    for i,(a,b,k,v) in enumerate(line):
        if i+1<len(line):
            t,_,p,_=line[i+1]
            if .075<t-b<.38 and b-a>=.12:
                ref=max(support(a+(b-a)*r,k) for r in (.46,.72))
                if ref>2.5:
                    edge=t-(.069 if k==p else .038)
                    for u in np.linspace(b,edge,4)[1:]:
                        mid=(b+u)/2
                        if support(mid,k)<ref*.29 or support(u,k)<ref*.22:break
                        b=float(u)
        out.append((a,b,k,v))
    return out

def pickup_repeat(line,pcm,until):
    """Transcribe a double strike only in a sparse piano pickup, before
    either the piano backing or the singer enters. Two independent attacks
    and a local fundamental maximum are mandatory. Never fill a gap by meter."""
    if pcm is None or len(line)<4:return line
    def spectrum(time):
        center=round(time*44100)
        x=pcm[center-1323:center+1323]
        return abs(np.fft.rfft(x*np.hanning(len(x)),16384))
    for i in range(3,min(9,len(line))):
        t,_,pitch,velocity=line[i]
        a,b,k,v=line[i-1]
        if t>min(until+.04,6) or t+.2>len(pcm)/44100:break
        if not (60<=pitch<=86 and 1<=abs(pitch-k)<=9):continue
        step=(t-a)/2
        if not .25<step<.64 or max(abs(line[j][0]-line[j-1][0]-step) for j in (i-2,i-1))>.043:continue
        hz=440*2**((pitch-69)/12)
        bins=np.arange(1,4)*hz*16384/44100
        def energy(s):
            return np.array([s[round(j)-4:round(j)+6].max() for j in bins])
        def attack(u,first):
            prev=energy(spectrum(u-.050))
            now=spectrum(u+.046)
            post=energy(now)
            # Reject sustained tones, octave bleed, and a chord whose
            # strongest new spectral line belongs to a different key.
            peak=np.argmax(now[45:600])+45
            if first and (abs(peak-bins[0])>4 or post[0]<.033*np.linalg.norm(now)):return False
            if post[0] < max(1.,prev[0]*(6 if first else 1.52)):return False
            if not np.any(post[1:] > np.maximum(post[0]*.032,prev[1:]*1.45)):return False
            return energy(spectrum(u+.126))[0]>post[0]*.40
        start=a+step
        if not attack(start,True) or not attack(t+.021,False):continue
        return line[:i-1]+[(a,min(b,start-.018),k,v),(start,t-.065,pitch,velocity)]+line[i:]
    return line

def voices(ref,shift,pcm=None):
    line,accompaniment=session_parts(ref) if ref.session else lead_sheet(ref)
    right=[]
    for idx,(a,b,p,v) in enumerate(line):
        if ref.session and right:
            gap=a+shift-right[-1][0]
            if gap<.142:continue
        start=max(0.,a+shift)
        end=max(start+.095,b+shift)
        if right:
            t,u,k,w=right[-1]
            if start-t<.092:continue
            right[-1]=(t,min(start-(.035 if k==p else .018),u),k,w)
        right.append((start,end,p,v))
    if not ref.session:
        right=sustain_vowels(right,pcm)
        if ref.piano and ref.theme and ref.fill:
            right=pickup_repeat(right,pcm,min(ref.piano[0][0],ref.theme[0][0])+shift)
    return right,accompaniment

def perform(ref,shift,pcm=None):
    right,accompaniment=voices(ref,shift,pcm)
    starts=[n[0] for n in right]
    lower=[]
    for group in chords(accompaniment):
        a,b,p,v=min(group,key=lambda n:n[2])
        start=max(0.,a+shift)
        if p>66:continue
        if p>57 and not (ref.session and a<ref.piano[0][0]):
            # Retain the top of an ascending arpeggio when there is room.
            room=min((k-p for t,u,k,w in right[max(0,bisect_left(starts,start)-2):] if t<start+.28 and u>start-.03),default=24)
            if p>62 or room<8 or not lower or abs(p-lower[-1][2])>7:p-=12
        if p<31:p+=12
        j=bisect_left(starts,start)
        # Move only the accompanying hand into unison with a nearby attack.
        near=min(starts[max(0,j-1):j+1],key=lambda t:abs(t-start))
        if abs(start-near)<.055:start=near
        if lower:
            gap=start-lower[-1][0]
            if gap<.27 or (p==lower[-1][2] and gap<.36):continue
            if gap<.52 and abs(p-lower[-1][2])>14:continue
        end=max(start+.19,min(start+1.42,b+shift))
        for t,u,k,w in right[max(0,j-2):]:
            if t>end+.04:break
            if u>start-.025 and k-p<5:end=min(end,t-.04)
        if end-start<.12:continue
        if lower:
            t,u,k,w=lower[-1]
            lower[-1]=(t,min(u,start-.035),k,w)
        lower.append((start,end,p,v))
    return phrase_touch(right,True),phrase_touch(lower,False)

def encode(ref,shift,hands,*,pedal=None):
    """Translate a whole score once, with one clock shared by each hand."""
    import io
    out=mido.MidiFile(type=1,ticks_per_beat=960)
    prefix="Ivory Session Concert" if ref.session else "Ivory Score Concert"
    if pedal is not None:prefix="Ivory Score Harmony"
    clock=out.add_track(prefix)
    marks={0:ref.tempo[0]}
    for point,sec in zip(ref.ticks[1:],ref.seconds[1:]):
        marks[max(sec+shift,0)]=ref.tempo[point]
    times=sorted(marks)
    ticks=[0]
    for i,sec in enumerate(times):
        if i:
            prev=times[i-1]
            ticks.append(ticks[-1]+round((sec-prev)*960e6/marks[prev]))
        clock.append(mido.MetaMessage("set_tempo",tempo=marks[sec],time=ticks[-1]-(ticks[-2] if i else 0)))
    def tick(t):
        j=bisect_right(times,t)-1
        return ticks[j]+round((t-times[j])*960e6/marks[times[j]])
    for i,part in enumerate(hands):
        if not part:continue
        track=out.add_track(prefix+(" LH" if i else " RH"))
        track.append(mido.Message("program_change",channel=i,program=0))
        events=[]
        for a,b,p,v in part:
            events.extend(((tick(a),v,p),(tick(b),0,p)))
        prev=0
        # Sustain is per channel in an exported MIDI. Both hands share the
        # same pedal. MIDIReader merges coincident channel transitions.
        for a,down in pedal or []:
            events.append((tick(a),-1,int(down)))
        for t,v,p in sorted(events):
            if v<0:
                track.append(mido.Message("control_change",control=64,value=127*p,channel=i,time=t-prev))
            else:
                track.append(mido.Message("note_on" if v else "note_off",note=p,velocity=v,channel=i,time=t-prev))
            prev=t
    buf=io.BytesIO()
    out.save(file=buf)
    return buf.getvalue()
