"""Compare frozen runs. Same pitch and one-to-one onset pairs only, never pitch classes."""
from pathlib import Path
import hashlib,json,sys
folder=Path(sys.argv[1])
def rows(name):
    return sorted(json.loads((folder/(name+".json")).read_text()))
def pair(line,ref,window):
    # Earliest feasible pair is maximum cardinality for a fixed onset tolerance.
    used=set()
    hits=set()
    for i,note in enumerate(line):
        for j,target in enumerate(ref):
            if target[0]>=note[0]+window:break
            if j not in used and note[2]==target[2] and abs(note[0]-target[0])<window:
                used.add(j)
                hits.add(i)
                break
    return hits
def compare(x,r,voice):
    hit=pair(x,r,.11)
    near=pair(x,r,.05)
    vocal=pair(x,voice,.095)
    late=set(i for i,n in enumerate(x) if n[0]>=200)
    print("events",len(x),"piano 110/50 ms",len(hit),len(near),"unmatched",len(x)-len(hit),
          "vocal",len(vocal),"no reference",len(vocal-hit),"ending",len(hit&late),"/",len(late))
    print("10 s bins",[(len(ids&hit),len(ids)) for ids in
        ({i for i,n in enumerate(x) if t<=n[0]<t+10} for t in range(40,230,10))])
    return len(hit)
if __name__=="__main__":
    r=rows("reference")
    voice=rows("voice")
    a=rows("original")
    b=rows("line")
    flagged=[x for x in a if x[6]]
    def retained(line):
        kept=pair(line,flagged,.075)
        print("Kept from",len(flagged),"previously flagged",len(kept),"corroborated",len(kept & pair(line,r,.11)))
    print("Reference snapshot",hashlib.sha256((folder/"comparison.mid").read_bytes()).hexdigest())
    old=compare(a,r,voice)
    new=compare(b,r,voice)
    retained(b)
    print("Before teaching adjustments")
    compare([[n[0],n[1],n[7]] for n in b],r,voice)
    if (folder/"selected.json").exists():
        indices=rows("selected")
        assert indices and len(indices)==len(set(indices))
        selected=[b[i] for i in indices]
        print("Repeated phrases")
        selected_hits=compare(selected,r,voice)
        retained(selected)
        print("Repeated before teaching adjustments")
        compare([[n[0],n[1],n[7]] for n in selected],r,voice)
        if selected_hits/len(selected)<=new/len(b):sys.exit("Repetition did not improve agreement")
    print("Unchanged",len(pair(b,a,.075)))
    if new<=old or new/len(b)<=old/len(a):sys.exit("Agreement did not improve on both measures")
