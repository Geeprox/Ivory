"""Audit reference selection, retained notes, rendered attacks and false matches."""
from pathlib import Path
import sys, subprocess, io
sys.path.insert(0,str(Path("Resources").resolve()))
import mido
import numpy as np
from scipy.signal import find_peaks
import ScoreMatch as sm
import Melody

work=Path(sys.argv[1])
library=list(sm.default_paths())
for arg in sys.argv[2:]:
    if not arg.startswith("--"):
        for path in sm.default_paths(Path(arg).stem):
            if isinstance(path,Path) and path not in library:library.append(path)

def decode(path,rate=44100):
    data=subprocess.check_output(["/opt/homebrew/bin/ffmpeg","-v","error","-i",path,
                                  "-ar",str(rate),"-ac","2","-f","f32le","-"])
    return np.frombuffer(data,dtype="<f4").reshape(-1,2).mean(axis=1)

def right(path,both=False):
    t=0
    out=[]
    for msg in mido.MidiFile(path):
        t+=msg.time
        if msg.type=="note_on" and (both or msg.channel==0) and msg.velocity:
            out.append((t,msg.note))
    return out

def retained(lead,performance,seconds):
    # One-to-one event matching, exact register. Two adjacent melody notes
    # cannot claim the same performance attack.
    last=-1;matches=[]
    for t,k in lead:
        choices=[(abs(a-t),i) for i,(a,p) in enumerate(performance)
                 if i>last and p==k and abs(a-t)<=seconds]
        if choices:
            error,last=min(choices)
            matches.append(error)
    return matches

def measure_attacks(pcm,notes):
    # Independent, shorter window than the alignment function. Detect attacks
    # in encoded piano audio, including simultaneous bass notes. No MIDI input
    # to peak picking. Count missing transient peaks separately.
    x=np.pad(pcm,240)
    frames=np.lib.stride_tricks.sliding_window_view(x,480)[::60]
    window=np.hanning(480).astype('f')
    energy=[]
    prev=np.zeros(241)
    for i in range(0,len(frames),512):
        y=np.log1p(30*np.abs(np.fft.rfft(frames[i:i+512]*window)))
        energy.extend(np.maximum(0,np.diff(y,axis=0,prepend=prev[None,:])).mean(axis=1))
        prev=y[-1]
    peaks=find_peaks(energy,distance=11,prominence=max(.005,np.percentile(energy,94)*.22))[0]/200
    offsets=np.array([min(abs(peaks-a)) for a,k in notes])
    return np.percentile(offsets,[50,95]).round(4).tolist(),int((offsets>.055).sum())

