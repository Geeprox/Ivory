"""Extract only leading 3D joint samples of four technique exercises.

Wang et al., FürElise, SIGGRAPH Asia 2024. CC BY-NC 4.0.
No pickle execution. Never request the MIDI, audio or key annotations.
"""
import hashlib
import json
from pathlib import Path
import struct
import subprocess
import sys
import zlib
import numpy as np

root = Path(sys.argv[1])
url = 'https://huggingface.co/datasets/rcwang/for_elise/resolve/ea14b581cbc33d8f2d0aca8e609e3e5c62423e50/dataset.zip'
offsets = {23: 12958214419, 46: 43549360429, 86: 10365323437, 105: 14086748970}
checksums = {
    23: "10023a1ea25fa61f8b5a6434764dfbaa247574084126105db91b1a19dc499183",
    46: "f90c716fdab8f76bde723625bc763f5c9e618ffb828569b44eff2e7ca3296777",
    86: "593e1e4968afcd77f2a10b03c6a3ca6af5e2a31a2e12e7eed7ae1e0cc9013785",
    105: "de1adec04cf4f03e8945112196d91c34419a1e43960da128c78b23000c4c39ca",
}


def read(n):
    p = root / f"joints-{n}.bin"
    if not p.exists():
        start = offsets[n]
        size = 2_000_000 if n in (46, 105) else 1_100_000
        raw = subprocess.check_output(["curl", "-fsSL", "--retry", "1", "--max-time", "40",
                                       "--max-filesize", str(size), "--range", f"{start}-{start+size-1}", url])
        assert raw[:4] == b"PK\x03\x04" and len(raw) == size
        width, extra = struct.unpack_from("<HH", raw, 26)
        assert raw[30:30+width] == f"dataset/{n:03d}/motion.pkl".encode()
        block = zlib.decompressobj(-15).decompress(raw[30+width+extra:], 2_100_000)
        assert b"left" in block[:25] and b"joints" in block[:35]
        assert b"K\x15K\x03" in block[:130] and b"f4" in block[:150]
        b = block.index(b"\x89B", 155, 180)+2
        length, = struct.unpack_from("<I", block, b)
        assert length % 252 == 0
        count = min(8000, length//252, (len(block)-b-4)//252)
        coords = block[b+4:b+4+count*252]
        p.write_bytes(coords)
    data = p.read_bytes()
    if hashlib.sha256(data).hexdigest() != checksums[n]:
        raise ValueError("Unexpected 3D coordinates")
    print(n, len(data)//252, hashlib.sha256(data).hexdigest(), flush=True)
    points = np.frombuffer(data, dtype="<f4").reshape(-1, 21, 3)
    assert len(points)>2000 and np.isfinite(points).all() and np.max(abs(points))<10
    return points


def norm(x):
    return np.linalg.norm(x, axis=-1)


def unit(x):
    return x/np.maximum(norm(x)[..., None], 1.e-8)


def axes(h):
    # XYZ are distance from the keyboard, lateral, up. All sampled
    # hands are left hands. Use the local palm basis for mirroring.
    bases = h[:, [5, 9, 13, 17]]
    proximal = h[:, [6, 10, 14, 18]] - bases
    middle = h[:, [7, 11, 15, 19]] - h[:, [6, 10, 14, 18]]
    tips = h[:, 4::4]
    height = tips[:, :, 2]
    width = norm(bases[:, 0]-bases[:, 3])
    arch = bases.mean(1)-h[:, 0]
    forward = unit(arch[:, :2])
    ray = tips[:, 1:, :2]-bases[:, :, :2]
    along = (ray*forward[:, None]).sum(-1)
    out = (ray*forward[:, None, ::-1]*[-1, 1]).sum(-1)
    yaw = np.arctan2(out, along)
    bend = np.arccos((unit(proximal)*unit(middle)).sum(-1).clip(-1, 1))
    pitch = np.arcsin(unit(proximal)[:, :, 2])
    speed = norm(np.gradient(h[:, 0], axis=0))*59.94
    # Select a compact, low-motion style. Keep only the region of
    # the keyboard. No note identity or fingering labels are used.
    ok = ((height.min(1)>-.023) & (height.max(1)<.033) &
          (np.median(height, axis=1)<.017) & (arch[:, 0]<-.04) &
          (bases[:, :, 2].min(1)>.011) & (bases[:, :, 2].max(1)<.104) &
          (width>.045) & (width<.095) & (speed<.34))
    # A low tip is a proxy for support. A hovering hand can include
    # black-key contact. Omit ambiguous positions around white-key zero.
    ok &= (height.min(1)<-.003) | (height.min(1)>.001)
    state = np.where(height.min(1)<-.003, height.argmin(1), 5)
    features = np.stack((pitch, bend, yaw), -1)
    # At a downward crossing, collect motion around the stroke. Suppress
    # the striking digit itself. This is a geometric proxy for load onset,
    # not a reconstruction of note timing. Retain medians only.
    for digit in range(5):
        down = height[:, digit] < -.003
        for t in np.flatnonzero(ok & down & ~np.roll(down, 1)):
            if t < 12 or t+15 >= len(h):
                continue
            index = np.arange(t-12, t+16, 3)
            if height[index].max()>.08 or height[index].min()<-.03:
                continue
            sample = features[index].copy()
            if digit:
                sample[:, digit-1] = 0
            gestures[digit].append(sample)
    return features[ok], state[ok]


gestures = [[] for _ in range(5)]
values, states = map(np.concatenate, zip(*(axes(read(n)) for n in offsets)))
profile = []
for i in range(6):
    examples = values[states == i]
    assert len(examples)>300
    median = np.median(examples, axis=0)
    profile.append(median.round(6).tolist())
    print(i, len(examples), np.degrees(median).round(1).tolist())
print("Total", len(states))
motion = []
for clips in gestures:
    assert len(clips)>50
    # Isolate changes within each 451 ms window, not differences between
    # pianists. Fade in/out when sampling this response in the renderer.
    samples = np.stack(clips)
    change = np.median(samples-np.median(samples, axis=1, keepdims=True), axis=0)
    change[1:-1] = (change[:-2]+2*change[1:-1]+change[2:])*.25
    print("gesture", len(clips), "peak degrees", np.degrees(abs(change)).max().round(2))
    motion.extend(change.round(6).tolist())
(root/"poise.json").write_text(json.dumps(profile+motion, separators=(',', ':'))+'\n')
