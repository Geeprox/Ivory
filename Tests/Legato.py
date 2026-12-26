"""Measure the actual local render. Keep score seconds separate from audio time."""
import json
from bisect import bisect_right
from pathlib import Path
import re
import subprocess
import sys

import numpy as np
import soundfile as sf

root = Path(sys.argv[1])
ffmpeg = "/opt/homebrew/bin/ffmpeg"


def check(file):
    data = json.loads(file.read_text())
    notes = data["notes"]
    starts = np.array([n["start"] for n in notes])
    played = np.array(data.get("performed", starts))
    assert np.max(np.abs(played-starts)) < .039
    change = np.diff(starts)
    assert np.all(np.diff(played)[change == 0] == 0)
    rates = np.diff(played)[change > 0]/change[change > 0]
    assert rates.min() >= .915 and rates.max() <= 1.085
    if file.name.endswith("演绎版.json"):
        assert rates.min() >= .9819 and rates.max() <= 1.0181
        assert np.max(np.abs(played-starts)) <= .010001
    pedal=data["pedal"]
    assert len(pedal)%2==0 and all(b>a for a,b in zip(pedal,pedal[1:]))
    losses=[]
    for n in notes:
        i=bisect_right(pedal,n["end"])
        stop=pedal[i] if i%2 else n["end"]
        losses.append(max(0,n["written"]-stop))
    print("Early damper >50ms",sum(v>.05 for v in losses),"total seconds",round(sum(losses),2))
    if file.name.startswith("蒲公英的约定-"):
        # This long pickup used to fall outside the 160–700 ms audit.
        attack=next(i for i,n in enumerate(notes) if n["left"])
        t=played[attack]
        assert 2.24<t<2.28
        with sf.SoundFile(file.with_suffix(".wav")) as audio:
            audio.seek(round((t-.070)*audio.samplerate))
            part=audio.read(round(.147*audio.samplerate),always_2d=True)
            win=round(.065*audio.samplerate)
            delta=10*np.log10(np.mean(part[-win:]**2)/np.mean(part[:win]**2))
        print("First bass join dB",round(delta,2),"pedal catch",round(pedal[0],3))
        if file.name.endswith("演绎版.json") and not any(n["pitch"]==notes[attack-1]["pitch"] and n["start"]==notes[attack]["start"] for n in notes[attack:]):
            assert pedal[0]<notes[attack-1]["end"]<t and delta<12
    ids = [i for i,n in enumerate(notes) if n["top"]]
    top = [notes[i] for i in ids]
    score_spacing = np.diff(starts[ids])
    joins = np.where((score_spacing >= .16) & (score_spacing <= .70))[0]+1
    print(file.stem, "pairs",len(joins), "tempo ratios", rates.min(), rates.max())
    for suffix in ["-solo",""]:
        audio, hz = sf.read(file.parent/(file.stem+suffix+".wav"), dtype="float32", always_2d=True)
        assert hz == 44100 and np.all(np.isfinite(audio)) and np.max(np.abs(audio)) < 1.29
        def db(t):
            a = audio[round(t*hz):round((t+.065)*hz)]
            return 10*np.log10(1e-12+np.mean(a*a))
        values = np.array([db(t+.012)-db(t-.070) for t in played[ids][joins]])
        print(suffix or "mix","attack rise dB median / p90",np.round(np.percentile(values,[50,90]),2),
              "above 12 dB",np.sum(values > 12))
    return [(n["id"],n["pitch"],n["start"],n["written"]) for n in notes],pedal,losses


def run(*args):
    return subprocess.run([ffmpeg,"-hide_banner","-nostdin",*args],check=True,
                          capture_output=True,text=True).stderr


def loudness(path,start,duration):
    output = run("-ss",str(start),"-t",str(duration),"-i",str(path),"-af",
                 "ebur128=peak=true","-f","null","-")
    summary = output.rsplit("Summary:",1)[1]
    return tuple(float(re.search(k+r":\s+([-0-9.]+)",summary)[1]) for k in ("I","Peak"))


def compare(song,start,length,sources=("-基准","-演绎版"),suffix="-同响度对照",paths=None):
    # Two passes, static gain only. No limiter or dynamic processing.
    stems=paths or [root/(song+s+".wav") for s in sources]
    levels=[loudness(f,start,length) for f in stems]
    target=min(-17,min(i-p-2 for i,p in levels))
    print("Source I/TP",levels,"target",target)
    args=[]
    filters=[]
    for j, (path,(i,_)) in enumerate(zip(stems,levels)):
        args+=["-ss",str(start),"-t",str(length),"-i",str(path)]
        filters.append(f"[{j}:a]volume={target-i:.2f}dB,afade=t=in:d=0.08,afade=t=out:st={length-.24}:d=0.24[a{j}]")
    dest=root/(song+suffix+".mp3")
    count=len(stems)
    join="".join(f"[a{j}]" for j in range(count))+f"concat=n={count}:v=0:a=1[out]"
    run("-y",*args,"-filter_complex",";".join(filters+[join]),
        "-map","[out]","-metadata","title="+song+suffix,"-b:a","224k",str(dest))
    values=[loudness(dest,j*length,length) for j in range(count)]
    print("Matched I/TP",values)
    assert np.ptp([x[0] for x in values])<=0.4 and max(x[1] for x in values)<0
    return dest


