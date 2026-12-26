"""Install the pinned, data-only piano transcription graph for local inference."""
import os,sys,subprocess,json,hashlib
from pathlib import Path
root=Path.home()/"Library/Application Support/Ivory/Audio-v1"
work=Path(sys.argv[1])
exe=root/"python/bin/python"
dst=root/"models/piano_crnn.onnx"
meta=root/"ivory-engine.json"
info=json.loads(meta.read_text())
if info["app"]!="studio.dailybits.Ivory" or dst.resolve()!=dst or meta.resolve()!=meta:
    sys.exit("Unknown audio runtime")
url="https://huggingface.co/stelee/piano-transcription-onnx/resolve/24c14424609da2cc2c4b16d051365904327dd242/piano_crnn.onnx"
digest="743cf9fc88d1c24e5d4cc7a47ba55abd5c52c8623274355d79a981955fbbea99"
def verify(p):
    if p.stat().st_size!=154206740 or hashlib.sha256(p.read_bytes()).hexdigest()!=digest:
        sys.exit("Invalid piano graph")
if not dst.exists():
    partial=dst.with_suffix(".download")
    if partial.is_symlink():sys.exit("Unexpected graph path")
    subprocess.run(["/usr/bin/curl","--proto","=https","--proto-redir","=https","--fail","-sSL","--retry","3","--connect-timeout","20","--max-time","360","--output",partial,url],check=True)
    verify(partial)
    os.replace(partial,dst)
verify(dst)
deps=["onnxruntime==1.32.0","flatbuffers==26.12.11","protobuf==7.36.2"]
os.environ.update(UV_LINK_MODE="clone",UV_PYTHON_DOWNLOADS="never",PYTHONDONTWRITEBYTECODE="1")
subprocess.run([Path.home()/".local/bin/uv","pip","install","--python",exe,"--offline","--no-deps",*deps],check=True)
subprocess.run([exe,"-I","-B","-c",'''import sys,onnxruntime as ort
cfg=ort.SessionOptions()
cfg.intra_op_num_threads=3
cfg.graph_optimization_level=ort.GraphOptimizationLevel.ORT_DISABLE_ALL
model=ort.InferenceSession(sys.argv[1],cfg,providers=["CPUExecutionProvider"])
print([(v.name,v.shape) for v in model.get_inputs()+model.get_outputs()])''',dst],check=True)
info.update(piano=dict(url=url,sha256=digest,requirements=deps,retention="Keep for offline piano transcription while Ivory uses this model."))
meta.write_text(json.dumps(info,indent=2))
