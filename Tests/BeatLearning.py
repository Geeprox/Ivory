"""Fit local, pitch-free dynamics and timing models. See Resources/Phrasing-Source.md."""
from pathlib import Path
import hashlib, json, subprocess, sys, concurrent.futures, re

revision = "00c5b67cc5a1a0d9b7cce401729f2bca666aa6f5"
work = Path(sys.argv[2])
data = work / "annotations"


def fetch():
    # No score, audio, MIDI, performer metadata or remote code.
    manifest = work / (revision+".json")
    if not manifest.exists():
        raw = subprocess.check_output([
            "gh", "api", f"repos/katkost/MazurkaBL/git/trees/{revision}?recursive=1"
        ])
        json.loads(raw)
        manifest.write_bytes(raw)
    tree = json.loads(manifest.read_bytes())
    assert tree["sha"] == revision and not tree["truncated"]
    files = [e for e in tree["tree"] if e["type"] == "blob" and
             re.fullmatch(r"beat_(?:time|dyn)/[a-zA-Z0-9_.-]+\.csv", e["path"])]
    assert len(files) >= 80
    print(len(files), files[0]["path"], files[-1]["path"], flush=True)

    def download(e):
        path = data / e["path"]
        path.parent.mkdir(parents=True, exist_ok=True)
        def valid():
            if not path.is_file() or path.stat().st_size != e["size"]:
                return False
            return hashlib.sha1(f"blob {e['size']}\0".encode()+path.read_bytes()).hexdigest() == e["sha"]
        if not valid():
            result = subprocess.run(["curl","-fsSL","--retry","2","--retry-all-errors","--connect-timeout","10","--max-time","105",
                f"https://raw.githubusercontent.com/katkost/MazurkaBL/{revision}/{e['path']}",
                "--output",path])
            if result.returncode or not valid():
                with path.open("wb") as stream:
                    subprocess.run(["gh","api","-H","Accept: application/vnd.github.raw+json",
                                    f"repos/katkost/MazurkaBL/git/blobs/{e['sha']}"],
                                    stdout=stream)
        if not valid():
            print("Retry required",path.name,flush=True)
            return 0
        return e["size"]

    with concurrent.futures.ThreadPoolExecutor(max_workers=4) as pool:
        sizes=list(pool.map(download, files))
        print("Verified CSV bytes", sum(sizes),flush=True)
        assert all(sizes)


if sys.argv[1]=="--beat-data":
    fetch()
    sys.exit()


import numpy as np
from numpy.lib.stride_tricks import sliding_window_view


def load(path):
    with path.open() as stream:
        ids = stream.readline().strip().split(",")[3:]
    table = np.genfromtxt(path, delimiter=",", skip_header=1)
    assert table.shape[1] == len(ids)+3 and len(set(ids)) == len(ids)
    return ids, table[:,1:3], table[:,3:]


def centered(x, phase):
    # Suppress the corpus's characteristic three-beat accent. Retain
    # changes inside a phrase, not the gain or speed of the recording.
    for k in range(3):
        x[phase==k] -= np.median(x[phase==k], axis=0)
    w = sliding_window_view(np.pad(x, ((8,8),(0,0)), mode="edge"), 17, axis=0)
    return np.clip(x - w.mean(axis=-1), -0.65, 0.65)


def examples(path):
    ids, beat, loud = load(path)
    other, stamps, time = load(data/"beat_time"/path.name.replace("dynNORM","time"))
    # A few annotations terminate on a different final beat. Do not
    # interpolate a time across a missing interior beat or a repeat.
    length = min(len(beat),len(stamps))
    assert np.array_equal(beat[:length],stamps[:length]) and set(ids)==set(other)
    interval = np.diff(time[:length,[other.index(i) for i in ids]],axis=0)
    loud = loud[:length-1]
    valid = np.isfinite(loud) & np.isfinite(interval) & (interval>0.08) & (interval<4) & (loud>=0)
    keep = valid.mean(axis=0) >= 0.98
    loud, interval, valid = (a[:,keep] for a in (loud,interval,valid))
    assert loud.shape[1]>=10
    # Repair sparse holes only for computing context. Exclude windows
    # around them on the input side and exclude them from the targets.
    phase = beat[:length-1,1]
    def clean(x):
        x = np.where(valid,x,np.nan)
        return centered(np.where(valid,x,np.nanmedian(x,axis=0)),phase)
    levels = clean(np.log(np.maximum(loud,0.025)))
    pace = clean(np.log(np.maximum(interval,0.08)))
    batches = []
    # Predict a different set of performances of the same piece. No
    # recording contributes both an input and its own target for a row.
    for side in (0,1):
        group = np.arange(loud.shape[1])%2 == side
        def target(values):
            return np.nanmedian(np.where(valid[:,~group],values[:,~group],np.nan),axis=1)
        targets = np.column_stack((target(levels), target(pace)))[4:-4]
        windows = sliding_window_view(np.round(levels[:,group]*10)*0.1, 9, axis=0)
        usable = sliding_window_view(valid[:,group], 9, axis=0).all(axis=-1)
        usable &= np.isfinite(targets).all(axis=1)[:,None]
        batches.append(np.column_stack((windows[usable],targets[np.where(usable)[0]])))
    return loud.shape[1], np.vstack(batches)


def fit():
    meta = json.loads((work/(revision+".json")).read_bytes())
    assert meta["sha"] == revision and not meta["truncated"]
    for e in meta["tree"]:
        if re.fullmatch(r"beat_(?:time|dyn)/[a-zA-Z0-9_.-]+\.csv", e["path"]):
            raw = (data/e["path"]).read_bytes()
            assert hashlib.sha1(f"blob {e['size']}\0".encode()+raw).hexdigest() == e["sha"]
    pieces = sorted((data/"beat_dyn").glob("*beat_dynNORM.csv"))
    assert len(pieces)==46
    # Split before constructing windows, including all interpretations
    # and repetitions of a work in just one partition.
    training, testing = [], []
    train_count = test_count = 0
    for i,path in enumerate(pieces):
        count, rows = examples(path)
        if i%5:
            training.append(rows)
            train_count += count
        else:
            testing.append(rows)
            test_count += count
    x, y = np.split(np.concatenate(training),[9],axis=1)
    a, b = np.split(np.concatenate(testing),[9],axis=1)
    # Two ridge-regularized temporal convolutions. No absolute beat
    # numbers, note names, performer IDs or song identifiers as inputs.
    regularizer = 0.001*len(x)*np.eye(x.shape[1])
    weights = np.linalg.solve(x.T@x+regularizer,x.T@y).round(8)
    pred = a@weights
    single = a[:,4:5]@np.linalg.lstsq(x[:,4:5],y,rcond=None)[0]
    def error(estimate):
        return np.sqrt(np.mean((estimate-b)**2,axis=0)).round(7).tolist()
    def stats(blocks,performances):
        return dict(works=len(blocks),performances=performances,windows=sum(map(len,blocks)))
    model = dict(version=1,revision=revision,train=stats(training,train_count),
                 validation=stats(testing,test_count),level=weights[:,0].tolist(),
                 duration=weights[:,1].tolist(),flatRMSE=error(0),singleRMSE=error(single),
                 heldOutRMSE=error(pred),
                 correlation=[round(float(np.corrcoef(b[:,k],pred[:,k])[0,1]),6) for k in range(2)])
    print(json.dumps(model),flush=True)
    (work/"Phrasing.json").write_text(json.dumps(model,indent=2)+"\n")


if sys.argv[1]=="--train-phrasing":
    fit()
