"""The single build entry point. Use swiftc directly, with no third-party packages."""
import os, sys, hashlib, datetime, fcntl, shutil, subprocess, pathlib, plistlib, json
from pathlib import Path
root=Path.cwd().resolve()
name="Ivory-"+hashlib.sha256(str(root).encode()).hexdigest()[:12]
base=Path.home()/"Library/Caches/CodexBuilds.noindex"/name/"swiftc-macOS"/"Release"
task=os.environ.get("IVORY_TASK") or os.environ.get("CODEX_THREAD_ID") or f"local-{os.getppid()}"
if not task.replace("-","").replace("_","").isalnum():sys.exit("Invalid task identifier")
cache=base/task
cache.mkdir(exist_ok=True,parents=True)
assert cache.resolve()==cache
lock=(cache/"build.lock").open("a")
fcntl.flock(lock,fcntl.LOCK_EX|fcntl.LOCK_NB)
manifest=cache/"manifest.json"
mode=sys.argv[1] if len(sys.argv)>1 else "run"
train_ear=mode=="--train-listener"
train_attacks=mode=="--train-attacks"
if train_ear or train_attacks:mode="--pitch"
baseline=mode=="--baseline"
if baseline:mode="--benchmark"
popmode=mode in ("--prepare-pop","--cover","--cover-test","--cover-preview","--prepare-singing","--melody-test","--melody-audit","--melody-render","--compare-covers","--reference","--reference-audit","--compare-reference","--legato-audit")
popmode=popmode or mode in ("--harmony-audit","--expression","--expression-preview","--expression-audit","--landmarks","--trajectory","--synergy","--flow-preview","--flow-audio","--cadence","--poise","--projection","--get-c5","--concert")
popmode=popmode or mode in ("--model-b","--gesture-review","--pop-index","--active-audio","--prepare-songs")
phrasing=mode in ("--beat-data","--train-phrasing","--train-pop-touch","--piano-render")
assert phrasing or popmode or mode in ["--tone","--songs","--test","--scores","--hosted","--editions","--edition-preview","--build","--verify","--clean","run","--debug","--telemetry","--logs","--audio","--stage","--song","--prepare","--prepare-keys","--pianists","--profile","--hands","--motion","--pitch","--isolate","--benchmark","--check-song","--core-test","--release-test","--coach","--rehearse","--reopen","--prepare-separator","--second","--mixtures","--agreement"]
work=cache/"work"
app=root/"Ivory.app"
bin=app/"Contents/MacOS/Ivory"
def stamp():return datetime.datetime.now(datetime.timezone.utc).isoformat()
def run(*cmd,**opts):
    subprocess.run([str(x) for x in cmd],check=True,**opts)
prior=json.loads(manifest.read_text()) if manifest.exists() else {}
if work.exists() and (prior.get("source")!=str(root) or work.is_symlink()):sys.exit("Unknown work directory")
entry=dict(source=str(root),toolchain="swiftc / swift5 arm64 macOS 14+ / Metal runtime",
           purpose="Ivory Mac build, score import, hosted library checks and piano practice verification",created=prior.get("created",stamp()),started=stamp(),
           command="./script/build_and_run.sh "+("--baseline" if baseline else mode),status="running",outputs=[str(app)],
           disposable=["work (compiler cache, icon build, compiled ML, validation binaries, MusicXML and MXL fixtures, reference snapshot, audio fixtures, temporary validation samples, feature matrices, separation probes, synthesized WAV, rendered test frames)"],retention="clean after validation, keep only receipt and lock")
if train_ear:
    entry.update(purpose="Offline chord detector training with isolated notes, never microphone input",command="./script/build_and_run.sh --train-listener",outputs=[str(work/"ear.json")])
if train_attacks:
    entry.update(purpose="Offline key attack training on generated keyboard exercises",outputs=[str(work/"attacks.json")])
if mode=="--songs":
    entry.update(purpose="Compare full-song piano and vocal estimates with the shipping models",command=subprocess.list2cmdline(["./script/build_and_run.sh"]+sys.argv[1:]))
pop=Path.home()/"Library/Application Support/Ivory/Pop2Piano-v1"
entry["disposable"].append("Pop2Piano installer caches, test fixtures, arrangement comparisons, preview renderer")
if popmode or task.endswith("-pop"):
    entry["purpose"]="Ivory piano cover integration, local full-song rendering and app verification"
    entry["reproduction"]="Lessons/钢琴改编.md"
if popmode:entry["command"]=subprocess.list2cmdline(["./script/build_and_run.sh"]+sys.argv[1:])
if (pop/"ivory-engine.json").is_file() or mode=="--prepare-pop":entry["outputs"].append(str(pop))
runtime=Path.home()/"Library/Application Support/Ivory/Audio-v1"
singing=runtime.parent/"GAME-1.0.3"
if singing.exists() or mode=="--prepare-singing":entry["outputs"].append(str(singing))
entry["disposable"].append("GAME archive, transient stems and melody validation data")
if popmode or task.startswith("ivory-melody-"):
    entry["purpose"]="Ivory: compare vocal melody against arrangements and build Mac app"
    entry["reproduction"]="Lessons/旋律版实测.md"
    entry["steps"]=prior.get("steps",[])[-22:]+[entry["command"]]
if task.startswith("ivory-melody-time-") or mode in ("--reference","--reference-audit","--compare-reference"):
    entry["purpose"]="Ivory: align and audition local reference scores, validate Mac playback"
    entry["reproduction"]="Lessons/曲谱版实测.md"
    entry["outputs"].append(str(root/"SheetMusic"/"POP909"))
for name in ("夜的第七章-教学钢琴.wav","夜的第七章-分离钢琴.wav"):
    preview=root/"Lessons"/name
    if preview.is_file():entry["outputs"].append(str(preview))
for path in sorted((root/"Lessons").glob("*")):
    if path.suffix in {".musicxml",".md",".mid",".mp3",".mp4",".png",".html"} and path.is_file():entry["outputs"].append(str(path))
if (runtime/"ivory-engine.json").is_file():entry["outputs"].append(str(runtime))
entry["keep"]="App and two local practice clips are retained for playback and comparison. Retain Audio-v1 while this build uses the separator. Recheck references on upgrade or uninstall."
entry["keep"]+=" Retain MusicXML examples, MIDI, MP3, MP4, PNG and evaluation notes while referenced by lesson documentation or used as practice material. Keep Pop2Piano-v1 for offline arrangement until removed or superseded."
entry["keep"]+=" Retain GAME while needed for singing transcription. Recheck at model replacement."
entry["keep"]+=" SheetMusic contains local reference inputs for audio matching. Review only when replacing or removing the library."
if task.startswith("ivory-hands-"):
    entry.update(purpose="Piano hand contact and motion audits, pedal cues, Metal demo and app verification",
                 command=subprocess.list2cmdline(["./script/build_and_run.sh"]+sys.argv[1:]),
                 reproduction="Lessons/演奏动作实测.md")
    entry["steps"]=prior.get("steps",[])[-24:]+[entry["command"]]
if task.startswith("ivory-harmony-"):
    entry.update(purpose="Restore written harmony and damper, audit playable hands and rendered sound",
                 command=subprocess.list2cmdline(["./script/build_and_run.sh"]+sys.argv[1:]),
                 reproduction="Lessons/和声版实测.md")
    entry["steps"]=prior.get("steps",[])[-24:]+[entry["command"]]
