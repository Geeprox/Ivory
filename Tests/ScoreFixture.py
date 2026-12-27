"""Known two-staff notation with a higher vocal part, in both containers."""
from pathlib import Path
from zipfile import ZipFile, ZIP_DEFLATED
import sys
import struct, plistlib
base=Path(sys.argv[1])

def garage_fixture():
    directory=base/"direct"/"Bridge.band"/"Alternatives"/"000"
    directory.mkdir(parents=True,exist_ok=True)
    (directory/"MetaData.plist").write_bytes(plistlib.dumps(dict(
        SongSignatureNumerator=4,SongSignatureDenominator=4,BeatsPerMinute=120.0)))
    def chunk(kind,group,body,version=1,identifier=0):
        return struct.pack("<4sHIIIIHIQ",kind[::-1],version,group,4,identifier,0,2,0,len(body))+body
    def row(*words):
        return struct.pack("<IIII",*words)
    end=row(241,0x3fffffff,0,0)
    chunks=chunk(b"Song",0,b"",6)
    chunks+=chunk(b"EvSq",3,row(96,39360,0,127)+row(600000,0x88400000,0,0)+end)
    label=b"Grand Piano"
    for number,shift in enumerate([0,960],1):
        body=bytearray(297+len(label))
        struct.pack_into("<I",body,8,number)
        struct.pack_into("<H",body,16,len(label))
        body[18:18+len(label)]=label
        struct.pack_into("<I",body,len(body)-67,65535)
        struct.pack_into("<i",body,len(body)-55,shift)
        chunks+=chunk(b"MSeq",23,body,5)+chunk(b"Trak",23,b"",6)
        event=row(144,38400,73<<24,60)+row(0,0x89000000,0,480)
        pedals=row(176,38500,127<<24,64)+row(176,39120,0,64)
        chunks+=chunk(b"EvSq",23,event+pedals+end,1,number)
    (directory/"ProjectData").write_bytes(struct.pack("<I12xQ",0xabc04723,len(chunks))+chunks)
garage_fixture()
part='''<score-partwise version="4.0"><work><work-title>溪流</work-title></work>
<part-list><score-part id="S"><part-name>Voice</part-name></score-part>
<score-part id="P"><part-name>Piano</part-name></score-part></part-list>
<part id="S"><measure number="1"><barline location="left"><repeat direction="forward"/></barline>
<note><pitch><step>G</step><octave>5</octave></pitch><duration>2</duration></note></measure>
<measure number="2"><note><rest/><duration>2</duration></note><barline><repeat direction="backward"/></barline></measure></part>
<part id="P"><measure number="1"><attributes><divisions>4</divisions><time><beats>2</beats><beat-type>4</beat-type></time><staves>2</staves></attributes>
<direction><sound tempo="60" damper-pedal="yes"/></direction>
<note><pitch><step>D</step><alter>-1</alter><octave>4</octave></pitch><duration>4</duration><staff>1</staff><notations><technical><fingering>2</fingering></technical></notations></note>
<note><chord/><pitch><step>F</step><octave>4</octave></pitch><duration>4</duration><staff>1</staff></note>
<note><pitch><step>E</step><octave>4</octave></pitch><duration>4</duration><tie type="start"/><staff>1</staff></note>
<backup><duration>8</duration></backup>
<note><pitch><step>G</step><octave>4</octave></pitch><duration>8</duration><voice>5</voice><staff>2</staff></note>
</measure><measure number="2"><direction><sound tempo="120" damper-pedal="no"/></direction>
<note><pitch><step>E</step><octave>4</octave></pitch><duration>4</duration><tie type="stop"/><staff>1</staff></note>
<note><pitch><step>D</step><octave>4</octave></pitch><duration>4</duration><staff>1</staff></note>
</measure></part></score-partwise>'''
(base/'fixture.musicxml').write_text(part,encoding="utf-8")
with ZipFile(base/'fixture.mxl','w',ZIP_DEFLATED) as z:
    z.writestr('preview.xml','<wrong/>')
    z.writestr('META-INF/container.xml','<container xmlns="urn:oasis:names:tc:opendocument:xmlns:container"><rootfiles><rootfile full-path="scores/练习.xml" media-type="application/vnd.recordare.musicxml+xml"/></rootfiles></container>')
    z.writestr('scores/练习.xml',part)

# One isolated middle C. Test that archives are indexed by filename and
# decoded in memory without extracting anything or trusting relative paths.
event=bytes.fromhex("00903c508360803c0000ff2f00")
single=b"MThd"+bytes.fromhex("000000060000000101e0")+b"MTrk"+len(event).to_bytes(4,"big")+event
(base/"single.mid").write_bytes(single)

