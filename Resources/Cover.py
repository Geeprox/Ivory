"""Ivory local cover worker. Input: 44.1 kHz stereo float32. Output: progress bytes then NUL and SMF."""
import io, json, os, signal, subprocess, sys
from itertools import groupby
from pathlib import Path
os.environ.update(HF_HUB_OFFLINE="1", HF_HUB_DISABLE_PROGRESS_BARS="1", TOKENIZERS_PARALLELISM="false",
                  OMP_NUM_THREADS="3", OPENBLAS_NUM_THREADS="1", VECLIB_MAXIMUM_THREADS="2")
import numpy as np
import mido

def arrange(pcm, progress, evidence=None, snapshot=None):
    import torch
    from scipy.signal import resample_poly
    from transformers import Pop2PianoFeatureExtractor, Pop2PianoForConditionalGeneration, Pop2PianoTokenizer
    torch.set_num_threads(3)
    folder=Path(sys.prefix).parent/"model"
    extractor=Pop2PianoFeatureExtractor.from_pretrained(str(folder), local_files_only=True)
    tokenizer=Pop2PianoTokenizer(vocab=str(folder/"vocab.json"))
    progress(12)
    if not np.isfinite(pcm).all() or np.max(np.abs(pcm))<0.0001:
        return None
    _,beats,_,_,_=extractor.extract_rhythm(pcm)
    if len(beats)<4 or np.any(np.diff(beats)<=0):
        return None
    duration=len(pcm)/44100
    # Preserve pickups and absolute positions for comparison with the original.
    step=np.median(np.diff(beats[:9]))
    before=np.arange(beats[0]-step,-step,-step)[::-1]
    beats=np.r_[before,beats].astype(float)
    steps=extractor.interpolate_beat_times(beats,2,1)
    start=steps[0]
    y=resample_poly(pcm,1,2)
    offset=round(start*22050)
    y=np.pad(y,(max(0,-offset),0))[max(offset,0):]
    padded,grid=extractor.preprocess_mel(y,steps-start)
    grid+=start
    mel=extractor.mel_spectrogram(padded.astype(np.float32))
    features=torch.from_numpy(np.log(np.maximum(mel,1e-6)).transpose(0,2,1).copy()).float()
    progress(23)
    model=Pop2PianoForConditionalGeneration.from_pretrained(str(folder),local_files_only=True,weights_only=True).eval()
    progress(28)
    parts=[]
    with torch.inference_mode():
        for style in ("composer9","composer6"):
            spans={}
            for first in range(0,len(features),24):
                batch=features[first:first+24]
                ids=model.generate(input_features=batch,composer=style)
                for i,tokens in enumerate(ids.cpu().numpy(),first):
                    if np.max(np.abs(padded[i]))<0.001:continue
                    for a,b,p,_ in tokenizer.relative_tokens_ids_to_notes(tokens,start_idx=i*8,cutoff_time_idx=i*8+12):
                        a,b,p=int(a),int(b),int(p)
                        if 21<=p<=108 and a<(i+1)*8 and b<len(grid) and grid[a]>=-0.09 and grid[a]<duration:
                            chord=spans.setdefault(a,{})
                            chord[p]=max(chord.get(p,0),b)
                progress(28+len(parts)*34+int(33*(first+len(batch))/len(features)))
            parts.append(spans)
    hands=combine(*parts,grid)
    if evidence is not None:
        sys.path.insert(0,str(Path(__file__).resolve().parent))
        import Melody
        grid=Melody.steady_grid(grid)
        if snapshot is not None:snapshot(grid,hands)
        performance=Melody.arrange(evidence,grid,hands)
        if not performance[0]:return None
        return encode(hands,grid,pcm,performance)
    if not any(hands):return None
    return encode(hands,grid,pcm)

