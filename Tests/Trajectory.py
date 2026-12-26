"""Measure relative motion from overhead hand coordinates only, at 60 Hz.

No MIDI or annotations are required. No absolute positions are retained.
Use the third take to check that the estimated time scale transfers.
"""
from pathlib import Path
import json
import sys
import numpy as np


def transfers(file):
    frames=json.loads(file.read_bytes())
    paths=[]
    for side in ('Right','Left'):
        points=np.array([frames[str(i)][side] or [[np.nan]*3]*21 for i in range(len(frames))])
        # Wrist, knuckle centroid, and fingertip centroid. Reject tracking
        # swaps, gaps, very small displacements and turns within the window.
        x=points[:,:,0]
        width=np.nanmedian(abs(x[:,5]-x[:,17]))
        assert .012<width<.14
        raw=np.stack([x[:,0],x[:,[5,9,13,17]].mean(axis=1),x[:,[4,8,12,16,20]].mean(axis=1)],axis=1)/width
        track=(raw[2:]+2*raw[1:-1]+raw[:-2])/4
        speed=abs(track[4:,1]-track[:-4,1])
        last=-30
        for i in range(12,len(track)-12):
            if i-last<16 or speed[i-2]<.22 or speed[i-2]<max(speed[i-9:i+6]):continue
            piece=track[i-10:i+11]
            delta=piece[-1]-piece[0]
            if not np.isfinite(piece).all() or min(abs(delta))<.60 or max(abs(delta))>4.5:continue
            if np.max(abs(np.diff(piece,axis=0)))>.42:continue
            path=(piece-piece[0])/delta
            if np.max(abs(np.diff(path,axis=0)).sum(axis=0))>1.24:continue
            paths.append(path)
            last=i
    print(file.stem, len(frames),'frames',len(paths),'transfers')
    return np.array(paths)


def profile(paths):
    # Timing is in original frames relative to peak palm speed.
    center=np.median(paths,axis=0)
    crossings=np.array([np.interp([.1,.5,.9],np.maximum.accumulate(p),np.arange(-10,11)) for p in center.T])
    print('10/50/90%, ms',np.round(crossings*1000/60,1).tolist())
    print('median wrist',np.round(center[:,0],3).tolist())
    return center


work=Path(sys.argv[1])
files=sorted((work/'performances').glob('*.json'))
assert len(files)==3
a,b,c=map(transfers,files)
assert min(len(a),len(b),len(c))>=5
fit=profile(np.concatenate([a,b]))
test=profile(c)
print("median path discrepancy",np.mean(abs(fit-test),axis=0))
(work/'trajectory.json').write_text(json.dumps(np.round(fit.T,4).tolist())+'\n')
