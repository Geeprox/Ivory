"""Offline acceptance tests against the previous three local piano lessons."""
from collections import defaultdict, Counter
from pathlib import Path
from statistics import median
import sys, subprocess, json, os
import mido
import numpy as np

sys.path.insert(0,str(Path("Resources").resolve()))
import ScoreMatch as sm

lessons=Path("Lessons")
cases=[("花海","751",76.57),("晴天","516",84.53),("蒲公英的约定","761",77.89)]


def read(path):
    right=defaultdict(list)
    pedal=[[],[]]
    backing=[]
    down={}
    t=0.
    for m in mido.MidiFile(path):
        t+=m.time
        if m.type=="control_change" and m.control==64:
            pedal[m.channel].append((t,m.value>=64))
        if m.type not in ("note_on","note_off"):continue
        key=(m.channel,m.note)
        if m.type=="note_on" and m.velocity:
            assert key not in down
            down[key]=t
            if m.channel==0:right[t].append((m.note,m.velocity))
            else:backing.append((t,m.note))
        else:
            assert down.pop(key)<t
    assert not down and pedal[0]==pedal[1]
    assert len(pedal[0])%2==0 and all(value==(i%2==0) for i,(_,value) in enumerate(pedal[0]))
    melody=[]
    for t,keys in right.items():
        keys.sort()
        high,v=keys.pop()
        melody.append((t,high))
        assert all(vol<v for _,vol in keys)
        backing.extend((t,p) for p,_ in keys)
    return melody,sorted(backing),len(pedal[0])//2


def match(part,source,shift):
    # One-to-one alignment within a rolled chord and melody snap window.
    available=defaultdict(list)
    for a,b,k,v in source:
        available[k%12].append((max(0,a+shift),k))
    exact=found=0
    for t,p in part:
        candidates=available[p%12]
        near=[(a,k) for a,k in candidates if abs(t-a)<.087]
        if not near:continue
        a,k=min(near,key=lambda item:(item[1]!=p,abs(item[0]-t)))
        candidates.remove((a,k))
        exact+=p==k
        found+=1
    return found,exact


def check(name,code,folder):
    ref=sm.Reference(Path("SheetMusic/POP909")/(code+".mid"))
    old,thin,_=read(lessons/(name+"-演奏版.mid"))
    melody,backing,pedals=read(folder/(name+"-和声版.mid"))
    assert len(old)==len(melody) and pedals>0
    assert all(p==q and abs(t-a)<.000001 for (t,p),(a,q) in zip(melody,old))
    reference=sm.voices(ref,0)[0]
    shift=median(a-b[0] for (a,p),b in zip(melody,reference))
    prev=match(thin,ref.piano,shift)
    new=match(backing,ref.piano,shift)
    grips=sum(x>=2 for x in Counter(t for t,p in backing).values())
    print(name,"melody",len(melody),"source",len(ref.piano),"old",len(thin),prev,
          "new",len(backing),new,"backing grips",grips,"pedal",pedals,"shift",round(shift,4))
    assert new[0]==len(backing) and new[0]>prev[0] and new[1]>prev[1] and grips>0


def compare(work,expression=False):
    """Use a single constant gain per take, without compressing dynamics."""
    rate=44100
    ff=["/opt/homebrew/bin/ffmpeg","-hide_banner","-nostats"]
    raw=["-ar",str(rate),"-ac","2","-f","f32le"]
    def loudness(y):
        result=subprocess.run(ff+raw+["-i","-","-af","loudnorm=print_format=json","-f","null","-"],
                              input=y.tobytes(),capture_output=True,check=True)
        log=result.stderr.decode()
        return float(json.loads(log[log.rindex("{"):log.rindex("}")+1])["input_i"])
    order=[]
    for name,_,start in cases:
        for label in (("和声版","演绎版") if expression else ("演奏版","和声版")):
            src=lessons/(name+"-"+label+".mp3")
            data=subprocess.check_output(ff+["-v","error","-ss",str(start),"-i",src,"-t","14"]+raw+["-"])
            x=np.frombuffer(data,dtype="<f4").reshape(-1,2).copy()
            assert x.shape==(14*rate,2)
            x[:4410]*=np.linspace(0,1,4410)[:,None]
            x[-17640:]*=np.linspace(1,0,17640)[:,None]
            x*=10**((-20-loudness(x))/20)
            order.append(x)
    mix=np.zeros((89*rate,2),dtype="<f4")
    gain=min(1,.84/max(np.max(np.abs(x)) for x in order))
    for i,x in enumerate(order):
        mix[15*i*rate:(15*i+14)*rate]=x*gain
    file=work/("三首触键对照.mp3" if expression else "三首和声对照.mp3")
    dest=lessons/file.name
    refresh=(expression and os.environ.get("IVORY_REFRESH_PREVIEW")=="1" and file.is_file()
             and dest.is_file() and not dest.is_symlink() and file.read_bytes()==dest.read_bytes())
    order_name="和声版再演绎版" if expression else "演奏版再和声版"
    subprocess.run(ff+["-v","error","-y"]+raw+["-i","-","-b:a","224k","-metadata",
                   "title=花海 · 晴天 · 蒲公英的约定   每组先"+order_name,file],input=mix.tobytes(),check=True)
    decoded=subprocess.check_output(ff+["-v","error","-i",file]+raw+["-"])
    y=np.frombuffer(decoded,dtype="<f4").reshape(-1,2)
    # The last MP3 frame can contain a short tail of encoder padding.
    assert len(mix)<=len(y)<len(mix)+1152 and np.max(np.abs(y))<1
    for i in range(5):
        assert np.max(np.abs(y[(15*i+14)*rate+2000:(15*i+15)*rate-2000]))<.001
    levels=[loudness(y[15*i*rate:(15*i+14)*rate]) for i in range(6)]
    print("89 s integrated LUFS after encoding",levels,"peak",float(np.max(np.abs(y))))
    assert max(levels)-min(levels)<.40
    if refresh:
        dest.write_bytes(file.read_bytes())
    elif not dest.exists():
        with dest.open("xb") as f:f.write(file.read_bytes())
    assert dest.read_bytes()==file.read_bytes(),"Existing comparison preserved"


if __name__=="__main__":
    for name,code,_ in cases:check(name,code,lessons)
    compare(Path(sys.argv[1]),"--expression-audit" in sys.argv)
