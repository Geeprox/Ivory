"""Compare aligned PianoRender directories. --same-take isolates the sampler."""
import json
from pathlib import Path
import sys
import numpy as np
from scipy.fft import rfft, rfftfreq
from scipy.io import wavfile
from scipy.ndimage import maximum_filter1d, minimum_filter1d


def load(root, name):
    report = json.loads((root/name).read_bytes())
    events = np.array(report["events"])
    rate, audio = wavfile.read((root/name).with_suffix(".wav"), mmap=True)
    assert rate == 44100 and audio.ndim == 2 and audio.shape[1] == 2
    return report, events, audio


def leaders(notes, track):
    # Same melody rule as Voicing.leaders, including rolled chords.
    picked = []
    for i, event in enumerate(notes):
        if (event[2] != track if track >= 0 else event[3] != 0):
            continue
        if not picked or event[4]-t >= 0.043:
            picked.append(i)
            t = event[4]
        elif event[1] > notes[picked[-1],1]:
            picked[-1] = i
    return picked


def attacks(melody, pcm):
    def attack(t):
        lo, hi = round(44100*(t+0.010)), round(44100*(t+0.105))
        return 10*np.log10(1e-12+np.mean(np.square(pcm[lo:hi],dtype=np.float64)))
    return np.array([attack(t) for t in melody[:,5]])


