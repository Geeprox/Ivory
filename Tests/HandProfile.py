"""One small profile, independent of the user's music. See Resources/PianoVAM-Source.txt."""
import sys, json
from pathlib import Path
import numpy as np

def read(f):
    return [r.split('\t') for r in f.read_text().splitlines()[1:]]

def shape(file):
    a=json.loads(file.read_bytes())
    # These overhead camera files use the opposite label to the player's
    # hand. Validate against annotated pitch, not just a visual guess.
    arr=np.array([[a[str(i)][h] or [[np.nan]*3]*21 for h in ['Right','Left']] for i in range(len(a))])
    tm,hand,fing,k=np.array([[float(r[0]),int(r[5]=='R'),int(r[6]),int(r[3])] for r in read(file.with_suffix('.tsv'))]).T
    hand=hand.astype(int);fing=fing.astype(int);k=k.astype(int)
    x=(k//12-5)*7+np.array([0,.41,1,1.59,2,3,3.39,4,4.5,5,5.61,6])[k%12]
    ii=np.rint(tm*60).astype(int)+1
    pts=arr[ii,hand,4*fing,0];ok=np.isfinite(pts)
    for _ in range(3):
        m,b=np.polyfit(pts[ok],x[ok],1)
        ok=np.abs(m*pts+b-x)<.75
    assert 45<m<80 and ok.mean()>.90
    err=np.nanmedian(abs(m*pts+b-x))
    print(file.stem,ok.sum(),"valid contacts, median absolute error in keys",round(float(err),3))
    rel=(pts-arr[ii,hand,0,0])*m*(hand*2-1)
    speed=abs(arr[6:,:,0,0]-arr[:-6,:,0,0])*m*10
    return [rel[(fing==f)&ok] for f in range(1,6)],speed[np.isfinite(speed)&(speed<50)]

work=Path(sys.argv[1])
files=sorted((work/'performances').glob('*.tsv'))
assert len(files)==11
counts=np.zeros((2,25,5,5),int)
use=np.zeros((2,5),int)
for f in files[:8]:
    for hand in ('R','L'):
        prev=None
        for r in read(f):
            if r[5]!=hand:continue
            t,n,i=float(r[0]),int(r[3]),int(r[6])-1
            assert 0<=i<5
            use[int(n%12 in (1,3,6,8,10)),i]+=1
            if prev:
                old,p,j=prev
                d=(n-p)*(1 if hand=='R' else -1)
                if abs(d)<=12 and t-old<=.72:
                    counts[int(t-old<.043),12+d,j,i]+=1
            prev=(t,n,i)

traces=[shape(f) for f in sorted((work/'performances').glob('*.json'))]
offset=[round(float(np.median(np.concatenate([r[0][j] for r in traces[:2]]))),3) for j in range(5)]
speed=np.concatenate([r[1] for r in traces[:2]])
rate=round(float(np.percentile(speed,95)),2)
test=traces[2]
print('training',use.sum(),'transitions',counts.sum(),'wrist to key',offset,'P95 speed',rate)
print('held-out unadjusted wrist MAE',round(float(np.mean(np.abs(np.concatenate([r-offset[j] for j,r in enumerate(test[0])])))),3),'white keys')
profile=dict(transitions=counts.flatten().tolist(),usage=use.flatten().tolist(),offset=offset,travel=rate)
(work/'touch.json').write_text(json.dumps(profile,separators=(',',':'))+'\n')
