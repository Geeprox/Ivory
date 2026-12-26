"""Regenerate searchable metadata only. No scores, audio or MIDI are requested."""
import hashlib,io,subprocess,zipfile
from pathlib import Path
from xml.etree import ElementTree as XML

url="https://raw.githubusercontent.com/music-x-lab/POP909-Dataset/master/POP909/index.xlsx"
data=subprocess.check_output(["curl","-fsS","--max-filesize","2097152","--max-time","35",url])
with zipfile.ZipFile(io.BytesIO(data)) as z:
    rows=XML.fromstring(z.read("xl/worksheets/sheet1.xml")).find("{*}sheetData")
    strings=["".join(t.itertext()) for t in XML.fromstring(z.read("xl/sharedStrings.xml"))] if "xl/sharedStrings.xml" in z.namelist() else []
    def fields(row):
        return [" ".join((strings[int(k.findtext("{*}v"))] if k.get("t")=="s" else "".join(k.itertext())).split()) for k in row[:3]]
    assert len(rows)==910 and fields(rows[0])==["song_id","name","artist"]
    songs=[fields(row) for row in rows[1:]]
    assert all(len(s)==3 and all(s) and s[0]==f"{i:03}" for i,s in enumerate(songs,1))
license=Path("SheetMusic/POP909/LICENSE").read_text()
Path("Resources/POP909.tsv").write_text("".join("\t".join(s)+"\n" for s in songs))
Path("Resources/POP909-Source.txt").write_text(
    "POP909 · Music X Lab\n"+url+"\nindex.xlsx SHA256 "+hashlib.sha256(data).hexdigest()+
    "\nTitle, artist and identifier metadata only. Regenerate with --pop-index.\n"
    "This notice does not grant rights to the underlying songs or arrangements.\n\n"+license)
print(len(songs),"catalog entries")
