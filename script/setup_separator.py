"""Second piano estimate for the local audio runtime. Never read any recording here."""
import os,sys,subprocess,json,hashlib
from pathlib import Path
root=Path.home()/"Library/Application Support/Ivory/Audio-v1"
work=Path(sys.argv[1])
exe=root/"python/bin/python"
models=root/"models"
meta=root/"ivory-engine.json"
info=json.loads(meta.read_text())
if info["app"]!="studio.dailybits.Ivory" or models.resolve()!=models or meta.resolve()!=meta:
    sys.exit("Unknown audio runtime")
def download(url,dest,size,digest,blob=False):
    if dest.is_symlink():sys.exit("Bad output")
    temporary=dest.with_suffix(".download")
    if temporary.is_symlink():sys.exit("Bad path")
    if not dest.exists():
        subprocess.run(["/usr/bin/curl","--proto","=https","--proto-redir","=https","--fail","-sSL","--retry","2","--connect-timeout","18","--max-time","600","--output",temporary,url],check=True)
    file=dest if dest.exists() else temporary
    if size and file.stat().st_size!=size:sys.exit("Model size mismatch")
    if blob:
        actual=hashlib.sha1(("blob %d\0"%size).encode()+file.read_bytes()).hexdigest()
    else:
        h=hashlib.sha256()
        with open(file,"rb") as stream:
            for chunk in iter(lambda:stream.read(1024*1024),b""):h.update(chunk)
        actual=h.hexdigest()
    if actual!=digest:sys.exit("Model digest mismatch")
    if file!=dest:os.replace(file,dest)
    print(dest.name,"verified",flush=True)
wheel=work/"mlx_audio_separator-0.1.20-py3-none-any.whl"
release=json.loads(subprocess.check_output(["/usr/bin/curl","--retry","2","-fsSL","--max-time","40","https://pypi.org/pypi/mlx-audio-separator/0.1.20/json"]))
url=next(f["url"] for f in release["urls"] if f["filename"]==wheel.name)
download(url,wheel,0,"a9a496107fa07e943116ab035875b81fc50f44ad1873c116f066440088d00324")
deps=["pyyaml==6.0.3","requests==2.34.2","charset-normalizer==3.5.2","idna==3.20","urllib3==2.8.0","certifi==2026.10.23"]
os.environ.update(UV_LINK_MODE="clone",UV_PYTHON_DOWNLOADS="never",PYTHONDONTWRITEBYTECODE="1")
subprocess.run([Path.home()/".local/bin/uv","pip","install","--python",exe,"--offline","--no-cache","--no-deps",wheel],check=True)
subprocess.run([Path.home()/".local/bin/uv","pip","install","--python",exe,"--offline","--no-deps",*deps],check=True)
repo="https://huggingface.co/ssmall256/mlx-audio-separator/resolve/main/models/bs-roformer-sw/"
blob="dbdac15425ef1da8171df21d4478bcef087ae131"
digest="f95907cd5bfdbc783c1cb32f6aafc49b8b6a598477a9d4a48b4f9191c5167707"
download(repo+"config.json",models/"bs-roformer-sw.json",4282,blob,True)
download(repo+"model.safetensors",models/"bs-roformer-sw.safetensors",698841589,digest)
info.update(second=dict(url=repo,sha256=digest,config=blob,requirements=["mlx-audio-separator==0.1.20",*deps],retention="Local cross-check of piano separation for Ivory."))
meta.write_text(json.dumps(info,indent=2))
