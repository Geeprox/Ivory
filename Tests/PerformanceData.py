"""Test-only numeric data from PianoVAM. No recordings, images or executable code.
Kim, Park, Bae, Kim, Kwon, Lerch & Nam. PianoVAM, ISMIR 2025. CC BY-NC 4.0.
https://huggingface.co/datasets/PianoVAM/PianoVAM_v1
"""
from pathlib import Path
import subprocess,hashlib,sys,concurrent.futures
DATA = [
 [
  "Fingering_GT/2024-02-15_20-07-54.tsv",
  6023,
  "0edfa3764c190949adb60b3081857a86accf636a"
 ],
 [
  "Fingering_GT/2024-02-15_21-40-43.tsv",
  6068,
  "1c209baf6456bafb9f59bbaad5308117ea1138ac"
 ],
 [
  "Fingering_GT/2024-02-15_21-57-38.tsv",
  6014,
  "945792208cbce1af661903242e9d60ba9546a3e1"
 ],
 [
  "Fingering_GT/2024-02-17_21-44-37.tsv",
  6056,
  "351d2a7728c26dc5272ab5f032116c95941f2904"
 ],
 [
  "Fingering_GT/2024-02-17_22-33-45.tsv",
  12054,
  "dbf89d694a4cd14adc396f713a010f55b94b64f2"
 ],
 [
  "Fingering_GT/2024-02-22_11-58-09.tsv",
  6057,
  "23919dec7d357440ef5e47990cc66fe1b4b11fe8"
 ],
 [
  "Fingering_GT/2024-03-11_22-23-29.tsv",
  5956,
  "ad2c68b7558a9aeeb1286792b17d9825c2a99133"
 ],
 [
  "Fingering_GT/2024-04-08_22-49-18.tsv",
  5823,
  "3a7ef8dfa210ab545c57878cd476ff6f03ad5f3c"
 ],
 [
  "Fingering_GT/2024-09-02_14-10-41.tsv",
  5985,
  "767471da41ffc9444628c87849ed294aaabbe86f"
 ],
 [
  "Fingering_GT/2024-09-04_19-52-57.tsv",
  5889,
  "913cd0c5569fd202f679d06fec7cb05780bc4abd"
 ],
 [
  "Fingering_GT/2024-09-05_13-25-10.tsv",
  6043,
  "70a75d397db2762f50a630d2de0285e39cae288f"
 ],
 [
  "Handskeleton/2024-02-17_21-44-37.json",
  27463857,
  "f2c2f12076f0a54a62183cd2fc2b6b3d7ca84eafb449c60d63b2e1f55b5855ab"
 ],
 [
  "Handskeleton/2024-04-08_22-49-18.json",
  28452437,
  "09044afc03338477b7964fe63c74ca6031be0b369ed43e0990413ba29bd5a9f7"
 ],
 [
  "Handskeleton/2024-09-05_13-25-10.json",
  31544978,
  "cc073df47f1329ae67d88da64a42da929483cdd0065d3aa40ee173a1f448cd18"
 ]
]
def fetch(row):
    path,size,digest=row
    name=Path(path).name
    out=dest/name
    def valid():
        if not out.is_file() or out.is_symlink() or out.stat().st_size!=size:return False
        data=out.read_bytes()
        if len(digest)==64:return hashlib.sha256(data).hexdigest()==digest
        return hashlib.sha1(f'blob {size}\0'.encode()+data).hexdigest()==digest
    if not valid():
        if out.is_symlink():raise ValueError('Unexpected link')
        url="https://huggingface.co/datasets/PianoVAM/PianoVAM_v1/resolve/main/"+path
        subprocess.run(["curl","-4","--connect-timeout","10","--proto","=https","--proto-redir","=https","--retry","3","--retry-all-errors","-fsSL","--max-time","100","--max-filesize",str(size),url,"-o",str(out)],check=True)
        if not valid():raise ValueError('Unexpected performance data '+name)
    print('validated',name,size,flush=True)
if __name__=='__main__':
    dest=Path(sys.argv[1])/'performances'
    dest.mkdir(exist_ok=True)
    if dest.resolve()!=dest:raise ValueError('Unexpected path')
    rows=[r for r in DATA if r[0].startswith('Handskeleton/') and r[0].endswith('.json')] if '--landmarks' in sys.argv else DATA[-3:]+DATA[:-3]
    with concurrent.futures.ThreadPoolExecutor(max_workers=2) as pool:list(pool.map(fetch,rows))
