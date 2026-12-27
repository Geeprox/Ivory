"""Build an offline listening page from local level-matched pairs and audio.json."""
import json
from pathlib import Path
import subprocess
import sys

import numpy as np


def samples(path):
    pcm = subprocess.check_output(["ffmpeg", "-v", "error", "-nostdin", "-i", str(path),
                                   "-ac", "1", "-ar", "11025", "-f", "f32le", "-"])
    return np.frombuffer(pcm, "<f4")


def describe(root, row):
    name = row["title"]
    if not name or Path(name).name != name:
        raise ValueError("Expected a title, not a path")
    a, b = [samples(root / f"{name}-{key}.mp3") for key in "AB"]
    size = min(len(a), len(b))
    if abs(len(a)-len(b)) > 551 or size < 11025:
        raise ValueError(f"Align the two takes of {name} first")
    # A single, symmetric visual reference cannot identify either side.
    energy = (np.abs(a[:size]) + np.abs(b[:size])) / 2
    peaks = np.array([np.percentile(chunk, 95) for chunk in np.array_split(energy, 168)])
    peaks = np.clip(80*(peaks/max(1e-6, peaks.mean())/1.5)**.85, 5, 99).astype(int)
    start = float(row.get("startSeconds", 0))
    if not 0 <= start < size/11025:
        raise ValueError("Cue lies outside the recording")
    return dict(name=name, seconds=size/11025, start=start, peaks=peaks.tolist(),
                cue=row.get("cue", "同一位置切换，比较两次演奏。"),
                solo=(root / f"{name}-右手前五音.mp3").is_file(),
                clip=(root / f"{name}-AB.mp3").is_file(),
                reference=(root / f"{name}-参考伴奏.mp3").is_file())


def main(root):
    rows = json.loads((root / "audio.json").read_bytes())
    if not rows:
        raise ValueError("No pairs")
    items = [describe(root, row) for row in rows]
    template = Path(__file__).with_suffix(".html").read_text()
    payload = json.dumps(items, ensure_ascii=False).replace("<", "\\u003c")
    (root / "试听.html").write_text(template.replace("__DATA__", payload))
    print("Local comparisons:", len(items))


if __name__ == "__main__":
    main(Path(sys.argv[1]))
