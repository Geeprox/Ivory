"""Compare aligned PianoRender directories. Only aggregate metrics go to stdout."""
import json
from pathlib import Path
import sys
import numpy as np
from scipy.io import wavfile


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


def metrics(melody, pcm, selected):
    def attack(t):
        lo, hi = round(44100*(t+0.010)), round(44100*(t+0.105))
        return 10*np.log10(1e-12+np.mean(np.square(pcm[lo:hi],dtype=np.float64)))
    levels = [attack(t) for t in melody[:,5]]
    movement = np.abs(np.diff(levels)[selected])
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
                p90AttackChangeDB=round(float(np.percentile(movement,90)),5),
                p98AttackChangeDB=round(float(np.percentile(movement,98)),5),
                eightSecondContrastDB=round(contrast,5) if contrast is not None else None,
                meanVelocityChange=round(float(velocity.mean()),5),
                blockMeanVelocitySD=round(float(np.std([block.mean() for block in phrases])),5),
                peak=round(float(np.max(np.abs(pcm))),5))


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


def compare(a,b,name,reference=None):
    ref, raw, left = load(a,name)
    new, test, right = load(b,name)
    assert left.shape == right.shape and ref["melody"] == new["melody"]
    # No change in identity, hand, written onset, key release or source velocity.
    fixed = [0,1,2,3,4,6,8,11]
    assert np.array_equal(raw[:,fixed],test[:,fixed])
    # A dry broken chord before the accompaniment can add one pedal cycle.
    extra = len(new["pedal"]) - len(ref["pedal"])
    assert extra in (0, 2)
    assert [e[1] for e in ref["pedal"]] == [e[1] for e in new["pedal"][extra:]]
    if extra:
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
    result=dict(notes=len(raw),pedalChanges=len(ref["pedal"]),pedalAfter=len(new["pedal"]),pairs=int(pairs.sum()),
                maximumTimeShiftMS=round(1000*float(timing.max()),3),
                maximumDeviationFromScoreMS=round(1000*float(deviation.max()),3),
                identicalPCM=bool(np.array_equal(left,right)),
                before=metrics(raw[chosen],left,pairs),after=metrics(test[chosen],right,pairs))
    if reference is not None:
        _,backing,_=load(reference,name)
        result["backing"]=compare_backing(raw,test,ref["melody"],backing)
    return result


if __name__ == "__main__":
    a,b = map(Path,sys.argv[1:3])
    reference = Path(sys.argv[3]) if len(sys.argv)==4 else None
    paths = sorted(f.name for f in a.glob("take-*.json"))
    assert paths and paths == sorted(f.name for f in b.glob("take-*.json"))
    print(json.dumps([compare(a,b,name,reference) for name in paths],indent=2))