if task.startswith("ivory-expression-"):
    entry.update(purpose="Verify piano articulation, register balance, finger joints, wrist and local playback",
                 command=subprocess.list2cmdline(["./script/build_and_run.sh"]+sys.argv[1:]),
                 reproduction="Lessons/触键与手型实测.md")
    entry["steps"]=prior.get("steps",[])[-36:]+[entry["command"]]
if task.startswith("ivory-flow-"):
    entry.update(purpose="Compare anticipatory hand motion, chord fingering and actual Metal presentation",
                 command=subprocess.list2cmdline(["./script/build_and_run.sh"]+sys.argv[1:]),
                 reproduction="Lessons/连续动作实测.md")
    entry["disposable"].append("PianoVAM hand landmarks, profile estimates, motion metrics, comparison renders")
    entry["steps"]=prior.get("steps",[])[-49:]+[entry["command"]]
    if task.endswith("-gesture"):
        entry.update(purpose="Pianist movement, anatomy, score search, open sample licensing and app checks",
                     reproduction="Lessons/手部动力学实测.md")
        flags=[k+"=1" for k in ("IVORY_TIMED","IVORY_BASELINE","IVORY_GESTURE","IVORY_KINEMATICS","IVORY_C5","IVORY_MODEL_B","IVORY_SAME_TOUCH","IVORY_SEARCH_LIVE") if os.getenv(k)=="1"]
        entry["command"]=" ".join(flags+[entry["command"]])
        entry["steps"][-1]=entry["command"]
        entry["disposable"].append("isolated note staging, movement regression metrics, old/new Metal movies and frame probes")
        entry["keep"]+=" Retain sourced banks and metadata while used by Ivory. Keep local practice demonstrations referenced by the report until superseded and reviewed."
        entry["outputs"].extend(str(root/name) for name in ("Resources/POP909.tsv","Resources/POP909-Source.txt",entry["reproduction"]))
        if "steinway" in task:
            entry["purpose"]="Validate and bundle the CC0 VCSL Keys Steinway B recording, verify catalog queries and Mac playback"
            entry["outputs"].append(str(root/"Resources/ModelB"))
            entry["outputs"].extend(str(root/"Lessons"/(song+"-两台Steinway.mp3")) for song in ("花海","晴天","蒲公英的约定"))
        else:
            entry["outputs"].extend(str(root/"Lessons"/file) for file in ("三首-手势上下对照.mp4","三首-手部动力学.mp4"))
    if task.endswith("-c5") or mode in ("--get-c5","--concert"):
        entry.update(purpose="Build attributed C5 bank, measure pianist articulation, compare playback and verify app",
                     reproduction="Lessons/C5音源与演奏实测.md")
        flags=[k+"=1" for k in ("IVORY_BASELINE","IVORY_STUDIO","IVORY_SAME_TOUCH","IVORY_C5") if os.getenv(k)=="1"]
        entry["command"]=" ".join(flags+[entry["command"]])
        entry["steps"][-1]=entry["command"]
        entry["disposable"].append("Salamander source archive and staging, MIDI diagnostics and temporary comparison WAV/MP3")
        entry["outputs"].extend([str(root/"Resources"/f) for f in ("Salamander","Pianist.json")])
        entry["keep"]+=" Keep the attributed bank and performance statistics until replaced or no longer referenced."
    if task.endswith("-keys"):
        entry.update(purpose="Check registered keyboard labels, note trajectories and key edge coverage",
                     reproduction="Lessons/琴键与音名实测.md")
        flags=[name+"=1" for name in ("IVORY_BASELINE","IVORY_STUDIO") if os.getenv(name)=="1"]
        entry["command"]=" ".join(flags+[entry["command"]])
        entry["steps"][-1]=entry["command"]
        entry["disposable"].append("Keyboard reference frames, instrument and pedal test waveforms, temporary score copies and comparison renders")
    if task.endswith(("-palm","-poise","-tendon")):
        flags=[name+"=1" for name in ("IVORY_TIMED","IVORY_SAME_AUDIO","IVORY_POISE","IVORY_BASELINE","IVORY_TENDON","IVORY_DIGITS") if os.getenv(name)=="1"]
        if os.getenv("IVORY_INSPECT"):flags.append("IVORY_INSPECT="+str(float(os.environ["IVORY_INSPECT"])))
        entry["command"]=" ".join(flags+[entry["command"]])
        entry["steps"][-1]=entry["command"]
        entry.update(purpose="Learn multi-finger coordination, check rig geometry and compare Metal playback",
                     reproduction="Lessons/手指联动实测.md")
        if task.endswith("-tendon"):
            entry.update(purpose="Audit score, damper, waveform and muscle-driven finger motion against a paired baseline",
                         reproduction="Lessons/肌腱联动与连奏实测.md")
            entry["disposable"].append("Isolated old and new WAV, temporary score event data and paired hand renders")
        if task.endswith("-poise"):
            entry.update(purpose="Measure unloaded hands and chord releases against 3D motion, validate display and teaching",
                         reproduction="Lessons/松弛手型实测.md")
            entry["disposable"].append("Temporary numeric 3D motion data and diagnostic renders")
            entry["outputs"].extend([str(root/"Resources"/f) for f in ("poise.json","Poise-Source.txt")])
            entry["keep"]+=" Keep the derived low-motion profile and attribution while the rig references them."
if task.startswith(("ivory-legato-","ivory-trajectory-")):
    entry.update(purpose="Ivory phrase continuity, hand preparation and visible frame cadence",
                 command=subprocess.list2cmdline(["./script/build_and_run.sh"]+sys.argv[1:]),
                 reproduction="Lessons/乐句连贯性实测.md")
    if task.startswith(("ivory-legato-studio-","ivory-trajectory-")):
        flags=[key+"=1" for key in ("IVORY_TIMED","IVORY_C5","IVORY_MODEL_B") if os.getenv(key)=="1"]
        guide="换位与踏板实测" if task.startswith("ivory-trajectory-") else "练习与触键验收"
        entry.update(reproduction=f"Lessons/{guide}.md", command=" ".join(flags+[entry["command"]]))
    entry["disposable"].append("Local performance baseline, release measurements and media comparison copies")
    entry["steps"]=prior.get("steps",[])[-39:]+[entry["command"]]
    if task.startswith("ivory-trajectory-") and (root/"Lessons/智能陪练与回弹实测.md").exists():
        entry.update(purpose="Local adaptive piano coaching, score lookup, piano releases and hand motion",
                     reproduction="Lessons/智能陪练与回弹实测.md")
        entry["outputs"].append(str(root/"Lessons/练习与演奏迭代.tsv"))
        entry["disposable"].append("adaptive report render, hand frames, audio wait sample and offline study input fixtures")
if task.startswith("ivory-search-"):
    entry.update(purpose="Ivory in-app score lookup, edition verification and offline playback",
                 reproduction="Resources/Mutopia-Source.md",
                 command=subprocess.list2cmdline(["./script/build_and_run.sh"]+sys.argv[1:]))
    entry["steps"]=prior.get("steps",[])[-24:]+[entry["command"]]
    entry["disposable"].append("isolated score shelves, public edition audits, archive fixtures and search test programs")
    entry["keep"]+=" User-selected downloads in Application Support/Ivory/OnlineScores-v1 persist until removed in Finder."
    if task.startswith("ivory-search-practice-"):
        entry.update(purpose="POP909 personal library lookup, direct phrase practice and Mac playback",
                     reproduction="SheetMusic/README.md")
        entry["disposable"].append("Synthetic single-key catalog and isolated practice checks")
        if mode=="--projection":
            entry.update(purpose="Render and verify both end blocks, end-key shadows and all 88 keys",
                         reproduction="Tests/Projection.swift")
