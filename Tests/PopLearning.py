"""Offline pop interpretation training. No download, score output or pitch targets."""
import hashlib
import json
from pathlib import Path
import struct
import subprocess
import sys
import unicodedata
from zipfile import ZipFile

import numpy as np
import torch
from torch import nn

sys.path.insert(0, str(Path("script").resolve()))
from PersonalScores import LIMIT, number

work, archive = map(Path, sys.argv[1:])
WIDTH = 96
TARGETS = 5
SEED = 3217


def split():
    def norm(s):
        return "".join(c for c in unicodedata.normalize("NFKC", s).casefold() if c.isalnum())
    rows = [line.split("\t") for line in Path("Resources/POP909.tsv").read_text().splitlines()]
    # Withhold the entire credited artist of each listening example, even
    # in collaborations, plus title matches in other artists' catalogues.
    demo = [row for row in rows if row[0] in ("516", "751", "761")]
    assert len(demo)==3
    singers = {norm(s) for _,_,s in demo}
    titles = {norm(t) for _,t,_ in demo}
    train, test = set(), set()
    held = set()
    for key,title,artist in rows:
        name = norm(artist)
        if norm(title) in titles or any(s in name for s in singers):
            continue
        if int(hashlib.sha256(name.encode()).hexdigest()[:8],16)%5 == 0:
            held.add(norm(title))
            test.add(key)
        else:
            train.add(key)
    train -= {k for k,t,_ in rows if norm(t) in held}
    for col in (1,2):
        assert not ({norm(r[col]) for r in rows if r[0] in train} &
                    {norm(r[col]) for r in rows if r[0] in test})
    return train,test


def read(stream, n):
    data=stream.read(n)
    if len(data)!=n:
        raise ValueError("The local feature extractor stopped")
    return data


def examples():
    train,test = split()
    batches=[[],[]]
    with ZipFile(archive) as z, subprocess.Popen([work/"PopExamples"],stdin=subprocess.PIPE,
                                                stdout=subprocess.PIPE) as proc:
        try:
            files={}
            for entry in z.infolist():
                key=number(entry.filename)
                if not key or key not in train|test:
                    continue
                if key in files or not 14 < entry.file_size <= LIMIT:
                    raise ValueError("Check for duplicate or oversized inputs")
                files[key]=entry
            if len(files)!=len(train|test):
                raise ValueError("Expected the full local collection")
            seen=set()
            for key in sorted(files):
                raw=z.read(files[key])
                digest=hashlib.sha256(raw).digest()
                if digest in seen:
                    continue
                seen.add(digest)
                proc.stdin.write(struct.pack(">I",len(raw))+raw)
                proc.stdin.flush()
                count,=struct.unpack(">I",read(proc.stdout,4))
                if count:
                    rows=np.frombuffer(read(proc.stdout,4*count),dtype="<f4").reshape(-1,WIDTH+TARGETS)
                    batches[int(key in test)].append(rows)
        finally:
            proc.stdin.close()
            proc.stdout.close()
    assert proc.returncode==0
    return batches


def stats(blocks):
    rows=np.concatenate(blocks)
    return dict(songs=len(blocks),notes=len(rows),bridge=int(rows[:,0].sum()),
                gates=int((rows[:,WIDTH+2]>=0).sum()),chordNotes=int((rows[:,10]>0).sum()),
                pedalled=int(rows[:,1].sum()))


