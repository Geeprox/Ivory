"""Run production separation on local recordings. Stems exist only in the locked test directory."""
from pathlib import Path
import sys, subprocess, time
sys.path.insert(0,str(Path("Resources").resolve()))
import Singing as singer
import numpy as np
work=Path(sys.argv[1])
for path in (p for p in sys.argv[2:] if p!="--voice-only"):
    song=Path(path).stem.split(' - ')[-1]
    out=work/(song+".npy")
    if not out.exists():
        start=time.monotonic()
        raw=subprocess.check_output(["/opt/homebrew/bin/ffmpeg","-v","error","-i",path,"-ac","2","-ar","44100","-f","f32le","-"])
        stereo=np.frombuffer(raw,dtype="<f4").reshape(-1,2)
        stems=singer.isolate(stereo,lambda x:None)
        np.save(out,stems)
        print(song,"separation",stems.shape,round(time.monotonic()-start,1),flush=True)
    import json
    start=time.monotonic()
    voice=np.load(out,mmap_mode='r')[0]
    cache=work/(song+".json")
    rows=json.loads(cache.read_text()) if cache.exists() else singer.Transcriber().notes(voice,lambda x:None)
    print(song,"GAME",len(rows),round(time.monotonic()-start,1),rows[:6],flush=True)
    (work/(song+".json")).write_text(json.dumps(rows))
    if "--voice-only" in sys.argv:continue
    result=singer.features(np.load(out,mmap_mode="r"),rows,lambda x:None)
    print(song,"instrumental tones",len(result["instruments"]),len(result["keys"]),result["keys"][:4],flush=True)
    (work/(song+".analysis")).write_text(json.dumps(result))