if mode in ("--coach","--pitch") or "--personal-pop" in sys.argv:
    entry["command"]=subprocess.list2cmdline(["./script/build_and_run.sh"]+sys.argv[1:])
    if mode in ("--coach","--pitch") and not (train_ear or train_attacks):
        entry.update(purpose="Offline practice regression with synthetic test material",
                     outputs=[str(work/("CoachTest" if mode=="--coach" else "Pitch"))])
        if mode=="--coach" and len(sys.argv)>3 and sys.argv[2]=="--phrasing":
            entry["purpose"]="Offline phrase comparison and retry with simulated dynamics on supplied scores"
if mode=="--motion" and not entry.get("steps"):
    flags=[k+"=1" for k in ("IVORY_TIMED","IVORY_KINEMATICS","IVORY_DIGITS") if os.getenv(k)=="1"]
    if os.getenv("IVORY_SLOW"):flags.append("IVORY_SLOW="+str(float(os.environ["IVORY_SLOW"])))
    entry.update(command=" ".join(flags+[subprocess.list2cmdline(["./script/build_and_run.sh"]+sys.argv[1:])]),
                 purpose="Measure hand motion, landing accuracy and idle positions at 60 Hz",
                 outputs=[str(work/"Movement")])
if mode=="--scores" and not entry.get("steps"):
    entry.update(purpose="Validate local scores, GarageBand regions, ranking and practice without network",
                 outputs=[str(work/"ScoreTests")])
if mode=="--projection":
    entry.update(purpose="Verify 88 keys and captions. Compare jumps, holds, chords and rests at two tempos",
                 command=subprocess.list2cmdline(["./script/build_and_run.sh"]+sys.argv[1:]),
                 outputs=[str(work/"Projection"),str(work/"*.png")])
if mode=="--core-test":
    entry.update(purpose="Offline release checks for piano sound and hand motion",outputs=[str(work/"ReleaseTest")])
if mode=="--release-test" and not entry.get("steps"):
    flags=[k+"=1" for k in ("IVORY_C5","IVORY_MODEL_B","IVORY_TAILS") if os.getenv(k)=="1"]
    entry.update(command=" ".join(flags+[subprocess.list2cmdline(["./script/build_and_run.sh"]+sys.argv[1:])]),
                 purpose="Offline piano timing, pedal and release energy checks",
                 outputs=[str(work/"ReleaseTest")])
holdout=mode=="--pitch" and not (train_ear or train_attacks) and os.getenv("IVORY_LISTENER_HOLDOUT")=="1"
if holdout:entry["command"]="IVORY_LISTENER_HOLDOUT=1 "+entry["command"]
for flag in ("IVORY_COACH_DEBUG","IVORY_VERIFY_EPHEMERAL","IVORY_TUTOR_ONLY","IVORY_BAND_COMPARE"):
    if os.getenv(flag)=="1":
        entry["command"]=flag+"=1 "+entry["command"]
        if entry.get("steps"):entry["steps"][-1]=entry["command"]
if mode=="--prepare-songs" or prior.get("personalLibrary"):
    entry["personalLibrary"]=str(runtime.parent/"Arrangements-v1")
    entry["keep"]+=" Retain personal, source-bound MIDI for repeat practice. Review when removing the associated recordings or resetting the app."
if phrasing:
    entry.update(purpose="Phrasing model and controlled playback comparison",
                 outputs=[str(work)],command=subprocess.list2cmdline(["./script/build_and_run.sh"]+sys.argv[1:]))
    entry.update(steps=prior.get("steps",[])[-8:]+[entry["command"]],reproduction="Resources/Phrasing-Source.md")
    entry["disposable"].append("beat and loudness annotations, model evaluation, isolated render sources and offline PCM")
    if mode=="--train-pop-touch":
        entry.update(reproduction="Resources/PopTouch-Source.md",purpose="Fit pop touch and phrase dynamics from a private local collection")
def save(): manifest.write_text(json.dumps(entry,ensure_ascii=False,indent=2))
save()
print(cache,flush=True)
def inputs():
    # Never touch linked scores, the user's Downloads, or a signing key when
    # opening an unchanged build. Hash sources as well as optional bank files.
    h=hashlib.sha256()
    files=[Path("script")/s for s in ("build.py","Icon.swift","PersonalScores.py")]
    files.extend(Path("Tests")/s for s in ("Release.swift","OutputCalibrationTests.swift","Movement.swift","PracticeFiles.swift","CoachTests.swift","BeatDynamics.py","BeatDynamics.csv",
                                         "ComparePhrasing.py","TestPhrasingGate.py","Pitch.swift","Polyphony.swift","OnsetExamples.swift","TrainAttacks.py"))
    for folder in ("App","Services","Stage","Stores","Views","Models","Resources"):
        for f in Path(folder).rglob("*"):
            if f.name.startswith(".") or f.name=="Hand.glb":continue
            if folder!="Resources" and f.suffix not in (".swift",".c",".h") and "nmp.mlpackage" not in f.parts:continue
            if f.is_file():files.append(f)
    for f in sorted(files):
        if not f.exists():continue
        h.update(str(f).encode()+b"\0")
        h.update(hashlib.sha256(f.read_bytes()).digest())
    h.update(os.environ.get("IVORY_SIGN_IDENTITY","-").encode())
    return h.hexdigest()

def open_unchanged(digest):
    if app.is_symlink() or not bin.is_file():return False
    try:info=plistlib.loads((app/"Contents/Info.plist").read_bytes())
    except (OSError,plistlib.InvalidFileException):return False
    if info.get("CFBundleIdentifier")!="studio.dailybits.Ivory" or info.get("IvoryInputs")!=digest:return False
    run("codesign","--verify","--strict",app)
    entry["reuse"]=True
    print("Opening verified Ivory without rebuilding or signing",flush=True)
    run("open",app)
    return True

def check_listener(folder):
    import math
    digests={}
    for name,width,hidden in (("ear.json",49,48),("attacks.json",115,64)):
        data=(folder/name).read_bytes()
        weights=json.loads(data)
        if ([len(row) for row in weights]!=[width*hidden,hidden,hidden*24,24,24,1] or
            not all(type(w) in (int,float) and math.isfinite(w) and abs(w)<3.4e38 for row in weights for w in row)):
            sys.exit("Invalid listening model: "+name)
        digests[name]=hashlib.sha256(data).hexdigest()
    return digests

def stop():
    # Match only an instance launched from this checkout.
    for row in subprocess.check_output(["ps","-axo","pid=,comm="],text=True).splitlines():
        pair=row.strip().split(None,1)
        if len(pair)==2 and pair[1]==str(bin):
            import time
            pid=int(pair[0])
            try:
                os.kill(pid,15)
                deadline=time.monotonic()+4
                while time.monotonic()<deadline:
                    os.kill(pid,0)
                    time.sleep(0.08)
                sys.exit("Previous Ivory instance is still releasing resources")
            except ProcessLookupError:
                pass