def learn():
    torch.set_num_threads(1)
    torch.manual_seed(SEED)
    train,test=examples()
    metadata=dict(version=2,width=WIDTH,train=stats(train),heldOut=stats(test))
    print(metadata,flush=True)
    assert len(train)>500 and len(test)>80
    x,y=torch.from_numpy(np.concatenate(train)).split([WIDTH,TARGETS],1)
    a,b=torch.from_numpy(np.concatenate(test)).split([WIDTH,TARGETS],1)
    del train,test
    # The same nonlinear filters scan each dilated window without padding
    # across lanes. Gate and chord losses use only observable transitions.
    network=nn.Sequential(nn.Linear(WIDTH,48),nn.Tanh(),nn.Linear(48,24),nn.Tanh(),nn.Linear(24,TARGETS))
    optimizer=torch.optim.AdamW(network.parameters(),lr=0.004,weight_decay=0.008)
    for epoch in range(20):
        if epoch in (14,18):
            optimizer.param_groups[0]["lr"]*=0.35
        for idx in torch.randperm(len(x)).split(4096):
            features=x[idx]
            pred=network(features)
            actual=y[idx]
            loss=(pred-actual).square()
            objective=(loss[:,:2].mean()+loss[:,2].masked_fill(actual[:,2]<0,0).mean()+
                       0.34*loss[:,3].mean()+0.40*loss[:,4].masked_fill(features[:,10]==0,0).mean())
            optimizer.zero_grad(set_to_none=True)
            objective.backward()
            optimizer.step()
        if (epoch+1)%5==0:
            print("Epoch",epoch+1,flush=True)
    def error(pred):
        residual=(pred-b).square()
        scores=[residual[:,k].mean().sqrt()*16 for k in range(2)]
        scores.append(residual[b[:,2]>=0,2].mean().sqrt())
        scores.append(residual[:,3].mean().sqrt()*16)
        scores.append(residual[a[:,10]>0,4].mean().sqrt()*16)
        return [round(float(t),5) for t in scores]
    with torch.no_grad():
        # A context-free but role-specific mean is the comparison.
        base=torch.zeros_like(b)
        for role in (0,1):
            part=y[x[:,0]==role]
            base[a[:,0]==role,:2]=part[:,:2].mean(0)
            base[a[:,0]==role,2]=part[part[:,2]>=0,2].mean()
            base[a[:,0]==role,3]=part[:,3].mean()
            base[a[:,0]==role,4]=part[x[x[:,0]==role,10]>0,4].mean()
        metadata["meanRMSE"]=error(base)
        for layer in (network[0],network[2],network[4]):
            for p in layer.parameters():
                p.copy_(torch.tensor(p.double().numpy().round(7),dtype=p.dtype))
        prediction=network(a)
        metadata["heldOutRMSE"]=error(prediction)
        # V1 used the same artist split and the unchanged first 24 inputs.
        # Compare the three common targets only. No validation examples
        # influence the weights, stopping rule or the normalization.
        old=subprocess.run(["git","show","8cd9d51929bb5c59dae5fa0bb65a28f6a0a1bdec:Resources/PopTouch.json"],
                           capture_output=True)
        if old.returncode==0:
            model=json.loads(old.stdout)
            def apply(rows,name):
                layer=torch.tensor(model[name])
                return rows@layer[:,:-1].T+layer[:,-1]
            prev=apply(apply(a[:,:24],"hidden").tanh(),"output")
            metadata["previousRMSE"]=error(torch.cat([prev,base[:,3:]],dim=1))[:3]
        print(metadata,flush=True)
        if not all(m<n for m,n in zip(metadata["heldOutRMSE"],metadata["meanRMSE"])):
            raise RuntimeError("The held-out test did not beat the role baseline")
        def layer(l):
            return np.column_stack((l.weight.numpy(),l.bias.numpy())).astype(float).round(7).tolist()
        metadata.update(hidden=layer(network[0]),context=layer(network[2]),output=layer(network[4]))
        output=work/"PopTouch.json"
        output.write_text(json.dumps(metadata,allow_nan=False,separators=(",",":"))+"\n")
        probe=torch.rand((128,WIDTH))*2-1
        expected=network(probe)
        expected[:,2].clamp_(0,1)
        expected*=torch.tensor([16,16,1,16,16])
        result=subprocess.check_output([work/"PopExamples","--check",output],
                                       input=json.dumps(probe.tolist()).encode())
        delta=np.max(np.abs(np.asarray(json.loads(result))-expected.numpy()))
        if not delta<0.0001:
            raise RuntimeError("Exported Swift predictions differ from the trainer")
        print("PASS Swift/Torch max absolute error",delta,flush=True)


if __name__=="__main__":
    learn()
