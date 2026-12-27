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
    return dict(meanAttackChangeDB=round(float(movement.mean()),5),
                p90AttackChangeDB=round(float(np.percentile(movement,90)),5),
                meanVelocityChange=round(float(velocity.mean()),5),
                blockMeanVelocitySD=round(float(np.std([block.mean() for block in phrases])),5),
                peak=round(float(np.max(np.abs(pcm))),5))


def compare(a,b,name):
    ref, raw, left = load(a,name)
    new, test, right = load(b,name)
    assert left.shape == right.shape and ref["melody"] == new["melody"]
    # No change in identity, hand, written onset, key release or source velocity.
    fixed = [0,1,2,3,4,6,8,11]
    assert np.array_equal(raw[:,fixed],test[:,fixed])
    assert [e[1] for e in ref["pedal"]] == [e[1] for e in new["pedal"]]
    chosen = leaders(raw,ref["melody"])
    ioi = np.diff(raw[chosen,4])
    pairs = (ioi >= 0.120) & (ioi < 0.650)
    if not pairs.any():
        raise ValueError("No close melody attacks in "+name)
    timing = np.abs(raw[:,[5,7]]-test[:,[5,7]])
    return dict(notes=len(raw),pedalChanges=len(ref["pedal"]),pairs=int(pairs.sum()),
                maximumTimeShiftMS=round(1000*float(timing.max()),3),
                identicalPCM=bool(np.array_equal(left,right)),
                before=metrics(raw[chosen],left,pairs),after=metrics(test[chosen],right,pairs))


if __name__ == "__main__":
    a,b = map(Path,sys.argv[1:])
    paths = sorted(f.name for f in a.glob("take-*.json"))
    assert paths and paths == sorted(f.name for f in b.glob("take-*.json"))
    print(json.dumps([compare(a,b,name) for name in paths],indent=2))