def metrics(melody, pcm, selected, levels, sustained):
    movement = np.abs(np.diff(levels)[selected])
    dt = np.diff(melody[:,4])
    written = melody[:-1,6]+melody[:-1,11]-melody[:-1,4]
    joined = selected & (written >= .56*dt) & (dt-written < .125)
    repeat = selected & (np.diff(melody[:,1]) == 0)
    def tail(t):
        start, stop = round(44100*(t-.045)),round(44100*(t-.010))
        return 10*np.log10(1e-12+np.mean(np.square(pcm[start:stop],dtype=np.float64)))
    tails = np.array([tail(t) for t in melody[1:,5][joined]])
    def p90(d):
        return round(float(np.percentile(d,90)),5) if len(d) else None
    velocity = np.abs(np.diff(melody[:,9])[selected])
    phrases = np.array_split(melody[:,9], max(1,len(melody)//12))
    # Use fixed seconds, not a fixed note count. A fast run and a sparse
    # passage should have the same influence on the long-range measurement.
    frames=8*44100
    blocks=len(pcm)//frames
    levels8=[10*np.log10(1e-12+np.mean(np.square(pcm[i*frames:(i+1)*frames],dtype=np.float64)))
             for i in range(blocks)]
    contrast=float(np.ptp(np.percentile(levels8,[10,90]))) if blocks>=5 else None
    return dict(meanAttackChangeDB=round(float(movement.mean()),5),
                overThreeDB=int(np.sum(movement>3)),
                heldPairs=len(sustained), p90HeldDropDB=p90(sustained),
                meanHeldDropDB=round(float(sustained.mean()),5) if len(sustained) else None,
                repeatPairs=int(repeat.sum()), joinedPairs=int(joined.sum()),
                p90RepeatChangeDB=p90(np.abs(np.diff(levels))[repeat]),
                p90DropDB=p90(np.asarray(levels[:-1])[joined]-tails),
                p90ArrivalDB=p90(np.asarray(levels[1:])[joined]-tails),
                p90AttackChangeDB=round(float(np.percentile(movement,90)),5),
                p98AttackChangeDB=round(float(np.percentile(movement,98)),5),
                eightSecondContrastDB=round(contrast,5) if contrast is not None else None,
                meanVelocityChange=round(float(velocity.mean()),5),
                blockMeanVelocitySD=round(float(np.std([block.mean() for block in phrases])),5),
                peak=round(float(np.max(np.abs(pcm))),5))


def held_drop(pcm, start, end):
    def power(lo, hi):
        data=pcm[round(44100*lo):round(44100*hi)]
        return 1e-12+np.mean(np.square(data,dtype=np.float64))
    return 10*np.log10(power(start+.045,start+.135)/power(end-.035,end))


def compare_backing(raw, test, track, reference):
    """Match retained accompaniment, allowing a pickup shift and octave folding."""
    from scipy.signal import correlate
    def grid(notes):
        return np.bincount(np.rint(notes[:,4]*100).astype(int)).astype(float)
    chosen=np.flatnonzero(raw[:,2]!=track)
    if track<0 or not chosen.size:
        raise ValueError("Expected a separate accompaniment")
    x,y=grid(raw[chosen]),grid(reference)
    coarse=(int(np.argmax(correlate(x,y)))-len(y)+1)/100
    times=reference[:,4]+coarse
    used=set()
    pairs=[]
    for i in chosen:
        t=raw[i,4]
        lo,hi=np.searchsorted(times,[t-0.028,t+0.028])
        options=[j for j in range(lo,hi) if j not in used and (reference[j,1]-raw[i,1])%12==0]
        if not options:
            continue
        j=min(options,key=lambda k:(abs(times[k]-t),abs(reference[k,1]-raw[i,1])))
        used.add(j)
        pairs.append((i,j))
    if len(pairs)<max(24,len(chosen)*0.8):
        raise ValueError("Insufficient common accompaniment")
    i,j=np.array(pairs).T
    def corr(scores):
        r=np.corrcoef(reference[j,9],scores[i,9])[0,1]
        return round(float(r),5) if np.isfinite(r) else None
    return dict(matched=len(pairs),total=len(chosen),referenceNotes=len(reference),
                shiftSeconds=round(float(np.median(raw[i,4]-reference[j,4])),7),
                velocityCorrelationBefore=corr(raw),velocityCorrelationAfter=corr(test))


def check_brushes(before,after,notes,solo=False):
    """Every original CC64 point is mandatory, in place, at its original depth."""
    old=j=0
    spans=[]
    if any(a[0]>=b[0] for a,b in zip(after,after[1:])):
        raise ValueError("Out-of-order pedal")
    while j<len(after):
        if old<len(before) and after[j]==before[old]:
            old+=1
            j+=1
            continue
        first=j
        while j<len(after) and 0<after[j][1]<64:
            j+=1
        levels=[p[1] for p in after[first:j]]
        if (not 0<old<len(before) or before[old-1][1]!=127 or before[old][1]!=0
                or len(levels)!=3 or not (levels[0]==levels[2]>levels[1]>=48)
                or (spans and after[first][0]<spans[-1][1])
                or j==len(after) or after[j][1]!=127 or after[j][0]>=before[old][0]):
            raise ValueError("Expected an extra partial return inside an existing full pedal")
        lift,catch=after[first][0]/44100,after[j][0]/44100
        starts,ends=notes[:,5],notes[:,7]
        held=notes[(starts<lift)&(starts>=lift-.12)&(ends>catch)]
        if not (.04<=catch-lift<=.16 and len(held)>0 and lift-held[:,5].max()<=.08 and
                (solo or (len(held)>=3 and set(held[:,3])=={0,1})) and
                not np.any(((starts>=lift)&(starts<=catch))|((ends>=lift)&(ends<=catch)))):
            raise ValueError("Pedal brush crosses an attack or a key release")
        spans.append((after[first][0],before[old][0]))
        j+=1
    if old!=len(before):
        raise ValueError("Missing original pedal events")
    return spans


def brush_growth(spans,before,after):
    from ComparePedal import RATE, power
    worst=np.zeros(2)
    for lift,stop in spans:
        for start in range(lift,min(stop,len(before)-RATE+1),RATE//4):
            section=slice(start,start+RATE)
            was,now=power(before[section]),power(after[section])
            worst=np.maximum(worst,np.where(now>-45,now-was,0))
    return worst.tolist()


def compare(a,b,name,reference=None,pedal_trial=False):
    ref, raw, left = load(a,name)
    new, test, right = load(b,name)
    assert left.shape == right.shape and ref["melody"] == new["melody"]
    # No change in identity, hand, written onset, key release or source velocity.
    fixed = [0,1,2,3,4,6,8,11]
    assert np.array_equal(raw[:,fixed],test[:,fixed])
    if pedal_trial:
        if not np.array_equal(raw,test):
            raise ValueError("Pedal experiment changed a note, clock or touch")
        brushes=check_brushes(ref["pedal"],new["pedal"],test,name.startswith("right/"))
    # A dry broken chord before the accompaniment can add one pedal cycle.
    extra = len(new["pedal"]) - len(ref["pedal"])
    if not pedal_trial:
        assert extra in (0, 2)
        assert [e[1] for e in ref["pedal"]] == [e[1] for e in new["pedal"][extra:]]
    if extra and not pedal_trial:
        bass = test[test[:,3]==1,5].min()
        first, lift, retake = np.array(new["pedal"][:3])[:,0]/44100
        assert [e[1] for e in new["pedal"][:3]]==[127,0,127]
        assert test[0,5] < first < test[0,7] and bass < lift < retake < bass+0.13
        assert retake-lift > 0.08
    chosen = leaders(raw,ref["melody"])
    ioi = np.diff(raw[chosen,4])
    pairs = (ioi >= 0.120) & (ioi < 0.650)
    if not pairs.any():
        raise ValueError("No close melody attacks in "+name)
    timing = np.abs(raw[:,[5,7]]-test[:,[5,7]])
    deviation = np.abs(test[:,[4,6]]-test[:,[5,7]])
    old = attacks(raw[chosen],left)
    new_levels = attacks(test[chosen],right)
    # A held destination can lose its tail even when every short pair
    # improved. Compare the same event IDs in each take's playback clock.
    gap = raw[chosen[1:],4]-raw[chosen[:-1],6]-raw[chosen[:-1],11]
    held = np.flatnonzero((ioi >= .650) & (ioi < 1.8) & (gap < .125))
    def drops(events, audio):
        times = events[chosen,5]
        return np.array([held_drop(audio,times[j],times[j+1]) for j in held])
    drop_a, drop_b = drops(raw,left), drops(test,right)
    held_increases = np.flatnonzero(drop_b-drop_a > .1)
    held_review = [dict(start=round(float(raw[chosen[held[j]],4]),3),
                        end=round(float(raw[chosen[held[j]+1],4]),3),
                        beforeDB=round(float(drop_a[j]),4),afterDB=round(float(drop_b[j]),4))
                   for j in sorted(held_increases,key=lambda j:drop_a[j]-drop_b[j])[:5]]
    # A falling percentile can hide local regressions. Return seekable
    # timestamps for the worst remaining increases without copying the score.
    jumps = np.abs(np.diff(old)), np.abs(np.diff(new_levels))
    delta = jumps[1] - jumps[0]
    worse = np.flatnonzero(pairs & (delta > .1))
    review = [dict(start=round(float(raw[chosen[j],4]),3),
                   end=round(float(raw[chosen[j+1],4]),3),
                   beforeDB=round(float(jumps[0][j]),4),afterDB=round(float(jumps[1][j]),4))
              for j in sorted(worse,key=lambda j: -jumps[1][j])[:5]]
    result=dict(notes=len(raw),pedalChanges=len(ref["pedal"]),pedalAfter=len(new["pedal"]),pairs=int(pairs.sum()),
                maximumTimeShiftMS=round(1000*float(timing.max()),3),
                maximumDeviationFromScoreMS=round(1000*float(deviation.max()),3),
                identicalPCM=bool(np.array_equal(left,right)),
                samePerformance=bool(np.array_equal(raw,test) and ref["pedal"]==new["pedal"]),
                newLargeJumps=int(np.sum(pairs & (delta>.1) & (jumps[1]>3))),
                smallerJumps=int(np.sum(pairs & (delta<-.1))),largerJumps=len(worse),review=review,
                heldReview=held_review, lostTails=int(np.sum(drop_b-drop_a>.5)),
                before=metrics(raw[chosen],left,pairs,old,drop_a),
                after=metrics(test[chosen],right,pairs,new_levels,drop_b))
    if pedal_trial:
        result["verifiedBrushes"]=len(brushes)
        result["brushGrowthDB"]=brush_growth(brushes,left,right)
    if reference is not None:
        _,backing,_=load(reference,name)
        result["backing"]=compare_backing(raw,test,ref["melody"],backing)
    return result


def spectrum(pcm):
    """Level-matched power and one-second local peaks, in stereo."""
    n, hop = 11025, 4410
    if len(pcm)<n+8*hop:
        raise ValueError("Need a full second of audio to measure ringing")
    frames=np.lib.stride_tricks.sliding_window_view(pcm,n,axis=0)[::hop]
    window=np.hanning(n).astype("f")
    power=np.mean(np.square(pcm,dtype=np.float64))
    if not np.isfinite(power) or power<1e-12:
        raise ValueError("Silent or non-finite comparison audio")
    hz=rfftfreq(n,1/44100)
    # Nine windows, 100 ms apart, span 1.05 s. Carry eight across
    # blocks for the absolute peak test below.
    peaks=[]
    regions=[]
    active=(hz[1:-1]>=35)&(hz[1:-1]<5000)
    energy=np.zeros(2)
    body=(hz>=35)&(hz<360)
    edge=(hz>=2400)&(hz<6500)
    for start in range(0,len(frames)-8,128):
        spectrum=rfft(frames[start:start+136]*window,axis=-1)
        bins=np.square(np.abs(spectrum)).sum(axis=1)
        local=bins[:,:-2]+bins[:,1:-1]+bins[:,2:]
        sustained=minimum_filter1d(local,9,axis=0)[4:-4]
        # The next chunk starts with the eight context frames. Count
        # them just once in the long-term energy ratio.
        size=len(bins) if start+136>=len(frames) else 128
        counted=bins[:size]
        regions.append(local[:size,active])
        energy+=[counted[:,mask].sum(dtype=np.float64) for mask in (body,edge)]
        peaks.append(np.column_stack([
            sustained[:,(hz[1:-1]>=lo)&(hz[1:-1]<hi)].max(axis=1)
            for lo,hi in BANDS]))
    scale=power*n*np.sum(window**2)
    levels=10*np.log10(np.maximum(1e-15,np.vstack(peaks)/scale))
    colour=10*np.log10(np.maximum(1e-15,energy/(scale*len(frames))))
    return levels,colour,10*np.log10(np.maximum(1e-15,np.vstack(regions)/scale)),hz[1:-1][active]


BANDS=((35,360),(360,1300),(1300,5000))


def ringing(pcm):
    return spectrum(pcm)[0].max(axis=0)


def tail_change(stronger,weaker,hz,attacks):
    windows=np.lib.stride_tricks.sliding_window_view
    level=windows(stronger,9,axis=0)[:,:,4:].min(axis=-1)
    gap=windows(np.maximum(stronger,-48)-np.maximum(weaker,-48),9,axis=0)
    early=gap[:,:,:2].max(axis=-1)
    late=gap[:,:,4:].min(axis=-1)
    peak=level==maximum_filter1d(level,5,axis=1)
    change=np.where((level>-24) & peak,late-np.maximum(0,early),0)
    # A new strike can change the balance of its own partials. Keep
    # monitoring other pitches even under a moving accompaniment.
    keys={}
    for start,pitch in attacks:
        if pitch not in keys:
            root=440*2**((pitch-69)/12)
            harmonic=np.maximum(1,np.rint(hz/root))
            keys[pitch]=np.flatnonzero(np.abs(hz-root*harmonic)<=8+.012*hz)
        i=int(np.ceil(start*10-1e-6))
        change[max(0,i-6):max(0,i),keys[pitch]]=0
    index,key=np.unravel_index(change.argmax(),change.shape)
    if change[index,key]<=0:
        return None
    return dict(changeDB=float(change[index,key]),start=float((index+4)/10),
                frequencyHz=int(hz[key]))


def tonal_change(left,right,attacks=()):
    # A louder peak elsewhere in the song can mask a new whistle or
    # a fading bass. Compare each aligned second as well as the maxima.
    before,a,old,hz=spectrum(left)
    after,b,new,_=spectrum(right)
    if before.shape!=after.shape:
        raise ValueError("Expected identical playback clocks")
    names=("bass","middle","treble")
    delta=after.max(axis=0)-before.max(axis=0)
    local={}
    # Compare the very same partial in every frame BEFORE taking the
    # minimum. Subtracting two minima mistakes a single dip at the end
    # of a decaying note for one second of extra energy.
    change=minimum_filter1d(np.where(new>-15,new-old,0.),9,axis=0)[4:-4]
    for name,(lo,hi) in zip(names,BANDS):
        indices=(hz>=lo)&(hz<hi)
        region=change[:,indices]
        index,key=np.unravel_index(region.argmax(),region.shape)
        local[name]=dict(increaseDB=float(max(0,region[index,key])),start=float(index/10),
                         frequencyHz=int(hz[indices][key]))
    bass=hz<200
    return dict(sustainedPeakChangeDB=dict(zip(names,delta.tolist())),
                tailLoss=tail_change(old,new,hz,attacks),
                bassBuildup=tail_change(new[:,bass],old[:,bass],hz[bass],attacks),
                localPeakChange=local,bodyChangeDB=float(b[0]-a[0]),
                brightnessChangeDB=float((b[1]-b[0])-(a[1]-a[0])))


def regressions(row, same_take=False, pedal_trial=False):
    # A quieter entire take cannot improve dB differences. Keep a second
    # guard against making the whole phrase flat to meet the attack gate.
    left,right = row["before"],row["after"]
    if row["pairs"]<40:
        return ["not enough adjacent attacks"]
    checks = {"p90AttackChangeDB":0, "meanAttackChangeDB":0, "p98AttackChangeDB":.1}
    if left["repeatPairs"]>=20:
        checks["p90RepeatChangeDB"]=0
    if left["joinedPairs"]>=40:
        checks.update(p90ArrivalDB=.1, p90DropDB=.1)
    if left["heldPairs"]>=10:
        checks.update(p90HeldDropDB=.1, meanHeldDropDB=.1)
    failed = [k for k,tolerance in checks.items() if right[k]>left[k]+tolerance]
    if same_take:
        for band,increase in row.get("sustainedPeakChangeDB",{}).items():
            if increase>1.0:
                failed.append(f"{band} sustained peak +{increase:.2f} dB")
        for band,peak in row.get("localPeakChange",{}).items():
            if peak["increaseDB"]>1.5:
                failed.append(f"{band} local peak +{peak['increaseDB']:.2f} dB at {peak['start']:.1f}s")
        for key in ("tailLoss","bassBuildup"):
            if (issue:=row.get(key)) and issue["changeDB"]>1.5:
                failed.append(f"{key} {issue['changeDB']:.2f} dB at {issue['start']:.1f}s, {issue['frequencyHz']} Hz")
        if row.get("bodyChangeDB",0)<-.5:
            failed.append("reduced low-register body")
        if not -1.5 <= row.get("brightnessChangeDB",0) <= .5:
            failed.append("changed treble to body balance")
        if not row["samePerformance"] and not (pedal_trial and row.get("verifiedBrushes",0)>0):
            failed.append("changed notes, timing, dynamics or pedal")
        if pedal_trial and max(row["brushGrowthDB"])>1.5:
            failed.append("low-register surge after pedal brush")
        if pedal_trial and not row["verifiedBrushes"] and not row["identicalPCM"]:
            failed.append("unaffected performance changed")
        if row["newLargeJumps"]:
            failed.append("larger local jump above 3 dB")
        if row["lostTails"]:
            failed.append("individual held tone lost over 0.5 dB")
    if left["eightSecondContrastDB"] is not None and right["eightSecondContrastDB"]<left["eightSecondContrastDB"]-.1:
        failed.append("eightSecondContrastDB")
    if right["peak"]>=1 or row["maximumDeviationFromScoreMS"]>10.02:
        failed.append("peak or clock")
    return failed


if __name__ == "__main__":
    # -I excludes the script directory. Resolve the sibling band meter
    # from this checkout, independent of the caller's working directory.
    sys.path.insert(0,str(Path(__file__).resolve().parent))
    args = sys.argv[1:]
    pedal_trial = "--pedal-trial" in args
    paired = "--paired" in args or pedal_trial
    if pedal_trial and ("--same-take" in args or "--paired" in args):
        sys.exit("Choose either a fixed pedal or a pedal trial")
    same_take = "--same-take" in args or paired
    guard = "--guard" in args or same_take
    args = [arg for arg in args if arg not in ("--guard", "--same-take", "--paired", "--pedal-trial")]
    if len(args) not in (2,3):
        sys.exit("ComparePhrasing.py [--guard] [--same-take | --paired | --pedal-trial] BEFORE AFTER [REFERENCE]")
    a,b = map(Path,args[:2])
    reference = Path(args[2]) if len(args)==3 else None
    paths = sorted(f.name for f in a.glob("take-*.json"))
    for folder in ([a,b,a/"right",b/"right"] if paired else [a,b]):
        if not paths or paths!=sorted(f.name for f in folder.glob("take-*.json")):
            sys.exit(f"Missing or mismatched performances in {folder}")
    if paired:
        paths += ["right/"+name for name in paths]
    results=[]
    for name in paths:
        row=compare(a,b,name,None if name.startswith("right/") else reference,pedal_trial)
        if pedal_trial and name.startswith("right/"):
            for directory in (a,b):
                full=json.loads((directory/Path(name).name).read_bytes())
                solo=json.loads((directory/name).read_bytes())
                if full["pedal"]!=solo["pedal"]:
                    sys.exit("Different pedal in isolated hand "+name)
        if same_take:
            _,notes,old=load(a,name)
            row.update(tonal_change(old,load(b,name)[2],notes[:,[5,1]]))
        results.append(row)
    print(json.dumps(results,indent=2,allow_nan=False))
    if guard:
        failed = [f"{path}: {', '.join(issues)}" for path,row in zip(paths,results)
                  if (issues:=regressions(row,same_take,pedal_trial))]
        if failed:
            sys.exit("Regression in " + " / ".join(failed))
