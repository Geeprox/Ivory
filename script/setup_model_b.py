"""Read the CC0 VCSL Keys distribution; do not install the SFZ scripts."""
from pathlib import Path
import subprocess,hashlib,sys,zipfile
import io,json,re,shutil
import soundfile as sf
import numpy as np
work=Path(sys.argv[1])
url="https://versilian-studios.com/Distro/VCSL_Keys.zip"
archive=work/"VCSL_Keys.zip"
def fetch():
    if not archive.exists() or archive.stat().st_size!=655370475:
        subprocess.run(["curl","--fail","--silent","--show-error","--location","--retry","3","--speed-time","40","--speed-limit","2000","--max-time","600","--connect-timeout","20","-C","-","-o",str(archive),url],check=True)
    h=hashlib.sha256()
    with archive.open("rb") as f:
        for chunk in iter(lambda:f.read(1048576),b""):h.update(chunk)
    if h.hexdigest()!="2e91c9aa7b16d936f035963149df1fe4cbd65911116fb3e3ea6daca52e92024b":
        raise ValueError("VCSL Keys distribution changed; review the source and licence first.")
    stage=work/"ModelB"
    stage.mkdir(exist_ok=True)
    hashes={}
    with zipfile.ZipFile(archive) as z:
        prefix="Grand Piano, S Model B 1895"
        for region in z.read(prefix+".sfz").decode().split("<region>")[1:]:
            data=dict(re.findall(r"^(\w+)=(.+?)\s*$",region,re.M))
            src=data["sample"]
            if "/Rel/" in src:continue
            pedal=int("/Sus/" in src)
            assert src.startswith(prefix+("/Sus/" if pedal else "/NoSus/")) and src.endswith(".flac")
            key=int(data["pitch_keycenter"])
            layer={0:1,66:2,100:3}[int(data["lovel"])]
            name=f"{key}-{layer}-{pedal}.flac"
            assert name not in hashes
            x,rate=sf.read(io.BytesIO(z.read(src)),frames=44100*10,dtype="float32",always_2d=True)
            assert rate==44100 and x.shape[1]==2 and len(x)>22050
            # Ivory measures energy per zone. Retain stereo image and the full attack.
            x*=min(1.,.975/np.abs(x).max())
            x[:66]*=np.linspace(0,1,66)[:,None]
            n=min(len(x)//5,44100)
            x[-n:]*=np.cos(np.linspace(0,np.pi/2,n))[:,None]**2
            sf.write(stage/name,x,rate,subtype="PCM_16")
            hashes[name]=hashlib.sha256((stage/name).read_bytes()).hexdigest()
    assert hashes.keys()=={f"{k}-{v}-{p}.flac" for k in range(22,105,2) for v in range(1,4) for p in (0,1)}
    (stage/"SHA256.json").write_text(json.dumps(hashes,indent=2,sort_keys=True)+"\n")
    (stage/"Attribution.txt").write_text(
        "Steinway Model B · VCSL Keys · Versilian Studios\n"
        "Source bank: Grand Piano, S Model B 1895. Close stereo, three velocities, pedal up/down.\n"
        "https://versilian-studios.com/vcsl-keys/\n"+url+"\nSHA256 "+h.hexdigest()+"\n"
        "CC0 1.0 Universal · https://creativecommons.org/publicdomain/zero/1.0/\n"
        "Ivory: isolated strikes only, level ceiling, edge fades, limited to 10 s, 44.1 kHz 16-bit FLAC.\n"
        "No Apple recordings or sampler programs. Brand names identify the recorded instrument only.\n")
    shutil.copytree(stage,"Resources/ModelB",dirs_exist_ok=True)
    print(len(hashes),"verified attacks, bytes",sum((stage/f).stat().st_size for f in hashes))
if __name__=="__main__":fetch()
