"""Compare the same Metal-rendered passages. No optical flow or resynthesis."""
from pathlib import Path
import json,sys,shutil,subprocess
work=Path(sys.argv[1])
songs=["蒲公英的约定","花海","晴天"]
clips=[work/(name+"-"+suffix+".mp4") for name in songs for suffix in ("原手势","手势")]
def verify(path,w,h,frames,audio):
    rows=json.loads(subprocess.check_output(["/opt/homebrew/bin/ffprobe","-v","error","-count_frames",
        "-show_streams","-of","json",str(path)]))["streams"]
    v=next(s for s in rows if s["codec_type"]=="video")
    assert (v["r_frame_rate"],v["width"],v["height"],int(v["nb_read_frames"]))==("60/1",w,h,frames)
    sound=[s for s in rows if s["codec_type"]=="audio"]
    assert bool(sound)==audio
    if audio:assert abs(float(sound[0]["duration"])-frames/60)<.06
    print(path.name,w,h,frames,"audio",audio)
def encode(name,tracks,graph,maps):
    dest=work/name
    command=["/opt/homebrew/bin/ffmpeg","-v","error","-xerror","-y"]
    for clip in tracks:command+=["-i",str(clip)]
    subprocess.run(command+["-filter_complex",graph,"-map","[out]",*maps,
        "-c:v","libx264","-preset","veryfast","-pix_fmt","yuv420p","-crf","16","-movflags","+faststart",str(dest)],check=True)
    return dest
for movie in clips:verify(movie,1600,1000,480,True)
full=encode("三首-手部动力学.mp4",clips[1::2],
            "[0:v][0:a][1:v][1:a][2:v][2:a]concat=n=3:v=1:a=1[out][sound]",
            ["-map","[sound]","-c:a","aac","-b:a","224k"])
verify(full,1600,1000,1440,True)
instructions=[]
for i in range(3):
    a,b=2*i,2*i+1
    for j in (a,b):
        instructions.append(f"[{j}:v]crop=1440:564:80:368,setpts=PTS-STARTPTS[v{j}]")
    instructions.append(f"[v{a}][v{b}]vstack=inputs=2[s{i}]")
instructions.append("[s0][s1][s2]concat=n=3:v=1:a=0[out]")
comparison=encode("三首-手势上下对照.mp4",clips,";".join(instructions),["-an"])
verify(comparison,1440,1128,1440,False)
for video in [full,comparison]:
    destination=Path("Lessons")/video.name
    if not destination.exists():shutil.copyfile(video,destination)
    assert video.read_bytes()==destination.read_bytes()