def verified_launch():
    # A live pid can still be waiting for the default audio device.
    import ctypes, uuid, time
    changed=ctypes.c_int()
    lib=ctypes.CDLL("/usr/lib/libSystem.B.dylib")
    nonce=str(uuid.uuid4()).upper()
    tokens={}
    phases={}
    try:
        for phase in ("window","midi","device","bank","ready"):
            channel=("studio.dailybits.Ivory."+phase+"."+nonce).encode()
            token=ctypes.c_int()
            if lib.notify_register_check(channel,ctypes.byref(token)):sys.exit("Cannot register startup check")
            tokens[phase]=token
            lib.notify_check(token,ctypes.byref(changed))
        started=time.monotonic()
        display=os.getenv("IVORY_VERIFY_DISPLAY") if mode=="--reopen" else None
        run("open","-n",app,"--args","--verify-window="+nonce,
            *(["--verify-display="+display] if display else []),
            *(["--no-save"] if os.getenv("IVORY_VERIFY_EPHEMERAL")=="1" else []))
        # HAL can take a minute to hand an output device to a new process.
        # Keep verification attached to the same launch during that wait.
        deadline=started+90
        waiting=False
        while time.monotonic()<deadline:
            for phase,token in tokens.items():
                if phase in phases:continue
                if lib.notify_check(token,ctypes.byref(changed)):sys.exit("Startup notification error")
                if changed.value:
                    phases[phase]=round(time.monotonic()-started,3)
                    print(phase,phases[phase],"s",flush=True)
            if "ready" in phases:break
            if not waiting and time.monotonic()-started>=18:
                waiting=True
                print("Still waiting for Ivory's window and audio output",flush=True)
            time.sleep(0.025)
        else:sys.exit("Timed out waiting for a visible window and running AVAudioEngine")
        print("Ivory visible window and audio engine ready",round(time.monotonic()-started,2),"s")
        run("/usr/bin/python3","-IB","Tests/ActiveAudio.py",bin,"--startup")
    finally:
        entry["launchSeconds"]=phases
        for token in tokens.values():lib.notify_cancel(token)
def cleanup():
    if not work.exists():return
    if work.resolve()!=work or prior.get("status")=="running":sys.exit("Check ownership first")
    if subprocess.run(["git","-C",work,"rev-parse","--is-inside-work-tree"],capture_output=True).returncode==0:sys.exit("Unexpected repository")
    if subprocess.run(["lsof","+D",work],capture_output=True).stdout:sys.exit("Build still in use")
    if any(p.is_symlink() and not str(p.resolve()).startswith(str(work)+"/") for p in work.rglob("*")):sys.exit("Unexpected reference")
    # Reopening a signed app or reusing a build produces no compiler files.
    last=max((p.stat().st_mtime for p in work.rglob("*") if p.exists()),default=work.stat().st_mtime)
    entry.update(lastRun=prior.get("command"),lastStatus=prior.get("status"),lastWrite=last)
    for name in ("launchSeconds","reuse","privateScores","coreChecks","spectralChecks","coachingChecks","listeningChecks","displayChecks"):
        if name in prior:entry[name]=prior[name]
    shutil.rmtree(work)
    assert not work.exists()
def render(compiler):
    # Use the same probe against the historical engines without
    # checking out another app, its resources, or any personal files.
    if len(sys.argv)<5 or (len(sys.argv)==5 and sys.argv[4] in ("--unshaped","--right-hand","--paired","--piano-track")):
        sys.exit("Usage: --piano-render REVISION BANK ([--unshaped | --right-hand | --paired] MIDI... | --piano-track LOCAL_ID... | --decay)")
    tag=sys.argv[2]
    revisions={"921f1de":"921f1de9d7bf273fcda6862e2503c34624617a51",
               "4545bd8":"4545bd849ca4bb8463564423d67184d60f8e7bb6",
               "e057893":"e057893cf4a8893c9d651f735932e877427feff4",
               "3fd5f53":"3fd5f538ba1301d4240a118e91302344f0175abd",
               "c66d9eb":"c66d9eb21e1a8d6e41a4b85fc606468df8c43ba1",
               "ed3088a":"ed3088af811fc845fb5d72be15c0b98fa78c8faf",
               "8cd9d51":"8cd9d51929bb5c59dae5fa0bb65a28f6a0a1bdec",
               "efb5284":"efb5284ef3101c278d8c6cc6fdbe718a155b30e0",
               "77fa9b6":"77fa9b626df34611e84d7bc41b322f694c5c72c5",
               "973c229":"973c2293ee05dacd07040aef80b45b3ca84b032f"}
    if tag!="live" and tag not in revisions:sys.exit("Expected live or one of "+", ".join(revisions))
    def source(name):
        if tag=="live":return root/name
        target=work/tag/name
        target.parent.mkdir(exist_ok=True,parents=True)
        target.write_bytes(subprocess.check_output(["git","show",revisions[tag]+":"+name]))
        return target
    names=["Services/Sequence.swift","Services/MIDIReader.swift","Services/Grand.swift","Services/Instrument.swift",
           "Models/Score.swift","Models/Studies.swift","Models/Fingering.swift","Models/Technique.swift",
           "Models/Pedal.swift","Stage/Performance.swift","Stage/HandRig.swift","Stage/Motion.swift","Stage/Tendon.swift"]
    if tag!="77fa9b6":names.append("Services/GarageProject.swift")
    contextual=("921f1de","4545bd8","e057893","3fd5f53","c66d9eb","ed3088a","8cd9d51")
    if tag=="live" or tag in contextual:names.append("Models/PopTouch.swift")
    obj=work/"Grand.o"
    flags=["-DLEGACY"] if tag=="77fa9b6" else []
    probe=work/"PianoRender"
    if tag in contextual:
        # Resolve the matching checkpoint next to this CLI, without changing
        # the app's resources or leaving a v1 model next to the live probe.
        probe=work/tag/"PianoRender"
        probe.parent.mkdir(exist_ok=True)
        (probe.parent/"PopTouch.json").write_bytes(subprocess.check_output(
            ["git","show",revisions[tag]+":Resources/PopTouch.json"]))
        if tag in ("921f1de","4545bd8","e057893","3fd5f53","c66d9eb"):
            (probe.parent/"BeatDynamics.json").write_bytes(subprocess.check_output(
                ["git","show",revisions[tag]+":Resources/BeatDynamics.json"]))
        flags=["-DPOP_V1" if tag=="8cd9d51" else "-DPOP_CURRENT"]
    if tag=="live":flags=["-DPOP_CURRENT"]
    header=source("Services/Grand.h")
    run("xcrun","clang","-arch","arm64","-mmacosx-version-min=14.0","-std=c11","-O3","-c",source("Services/Grand.c"),"-o",obj)
    run(*compiler,"-O","-whole-module-optimization",*flags,"-import-objc-header",header,obj,
        *[source(n) for n in names],"Tests/PianoRender.swift","-o",probe)
    if sys.argv[4]=="--decay":
        if len(sys.argv)!=5:sys.exit("Use --piano-render live BANK --decay without MIDI files")
        py=os.environ.get("IVORY_NUMPY",str(pop/"python/bin/python"))
        if not Path(py).is_file():sys.exit("Set IVORY_NUMPY to a Python interpreter with NumPy and SciPy")
        run(py,"-IB","Tests/DecayAtlas.py",work,sys.argv[3],probe)
    elif sys.argv[4]=="--paired":
        # Both renders must use the same executable and independent sampler
        # instances. Do not let the left hand mask a disappearing melody.
        solo=work/"right"
        solo.mkdir(exist_ok=True)
        run(probe,work,sys.argv[3],*sys.argv[5:])
        run(probe,solo,sys.argv[3],"--right-hand",*sys.argv[5:])
    elif sys.argv[4]=="--piano-track":
        from PersonalScores import NAME, MARKER, LIMIT
        from zipfile import ZipFile
        ids=sys.argv[5:]
        if len(ids)>12 or any(len(i)!=3 or not i.isascii() or not i.isdigit() for i in ids):
            sys.exit("Expect individual local practice IDs")
        with ZipFile(app/"Contents/Resources"/NAME) as library:
            if library.comment!=MARKER:sys.exit("Missing personal library")
            batch=bytearray()
            for key in ids:
                member=library.getinfo(key+".mid")
                if not 14<member.file_size<=LIMIT:sys.exit("Invalid local score")
                batch+=member.file_size.to_bytes(4,"big")+library.read(member)
        run(probe,work,*sys.argv[3:],input=batch)
    else:
        run(probe,work,*sys.argv[3:])

