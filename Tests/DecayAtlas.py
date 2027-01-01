"""Offline, isolated stereo power at each key. No samples or songs are exported."""
import hashlib
import subprocess
import sys
from pathlib import Path

import numpy as np
from scipy.fft import rfft

RATE = 44100
FRAMES = 3 * RATE
LEVELS = [24, 32, 40, 48, 59, 66, 73, 86, 99, 113, 124]
CASES = ["held", "sustain", "released", "partial"]
EDGES = [25, 120, 180, 235, 295, 360, 800, 2500, 7000, 16000]
WINDOW = RATE // 5
HOP = RATE // 10


def measure(work, bank, probe):
    # Add the two channel powers, never the pressures. Anti-phase bass
    # in a stereo sample should be just as visible as centred bass.
    window = np.hanning(WINDOW).astype(np.float32)
    norm = WINDOW * np.sum(window**2)
    bins = np.searchsorted(np.fft.rfftfreq(WINDOW, 1/RATE), EDGES)
    shape = (88, len(LEVELS), len(CASES), 1+(FRAMES-WINDOW)//HOP, len(EDGES)-1)
    atlas = np.empty(shape, dtype=np.float32)
    digest = hashlib.sha256()
    cmd = [probe, work, bank, "--decay", *map(str, LEVELS)]
    with subprocess.Popen(cmd, stdout=subprocess.PIPE) as proc:
        for pitch in range(21, 109):
            for i, velocity in enumerate(LEVELS):
                for j, case in enumerate(CASES):
                    buf = proc.stdout.read(FRAMES * 8)
                    if len(buf) != FRAMES * 8:
                        raise ValueError((pitch, velocity, case, "truncated"))
                    digest.update(buf)
                    x = np.frombuffer(buf, "<f4").reshape(2, FRAMES)
                    if not np.isfinite(x).all() or not x.any():
                        raise ValueError((pitch, velocity, case, "invalid voice"))
                    spans = np.lib.stride_tricks.sliding_window_view(x, WINDOW, axis=-1)[:, ::HOP]
                    power = (np.abs(rfft(spans * window))**2).sum(axis=0)
                    bands = np.add.reduceat(power, bins, axis=-1)[:, :-1] / norm
                    atlas[pitch-21, i, j] = 10 * np.log10(np.maximum(bands, 1e-13))
        if proc.stdout.read(1) or proc.wait():
            raise ValueError("Unexpected renderer output or error")
    np.savez_compressed(work/"decay.npz", db=atlas, keys=np.arange(21, 109),
                        levels=LEVELS, states=CASES, bands=EDGES, bank=bank,
                        times=(np.arange(shape[-2])*HOP+WINDOW/2)/RATE, sha=digest.hexdigest())
    print(bank, "isolated stereo voices", np.prod(shape[:3]), "sha256", digest.hexdigest())


def compare(a, b):
    with np.load(a/"decay.npz") as old, np.load(b/"decay.npz") as new:
        for key in ["keys", "levels", "states", "bands", "bank", "times"]:
            if not np.array_equal(old[key], new[key]):
                raise ValueError("Measurement conditions differ: "+key)
        if not np.array_equal(old["db"], new["db"]):
            delta = new["db"]-old["db"]
            i, j, k, t, band = np.unravel_index(np.abs(delta).argmax(), delta.shape)
            raise ValueError(f"Changed {old['states'][k]} key {old['keys'][i]} at velocity "
                             f"{old['levels'][j]}, {old['times'][t]:.1f}s, {old['bands'][band]} Hz "
                             f"and above: {delta[i,j,k,t,band]:+.3f} dB")
        if old["sha"] != new["sha"]:
            raise ValueError("Isolated stereo PCM changed despite equal band levels")
        print("PASS", new["bank"], np.prod(new["db"].shape[:3]), "identical isolated voices")


if __name__ == "__main__":
    if sys.argv[1] == "--compare":
        compare(Path(sys.argv[2]), Path(sys.argv[3]))
    else:
        measure(Path(sys.argv[1]), sys.argv[2], Path(sys.argv[3]))
