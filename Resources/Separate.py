"""Ivory local audio worker. Fixed-size PCM in, three mono PCM signals out.
Receives no filenames. No network access, temporary audio files or user scripts.
"""
from pathlib import Path
import os, sys

os.environ.update(DEMUCS_MLX_NO_DOWNLOAD="1", HF_HUB_OFFLINE="1",
                  DEMUCS_MLX_CACHE_DIR=str(Path(sys.prefix).parent/"models"))
import numpy as np
from demucs_mlx import Separator

length=343980
window=np.sqrt(np.hanning(2049)[:-1]).astype(np.float32)
def spectrogram(x):
    return np.fft.rfft(np.lib.stride_tricks.sliding_window_view(
        np.pad(x, (1024, 1536)), 2048)[::512]*window)
def suppress(piano, voice, background):
    # Soft mask in overlapping 93 ms frames. Preserve piano harmonics even
    # under simultaneous speech, attenuate bins dominated by the other stems.
    spec=spectrogram(piano)
    a=np.abs(spec)
    b=np.abs(spectrogram(voice))
    c=np.abs(spectrogram(background))
    keep=a*a/(a*a+(0.26*b)**2+(0.11*c)**2+1e-7)
    slices=np.fft.irfft(spec*(0.08+0.92*np.sqrt(keep)))*window
    out=np.zeros((len(slices)+3)*512, dtype=np.float32)
    for j in range(4):
        tmp=slices[j::4].ravel()
        out[512*j:512*j+len(tmp)]+=tmp
    return out[1024:1024+len(piano)]*0.5

t=np.arange(-9,10)
lpf=(np.sinc(0.46*t)*np.hamming(len(t))).astype(np.float32)
lpf/=lpf.sum()
def mono(a):
    return np.convolve(a.mean(axis=0), lpf, 'same')[::2]
def process():
    with Separator(model="htdemucs_6s",shifts=0,split=False,batch_size=1,compile=False) as model:
        assert model.samplerate==44100 and int(model.model.models[0].segment*44100)==length
        while True:
            block=sys.stdin.buffer.read(length*8)
            if not block: break
            if len(block)!=length*8: return
            data=np.frombuffer(block,dtype='<f4').reshape(2,length).copy()
            mid=data.mean(axis=0)
            scale=max(float(mid.std()),0.005)
            _,result=model.separate_tensor((data-mid.mean())/scale)
            p=mono(result["piano"])*scale
            v=mono(result["vocals"])*scale
            band=mono(result["other"]+result["guitar"])*scale
            cleaned=suppress(p,v,band)
            bass=mono(result["bass"])*scale
            packet=np.asarray([cleaned,v,band,bass],dtype="<f4")
            if not np.isfinite(packet).all(): raise ValueError("Invalid output")
            sys.stdout.buffer.write(packet.tobytes())
            sys.stdout.buffer.flush()
if __name__=="__main__":
    process()
