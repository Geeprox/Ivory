"""Learn finger coordination in the palm frame from validated PianoVAM tracks.

See Resources/PianoVAM-Source.txt. No notes or audio. Use image directions and
relative excursions only, never infer absolute depth or anatomical angles.
"""
import json
from pathlib import Path
import sys
import numpy as np


def samples(path):
    frames = json.loads(path.read_bytes())
    # Overhead MediaPipe labels are mirrored. The wrist to knuckle-centre
    # axis is steadier than the line between two outer knuckles under roll.
    for side, sign in [('Left', 1), ('Right', -1)]:
        xy = np.array([frames[str(i)][side] or [[np.nan]*3]*21
                       for i in range(len(frames))])[:, :, :2]*[sign, -9/16]
        roots = xy[:, [1, 5, 9, 13, 17]]
        forward = roots[:, 1:].mean(1)-xy[:, 0]
        length = np.linalg.norm(forward, axis=1)
        forward /= length[:, None]
        across = forward[:, ::-1]*[1, -1]
        palm = xy[:, 17]-xy[:, 5]
        width = np.linalg.norm(palm, axis=1)
        good = ((length > .8*np.nanmedian(length)) & (length < 1.25*np.nanmedian(length)) &
                (width > .7*np.nanmedian(width)) & (width < 1.25*np.nanmedian(width)) &
                (forward[:, 1] > .7) & ((palm*across).sum(-1) > .65*width))
        # Each digit in its own units. The fifth finger cannot move as far
        # as the third. Near-zero rays have unreliable angles.
        rays = xy[:, 4::4]-roots
        x, y = [(rays*u[:, None]).sum(-1) for u in (across, forward)]
        r = np.hypot(x, y)
        r /= np.percentile(r[good], 95, axis=0)
        a = np.arctan2(x, y)
        good &= (r.min(1) > .28) & (r.max(1) < 1.18) & (abs(a).max(1) < 1.42)
        pose = np.stack([a, r], axis=-1)
        # Measure changes across 8 frames (133 ms) with two frames of
        # context on each side. Discard the entire window on tracking loss.
        valid = np.convolve(good.astype(int), np.ones(13), mode='valid') == 13
        jump = np.max(abs(np.diff(pose, axis=0)), axis=(1, 2))
        valid &= np.convolve((jump > .26).astype(int), np.ones(12), mode='valid') == 0
        smooth = (pose[:-4]+4*pose[1:-3]+6*pose[2:-2]+4*pose[3:-1]+pose[4:])/16
        yield smooth[4:-4][valid], (smooth[8:]-smooth[:-8])[valid]


def take(path):
    poses, changes = map(np.concatenate, zip(*samples(path)))
    print(path.name, len(changes), "valid hand windows")
    assert len(changes) > 1000 and np.isfinite(changes).all()
    return poses, changes


def fit(train, test):
    # Estimate the movement of each hidden finger from simultaneous changes
    # of the others. Regularize correlated predictors and exclude self.
    weights = np.zeros((5, 5))
    for j in range(5):
        x = train.copy()
        x[:, j] = 0
        weights[j] = np.linalg.solve(x.T@x + np.eye(5)*len(x)*.001, x.T@train[:, j])
    baseline = np.sqrt((test**2).mean(0))
    error = np.sqrt(((test-test@weights.T)**2).mean(0))
    print("held-out RMSE, independent / coupled", baseline.round(4), error.round(4))
    assert (error[1:] < baseline[1:]).all()
    return weights.round(5).tolist()


work = Path(sys.argv[1])
first, second, check = map(take, sorted((work/'performances').glob('*.json')))
shape, train = map(np.concatenate, zip(first, second))
profile = dict(neutral=np.median(shape, axis=0).round(5).tolist(),
               turn=fit(train[:, :, 0], check[1][:, :, 0]),
               extend=fit(train[:, :, 1], check[1][:, :, 1]))
print(profile)
(work/'synergy.json').write_text(json.dumps(profile, separators=(',', ':'))+'\n')
