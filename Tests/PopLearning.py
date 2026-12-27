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
WIDTH = 24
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
                    rows=np.frombuffer(read(proc.stdout,4*count),dtype="<f4").reshape(-1,WIDTH+3)
                    batches[int(key in test)].append(rows)
        finally:
            proc.stdin.close()
            proc.stdout.close()
    assert proc.returncode==0
    return batches


def stats(blocks):
    rows=np.concatenate(blocks)
    return dict(songs=len(blocks),notes=len(rows),bridge=int(rows[:,0].sum()),
                gates=int((rows[:,-1]>=0).sum()),pedalled=int(rows[:,1].sum()))


def learn():
    torch.set_num_threads(1)
    torch.manual_seed(SEED)
    train,test=examples()
    metadata=dict(version=1,width=WIDTH,train=stats(train),heldOut=stats(test))
    print(metadata,flush=True)
    assert len(train)>500 and len(test)>80
    x,y=torch.from_numpy(np.concatenate(train)).split([WIDTH,3],1)
    a,b=torch.from_numpy(np.concatenate(test)).split([WIDTH,3],1)
    del train,test
    # Separate heads estimate note emphasis, phrase envelope and key gate.
    # A gate is undefined at the end of a line and across a long rest.
    network=nn.Sequential(nn.Linear(WIDTH,24),nn.Tanh(),nn.Linear(24,3))
    optimizer=torch.optim.AdamW(network.parameters(),lr=0.006,weight_decay=0.008)
    for epoch in range(16):
        if epoch==12:
            optimizer.param_groups[0]["lr"]=0.002
        for idx in torch.randperm(len(x)).split(4096):
            pred=network(x[idx])
            actual=y[idx]
            loss=(pred-actual).square()
            objective=loss[:,:2].mean()+loss[:,2].masked_fill(actual[:,2]<0,0).mean()
            optimizer.zero_grad(set_to_none=True)
            objective.backward()
            optimizer.step()
    def error(pred):
        residual=(pred-b).square()
        scores=[residual[:,k].mean().sqrt()*16 for k in range(2)]
        scores.append(residual[b[:,2]>=0,2].mean().sqrt())
        return [round(float(t),5) for t in scores]
    with torch.no_grad():
        # A context-free but role-specific mean is the comparison.
        base=torch.zeros_like(b)
        for role in (0,1):
            part=y[x[:,0]==role]
            base[a[:,0]==role,:2]=part[:,:2].mean(0)
            base[a[:,0]==role,2]=part[part[:,2]>=0,2].mean()
        metadata["meanRMSE"]=error(base)
        metadata["heldOutRMSE"]=error(network(a))
        print(metadata,flush=True)
        if not all(m<n for m,n in zip(metadata["heldOutRMSE"],metadata["meanRMSE"])):
            raise RuntimeError("The held-out test did not beat the role baseline")
        def layer(l):
            return np.column_stack((l.weight.numpy(),l.bias.numpy())).astype(float).round(7).tolist()
        metadata.update(hidden=layer(network[0]),output=layer(network[2]))
        (work/"PopTouch.json").write_text(json.dumps(metadata,allow_nan=False,separators=(",",":"))+"\n")


if __name__=="__main__":
    learn()
