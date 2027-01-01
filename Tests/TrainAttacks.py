"""Fit the score-blind temporal classifier from the live Swift feature extractor."""
import json
import sys
from pathlib import Path
import numpy as np

out=Path(sys.argv[1])
rows=np.fromfile(out/"onsets.f32",dtype="<f4").reshape(-1,117)
rng=np.random.default_rng(92841)
test=rows[:,0]==1
valid=rows[test,2:]
truth=rows[test,1:2]
x=rows[~test,2:]
y=rows[~test,1:2]
del rows
print("Attack frames",len(x),int(y.sum()),"unseen drills",len(valid),int(truth.sum()),flush=True)

def layer(i,j):
    return [rng.normal(0,np.sqrt(2/i),(i,j)).astype("f"),np.zeros(j,"f")]

p=layer(115,64)+layer(64,24)+layer(24,1)
m=[np.zeros_like(q) for q in p]
v=[q.copy() for q in m]

def forward(features):
    a=np.maximum(0,features@p[0]+p[1])
    b=np.maximum(0,a@p[2]+p[3])
    return a,b,1/(1+np.exp(-np.clip(b@p[4]+p[5],-30,30)))

best=np.inf
step=0
for epoch in range(26):
    order=rng.permutation(len(x))
    for start in range(0,len(x),768):
        ids=order[start:start+768]
        inputs=x[ids]
        a,b,prob=forward(inputs)
        dy=(prob-y[ids])/len(ids)
        db=(dy@p[4].T)*(b>0)
        da=(db@p[2].T)*(a>0)
        g=[inputs.T@da,da.sum(0),a.T@db,db.sum(0),b.T@dy,dy.sum(0)]
        step+=1
        for j,z in enumerate(g):
            m[j]=.9*m[j]+.1*z
            v[j]=.999*v[j]+.001*z*z
            p[j]-=(.0025 if epoch<18 else .0006)*m[j]/(1-.9**step)/(np.sqrt(v[j]/(1-.999**step))+1e-7)
    prob=forward(valid)[-1]
    loss=-np.log(np.where(truth,prob,1-prob).clip(1e-7,1)).mean()
    positive=prob>.85
    print("Epoch",epoch,"validation",round(float(loss),6),"FP",int((positive*(1-truth)).sum()),
          "FN",int((~positive*truth).sum()),flush=True)
    if loss<best:
        best=loss
        data=[q.T.ravel().astype(float).round(6).tolist() for q in p]
        (out/"attacks.json").write_text(json.dumps(data,separators=(",",":"),allow_nan=False)+"\n")
if not np.isfinite(best):
    raise RuntimeError("No finite validation result")