def check(file):
    path=Path(file)
    title=path.stem.split(" - ")[-1]
    dest=Path("Lessons")/(title+"-演奏版.mid")
    previous=Path("Lessons")/(title+"-曲谱版.mid")
    source=decode(path)
    ref,fit=sm.match(source,library)
    shift,_,votes,count=fit
    # Also try other songs *without* the duration gate to isolate the
    # contribution of the spectral and rhythmic tests.
    feature=sm.fingerprint(source)
    rejected=0
    for other in library:
        if other!=ref.path:
            assert sm.align(feature,sm.Reference(other)) is None,(title,other)
            rejected+=1
    assert sm.align((feature[0][::-1],feature[1][::-1]),ref) is None
    extra=.38
    later=sm.match(np.pad(source,(round(extra*44100),0)),[ref.path])
    assert later and abs(later[1][0]-shift-extra)<.026
    new=right(dest)
    baseline=right(previous)
    upper,bass=sm.perform(ref,shift,source)
    before,_=sm.perform(ref,shift)
    assert len(upper)==len(new)
    longer=[b-x[1] for (a,b,p,v),x in zip(upper,before) if b-x[1]>.001]
    print("RH",len(baseline),len(new),"LH",len(bass),"sustains",len(longer),round(sum(longer),3),flush=True)
    assert ref.session==(title=="夜的第七章")
    if not ref.session:
        melody=[(t+shift,p) for t,b,p,v in ref.theme]
        before=retained(melody,baseline,.08)
        after=retained(melody,new,.002)
        print("Vocal onsets",len(melody),"old within 80 ms",len(before),
              "new within 80 ms",len(retained(melody,new,.08)),"MIDI max delta",round(max(after),6),flush=True)
        assert len(after)==len(melody)
    else:
        opening=[(t+shift,p) for t,b,p,v in ref.theme if t<30]
        kept=retained(opening,right(dest,both=True),.002)
        print("Session opening",len(kept),len(opening))
        assert len(kept)==len(opening)
    pcm=decode(dest.with_suffix(".mp3"),12000)
    timing,miss=measure_attacks(pcm,new)
    print(title,ref.path.name,"offset",round(shift,4),"windows",votes,count,
          "wrong matches rejected",rejected,"rendered RH",len(new),"attack distances",timing,"over 55 ms",miss,flush=True)
    assert timing[0]<.02 and timing[1]<.06
    assert sm.match(source,[]) is None
    if "--performance-only" in sys.argv:
        import json
        # Independent GAME notes, never an input to the reference branch.
        voice=work/(title+".json")
        if ref.session or not voice.exists():return
        rows=json.loads(voice.read_text())
        matches=[];unclear=0;differences=0
        for a,b,p,v in ref.theme:
            a+=shift;b+=shift
            candidates=[(min(b,y)-max(a,x),x,k) for x,y,k in rows if min(b,y)-max(a,x)>.075]
            if not candidates:
                unclear+=1
                continue
            overlap,t,k=max(candidates)
            if abs((p-k+6)%12-6)<.70:matches.append(t-a)
            elif overlap>.15:differences+=1
            else:unclear+=1
        print(title,"vocal match",len(matches),"diverged",differences,"inconclusive",unclear,
              "median onset delta ms",round(1000*np.median(matches)),flush=True)

def clock_checks():
    for n in [48,49]:
        grid=np.arange(n)*.25
        noisy=grid+.012*np.cos(np.arange(n)*np.pi*.5)
        smoothed=Melody.steady_grid(noisy)
        assert np.std(np.diff(smoothed[::2]))<.7*np.std(np.diff(noisy[::2]))
        assert np.allclose(Melody.steady_grid(grid),grid)
        change=grid+.13*np.maximum(0,np.arange(n)-24)
        assert np.allclose(Melody.steady_grid(change),change)
    for file in sorted(Path("Lessons").glob("*-旋律版.mid")):
        durations=[e.tempo/1e6 for e in mido.MidiFile(file).tracks[0] if e.type=='set_tempo']
        if len(durations)<20:continue
        grid=np.r_[0,np.repeat(durations,2).cumsum()*.5]
        stable=Melody.steady_grid(grid)
        print("Mean change between consecutive beats (ms)",file.name,
              [round(1000*np.mean(abs(np.diff(x[::2],2))),2) for x in [grid,stable]])
        assert max(abs(stable-grid))<=.045

def fallback(path):
    # A partial recording has no corresponding full-length candidate.
    take=subprocess.check_output(["/opt/homebrew/bin/ffmpeg","-v","error","-ss","29","-t","32",
        "-i",path,"-ar","44100","-ac","2","-f","f32le","-"])
    response=subprocess.check_output([sys.executable,"-IBu","Resources/Cover.py"],input=take)
    progress,raw=response.split(b"\x00",1)
    assert list(progress)==sorted(progress) and 8 in progress
    song=mido.MidiFile(file=io.BytesIO(raw))
    assert song.tracks[1].name=="Ivory Melody RH"
    print("Audio fallback",round(song.length,2),"s",sum(e.type=='note_on' for e in song),"notes")

clock_checks()
for p in sys.argv[2:]:
    if p!="--performance-only":check(p)
if len(sys.argv)>2 and "--performance-only" not in sys.argv:fallback(sys.argv[2])
