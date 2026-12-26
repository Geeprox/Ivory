"""Independent piano estimate from the stereo mix. No song filenames or network."""
from pathlib import Path
import os,sys,json
os.environ.update(HF_HUB_OFFLINE="1", MLX_ENABLE_COMPILE="0")
import numpy as np
import mlx.core as mx
from mlx_audio_separator.separator.models.roformer.loader import create_bs_roformer_mlx,convert_torch_to_mlx_weights

def process():
    folder=Path(sys.prefix).parent/"models"
    graph=folder/"bs-roformer-sw.safetensors"
    if not graph.is_file():raise FileNotFoundError("Missing piano model")
    config=json.loads((folder/"bs-roformer-sw.json").read_bytes())
    length=config["audio"]["chunk_size"]
    piano=config["training"]["instruments"].index("piano")
    assert length==588800 and config["audio"]["sample_rate"]==44100
    # This safetensors export retains the original dotted names, not the
    # module paths used by mlx-audio-separator. Never allow a partial load.
    weights=convert_torch_to_mlx_weights(mx.load(str(graph)))
    model=create_bs_roformer_mlx(config)
    model.load_weights(list(weights.items()),strict=True)
    del weights
    model.eval()
    t=np.arange(-9,10)
    fir=(np.sinc(.46*t)*np.hamming(len(t))).astype(np.float32)
    fir/=fir.sum()
    while True:
        block=sys.stdin.buffer.read(length*8)
        if not block:break
        audio=mx.array(np.frombuffer(block,dtype="<f4").reshape(1,2,length))
        result=model(audio,stem_idx=piano)
        signal=np.array(result[0].mean(axis=0),dtype="<f4")
        if len(signal)!=length or not np.isfinite(signal).all():raise ValueError("Invalid piano audio")
        sys.stdout.buffer.write(np.convolve(signal,fir,"same")[::2].tobytes())
        sys.stdout.buffer.flush()
if __name__=="__main__":process()