def main():
    if mode=="--clean":
        cleanup()
        return
    work.mkdir(exist_ok=True)
    os.environ.update(TMPDIR=str(work)+"/",CLANG_MODULE_CACHE_PATH=str(work/"modules"))
    if mode in ("--beat-data","--train-phrasing"):
        executable=os.environ.get("IVORY_NUMPY",str(pop/"python/bin/python"))
        if mode=="--beat-data":executable="/usr/bin/python3"
        elif not Path(executable).is_file():sys.exit("Set IVORY_NUMPY to an absolute Python path with NumPy installed")
        run(executable,"-IB","Tests/BeatLearning.py",mode,work)
        return
    build_inputs=inputs() if mode in ("run","--build","--verify","--debug","--telemetry","--logs","--rehearse") else None
    if build_inputs or mode in ("--coach","--pitch") and not (train_ear or train_attacks):
        entry["listenerModels"]=check_listener(root/"Resources")
    if mode=="run" and len(sys.argv)<=2 and open_unchanged(build_inputs):return
    if mode=="--active-audio":
        run("codesign","--verify","--strict",app)
        run("/usr/bin/python3","-IB","Tests/ActiveAudio.py",bin)
        return
    if mode=="--pop-index":
        run("/usr/bin/python3","-IB","script/pop_index.py")
        return
    if mode in ("--model-b","--gesture-review"):
        file="script/setup_model_b.py" if mode=="--model-b" else "Tests/GestureReview.py"
        run(pop/"python/bin/python","-IB",file,work,*sys.argv[2:])
        return
    if mode in ("--get-c5","--concert"):
        run(pop/"python/bin/python","-IB","script/setup_c5.py" if mode=="--get-c5" else "Tests/Concert.py",work,*sys.argv[2:])
        return
    if mode=="--legato-audit":
        run(pop/"python/bin/python","-IB","Tests/Legato.py",work,*sys.argv[2:])
        return
    if mode=="--prepare-singing":
        run("/usr/bin/python3","-B","script/setup_singing.py",work)
        return
    if mode=="--melody-test":
        run(runtime/"python/bin/python","-IB","Tests/SingingTest.py",work,*sys.argv[2:])
        return
    if mode=="--melody-audit":
        run(pop/"python/bin/python","-IB","Tests/MelodyAudit.py",work,*sys.argv[2:])
        return
    if mode=="--reference-audit":
        run(pop/"python/bin/python","-IB","Tests/ReferenceAudit.py",work,*sys.argv[2:])
        return
    if mode in ("--harmony-audit","--expression-audit"):
        run(pop/"python/bin/python","-IB","Tests/HarmonyAudit.py",work,mode)
        return
    if mode in ("--compare-covers","--compare-reference"):
        run(pop/"python/bin/python","-IB","Tests/CompareCovers.py",work,*sys.argv[2:],env=dict(os.environ,IVORY_COMPARE_REF="1" if mode=="--compare-reference" else "0"))
        return
    if mode=="--prepare-pop":
        run("/usr/bin/python3","-B","script/setup_pop.py",work)
        return
    if mode=="--cover-test":
        run(pop/"python/bin/python","-IB","Tests/PopTest.py",work,*sys.argv[2:])
        return
    if mode=="--agreement":
        run(runtime/"python/bin/python","-I","-B","Tests/Agreement.py",work)
        return
    if mode=="--reopen":
        run("codesign","--verify","--strict",app)
        stop()
        verified_launch()
        return
    if mode=="--profile":
        run(runtime/"python/bin/python","-I","-B","Tests/HandProfile.py",work)
        return
    if mode=="--pianists":
        run("/usr/bin/python3","-B","Tests/PerformanceData.py",work)
        return
    if mode=="--landmarks":
        run("/usr/bin/python3","-B","Tests/PerformanceData.py",work,"--landmarks")
        return
    if mode=="--trajectory":
        run(runtime/"python/bin/python","-IB","Tests/Trajectory.py",work)
        return
    if mode=="--synergy":
        run(runtime/"python/bin/python","-IB","Tests/Synergy.py",work)
        return
    if mode=="--poise":
        run(runtime/"python/bin/python","-IB","Tests/Poise.py",work,*sys.argv[2:])
        return
    if mode=="--prepare":
        run("/usr/bin/python3","-B","script/setup_audio.py",work)
    if mode in ["--prepare","--prepare-keys"]:
        run("/usr/bin/python3","-B","script/setup_keys.py",work)
    if mode in ["--prepare","--prepare-separator"]:
        run("/usr/bin/python3","-B","script/setup_separator.py",work)
    if mode in ("--prepare","--prepare-keys","--prepare-separator"):return
    sources=sorted(str(f) for folder in ("Models","Services","Stage","Stores","Views") for f in Path(folder).glob("*.swift"))
    compiler=["xcrun","swiftc","-swift-version","5","-module-cache-path",work/"modules","-target","arm64-apple-macos14.0","-parse-as-library"]
    if mode in ("--scores","--hosted","--editions","--stage","--test","--motion",
                "--isolate","--second","--check-song","--benchmark","--song"):
        compiler.append("Tests/PracticeFiles.swift")
    plugins=Path(subprocess.check_output(["xcode-select","-p"],text=True).strip())/"Platforms/MacOSX.platform/Developer/usr/lib/swift/host/plugins"
    if plugins.is_dir():compiler.extend(["-plugin-path",plugins])
    if mode=="--prepare-songs":
        run(*compiler,"-Onone","-whole-module-optimization","Services/Instrument.swift","Models/Score.swift","Models/Studies.swift","Models/Fingering.swift","Models/Technique.swift","Models/Phrases.swift","Services/MIDIReader.swift","Services/GarageProject.swift","Services/CoverReader.swift","Services/SongRecording.swift","script/PrepareSongs.swift","-o",work/"PrepareSongs")
        run(work/"PrepareSongs",*sys.argv[2:])
        return
    def piano_bridge():
        obj=work/"Grand.o"
        run("xcrun","clang","-arch","arm64","-mmacosx-version-min=14.0","-std=c11","-O3","-c","Services/Grand.c","-o",obj)
        return ["-import-objc-header","Services/Grand.h",obj]
    if mode=="--piano-render":
        render(compiler)
        return
    if mode=="--train-pop-touch":
        from PersonalScores import NAME
        library=Path(sys.argv[2]) if len(sys.argv)>2 else app/"Contents/Resources"/NAME
        if not library.is_file():sys.exit("Pass an existing local POP909 ZIP")
        py=os.environ.get("IVORY_NUMPY",str(pop/"python/bin/python"))
        if not Path(py).is_file():sys.exit("Set IVORY_NUMPY to a Python interpreter with NumPy and PyTorch")
        run(*compiler,"-O","-whole-module-optimization","Services/Instrument.swift","Models/Score.swift",
            "Models/Studies.swift","Models/Fingering.swift","Models/Technique.swift","Models/PopTouch.swift",
            "Services/MIDIReader.swift","Services/GarageProject.swift","Tests/PopExamples.swift","-o",work/"PopExamples")
        run(py,"-IB","Tests/PopLearning.py",work,library)
        return
    if mode in ["--scores","--hosted","--editions"]:
        run("/usr/bin/python3","-B","Tests/ScoreFixture.py",work)
        if mode=="--scores":
            from PersonalScores import pack, NAME
            assert pack(work/"catalog-test.zip",work/NAME)==909
            assert pack(work/"POP909-fixture.zip",work/"filtered.zip")==2
            assert pack(work/"quality",work/"numbered.zip")==1
            assert pack(work/"exported.zip",work/"merged.zip",work/"POP909_001_001.mid",work/"POP909-fixture.zip")==3
        run(*compiler,"-Onone","-whole-module-optimization",*piano_bridge(),
            "Services/Instrument.swift","Services/Grand.swift","Services/Sequence.swift",
            "Models/Score.swift","Models/Studies.swift","Models/Fingering.swift","Models/Technique.swift","Models/Phrases.swift","Models/Pedal.swift","Models/PopTouch.swift",
            "Services/MIDIReader.swift","Services/GarageProject.swift","Services/MusicXML.swift","Services/ScoreContainer.swift","Services/ScoreLibrary.swift",
            "Services/Mutopia.swift","Services/ScoreSearch.swift","Services/CoverReader.swift","Services/SongRecording.swift",
            "Services/EditionQuality.swift","Services/PerformanceLibrary.swift","Tests/ScoreTests.swift","-o",work/"ScoreTests")
        run(work/"ScoreTests",work,mode)
        return
    if mode in ("--cadence","--projection"):
        audit=mode=="--projection"
        tool="Projection" if audit else "Cadence"
        run(*compiler,"-O","-whole-module-optimization","Services/Instrument.swift","Models/Score.swift","Models/Studies.swift","Models/Fingering.swift","Models/Technique.swift","Models/Pedal.swift","Models/PopTouch.swift","Stage/Performance.swift","Stage/HandRig.swift","Stage/Motion.swift","Stage/Tendon.swift","Stage/PianoView.swift","Stage/Renderer.swift","Services/MIDIReader.swift","Services/GarageProject.swift","Tests/"+tool+".swift","-o",work/tool)
        run(work/tool,*([work] if audit else []),*sys.argv[2:])
        return
    if mode=="--motion":
        run(*compiler,"-O","-whole-module-optimization","Services/Instrument.swift","Models/Score.swift","Models/Studies.swift","Models/Fingering.swift","Models/Technique.swift","Models/Pedal.swift","Models/PopTouch.swift","Services/MIDIReader.swift","Services/GarageProject.swift","Stage/Performance.swift","Stage/HandRig.swift","Stage/Motion.swift","Stage/Tendon.swift","-DMOVEMENT","Tests/Movement.swift","-o",work/"Movement")
        run(work/"Movement",work,*sys.argv[2:])
        return
    if mode=="--hands":
        run(*compiler,"-Onone","-whole-module-optimization","Services/Instrument.swift","Models/Score.swift","Models/Studies.swift","Models/Fingering.swift","Models/Technique.swift","Tests/Ergonomics.swift","-o",work/"Ergonomics")
        run(work/"Ergonomics",work)
        return
    if mode in ["--isolate","--second"]:
        run(*compiler,"-O","-whole-module-optimization","Services/Instrument.swift","Models/Score.swift","Models/Studies.swift","Models/Fingering.swift","Models/Technique.swift","Services/Isolation.swift","Tests/Isolate.swift","-o",work/"Isolate")
        run(work/"Isolate",work,mode)
        return
    if mode=="--audio":
        run(*compiler,"Services/Instrument.swift","Tests/Audio.swift","-o",work/"AudioTest")
        run(work/"AudioTest")
        return
    model=work/"nmp.mlmodelc"
    package=root/"Models/nmp.mlpackage"
    if package.is_dir():
        if not model.exists() or any(f.stat().st_mtime>model.stat().st_mtime for f in package.rglob("*") if f.is_file()):
            run("xcrun","coremlcompiler","compile",package,work)
    elif mode in ("--songs","--check-song","--benchmark","--song"):
        sys.exit("Audio analysis requires the optional Basic Pitch model. See Resources/BasicPitch-Source.txt.")
    if mode=="--songs":
        if len(sys.argv)<3:sys.exit("Pass local audio file paths after --songs")
        run(*compiler,"-O","-whole-module-optimization","Services/Instrument.swift","Models/Score.swift","Models/Studies.swift","Models/Fingering.swift","Models/Technique.swift","Models/Phrases.swift","Services/SongReader.swift","Services/Isolation.swift","Services/PianoLine.swift","Services/PianoEvidence.swift","Services/PianoConsensus.swift","Tests/SongAudit.swift","-o",work/"SongAudit")
        run(work/"SongAudit",work,*sys.argv[2:])
        return
    if mode in ("--check-song","--benchmark"):
        if baseline and (work/"original.json").exists():sys.exit("Baseline already captured")
        run(*compiler,"-O","-whole-module-optimization","Services/Instrument.swift","Models/Score.swift","Models/Studies.swift","Models/Fingering.swift","Models/Technique.swift","Services/SongReader.swift","Services/Isolation.swift","Services/PianoLine.swift","Services/PianoEvidence.swift","Services/PianoConsensus.swift","Services/MIDIReader.swift","Services/GarageProject.swift","Tests/Extract.swift","-o",work/"Extract")
        run(work/"Extract",work,"--baseline" if baseline else mode)
        if baseline:
            shutil.copyfile(work/"line.json",work/"original.json")
            print("Frozen MIDI SHA256",hashlib.sha256((work/"comparison.mid").read_bytes()).hexdigest())
        return
    if mode=="--song":
        run(*compiler,"-O","-whole-module-optimization","Services/Instrument.swift","Models/Score.swift","Models/Studies.swift","Models/Fingering.swift","Models/Technique.swift","Services/SongReader.swift","Tests/Song.swift","-o",work/"Song")
        run(work/"Song",work)
        return
    bridge=piano_bridge()
    if mode=="--tone":
        run(*compiler,"-O","-whole-module-optimization",*bridge,"Services/Instrument.swift","Services/Grand.swift","Tests/ToneAudit.swift","-o",work/"ToneAudit")
        run(work/"ToneAudit",work,*sys.argv[2:])
        run(pop/"python/bin/python","-IB","Tests/ToneAudit.py",work)
        return
    if mode in ("--cover-preview","--expression-preview","--flow-preview"):
        run(*compiler,"-O","-whole-module-optimization","Services/Instrument.swift","Models/Score.swift","Models/Studies.swift","Models/Fingering.swift","Models/Technique.swift","Models/Pedal.swift","Models/PopTouch.swift","Stage/Performance.swift","Stage/HandRig.swift","Stage/Motion.swift","Stage/Tendon.swift","Stage/Renderer.swift","Stage/PedalCue.swift","Services/MIDIReader.swift","Services/GarageProject.swift","Tests/CoverPreview.swift","-o",work/"Preview")
        if len(sys.argv)<5 or (len(sys.argv)-2)%3:sys.exit("Expected one or more MIDI start seconds triples")
        for i in range(2,len(sys.argv),3):
            run(work/"Preview",work,*sys.argv[i:i+3],env=dict(os.environ,IVORY_EXPRESSION=str(int(mode!="--cover-preview")),IVORY_FLOW=str(int(mode=="--flow-preview"))))
        return
    if mode in ("--cover","--melody-render","--reference","--expression","--flow-audio"):
        compiler.append("Services/Sequence.swift")
        if len(sys.argv)<3:sys.exit("Pass local song paths after --cover")
        run(*compiler,"-O","-whole-module-optimization",*bridge,"Services/Grand.swift","Services/Instrument.swift","Models/Score.swift","Models/Studies.swift","Models/Fingering.swift","Models/Technique.swift","Models/Phrases.swift","Models/Pedal.swift","Models/PopTouch.swift","Stage/Performance.swift","Stage/HandRig.swift","Stage/Motion.swift","Stage/Tendon.swift","Services/CoverReader.swift","Services/MIDIReader.swift","Services/GarageProject.swift","Tests/CoverTest.swift","-o",work/"CoverTest")
        run(work/"CoverTest",work,*sys.argv[2:],env=dict(os.environ,IVORY_EXPRESSION=str(int(mode in ("--expression","--flow-audio"))),IVORY_CHECK_ONLY="1" if mode=="--flow-audio" else os.environ.get("IVORY_CHECK_ONLY","0"),IVORY_RENDER_AUDIT="1" if mode=="--melody-render" else "0",IVORY_REQUIRE_REFERENCE="1" if mode=="--reference" else "0"))
        return
    if mode=="--mixtures":
        run(*compiler,"-O","-whole-module-optimization",*bridge,"Services/Grand.swift","Services/Instrument.swift","Models/Score.swift","Models/Studies.swift","Models/Fingering.swift","Models/Technique.swift","Services/SongReader.swift","Services/Isolation.swift","Services/PianoLine.swift","Services/PianoEvidence.swift","Services/PianoConsensus.swift","Tests/Mixtures.swift","Tests/MixChecks.swift","-o",work/"Mixtures")
        run(work/"Mixtures",work,mode)
        return
    if mode in ("--pitch","--verify"):
        run(*compiler,"-O","-whole-module-optimization",*(["-DTRAIN_ONSETS"] if train_attacks else []),
            *bridge,"Services/Grand.swift","Services/Instrument.swift","Models/Score.swift","Models/Studies.swift","Models/Fingering.swift","Models/Technique.swift","Services/Listening.swift","Services/ChordFollower.swift","Tests/Pitch.swift","Tests/Polyphony.swift","Tests/OnsetExamples.swift","-o",work/"Pitch")
        if train_attacks:
            run(work/"Pitch",work)
            run(runtime/"python/bin/python","-IB","Tests/TrainAttacks.py",work)
        elif train_ear:
            run(work/"Pitch",work,"--export-notes")
            run(runtime/"python/bin/python","-IB","Tests/TrainListener.py",work)
        else:
            bundled=mode=="--verify"
            run(work/"Pitch",work,*(["--bundled"] if bundled else []))
            entry["listeningChecks"]="bundled" if bundled else "holdout" if holdout else "available"
        if mode=="--pitch":return
    if mode in ("--release-test","--core-test") or build_inputs is not None:
        run(*compiler,"-O","Services/OutputCalibration.swift","Tests/OutputCalibrationTests.swift","-o",work/"CheckOutput")
        run(work/"CheckOutput")
        entry["displayChecks"]="passed"
        # Check the public, pitch-free fit before starting the compiler.
        fit=json.loads(subprocess.check_output([sys.executable,"-IB","Tests/BeatDynamics.py"]))
        if fit!=json.loads((root/"Resources/BeatDynamics.json").read_bytes()):
            sys.exit("Beat dynamics do not match the checked recording statistics")
        checks=["Services/Sequence.swift","Services/MIDIReader.swift","Services/GarageProject.swift"]
        if mode!="--release-test":
            checks.extend(["-DMOVEMENT","-DCORE_TEST","Tests/Movement.swift","Tests/PracticeFiles.swift"])
        run(*compiler,"-O","-whole-module-optimization",*bridge,*checks,"Services/Grand.swift","Services/Instrument.swift","Models/Score.swift","Models/Studies.swift","Models/Fingering.swift","Models/Technique.swift","Models/Pedal.swift","Models/PopTouch.swift","Stage/Performance.swift","Stage/HandRig.swift","Stage/Motion.swift","Stage/Tendon.swift","Tests/Release.swift","-o",work/"ReleaseTest")
        if mode=="--release-test":
            run(work/"ReleaseTest",work,*sys.argv[2:])
            return
        # Fail before stopping the installed app. Always exercise the public
        # bank, even on a development machine with optional instruments.
        run(work/"ReleaseTest",work,env=dict(os.environ,IVORY_MODEL_B="1",IVORY_C5="0"))
        entry["coreChecks"]="passed"
        # Exercise the offline comparator when the optional analysis runtime
        # is installed. Core playback and hand checks never depend on it.
        analysis=pop/"python/bin/python"
        probe="import importlib.util as u,sys; sys.exit(int(not all(u.find_spec(m) for m in ('numpy','scipy'))))"
        if os.access(analysis,os.X_OK) and subprocess.run([analysis,"-IB","-c",probe]).returncode==0:
            run(analysis,"-IB","-c","import runpy,sys; sys.path.insert(0,'Tests'); runpy.run_path('Tests/TestPhrasingGate.py',run_name='__main__')")
            entry["spectralChecks"]="passed"
        else:
            entry["spectralChecks"]="skipped: optional analysis runtime unavailable"
        if mode=="--core-test":return
    sources.extend(bridge)
    if mode=="--edition-preview":
        if len(sys.argv)!=3 or not sys.argv[2].isascii() or not sys.argv[2].isdigit():
            sys.exit("Pass the Mutopia number of a downloaded edition")
        run(*compiler,"-Onone","-whole-module-optimization",*sources,"Tests/EditionPreview.swift","-o",work/"EditionPreview")
        run(work/"EditionPreview",work,sys.argv[2])
        return
    if mode in ("--coach","--verify"):
        args=["--phrasing"] if mode=="--verify" else sys.argv[2:]
        if args and args[0]!="--phrasing":sys.exit("Use --coach [--phrasing [scores...]]")
        if not args:run("/usr/bin/python3","-B","Tests/ScoreFixture.py",work)
        level="-Onone" if mode=="--verify" or os.getenv("IVORY_COACH_DEBUG")=="1" else "-O"
        run(*compiler,level,"-whole-module-optimization",*sources,"Tests/PracticeFiles.swift","Tests/CoachTests.swift","-o",work/"CoachTest")
        run(work/"CoachTest",work,*args)
        entry["coachingChecks"]="phrasing" if args else "full"
        if mode=="--coach":return
    if mode=="--stage":
        compiler.append("-DSTAGE_ONLY")
        sources=[s for s in sources if not str(s).startswith("Views/")]
    if mode in ("--test","--stage"):
        run(*compiler,"-O","-whole-module-optimization",*sources,"Tests/Movement.swift","Tests/Verify.swift","-o",work/"Test")
        run(work/"Test",work)
        return
    run(*compiler,"-O","-whole-module-optimization",*sources,"App/IvoryApp.swift","-o",work/"Ivory")
    if (root/"script/Icon.swift").exists() and (not (work/"Ivory.icns").exists() or (root/"script/Icon.swift").stat().st_mtime>(work/"Ivory.icns").stat().st_mtime):
        run(*compiler,"script/Icon.swift","-o",work/"Icon")
        run(work/"Icon",work/"Ivory.iconset")
        run("iconutil","-c","icns",work/"Ivory.iconset","-o",work/"Ivory.icns")
    c5=root/"Resources/Salamander"
    model_b=root/"Resources/ModelB"
    banks={c5:{f"{k}-{v}.flac" for k in range(21,109,3) for v in range(1,17)},
           model_b:{f"{k}-{v}-{p}.flac" for k in range(22,105,2) for v in range(1,4) for p in (0,1)}}
    for bank,expected in banks.items():
        if bank==c5 and not bank.exists():continue
        if bank.is_symlink() or not bank.is_dir() or any(f.is_symlink() or not f.is_file() for f in bank.iterdir()):
            sys.exit("Missing or invalid sample bank: "+bank.name)
        hashes=json.loads((bank/"SHA256.json").read_bytes())
        if set(hashes)!=expected or {f.name for f in bank.iterdir()}!=expected|{"Attribution.txt","SHA256.json"}:
            sys.exit("Incomplete sample bank: "+bank.name)
        for file,sample_digest in hashes.items():
            if hashlib.sha256((bank/file).read_bytes()).hexdigest()!=sample_digest:sys.exit("Invalid sample: "+file)
    if len((root/"Resources/POP909.tsv").read_text().splitlines())!=909:sys.exit("Incomplete POP909 metadata")
    import zipfile
    with zipfile.ZipFile(root/"Resources/Recital.zip") as recital:
        entries=[line.split("\t") for line in (root/"Resources/Mutopia.tsv").read_text().splitlines()]
        if len(entries)!=168 or sorted(recital.namelist())!=sorted(x[0]+".mid" for x in entries):
            sys.exit("Unexpected offline catalog")
        for row in entries:
            if not row[0].isdigit() or int(row[4])>1918 or hashlib.sha256(recital.read(row[0]+".mid")).hexdigest()!=row[6]:
                sys.exit("Historical edition verification failed")
    if hashlib.sha256((root/"Resources/Pianist.ivh").read_bytes()).hexdigest()!="11ffae2a0856b2a5b6d70521a6f3f6f00e8158f924ca8d25e72a4d7839663387":
        sys.exit("Unexpected hand mesh. Check Resources/HandSource.txt")
    from PersonalScores import NAME, MARKER, pack
    private=app/"Contents/Resources"/NAME
    if app.is_symlink() or private.is_symlink():sys.exit("unexpected bundle path")
    if (root/"Resources"/NAME).exists():sys.exit("Personal scores must stay outside shared Resources")
    if private.exists():
        with zipfile.ZipFile(private) as previous:
            if previous.comment!=MARKER:sys.exit("Unexpected private pack. Inspect the installed app first.")
    personal="--personal-pop" in sys.argv
    if personal:
        if mode not in ("--verify","--build") or len(sys.argv)<4 or sys.argv[2]!="--personal-pop":
            sys.exit("Use --build or --verify followed by --personal-pop <local folder, ZIP or numbered MIDI> ...")
        count=pack(sys.argv[3],work/NAME,*sys.argv[4:])
        entry.update(privateScores=count)
        print("Local-only POP909 scores:",count,flush=True)
    if build_inputs!=inputs():sys.exit("Build inputs changed during compilation. Rerun to use the current sources.")
    if app.exists():
        old=plistlib.loads((app/"Contents/Info.plist").read_bytes())
        if old["CFBundleIdentifier"]!="studio.dailybits.Ivory":sys.exit("Unrelated app")
        stop()
    res=app/"Contents/Resources"
    res.mkdir(exist_ok=True,parents=True)
    if personal:
        shutil.copyfile(work/NAME,private)
    elif private.exists() and mode!="run":
        private.unlink()  # Only the marked build product. Never change the original library.
    # Retire only the known, previously packaged local evaluation copy.
    # Leave its source and any other user-owned files alone.
    legacy=res/"Hand.glb"
    original=root/"Resources/Hand.glb"
    if legacy.is_file() and not legacy.is_symlink() and original.is_file() and not original.is_symlink():
        if hashlib.sha256(legacy.read_bytes()).hexdigest()=="c9caa895969c775fe64cfdc512bdc82aa8614ef3b6d3d11a91556ed8347a86ce" and original.read_bytes()==legacy.read_bytes():
            legacy.unlink()
    bin.parent.mkdir(exist_ok=True)
    if package.is_dir():shutil.copytree(model,res/model.name,dirs_exist_ok=True)
    for bank in banks:
        if bank.is_dir():shutil.copytree(bank,res/bank.name,dirs_exist_ok=True)
    os.replace(work/"Ivory",bin)
    if (work/"Ivory.icns").exists():shutil.copyfile(work/"Ivory.icns",res/"Ivory.icns")
    for file in Path("Resources").glob("*"):
        if file.is_file() and file.name!="Hand.glb" and not file.name.startswith("."):shutil.copyfile(file,res/file.name)
    if check_listener(res)!=entry["listenerModels"]:sys.exit("Packaged listening models changed during build")
    (app/"Contents/Info.plist").write_bytes(plistlib.dumps(dict(CFBundleExecutable="Ivory",IvoryInputs=build_inputs,
        CFBundleIdentifier="studio.dailybits.Ivory",CFBundleIconFile="Ivory.icns",CFBundleName="Ivory",
        CFBundlePackageType="APPL",CFBundleShortVersionString="1.0",CFBundleVersion="1",
        NSMicrophoneUsageDescription="在你开启听琴练习时，识别琴音与和弦。仅在本机分析，不保存录音。",
        NSPrincipalClass="NSApplication",NSHighResolutionCapable=True,LSMinimumSystemVersion="14.0",
        CFBundleDevelopmentRegion="zh_CN",CFBundleLocalizations=["zh_CN"],NSHumanReadableCopyright="Ivory · DailyBits",
        CFBundleDocumentTypes=[
            dict(CFBundleTypeName="GarageBand",CFBundleTypeRole="Viewer",LSHandlerRank="Alternate",LSTypeIsPackage=True,CFBundleTypeExtensions=["band"]),
            dict(CFBundleTypeName="MusicXML",CFBundleTypeRole="Viewer",LSHandlerRank="Alternate",CFBundleTypeExtensions=["musicxml","mxl","xml"]),
            dict(CFBundleTypeName="MIDI",CFBundleTypeRole="Viewer",LSHandlerRank="Alternate",CFBundleTypeExtensions=["mid","midi"]),
            dict(CFBundleTypeName="Audio",CFBundleTypeRole="Viewer",LSHandlerRank="Alternate",CFBundleTypeExtensions=["m4a","mp3","wav","flac","aif","aiff","caf","aac"])
        ])))
    identity=os.environ.get("IVORY_SIGN_IDENTITY","-")
    run("codesign","--force","--sign",identity,"--timestamp=none",app)
    run("codesign","--verify","--strict",app)
    if plistlib.loads((app/"Contents/Info.plist").read_bytes()).get("IvoryInputs")!=inputs():
        sys.exit("Signed Ivory does not match the current build inputs")
    if mode=="--build":return
    if mode=="--debug":run("lldb","--",bin);return
    if mode=="--verify":
        verified_launch()
    else:
        run("open","-n",app,*(["--args","--no-save"] if mode=="--rehearse" else []))
    if mode in ("--verify","--rehearse"):
        import time
        time.sleep(2)
        run("pgrep","-f","^"+str(bin))
    if mode in ("--telemetry","--logs"):run("/usr/bin/log","stream","--info","--predicate",'process == "Ivory"')
try:
    main()
    entry.update(status="ok",workExists=work.exists())
except BaseException:
    entry.update(status="failed")
    raise
finally:
    entry.update(finished=stamp())
    save()
    lock.close()
