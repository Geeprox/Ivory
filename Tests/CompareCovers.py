"""Personal listening test. Decode the same time span for all three takes."""
from pathlib import Path
import os, sys, subprocess
import numpy as np

work = Path(sys.argv[1])
lessons = Path("Lessons")
# Listening fixtures only. The arrangement engine has no access to titles.
samples = {"晴天": (.52,29), "花海": (0,26.32), "蒲公英的约定": (.28,29), "夜的第七章": (0,186.35)}
ff = ["/opt/homebrew/bin/ffmpeg","-v","error"]
sr = 44100
aligned=os.getenv("IVORY_COMPARE_REF")=="1"
if aligned:
    samples={"晴天": (.52,84.53), "花海": (0,76.57), "蒲公英的约定": (.28,84.89), "夜的第七章": (0,42.45)}
length=12 if aligned else 8
stride=length+1
seconds=stride*6-1

def clip(path,start):
    data = subprocess.check_output(ff+["-ss",str(start),"-i",path,"-t",str(length),"-ar",str(sr),"-ac","2","-f","f32le","-"])
    y = np.frombuffer(data,dtype="<f4").reshape(-1,2).copy()
    assert y.shape == (length*sr,2)
    y[:882] *= np.linspace(0,1,882)[:,None]
    y[-4410:] *= np.linspace(1,0,4410)[:,None]
    rms = np.sqrt(np.mean(y*y))
    assert rms>.0001
    y *= min(.90/np.max(np.abs(y)),.085/rms)
    return y

for source in sys.argv[2:]:
    name = Path(source).stem.split(" - ")[-1]
    takes = [source,lessons/(name+"-钢琴改编.mp3"),lessons/(name+"-旋律版.mp3")]
    if aligned:takes=[source,lessons/(name+"-曲谱版.mp3"),lessons/(name+"-演奏版.mp3")]
    mix = np.zeros((seconds*sr,2),dtype="<f4")
    for i,start in enumerate(samples[name]):
        clips=[clip(src,start) for src in takes]
        for j,x in enumerate(clips):
            pos = (3*i+j)*stride*sr
            mix[pos:pos+length*sr] = x
    dest = work/(name+("-演奏对照.mp3" if aligned else "-旋律对照.mp3"))
    label="原曲 / 曲谱版 / 演奏版" if aligned else "原曲 / 旧版 / 旋律版"
    subprocess.run(ff+["-y","-ar",str(sr),"-ac","2","-f","f32le","-i","-","-b:a","192k",
                       "-metadata","title="+name+" · "+label,dest],input=mix.tobytes(),check=True)
    decoded = subprocess.check_output(ff+["-i",dest,"-f","f32le","-"])
    x = np.frombuffer(decoded,dtype="<f4").reshape(-1,2)
    assert len(x)==seconds*sr and np.max(np.abs(x))<1
    for j in range(6):
        region = x[j*stride*sr:(j*stride+length)*sr]
        assert np.mean(region**2)>.00005
        if j<5:assert np.max(np.abs(x[(j*stride+length)*sr+2000:((j+1)*stride)*sr-2000]))<.001
    current = lessons/dest.name
    if not current.exists():
        with current.open("xb") as out:out.write(dest.read_bytes())
    if current.read_bytes()!=dest.read_bytes():
        print("Existing comparison retained. New version in test directory only.",dest.name)
    else:
        print(current, len(x)/sr, float(np.max(np.abs(x))))
