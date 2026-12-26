"""Evaluate the right hand at the recording's timestamps, without a melody score."""
from pathlib import Path
import sys,json,subprocess
sys.path.insert(0,str(Path("Resources").resolve()))
import Cover, Melody
import mido,numpy as np

work=Path(sys.argv[1])
def read(file):
    t=0;out=[[],[]];held={}
    for msg in mido.MidiFile(file):
        t+=msg.time
        if msg.type=="note_on":
            assert (msg.channel,msg.note) not in held
            held[msg.channel,msg.note]=(t,msg.channel)
        if msg.type=="note_off":
            a,c=held.pop((msg.channel,msg.note))
            out[c].append([a,t,msg.note])
    assert not held
    return [np.array(rows) for rows in out]

def measure(stem):
    import essentia.standard as es
    # The generator does not use YIN. Pitch estimates are only compared at
    # high-periodicity, non-silent points of the independently tracked stem.
    f=es.PitchYin(frameSize=1024,sampleRate=11025,minFrequency=78,maxFrequency=790)
    voice=stem[0]
    scale=np.std(voice)*.43
    anchors=[]
    for i in range(2048,len(voice)-2048,882):
        clip=voice[i-2048:i+2048:4].copy()
        if np.std(clip)<scale:continue
        pitch,confidence=f(clip)
        if pitch>0 and confidence>=.88:
            n=69+12*np.log2(pitch/440)
            if abs(round(n)-n)<.38:anchors.append([i/44100,round(n)])
    return np.array(anchors)

def compare(anchors,rh):
    times,keys=anchors.T
    ids=np.searchsorted(rh[:,0],times,side="right")-1
    active=(ids>=0)&(rh[ids,1]>times)
    match=active&((rh[ids,2]-keys)%12==0)
    return [len(times),int(active.sum()),int(match.sum()),round(match.mean()*100,1)]

for path in sys.argv[2:]:
    name=Path(path).stem.split(" - ")[-1]
    data=json.loads((work/(name+".analysis")).read_text())
    if "rise" not in data:
        data["rise"]=Melody.corroborate(np.load(work/(name+".npy"),mmap_mode='r')[2],data)
        (work/(name+".analysis")).write_text(json.dumps(data))
    base=Path("Lessons")/(name+"-钢琴改编.mid")
    dest=work/(name+"-旋律版.mid")
    raw=subprocess.check_output(["/opt/homebrew/bin/ffmpeg","-v","error","-i",path,"-ac","2","-ar","44100","-f","f32le","-"])
    pcm=np.frombuffer(raw,dtype="<f4").reshape(-1,2).mean(axis=1)
    # Freeze the accompaniment and timing when comparing lead extraction.
    # Only used during A/B tests in the same locked work directory.
    store=work/(name+".rhythm")
    if store.exists():
        grid,raw=json.loads(store.read_text())
        hands=[{int(i):{int(p):b for p,b in notes.items()} for i,notes in part.items()} for part in raw]
        grid=np.asarray(grid)
        mid=Cover.encode(hands,grid,pcm,Melody.arrange(data,grid,hands))
    else:
        def capture(grid,hands):
            store.write_text(json.dumps([grid.tolist(),hands]))
        mid=Cover.arrange(pcm,lambda p:None,data,snapshot=capture)
    dest.write_bytes(mid)
    tests=work/(name+".yin.npy")
    if not tests.exists():np.save(tests,measure(np.load(work/(name+".npy"),mmap_mode="r")))
    anchors=np.load(tests)
    for source in [base,dest]:
        rh,lh=read(source)
        gap=sorted([(round(float(b-c),1),round(float(c),1)) for (a,c,p),(b,d,q) in zip(rh,rh[1:])],reverse=True)[:3]
        print(source.name,len(rh),len(lh),compare(anchors,rh),'gaps',gap,'intro',rh[:12,2].astype(int).tolist(),flush=True)
