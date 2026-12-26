"""Acquire only Alexander Holm's CC BY 3.0 isolated notes. Never extract archive paths."""
import hashlib, os, sys, subprocess, tarfile
from pathlib import Path
work=Path(sys.argv[1])
url="https://archive.org/download/SalamanderGrandPianoV3/SalamanderGrandPianoV3_44.1khz16bit.tar.bz2"
expected="ec5a179a1218a590d2f88728f56b583e79876896"
archive=work/"C5.tar.bz2"
def download():
    if not archive.exists() or archive.stat().st_size!=488713261:
        subprocess.run(["curl","--fail","--show-error","--silent","--location","--retry","3","--connect-timeout","18","--speed-time","45","--speed-limit","500","--max-time","540","-C","-","-o",str(archive),url],check=True)
    h=hashlib.sha1()
    with archive.open("rb") as src:
        for chunk in iter(lambda:src.read(2**20),b""):h.update(chunk)
    if h.hexdigest()!=expected:raise ValueError("Salamander archive integrity check failed")
    print("Verified",archive.stat().st_size,flush=True)
def package():
    import io, re, json, shutil, numpy as np, soundfile as sf
    target=Path("Resources/Salamander")
    dest=work/"Salamander"
    dest.mkdir(exist_ok=True)
    manifest={}
    keys={"A":9,"C":0,"D#":3,"F#":6}
    trims=[]
    with tarfile.open(archive,"r|bz2") as tar:
        for entry in tar:
            if not entry.isfile():continue
            name=Path(entry.name).name
            if name.lower().endswith((".txt",".sfz")):
                print(name,tar.extractfile(entry).read(900),flush=True)
            match=re.fullmatch(r"(A|C|D#|F#)(\d)v(\d+)\.wav",name)
            if not match:continue
            key=12*(int(match[2])+1)+keys[match[1]]
            layer=int(match[3])
            out=f"{key}-{layer}.flac"
            if out in manifest or entry.size>16000000:raise ValueError(name)
            data,rate=sf.read(io.BytesIO(tar.extractfile(entry).read()),dtype="float32")
            assert rate==44100 and data.shape[1]==2 and len(data)>rate
            # Leave the front of the hammer transient intact. Use stereo
            # energy, not the first non-zero sample or a mono zero crossing.
            env=np.sqrt((data[:13200].reshape(-1,44*2)**2).mean(1))
            threshold=max(env.max()*.05,1e-5)
            hit=np.flatnonzero((env[:-1]>threshold)&(env[1:]>threshold))
            if not len(hit):raise ValueError(name)
            begin=max(0,min(1584,int(hit[0])*44-110))
            trims.append(begin)
            # Bound total resident memory; retain longer bass decays.
            limit=rate*(11 if key<48 else 9 if key<72 else 7 if key<90 else 5)
            x=data[begin:begin+limit].copy()
            x[:64]*=np.linspace(0,1,64)[:,None]
            if len(x)==limit:x[-rate:]*=np.cos(np.linspace(0,np.pi/2,rate))[:,None]**2
            sf.write(dest/out,x,rate,subtype="PCM_16",format="FLAC")
            manifest[out]=hashlib.sha256((dest/out).read_bytes()).hexdigest()
    required={f"{k}-{v}.flac" for k in range(21,109,3) for v in range(1,17)}
    if required!=manifest.keys():raise ValueError(sorted(required^manifest.keys())[:10])
    credits="""Salamander Grand Piano V3 — Yamaha C5
Copyright © Alexander Holm. Creative Commons Attribution 3.0 Unported.
https://creativecommons.org/licenses/by/3.0/
https://sfzinstruments.github.io/pianos/salamander/
https://archive.org/details/SalamanderGrandPianoV3
Source archive SalamanderGrandPianoV3_44.1khz16bit.tar.bz2
Archive SHA-1 ec5a179a1218a590d2f88728f56b583e79876896

Ivory adaptation of the 480 isolated stereo note recordings, under CC BY 3.0.
Leading silence trimmed, edge fades applied, long tails tapered at 5–11 s
by register and WAV encoded as 44.1 kHz 16-bit FLAC. Custom velocity mapping.
No original SFZ, pedal or mechanical noise recordings included.
No endorsement by the author or instrument maker is implied.
"""
    (dest/"Attribution.txt").write_text(credits)
    (dest/"SHA256.json").write_text(json.dumps(manifest,indent=1,sort_keys=True)+"\n")
    if target.exists():
        if any(not (target/p.name).is_file() or (target/p.name).read_bytes()!=p.read_bytes() for p in dest.iterdir()):
            raise ValueError("Refusing to replace a different bank")
    else:shutil.move(str(dest),str(target))
    print("Saved",len(manifest),"notes",sum(p.stat().st_size for p in target.glob("*.flac")),"bytes, onset trim ms",np.percentile(trims,[5,50,95])/44.1)
if __name__=="__main__":
    download()
    package()