# A single-key timing probe. Each cycle occupies 127 ticks, which does
# not align with a 10 ms grid. Switch tempo halfway through the run.
probe=bytearray()
for i in range(2000):
    if i==1000:
        probe+=b"\0\xff\x51\x03"+(625000).to_bytes(3,"big")
    probe+=bytes([0,0x90,60,127 if i%2 else 45,0,0xb0,64,127,61,0x80,60,0,66,0xb0,64,0])
probe+=b"\0\xff\x2f\0"
(base/"clock-probe.mid").write_bytes(single[:18]+len(probe).to_bytes(4,"big")+probe)

# Identical timing and two fixed keys keep the selection check independent
# of any actual song. A "corrected" short excerpt must lose to the full take.
def repeated_keys(labels, count):
    def track(label, key):
        data=b"\0\xff\x03"+bytes([len(label)])+label+b"\0\xc0\0"
        data+=event[:-4].replace(b"\x3c",bytes([key]))*count+event[-4:]
        return b"MTrk"+len(data).to_bytes(4,"big")+data
    return b"MThd"+bytes.fromhex("000000060001000201e0")+track(labels[0],60)+track(labels[1],48)

quality=base/"quality"
(quality/"POP909").mkdir(parents=True,exist_ok=True)
(quality/"POP909/001.mid").write_bytes(repeated_keys([b"MELODY",b"PIANO"],16))
hands=[b"Ivory Score Harmony RH",b"Ivory Score Harmony LH"]
(quality/"123我爱你-和声版.mid").write_bytes(repeated_keys(hands,16))
(quality/"123我爱你-校订版.mid").write_bytes(repeated_keys(hands,4))

# The recording finder tests use silence and an isolated middle C.
import wave, json, hashlib
songs=base/"local-music"
songs.mkdir(exist_ok=True)
source=songs/"歌手 - 松林.wav"
with wave.open(str(source),"wb") as f:
    f.setparams((1,2,8000,0,"NONE",""))
    f.writeframes(bytes(8000*5*2))
(songs/"invalid.mp3").write_bytes(b"invalid")
(songs/"protected.ncm").write_bytes(b"not an input")
jobs=base/"personal-jobs"
for number in range(6):
    uid="5329d9c4-0def-48d0-ab88-aea33089421"+str(number)
    folder=jobs/uid
    folder.mkdir(exist_ok=True,parents=True)
    audio=folder/"original.wav"
    if number==4:
        if not audio.is_symlink():audio.symlink_to(source)
    else:audio.write_bytes(source.read_bytes())
    original={"bytes":audio.stat().st_size+(number==2),"filename":"../original.wav" if number==3 else "original.wav",
              "sha256":hashlib.sha256(audio.read_bytes()).hexdigest()}
    state={"id":uid,"state":"failed" if number==1 else "ready","simulated":number==5,
           "title":"01. 歌手 - 山路.flac","media":{"original":original}}
    (folder/"state.json").write_text(json.dumps(state))
track=b"Ivory Melody RH"
voice=b"\x00\xff\x03"+bytes([len(track)])+track+event
(base/"single-cover.mid").write_bytes(single[:18]+len(voice).to_bytes(4,"big")+voice)
with ZipFile(base/"POP909-fixture.zip","w",ZIP_DEFLATED) as z:
    z.writestr("test/POP909/063/063.mid",single)
    z.writestr("test/POP909/194/194.mid",single)
    z.writestr("test/POP909/194/194-v2.mid",single)
    z.writestr("../791/791.mid",single)
    z.writestr("test/POP909/123/516.mid",single)
with ZipFile(base/"exported.zip","w",ZIP_DEFLATED) as z:
    z.writestr("POP909_001_001.mid",single)
    z.writestr("POP909_791_063.mid",single)
    z.writestr("194/POP909_751_751.mid",single)
(base/"POP909_001_001.mid").write_bytes(single)

# Each member plays the same isolated test note. Its track name independently
# identifies the member so a wrong result can't pass by returning UI metadata.
with ZipFile(base/"catalog-test.zip","w",ZIP_DEFLATED) as z:
    for number in range(1,910):
        code=f"{number:03d}"
        name=b"Piano QA "+code.encode()
        track=b"\x00\xff\x03"+bytes([len(name)])+name+event
        z.writestr(f"test/POP909/{code}/{code}.mid",single[:18]+len(track).to_bytes(4,"big")+track)

with ZipFile(base/"library.zip","w",ZIP_DEFLATED) as z:
    z.writestr("钢琴/山路.mid",single)
    z.writestr("钢琴/双手试奏.mxl",(base/"fixture.mxl").read_bytes())
    z.writestr("钢琴/双手试奏.musicxml",(base/"fixture.musicxml").read_bytes())
    z.writestr("钢琴/失败.mid",b"bad")
    z.writestr("../越界.mid",single)
    z.writestr("__MACOSX/影子.mid",single)
