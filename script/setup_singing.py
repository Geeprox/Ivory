"""Install only the verified ONNX graphs, reusing Ivory's audio environment."""
import hashlib, json, shutil, subprocess, sys, zipfile
from pathlib import Path
work=Path(sys.argv[1]).resolve()
base=Path.home()/"Library/Application Support/Ivory"
target=base/"GAME-1.0.3"
url="https://github.com/openvpi/GAME/releases/download/v1.0.3/GAME-1.0.3-medium-onnx.zip"
digest="5b7a21e64c6310efac399f5d12838fffa70565be162436b5a4a65f290721e7d8"
def sha(file):
    m=hashlib.sha256()
    with file.open("rb") as stream:
        for block in iter(lambda:stream.read(512*1024),b""):m.update(block)
    return m.hexdigest()
if target.resolve()!=target:sys.exit("Unexpected model location")
exe=base/"Audio-v1/python/bin/python"
if not exe.exists():sys.exit("Prepare Ivory audio first")
receipt=target/"ivory-engine.json"
names=["config.json","encoder.onnx","segmenter.onnx","estimator.onnx","bd2dur.onnx"]
if target.exists():
    if receipt.is_symlink() or not receipt.is_file():sys.exit("Unrecognized model")
    data=json.loads(receipt.read_text())
    if data.get("sha256")!=digest or not all(sha(target/f)==data["files"][f] for f in names):sys.exit("Verify installed GAME files")
else:
    archive=work/"GAME.zip"
    if archive.is_symlink():sys.exit("Unexpected archive")
    if not archive.is_file() or sha(archive)!=digest:
        subprocess.run(["/usr/bin/curl","--proto","=https","--proto-redir","=https","-fsSL","--retry","2","--connect-timeout","15","--max-time","240","-o",archive,url],check=True)
    if sha(archive)!=digest:sys.exit("Invalid GAME archive")
    stage=target.with_name(target.name+"-incoming")
    stage.mkdir()
    with zipfile.ZipFile(archive) as z:
        for name in names:
            item,=[n for n in z.namelist() if Path(n).name==name]
            with z.open(item) as src,(stage/name).open("xb") as dst:shutil.copyfileobj(src,dst)
    data=dict(app="studio.dailybits.Ivory",url=url,sha256=digest,files={n:sha(stage/n) for n in names},
              retention="Required for offline vocal melody. Review on upgrade or uninstall.")
    (stage/receipt.name).write_text(json.dumps(data,indent=2))
    stage.rename(target)
print("Verified GAME",digest,(target/"config.json").read_text())
subprocess.run([exe,"-IB","-c","import onnxruntime as ort,sys\nfor name in sys.argv[1:]:\n m=ort.InferenceSession(name,providers=['CPUExecutionProvider']);print(name,[(i.name,i.type,i.shape) for i in m.get_inputs()],[o.name for o in m.get_outputs()])",*[target/n for n in names[1:]]],check=True)
basic=target/"nmp.onnx"
source="https://raw.githubusercontent.com/spotify/basic-pitch/main/basic_pitch/saved_models/icassp_2022/nmp.onnx"
key="2c3c1d144bfa61ad236e92e169c13535c880469a12a047d4e73451f2c059a0ec"
if basic.is_symlink():sys.exit("Unexpected model")
if not basic.exists():
    tmp=work/"nmp.download"
    if tmp.is_symlink():sys.exit("Unexpected path")
    subprocess.run(["/usr/bin/curl","--proto","=https","-fsSL","--retry","2","--max-time","60","-o",tmp,source],check=True)
    if sha(tmp)!=key:sys.exit("Unexpected Basic Pitch checksum")
    shutil.copyfile(tmp,basic)
if sha(basic)!=key:sys.exit("Invalid Basic Pitch model")
data.update(basic_pitch=source)
data["files"]["nmp.onnx"]=key
receipt.write_text(json.dumps(data,indent=2))
