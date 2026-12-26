"""Provision the app's persistent, local-only MLX helper from already-installed packages."""
import os,sys,shutil,hashlib,subprocess,json
from pathlib import Path
base=Path.home()/"Library/Application Support/Ivory/Audio-v1"
uv=Path.home()/".local/bin/uv"
work=Path(sys.argv[1])
venv=base/"python"
exe=venv/"bin/python"
weights=base/"models"
source=Path.home()/".cache/demucs-mlx"
deps=["demucs-mlx==1.6.1","mlx==0.32.5","mlx-metal==0.32.5","mlx-spectro==0.9.10","mlx-audio-io==1.3.24","numpy==2.5.5","tqdm==4.70.2","packaging==26.4"]
def run(*args):
    subprocess.run([str(a) for a in args],check=True)
assert base.resolve()==base and not venv.is_symlink() and not weights.is_symlink()
if base.exists() and not (base/'ivory-engine.json').exists():
    sys.exit("Unrecognized audio runtime")
base.mkdir(parents=True,exist_ok=True)
(base/'ivory-engine.json').write_text(json.dumps(dict(app="studio.dailybits.Ivory",purpose="Local instrument separation",requirements=deps,retention="Keep while Ivory uses the Audio-v1 runtime."),indent=2))
weights.mkdir(exist_ok=True)
for file,digest in [('htdemucs_6s_config.json','d5e18c0209be583027d6eb5ec3013a02cd7ef55bc3096e644d8d3577d92e9bd0'),
    ('htdemucs_6s.safetensors','d298f7f746bf53c21baad44fb08e88807ef47feb551dd22f1601a546c85b8e02')]:
    dst=weights/file
    if not dst.exists():
        assert hashlib.sha256((source/file).read_bytes()).hexdigest()==digest
        run("/bin/cp","-c",source/file,dst)
    assert hashlib.sha256(dst.read_bytes()).hexdigest()==digest
os.environ.update(UV_OFFLINE="1",UV_PYTHON_DOWNLOADS="never",UV_LINK_MODE="clone",PYTHONDONTWRITEBYTECODE="1",
                  DEMUCS_MLX_CACHE_DIR=str(weights),DEMUCS_MLX_NO_DOWNLOAD="1",HF_HUB_OFFLINE="1")
if not exe.exists(): run(uv,"venv","--offline","--python","3.12",venv)
# Reuse the local Metal wheel when uv has pruned its download index.
# Verify every file against the wheel RECORD before rebuilding it in scratch.
import zipfile,csv,base64
record=next((Path.home()/".cache/uv/archive-v0").glob("*/mlx_metal-0.32.5.dist-info/RECORD"),None)
if record:
    wheel=work/"mlx_metal-0.32.5-py3-none-macosx_27_0_arm64.whl"
    with zipfile.ZipFile(wheel,"w") as out:
        for rel,checksum,size in csv.reader(record.read_text().splitlines()):
            f=record.parent.parent/rel
            assert f.resolve().is_relative_to(record.parent.parent) and f.is_file()
            if checksum:
                actual=base64.urlsafe_b64encode(hashlib.sha256(f.read_bytes()).digest()).decode().rstrip("=")
                assert checksum=="sha256="+actual
            out.write(f,rel)
    run(uv,"pip","install","--no-deps","--offline","--no-cache","--python",exe,wheel)
run(uv,"pip","install","--offline","--python",exe,*deps)
run(exe,"-I","-B","-c","from demucs_mlx import Separator; m=Separator('htdemucs_6s',shifts=0); print(m.samplerate,m.model.sources)")
