"""Reduce an existing local MELODY + PIANO score for two physical hands.

An option only keeps, omits or octave-folds a written key at its own attack.
There is no chord dictionary, inferred backing pattern or generated doubling.
"""
from bisect import bisect_left
from itertools import product
import numpy as np
if __name__=="__main__":
    import sys
    from pathlib import Path
    sys.path.insert(0,str(Path(__file__).resolve().parent))
import ScoreMatch as sm


def pedals(ref, shift, end):
    """Keep recorded pedal boundaries, coalesce contact bounce and close a dangling down."""
    spans=[]
    start=None
    for stamp,down in ref.damper:
        t=max(0.,stamp+shift)
        if down and start is None:
            start=t
        if not down and start is not None:
            spans.append((start,t))
            start=None
    # Some sources contain only pedal-down messages near the start.
    # Closing that at EOF would sustain a whole performance. With no
    # complete cycle, let PedalPlan infer changes from the two hands.
    # Keep an ordinary final pedal and any explicitly recorded long hold.
    if start is not None and (spans or end-start<=8):
        spans.append((start,end))
    kept=[]
    for a,b in spans:
        b=min(end,b)
        if b-a<.105:continue
        if kept and a-kept[-1][0]<.038:
            kept.pop()
        else:
            kept.append((a,True))
        kept.append((b,False))
    return kept


def rows(ref, shift, melody):
    """Plan the treble inside voice before fixing the left-hand ceiling.
    A single right-hand attack has exactly one melody note, always on top.
    """
    starts=[n[0] for n in melody]
    added={}
    strokes=[]
    for chord in sm.chords(ref.piano,.042):
        t=max(0.,chord[0][0]+shift)
        i=bisect_left(starts,t-.042)
        match=i<len(starts) and abs(starts[i]-t)<.042
        if match:t=starts[i]
        keys={k:(t,max(t+.065,b+shift),k,v) for a,b,k,v in chord}
        if match:
            high=melody[i][2]
            keys.pop(high,None)
            if i not in added:
                # Retain a written high third/sixth in the melody hand when
                # the low anchor makes the original left-hand span impossible.
                extra=[]
                for p in sorted(keys,reverse=True):
                    if not 3<=high-p<=10 or (extra and extra[-1][2]-p<3):continue
                    if len(extra)==2 or (extra and high-p>9):break
                    if p<58 or p-min(keys)<8:continue
                    extra.append(keys.pop(p))
                if extra:added[i]=extra
        if keys:strokes.append((t,sorted(keys.values(),key=lambda n:n[2])))
    right=[]
    grips=[]
    for i,(a,b,k,v) in enumerate(melody):
        right.append((a,b,k,v))
        for _,end,p,w in added.get(i,[]):
            right.append((a,min(end,b),p,min(v-21,round(45+(w-72)*.19))))
        # The wrist still occupies the full grip while the upper voice
        # sustains, even if a lower finger has already released.
        grips.append((a,b,min([k]+[n[2] for n in added.get(i,[])])))
    right.sort()
    prepared=[]
    for t,keys in strokes:
        j=bisect_left(starts,t-.05)
        near=grips[max(0,j-1):bisect_left(starts,t+.25)]
        ceiling=min((p for a,b,p in near if b>t-.05),default=82)
        prepared.append((t,keys,ceiling))
    return right,prepared


def options(keys,ceiling):
    # Bound enumeration on dense / malformed imported tracks.
    if len(keys)>5:keys=keys[:2]+keys[-3:]
    choices=[]
    for t,end,p,v in keys:
        pitches=[p]
        if p>=55:pitches.append(p-12)
        if p>=68:pitches.append(p-24)
        choices.append([None]+[q for q in pitches if 29<=q<=min(70,ceiling-6)])
    candidates={}
    for pitches in product(*choices):
        notes=sorted((q,i) for i,q in enumerate(pitches) if q is not None)
        if not notes or len(notes)>3:continue
        lo,hi=notes[0][0],notes[-1][0]
        if hi-lo>(10 if len(notes)==3 else 12):continue
        if any(b-a<(5 if a<45 else 2) for (a,_),(b,_) in zip(notes,notes[1:])):continue
        # Do not invert the written bass when compressing an open chord.
        if notes[0][1]!=0 and keys[0][2]<55:continue
        if lo<keys[0][2] and len(notes)>1 and notes[0][1]!=0:continue
        score=0.
        seen=set()
        result=[]
        for q,i in notes:
            t,b,p,v=keys[i]
            score+= (8.0 if i==0 else 4.9) if q%12 not in seen else 1.0
            if i==0 and p<51:score+=4
            score-=abs(q-p)/12*(2.35 if i==0 else 1.55)
            score-=max(0,ceiling-q-32)*.035
            result.append((t,b,q,v))
            seen.add(q%12)
        score-=max(0,hi-lo-8)*.29+max(0,9-(ceiling-hi))*.38
        score-=max(0,hi-63)*.15
        signature=tuple(q for q,_ in notes)
        if signature not in candidates or score>candidates[signature][0]:
            candidates[signature]=(score,result)
    return list(candidates.values())