def pair():
    name="蒲公英的约定-连续动作60.mp4"
    paths=[Path("Lessons")/name,root/name]
    for path in paths:
        stream=json.loads(subprocess.check_output(["/opt/homebrew/bin/ffprobe","-v","error",
            "-select_streams","v","-show_streams","-of","json",str(path)]))["streams"][0]
        assert (stream["width"],stream["height"],stream["nb_frames"],stream["r_frame_rate"])==(1600,1000,"840","60/1")
    # Use the same fixed crop and source frames on both sides. Each frame
    # is displayed exactly once. No invented in-between frames or audio.
    crop="trim=start_frame=246:end_frame=642,crop=912:580:676:348,setpts=2*(PTS-STARTPTS)"
    run("-y","-i",str(paths[0]),"-i",str(paths[1]),"-an","-filter_complex",
        "[0:v]"+crop+",pad=920:580:0:0:color=0x100e0b[l];[1:v]"+crop+"[r];[l][r]hstack=inputs=2[out]",
        "-map","[out]","-r","30","-c:v","libx264","-crf","15","-preset","veryfast",
        "-pix_fmt","yuv420p","-movflags","+faststart",str(root/"蒲公英的约定-空闲指对照.mp4"))


if sys.argv[2:]==["--model-b"]:
    import shutil
    for song,start in [("蒲公英的约定",0),("花海",76.57),("晴天",84.53)]:
        out=compare(song,start,14,sources=("-琴手版","-演绎版"),suffix="-两台Steinway")
        dest=Path("Lessons")/out.name
        if not dest.exists():shutil.copyfile(out,dest)
        assert dest.read_bytes()==out.read_bytes()
    sys.exit(0)
if sys.argv[2:] in (["--c5"],["--c5","--save"]):
    deliver=[]
    for song,start in [("蒲公英的约定",0),("花海",76.57),("晴天",84.53)]:
        first=(root/"corrected" if start==0 else root)/(song+"-基准")
        mid=root/(song+"-琴手版")
        final=root/(song+"-演绎版")
        assert len({f.with_suffix(".mid").read_bytes() for f in (first,mid,final)})==1
        assert json.loads(mid.with_suffix(".json").read_text())==json.loads(final.with_suffix(".json").read_text())
        before=check(first.with_suffix(".json"))
        middle=check(mid.with_suffix(".json"))
        after=check(final.with_suffix(".json"))
        assert before[0]==middle[0]==after[0] and len(before[1])==len(after[1])
        if start==0:
            d=json.loads(final.with_suffix(".json").read_text())
            idx=[j for j,n in enumerate(d["notes"]) if n["top"]]
            assert d["notes"][idx[3]]["pitch"]==d["notes"][idx[4]]["pitch"]
            x,s=sf.read(root/(song+"-演绎版-solo.wav"),frames=44100*3)
            for j in idx[3:5]:
                t=d["performed"][j]
                def band(u):
                    frame=x[round(s*u)-1323:round(s*u)+1323]
                    y=np.fft.rfft(frame*np.hanning(len(frame))[:,None],s,axis=0)
                    return np.linalg.norm(y[649:671])
                rise=20*np.log10(band(t+.055)/band(t-.045))
                print("Repeated pitch onset",round(t,4),"s, rise",round(rise,2),"dB")
                assert rise>1
            path=compare(song,0,7,suffix="-补音前后",paths=[root/(song+"-基准.wav"),first.with_suffix(".wav")])
            deliver.append((path,path.name))
        path=compare(song,start,16,suffix="-三版试听",paths=[f.with_suffix(".wav") for f in (first,mid,final)])
        deliver.append((path,path.name))
        full=root/(song+"-C5演奏.mp3")
        run("-y","-i",str(final.with_suffix(".mp3")),"-c:a","copy","-metadata","title="+song+" · Yamaha C5",
            "-metadata","album=Ivory · 双手示范",str(full))
        deliver.append((full,full.name))
    if "--save" in sys.argv:
        for src,name in deliver:
            dst=Path("Lessons")/name
            if dst.exists():assert dst.read_bytes()==src.read_bytes()
            else:
                with dst.open("xb") as f:f.write(src.read_bytes())
    sys.exit(0)

if sys.argv[2:]==["--opening"]:
    song="蒲公英的约定"
    for suffix in ("-基准","-演绎版","-弦振版"):
        assert (root/(song+suffix+".mid")).read_bytes()==(Path("Lessons")/(song+"-和声版.mid")).read_bytes()
    compare(song,0,7,suffix="-开头连奏对照")
    compare(song,0,10,("-演绎版","-弦振版"),"-钢琴音源对照")
    sys.exit(0)

if sys.argv[2:]==["--pair"]:
    pair()
    sys.exit(0)


for song in ["花海","晴天","蒲公英的约定"]:
    new=check(root/(song+"-演绎版.json"))
    previous=root/(song+"-基准.json")
    if previous.exists():
        old=check(previous)
        assert old[0]==new[0] and len(old[1])==len(new[1]),"Source notes or pedal count changed"
        for i in range(1,len(old[1])-1,2):
            if old[1][i+1]-old[1][i]>.46:
                assert old[1][i:i+2]==new[1][i:i+2],"Long dry gap changed"
        assert sum(new[2])<=sum(old[2])+0.001
        compare(song,{"蒲公英的约定":77.89,"晴天":84.53,"花海":76.57}[song],14)
