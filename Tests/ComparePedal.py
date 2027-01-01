"""Check deliberate pedal insertions separately from the same-take sampler gate."""
import json
from pathlib import Path
import sys

import numpy as np
from scipy.io import wavfile

RATE = 44100


def audio(folder, name):
    take = json.loads((folder/name).read_bytes())
    rate, stereo = wavfile.read((folder/name).with_suffix(".wav"), mmap=True)
    if rate != RATE or stereo.ndim != 2 or stereo.shape[1] != 2:
        raise ValueError(f"{name}: expected stereo at 44.1 kHz")
    return take, stereo


def power(data):
    # One second of stereo power. Do not sum the two channels in phase.
    window = np.hanning(len(data))
    bins = np.fft.rfft(data * window[:, None], axis=0)
    energy = (abs(bins)**2).sum(axis=1) / (np.sum(window**2) * len(data))
    bands = [energy[35:150].sum(), energy[150:360].sum()]
    return 10*np.log10(1e-14 + np.array(bands))


def check(before, after, name):
    old, a = audio(before, name)
    new, b = audio(after, name)
    if a.shape != b.shape or old["events"] != new["events"] or old["melody"] != new["melody"]:
        raise ValueError(f"{name}: changed notes, clock, key release or touch")
    if not np.isfinite(b).all() or np.max(np.abs(b)) >= 1:
        raise ValueError(f"{name}: invalid samples or clipping")
    source, result = old["pedal"], new["pedal"]
    notes = np.asarray(old["events"])
    i = j = count = checked = 0
    worst = np.zeros(2)
    while i < len(result):
        if j < len(source) and result[i] == source[j]:
            i += 1
            j += 1
            continue
        if not (0 < j < len(source) and i+1 < len(result)):
            raise ValueError(f"{name}: unmatched pedal edge")
        (up, level), (down, catch) = result[i:i+2]
        stop = source[j][0]
        if not (source[j-1][1] == 127 and source[j][1] == 0 and
                result[i-1][0] < up < down < stop and 0 <= level < 64 and catch == 127 and
                .08 < (down-up)/RATE < .13):
            raise ValueError(f"{name}: changed controller at {up/RATE:.2f}s")
        bass = (notes[:, 3] == 1) & (notes[:, 1] <= 48)
        held = (up/RATE >= notes[:, 5]) & (up/RATE-notes[:, 5] < .065) & (notes[:, 7] > down/RATE)
        if not np.any(bass & held):
            raise ValueError(f"{name}: no new bass held across refresh at {up/RATE:.2f}s")
        # Removing old strings can accidentally make the next low note
        # louder. Scan the entire remainder, not only the damper lift.
        if up >= checked:
            for start in range(up, min(stop, len(a)-RATE+1), RATE//4):
                part = slice(start, start+RATE)
                was, now = power(a[part]), power(b[part])
                change = np.where(now > -45, now-was, 0)
                worst = np.maximum(worst, change)
                if np.max(change) > 1.5:
                    raise ValueError(f"{name}: bass rose {change.max():.2f} dB at {start/RATE:.2f}s")
            checked = stop
        count += 1
        i += 2
    if j != len(source):
        raise ValueError(f"{name}: missing original pedal edges")
    print(name, count, "refreshes, largest rises (35–150, 150–360 Hz) dB", worst.round(3))
    return count


if __name__ == "__main__":
    if len(sys.argv) != 3:
        sys.exit("ComparePedal.py ORIGINAL REFRESHED")
    before, after = map(Path, sys.argv[1:])
    names = sorted(p.name for p in before.glob("take-*.json"))
    if not names or names != sorted(p.name for p in after.glob("take-*.json")):
        sys.exit("Missing or mismatched takes")
    if not sum(check(before, after, name) for name in names):
        sys.exit("No pedal refresh exercised")
