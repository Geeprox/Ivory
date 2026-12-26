"""Offline audits. Only read authorised recordings from the user's local library."""
import io,sys,subprocess,json
from pathlib import Path
import mido,numpy as np,soundfile as sf
sys.path.insert(0,str(Path("Resources").resolve()))
import ScoreMatch as sm
work=Path(sys.argv[1])
lessons=Path("Lessons")
songs={"蒲公英的约定":"761","花海":"751","晴天":"516"}
def keep(path,data):
    if path.exists():
        if path.read_bytes()!=data:raise ValueError("Refusing to replace "+str(path))
    else:
        with path.open("xb") as out:out.write(data)

def profile():
    # Only aggregate velocities and key offsets remain in the app. Never
    # estimate rubato from time-quantised POP909 note-on positions.
    stats={key:[] for key in ("repeat","step","leap","backing")}
    for sid in songs.values():
        score=sm.Reference(Path("SheetMusic/POP909")/(sid+".mid"))
        for part in (score.fill,score.theme,score.piano):
            heads=[sm.top(c) for c in sm.chords(part)]
            for (a,b,k,v),(c,d,p,w) in zip(heads,heads[1:]):
                if not .14<c-a<.80:continue
                group="backing" if part is score.piano else "repeat" if p==k else "step" if abs(k-p)<5 else "leap"
                stats[group].append(((b-c)/(c-a),abs(v-w)))
    out={}
    for k,pairs in stats.items():
        gap,delta=np.median(pairs,axis=0)
        out[k]=dict(count=len(pairs),overlap=round(float(gap),5),delta=float(delta))
    # Published measurements under the performing condition, not the
    # exaggerated demonstration condition. See Pianist-Source.txt.
    out.update(experiment1=dict(n=31,ioiMS=185.23,legatoMS=14.01,neutral=70.68,soft=60.99,loud=81.65),
               experiment2=dict(n=20,legatoRatio=.12,soft=62.43,loud=81.49))
    keep(Path("Resources/Pianist.json"),(json.dumps(out,indent=2)+"\n").encode())
    print("Profile",out,flush=True)

def pickup():
    for title,sid in songs.items():
        ref=sm.Reference(Path("SheetMusic/POP909")/(sid+".mid"))
        audio=Path.home()/"Music/网易云音乐"/("周杰伦 - "+title+".flac")
        x,sr=sf.read(audio,frames=7*44100,dtype='float32')
        assert sr==44100
        x=x.mean(1)
        old=lessons/(title+"-和声版.mid")
        score=mido.MidiFile(old)
        def stamps(track):
            t=0
            for e in track:
                t+=e.time
                yield t,e
        rh=next(t for t in score.tracks if t.name.endswith(" RH"))
        heads=[(t,e) for t,e in stamps(rh) if e.type=="note_on" and e.velocity]
        tempo=next(e.tempo for e in score.tracks[0] if e.type=="set_tempo")
        tick=tempo/1e6/score.ticks_per_beat
        shift=heads[0][0]*tick-sm.lead_sheet(ref)[0][0][0]
        base=sm.voices(ref,shift)[0]
        confirmed=sm.voices(ref,shift,x)[0]
        print(title,"pickup corrections",len(confirmed)-len(base),flush=True)
        assert len(confirmed)-len(base)==(1 if sid=="761" else 0)
        if sid!="761":continue
        a,b,p,v=confirmed[3]
        assert p==heads[3][1].note and abs(a-1.82)<.005
        for muted in (a,confirmed[4][0]):
            test=x.copy()
            test[round((muted-.075)*sr):round((muted+.195)*sr)]=0
            assert len(sm.voices(ref,shift,test)[0])==len(base)
        assert len(sm.voices(ref,shift,np.zeros_like(x))[0])==len(base)
        # Preserve every other note, both channels' pedal and the tempo map.
        # Terminate only the preceding key at the verified new attack.
        events=list(stamps(rh))
        oldOff=next(i for i,(t,e) in enumerate(events) if e.type=="note_off" and t>heads[2][0])
        assert events[oldOff][1].note==heads[2][1].note
        events[oldOff]=(round(confirmed[2][1]/tick),events[oldOff][1])
        events.extend([(round(a/tick),heads[3][1].copy()),(round(b/tick),mido.Message("note_off",note=p,velocity=0))])
        rh.clear()
        previous=0
        for t,e in sorted(events,key=lambda pair:pair[0]):
            rh.append(e.copy(time=t-previous))
            previous=t
        buf=io.BytesIO()
        score.save(file=buf)
        keep(lessons/(title+"-校订版.mid"),buf.getvalue())
        print("Verified pickup",a,b,"re-strike",confirmed[4][0],flush=True)

def reimport():
    """Exercise automatic reference identification without a filename hint."""
    import Harmony
    for title,sid in songs.items():
        x,sr=sf.read(Path.home()/"Music/网易云音乐"/("周杰伦 - "+title+".flac"),dtype="float32")
        assert sr==44100
        pcm=x.mean(1)
        found=sm.match(pcm)
        assert found and found[0].path.stem==sid
        ref,fit=found
        encoded=Harmony.reduce_score(ref,fit[0],pcm)
        version="校订版" if sid=="761" else "和声版"
        old=mido.MidiFile(lessons/(title+"-"+version+".mid"))
        new=mido.MidiFile(file=io.BytesIO(encoded))
        def attacks(midi):
            for i,tr in enumerate(midi.tracks):
                tick=0
                for msg in tr:
                    tick+=msg.time
                    if msg.type=="note_on" and msg.velocity:yield i,tick,msg.note
        a,b=list(attacks(old)),list(attacks(new))
        print("Reimport",title,fit,len(a),len(b),flush=True)
        assert len(a)==len(b)
        assert all(i==j and k==p and abs(t-u)<=2 for (i,t,k),(j,u,p) in zip(a,b))

def room():
    # Use a local Playwright install, never install browser dependencies here.
    subprocess.run(["node","Tests/ListeningRoom.cjs"],check=True)

if __name__=="__main__":
    for arg in sys.argv[2:]:
        {"profile":profile,"pickup":pickup,"reimport":reimport,"room":room}[arg]()
