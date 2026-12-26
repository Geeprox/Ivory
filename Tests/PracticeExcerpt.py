"""Export a selected single-hand passage as one short MusicXML exercise."""
import argparse
import json
from pathlib import Path
from xml.etree import ElementTree as ET

def make_excerpt(data,first,count,tempo,last,fingering):
    span=data["notes"][first:first+count]
    if len(span)!=count or len({n["left"] for n in span})!=1:
        raise ValueError("Select a single-hand passage")
    title=data["name"].split(" - ")[-1]+" · "+("左手" if span[0]["left"] else "右手")+"短句"
    start=span[0]["start"]
    unit=60/tempo/4
    onsets=[(n["start"]-start)/unit for n in span]
    grid=[round(t) for t in onsets]
    if any(abs(a-b)*unit>0.045 for a,b in zip(onsets,grid)):
        raise ValueError("Timing too far from the sixteenth-note grid")
    lengths=[b-a for a,b in zip(grid,grid[1:])]+[last]
    types={1:"16th",2:"eighth",3:"eighth",4:"quarter",6:"quarter",8:"half",12:"half",16:"whole"}
    if any(d not in types for d in lengths):raise ValueError("Unsupported note duration")
    if fingering and (len(fingering)!=count or not all(f in "12345" for f in fingering)):
        raise ValueError("Invalid exercise fingering")
    def add(node,tag,value=None,**attrs):
        child=ET.SubElement(node,tag,attrs)
        if value is not None:child.text=str(value)
        return child
    score=ET.Element("score-partwise",version="4.0")
    add(add(score,"work"),"work-title",title)
    add(add(score,"identification"),"source",f'本机录音 {start:.2f} 秒起 · 模型提取的单声部练习，节奏已整理，指法为练习建议')
    part=add(add(score,"part-list"),"score-part",id="P1")
    add(part,"part-name","钢琴")
    add(add(part,"score-instrument",id="P1-I1"),"instrument-name","Piano")
    bar=add(add(score,"part",id="P1"),"measure",number="1",implicit="yes")
    attr=add(bar,"attributes")
    add(attr,"divisions",4)
    clef=add(attr,"clef")
    left=span[0]["left"]
    add(clef,"sign","F" if left else "G")
    add(clef,"line",4 if left else 2)
    add(bar,"sound",tempo=str(tempo))
    for i,(n,d) in enumerate(zip(span,lengths)):
        key=n["pitch"]
        note=add(bar,"note")
        pitch=add(note,"pitch")
        add(pitch,"step","CCDDEFFGGAAB"[key%12])
        if key%12 in (1,3,6,8,10):add(pitch,"alter",1)
        add(pitch,"octave",key//12-1)
        add(note,"duration",d)
        add(note,"type",types[d])
        if d in (3,6,12):add(note,"dot")
        add(add(add(note,"notations"),"technical"),"fingering",fingering[i] if fingering else n["finger"])
    ET.indent(score,space="  ")
    return ET.tostring(score,encoding="utf-8",xml_declaration=True)+b"\n"

if __name__=="__main__":
    p=argparse.ArgumentParser(description=__doc__)
    p.add_argument("input",type=Path)
    p.add_argument("first",type=int)
    p.add_argument("count",type=int)
    p.add_argument("tempo",type=float)
    p.add_argument("last",type=int,help="final duration in sixteenth notes")
    p.add_argument("output",type=Path)
    p.add_argument("--fingering")
    args=p.parse_args()
    result=make_excerpt(json.loads(args.input.read_text()),args.first,args.count,args.tempo,args.last,args.fingering)
    with args.output.open("xb") as out:out.write(result)