def combine(lead,full,grid):
    """Two decodes on the same half-beat grid. Keep an independent singing line."""
    right,left={},{}
    last_bass=-20
    for a in sorted(lead.keys()|full.keys()):
        harmony=full.get(a,{})
        solo=lead.get(a,{})
        near=[max(lead[t]) for t in range(a-5,a+6) if t in lead]
        center=float(np.median(near)) if near else 64
        split=min(62,max(48,center-10))
        top=max(solo,default=0)
        high=max(harmony,default=0)
        # Gloss over bass intrusions in the sparse arrangement, with a
        # fallback to the second pass during an instrumental passage.
        if top>=split and not (top<center-8 and abs(high-center)<4):
            right[a]={top:solo[top]}
        elif high>=split and (not solo or high>top):
            prev=next(reversed(right),None)
            if prev is None or a>=max(right[prev].values()) or not near:
                right[a]={high:harmony[high]}
        ceiling=min(right[a])-5 if a in right else center-6
        bass=sorted(p for p in harmony if p<=min(61,ceiling))
        if not bass:continue
        root=bass[0]
        if last_bass>=0 and grid[a]-grid[last_bass]<0.36:
            # Keep a longer bass foundation underneath repeated melody notes.
            if root in left[last_bass] or a%2:
                for key in left[last_bass]:
                    if key in harmony:left[last_bass][key]=max(left[last_bass][key],harmony[key])
                continue
        left[a]={root:harmony[root]}
        if a%2==0:
            for p in reversed(bass[1:]):
                if 4<=p-root<=9:
                    left[a][p]=harmony[p]
                    break
        last_bass=a
    # A sustained sound sometimes becomes a string of identical sixteenths.
    # Consult the harmony pass for a moving voice and tie the rest.
    for pitch,items in groupby(list(right),key=lambda a:max(right[a])):
        run=list(items)
        if len(run)<4:continue
        previous=run[0]
        for a in run[1:]:
            other=max(full.get(a,{}),default=0)
            if len(run)>=6 and other>=53 and 0<abs(other-pitch)<=9:
                right[a]={other:full[a][other]}
            elif pitch in right[previous] and grid[a]-grid[previous]<(1.22 if len(run)>=6 else 0.4):
                right[previous][pitch]=right.pop(a)[pitch]
                continue
            previous=a
    # Avoid crowding a held note in either hand. Work across chunk boundaries.
    held={}
    for a,keys in right.items():
        pitch=max(keys)
        for t in range(a,min(a+8,keys[pitch])):held[t]=pitch
    cleaned={}
    for a,chord in left.items():
        for pitch,b in chord.items():
            end=next((t for t in range(a,min(b,a+8)) if held.get(t,128)<pitch+5),b)
            if end>a:cleaned.setdefault(a,{})[pitch]=end
    return right,cleaned

