"""Check aligned, post-ambience stereo renders before and after display correction."""
import argparse
import json
from pathlib import Path

import numpy as np
from scipy.io import wavfile
from scipy.signal import welch


def measure(path):
    rate, x = wavfile.read(path, mmap=True)
    if rate != 44100 or x.ndim != 2 or x.shape[1] != 2 or x.dtype != np.float32 or len(x) < rate:
        raise ValueError("Expected at least 1 s of stereo Float32 at 44.1 kHz")
    if not np.isfinite(x).all() or np.max(np.abs(x)) >= 1:
        raise ValueError("Clipped or invalid render")
    f, p = welch(x, rate, nperseg=rate // 2, axis=0)
    p = p.mean(axis=1)
    if not p.any():
        raise ValueError("Silent render")
    return len(x), {
        "overall": np.mean(x*x, dtype=np.float64),
        "low": p[(f >= 25) & (f < 180)].sum(),
        "upper": p[(f >= 550) & (f < 1800)].sum(),
        "high": p[(f >= 1800) & (f < 8000)].sum()
    }


def compare(before, after):
    n, a = measure(before)
    m, b = measure(after)
    if n != m:
        raise ValueError("Duration changed")
    if any(min(a[k], b[k]) <= 1e-14 for k in a):
        raise ValueError("Insufficient energy in a reference band")
    return {k: float(10*np.log10(b[k]/a[k])) for k in a}


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("before", type=Path)
    parser.add_argument("after", type=Path)
    args = parser.parse_args()
    delta = compare(args.before, args.after)
    print(json.dumps(delta, allow_nan=False))
    for band, change in delta.items():
        if change > 0.01 or change < (-0.38 if band == "overall" else -0.10):
            raise SystemExit(f"Review display correction in {band} ({change:+.3f} dB)")
