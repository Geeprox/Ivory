"""Set up an isolated, local-only Pop2Piano runtime for Ivory."""
from pathlib import Path
import fcntl, hashlib, json, os, subprocess, sys

home=Path.home()
target=home/"Library/Application Support/Ivory/Pop2Piano-v1"
work=Path(sys.argv[1]).resolve()
revision="142e8ed35614bcf77a3515b979e48ed528342349"
assets={
    "config.json": "72516efea7322bf2b57f649abedc3d3585151ba4",
    "generation_config.json": "148bbe0af997524a10fdd3094a9234496b7571d5",
    "preprocessor_config.json": "c31d44265cc5ce3b8a8181e4b1cd6b8296addd2e",
    "pytorch_model.bin": "4ebff90f182961d1dc7c8cf481289b5c926610fe89993b5b02f1a61fb29dfa45",
    "tokenizer_config.json": "33e511b0bd0d39e534b5aac2addc593f89e06ff4",
    "vocab.json": "010abb45930c581a2b9377d4296ae31d23933cdf"
}
if target.resolve()!=target or target.is_symlink():sys.exit("Unexpected runtime location")
target.mkdir(parents=True,exist_ok=True)
receipt=target/"ivory-engine.json"
if receipt.exists():
    if receipt.is_symlink() or json.loads(receipt.read_text()).get("app")!="studio.dailybits.Ivory":sys.exit("Unrecognized runtime")
elif any(target.iterdir()):sys.exit("Unrecognized runtime directory")
lock=(target/".setup.lock").open("a")
fcntl.flock(lock,fcntl.LOCK_EX|fcntl.LOCK_NB)
model=target/"model"
model.mkdir(exist_ok=True)
if model.resolve()!=model:sys.exit("Unexpected model location")
info=dict(app="studio.dailybits.Ivory",purpose="Piano covers from local audio",revision=revision,assets=assets,
          status="preparing",retention="Retain for local arrangements while Ivory uses this model.")
def save():
    p=receipt.with_suffix(".new")
    p.write_text(json.dumps(info,indent=2))
    os.replace(p,receipt)
save()
def check(path,digest):
    if path.is_symlink() or not path.is_file():return False
    if len(digest)==64:
        h=hashlib.sha256()
        with path.open("rb") as f:
            for block in iter(lambda:f.read(1024*512),b""):h.update(block)
        return h.hexdigest()==digest
    return hashlib.sha1(b"blob "+str(path.stat().st_size).encode()+b"\0"+path.read_bytes()).hexdigest()==digest
for name,digest in sorted(assets.items(),key=lambda item:len(item[1]),reverse=True):
    dst=model/name
    if check(dst,digest):continue
    part=dst.with_suffix(".download")
    if part.is_symlink():sys.exit("Unexpected staging path")
    print("Fetching",name,flush=True)
    url=f"https://huggingface.co/sweetcocoa/pop2piano/resolve/{revision}/{name}"
    subprocess.run(["/usr/bin/curl","--proto","=https","--proto-redir","=https","--fail","-sSL","--retry","3","--connect-timeout","15","--max-time","360","--output",part,url],check=True)
    if not check(part,digest):sys.exit("Integrity check failed: "+name)
    os.replace(part,dst)
print("Verified",revision,flush=True)
uv=home/".local/bin/uv"
python=home/".local/share/uv/python/cpython-3.12-macos-aarch64-none/bin/python3"
venv=target/"python"
exe=venv/"bin/python"
if venv.is_symlink():sys.exit("Unexpected venv")
os.environ.update(UV_PYTHON_DOWNLOADS="never",UV_LINK_MODE="clone",UV_HTTP_TIMEOUT="100",
                  UV_CACHE_DIR=str(work/"packages"),PYTHONDONTWRITEBYTECODE="1",
                  HF_HOME=str(work/"huggingface"),NUMBA_CACHE_DIR=str(work/"numba"))
if not exe.exists():subprocess.run([uv,"venv","--python",python,venv],check=True)
cmd=[uv,"pip","install","--quiet","--python",exe]
def install(deps):
    offline=dict(os.environ,UV_CACHE_DIR=str(home/".cache/uv"))
    if subprocess.run(cmd+["--offline"]+deps,env=offline,capture_output=True).returncode:
        subprocess.run(cmd+deps,check=True)
install(["torch==2.14.0","transformers==5.17.0","scipy==1.18.1"])
install(["essentia==2.1b6.dev1389","librosa==0.11.0","pretty-midi==0.2.11","setuptools<81","soundfile>=0.13"])
subprocess.run([exe,"-I","-B","-c","from transformers import Pop2PianoForConditionalGeneration,Pop2PianoFeatureExtractor,Pop2PianoTokenizer; import essentia.standard,librosa,pretty_midi"],check=True)
info.update(status="ready",packages=subprocess.check_output([uv,"pip","freeze","--python",exe],text=True).splitlines())
save()