def encode(hands,grid,pcm,performance=None):
    # Re-create the detected tempo map with half beats exactly on the MIDI grid.
    output=mido.MidiFile(type=1,ticks_per_beat=960)
    clock=output.add_track("Ivory Pop2Piano")
    shift=round(grid[0]*960/(grid[2]-grid[0]))
    previous=0
    for i in range(0,len(grid)-2,2):
        if grid[i]>len(pcm)/44100:break
        tick=max(0,480*i+shift)
        tempo=round((grid[i+2]-grid[i])*1e6)
        clock.append(mido.MetaMessage("set_tempo",tempo=tempo,time=tick-previous))
        previous=tick
    if performance is None:
        # The decoder outputs a constant velocity. Follow broad dynamics of the
        # source and bring out the upper voice over inner notes and the bass.
        powers=np.sqrt(np.mean(pcm[:len(pcm)//4410*4410].reshape(-1,4410)**2,axis=1))
        soft,loud=np.percentile(powers,[10,90])
        events=[[],[]]
        for voice,chords in enumerate(hands):
            following=10**9
            for a,pitches in reversed(list(chords.items())):
                level=np.mean(powers[max(0,int(grid[a]*10)-2):int(grid[a]*10)+4])
                power=float(np.clip((level-soft)/max(0.01,loud-soft),0,1))
                start=max(0,480*a+shift)
                for p,b in pitches.items():
                    end=min(following-24,480*min(a+8,b)+shift)
                    if end-start<28:continue
                    velocity=(49 if voice else 69)+round(16*power)+(3 if a%2==0 else 0)
                    events[voice].extend([(start,velocity,p),(end,0,p)])
                following=start
    else:
        events=[[],[]]
        ticks=np.arange(len(grid))*480+shift
        def tick(sec):
            # Real timing between beats survives MIDI round trips.
            return max(0,round(float(np.interp(sec,grid,ticks))))
        for hand,line in enumerate(performance):
            for start,end,p,velocity in line:
                a,b=tick(start),tick(end)
                if b-a<28:continue
                events[hand].extend([(a,velocity,int(p)),(b,0,int(p))])
    for hand,part in enumerate(events):
        if not part:continue
        track=output.add_track(("Ivory Melody " if performance is not None else "Ivory Pop2Piano ")+("LH" if hand else "RH"))
        track.append(mido.Message("program_change",program=0,channel=hand))
        previous=0
        for t,v,p in sorted(part):
            track.append(mido.Message("note_on" if v else "note_off",channel=hand,note=p,velocity=v,time=t-previous))
            previous=t
    stream=io.BytesIO()
    output.save(file=stream)
    return stream.getvalue()

def analyze(raw,progress):
    audio=Path(sys.prefix).parent.parent/"Audio-v1"/"python"/"bin"/"python"
    worker=Path(__file__).with_name("Singing.py")
    with subprocess.Popen([str(audio),"-IBu",str(worker)],stdin=subprocess.PIPE,stdout=subprocess.PIPE) as proc:
        def cancel(signum,frame):
            if proc.poll() is None:proc.terminate()
            raise SystemExit(130)
        old=signal.signal(signal.SIGTERM,cancel)
        try:
            proc.stdin.write(raw)
            proc.stdin.close()
            while True:
                value=proc.stdout.read(1)
                if not value or value[0]>80:raise RuntimeError("Voice analysis stopped")
                if value==b"\0":break
                progress(8+round((value[0]-4)*70/74))
            result=json.load(proc.stdout)
            if proc.wait()!=0:raise RuntimeError("Voice analysis failed")
            return result
        finally:
            signal.signal(signal.SIGTERM,old)
            if proc.poll() is None:proc.terminate()

if __name__=="__main__":
    out=sys.stdout.buffer
    sys.stdout=sys.stderr
    def progress(value):
        out.write(bytes([value]))
        out.flush()
    raw=sys.stdin.buffer.read()
    pcm=np.frombuffer(raw,dtype="<f4").reshape(-1,2).mean(axis=1)
    progress(4)
    sys.path.insert(0,str(Path(__file__).resolve().parent))
    import ScoreMatch
    found=ScoreMatch.match(pcm,ScoreMatch.default_paths(os.environ.pop("IVORY_TITLE_HINT","")))
    if found:
        ref,fit=found
        progress(96)
        if ref.session:
            midi=ScoreMatch.encode(ref,fit[0],ScoreMatch.perform(ref,fit[0],pcm))
        else:
            import Harmony
            midi=Harmony.reduce_score(ref,fit[0],pcm)
    else:
        progress(8)
        home=Path(sys.prefix).parent.parent
        models=home/"GAME-1.0.3"
        if not (home/"Audio-v1/python/bin/python").is_file() or not all(
            (models/key).is_file() for key in ["config.json","encoder.onnx","segmenter.onnx",
                                               "estimator.onnx","bd2dur.onnx","nmp.onnx"]):
            sys.exit(3)
        evidence=analyze(raw,progress)
        del raw
        midi=arrange(pcm,lambda p:progress(78+p//5),evidence)
    if not midi:sys.exit(2)
    out.write(b"\x00"+midi)