def route(strokes):
    """Find a continuous path, pricing the approach AND exit of each grip.
    A jump may justify folding an upper arpeggio tone; do not octave-fold
    every note in isolation, or turn repeated patterns into octave tremolos.
    """
    states=[(0.,(),None)]
    for t,keys,ceiling in strokes:
        proposals={}
        for score,v,last in states:
            # Even a wholly unreachable stroke must leave a viable path.
            key=v if v and t-v[0]<.72 else ()
            if key not in proposals or score>proposals[key][0]:
                proposals[key]=(score,last)
        # The same next grip shares all future costs.
        result=dict(proposals)
        for gain,notes in options(keys,ceiling):
            lo,hi=notes[0][2],notes[-1][2]
            best=None
            for score,v,last in states:
                cost=0.
                if v:
                    old_t,low,high=v
                    dt=t-old_t
                    if dt<.115:continue
                    dist=max(abs(lo-low),abs(hi-high))
                    # A new palm needs less travel if both gestures fit
                    # one position. Allow more time on wider note values.
                    span=max(hi,high)-min(lo,low)
                    if dt<.50:
                        cost+=max(0,span-9)**2*.055*(.32/dt)
                        cost+=max(0,dist-5-dt*34)**2*.4
                        if hi==high and lo==low and dt<.26:cost+=1.75
                    if dt<.72:cost+=max(0,dist-5)*.055
                value=score+gain-cost
                if best is None or value>best[0]:best=(value,(notes,last))
            if best is not None:
                v=(t,lo,hi)
                if v not in result or best[0]>result[v][0]:result[v]=best
        states=sorted(((score,v,last) for v,(score,last) in result.items()),
                      key=lambda row:-row[0])[:14]
    path=[]
    node=states[0][2]
    while node is not None:
        path.append(node[0])
        node=node[1]
    return path[::-1]


def perform(ref,shift,pcm=None):
    line,_=sm.voices(ref,shift,pcm)
    if not line or not ref.piano:return line,[]
    melody=sm.phrase_touch(line,True)
    right,parts=rows(ref,shift,melody)
    path=route(parts)
    times=[n[0] for n in right]
    base=float(np.median([v for _,_,_,v in ref.piano]))
    lower=[]
    for i,group in enumerate(path):
        start=group[0][0]
        stop=path[i+1][0][0]-.028 if i+1<len(path) else start+3
        for a,b,k,w in right[bisect_left(times,start+.18):bisect_left(times,stop+.06)]:
            if k-group[-1][2]<6:
                stop=min(stop,a-.045)
                break
        for j,(a,b,p,v) in enumerate(group):
            anchor=j==0 and (p<50 or b-a>.82)
            velocity= (60 if anchor else 51 if j==0 else 44)+(v-base)*.33
            if len(group)>1 and j==0:velocity-=2
            if j>0 and len(group)>2:velocity-=2
            lower.append((a,min(b,stop),p,max(32,min(73,round(velocity)))))
    return right,lower


def reduce_score(ref,shift,pcm=None):
    right,left=perform(ref,shift,pcm)
    if not left:
        return sm.encode(ref,shift,sm.perform(ref,shift,pcm))
    end=max(n[1] for n in right+left)
    return sm.encode(ref,shift,[right,left],pedal=pedals(ref,shift,end+.85))

if __name__=="__main__":
    # Only the selected score enters here, including scores inside the user's
    # own archive. No recording, reference lookup, inference or temporary MIDI.
    ref=sm.Reference(sys.stdin.buffer.read(2_000_001))
    if ref.session or not ref.theme or not ref.piano:sys.exit(2)
    sys.stdout.buffer.write(reduce_score(ref,0.0))
