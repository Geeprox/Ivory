"""Fit a small shared pitch classifier from isolated notes. No score data."""
import os, sys, json
from pathlib import Path
os.environ.update(VECLIB_MAXIMUM_THREADS="2",OPENBLAS_NUM_THREADS="2",OMP_NUM_THREADS="2")
import numpy as np

out=Path(sys.argv[1])
rng=np.random.default_rng(2049)
samples=np.stack([np.fromfile(out/(name+".f32"),dtype="<f4").reshape(3,88,8820)
                  for name in ("studio","salamander","modelB")])
partials=np.array([1,2,3,4,5,6,7,8,10,12,.5,1/3,.25,.2,1.5,2/3])
offsets=np.array([-1,0,1])
bins=(440*2**((np.arange(88)[:,None,None]-48+offsets)/12)*partials[None,:,None]).reshape(88,-1)
# Include upper notes with a weak fundamental, sparse intervals and octaves.
def examples(n):
    index=np.arange(n)
    piano=rng.integers(0,len(samples),n)
    width=rng.choice([1,2,3,4,5,6],n,p=[.18,.24,.33,.17,.06,.02])
    root=np.where(rng.random(n)<.72,rng.integers(15,48,n),rng.integers(0,61,n))
    velocity=rng.integers(0,3,n)
    keys=np.full((n,88),False)
    x=np.zeros((n,6300),np.float32)
    for j in range(6):
        k=(root+rng.choice([0,2,3,3,4,4,5,7,7,8,9,10,11,12,12,12,14,15,16,17,19,21,24,27],n)) if j else root
        k=np.where(rng.random(n)<.25,rng.integers(0,88,n),k)
        sel=(width>j)&~keys[index,k]
        ids=index[sel]
        keys[ids,k[sel]]=True
        sounds=samples[piano[sel],np.where(rng.random(len(ids))<.6,velocity[sel],rng.integers(0,3,len(ids))),k[sel]]
        amp=np.sqrt((sounds[:,:5292]**2).mean(axis=1))
        gain=np.exp(rng.uniform(-.52,.52,len(ids)))/np.maximum(.001,amp)**.82*1.6
        loc=np.arange(x.shape[1])[None,:]-rng.integers(0,790,(len(ids),1))
        x[ids]+=np.where(loc<0,0,sounds[np.arange(len(ids))[:,None],loc])*gain[:,None]
    # Modest room reflections, output EQ, onset jitter, pitch drift and noise.
    loc=np.arange(x.shape[1])[None,:]-rng.integers(120,1600,(n,1))
    x+=np.where(loc<0,0,x[index[:,None],loc])*rng.uniform(-.39,.45,(n,1))
    x+=rng.normal(size=x.shape)*np.exp(rng.uniform(-6.5,-1.85,(n,1)))
    x=x.reshape(n,-1,4).mean(axis=2)
    start=rng.integers(-205,313,(n,1))
    width=round(11025*.112)
    take=np.arange(width)[None,:]+start
    x=np.where(take<0,0,x[index[:,None],take])
    spec=np.abs(np.fft.rfft(x*np.hanning(width),4096))[:,:2048]
    spec*=np.clip(np.arange(2048)[None,:]/180,.14,8)**rng.uniform(-.43,.55,(n,1))
    spec*=np.exp(rng.normal(scale=.085,size=spec.shape))
    loc=bins[None,:,:]*(4096/11025)*2**(rng.normal(scale=.072,size=(n,1,1))/12)
    k=np.clip(loc.astype(int),0,2046)
    mag=spec[index[:,None,None],k]*(1-(loc-k))+spec[index[:,None,None],k+1]*(loc-k)
    features=np.log1p(80*np.where(loc<2047,mag,0)/spec.max(axis=1)[:,None,None])/np.log(81)
    features=np.concatenate([features,np.broadcast_to(np.arange(88)[None,:,None]/87,(n,88,1))],axis=-1)
    return features.astype(np.float32),keys

def forward(x):
    a=np.maximum(0,x@p[0]+p[1])
    b=np.maximum(0,a@p[2]+p[3])
    y=1/(1+np.exp(-np.clip(b@p[4]+p[5],-30,30)))
    return a,b,y

def layer(i,j):
    return [rng.normal(0,np.sqrt(2/i),(i,j)).astype("f"),np.zeros(j,"f")]
p=layer(49,48)+layer(48,24)+layer(24,1)
m=[np.zeros_like(q) for q in p]
v=[q.copy() for q in m]
valid,truth=examples(384)
valid=valid.reshape(-1,49)
step=0
best=0
for epoch in range(37):
    for group in range(22):
        raw,truth_batch=examples(192)
        # Train on actual positives, confusing upper partials and random negatives.
        take=truth_batch|(rng.random(truth_batch.shape)<.05)|(raw[:,:,1:8:3].max(axis=2)>.43)
        x=raw[take]
        y=truth_batch[take].astype("f")[:,None]
        order=rng.permutation(len(x))
        for batch in range(0,len(x),384):
            ids=order[batch:batch+384]
            a,b,guess=forward(x[ids])
            dy=(guess-y[ids])/len(ids)
            db=(dy@p[4].T)*(b>0)
            da=(db@p[2].T)*(a>0)
            g=[x[ids].T@da,da.sum(0),a.T@db,db.sum(0),b.T@dy,dy.sum(0)]
            step+=1
            for j,z in enumerate(g):
                m[j]=.9*m[j]+.1*z
                v[j]=.999*v[j]+.001*z*z
                p[j]-=(.003 if epoch<25 else .0008)*m[j]/(1-.9**step)/(np.sqrt(v[j]/(1-.999**step))+1e-7)
    pred=forward(valid)[-1].reshape(-1,88)>.62
    f=2*(pred&truth).sum()/(pred.sum()+truth.sum())
    print(epoch,round(f,4),"exact",int((pred==truth).all(axis=1).sum()),flush=True)
    if f>best:
        best=f
        (out/"ear.json").write_text(json.dumps([q.T.ravel().astype(float).round(6).tolist() for q in p],separators=(",",":"))+"\n")
