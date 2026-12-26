"""Measure rendered pitch independently of the EXS note map, in the lesson register."""
from pathlib import Path
import numpy as np, sys
from scipy.signal import find_peaks
raw=np.fromfile(Path(sys.argv[1])/"tone.f32","<f4").reshape(2,4,88,2,-1)
pcm=raw[:,:,:,0]
for ped,bank in enumerate(pcm):
    for vel,notes in zip([45,73,90,112],bank):
        errors=[]; delays=[]; amplitudes=[]; outliers=[]
        for key,x in enumerate(notes,21):
            if not (35<=key<=92):continue
            y=x[:14700]
            env=np.sqrt((y.reshape(-1,147)**2).mean(axis=1))
            pair=raw[ped,[45,73,90,112].index(vel),key-21]
            amplitudes.append(10*np.log10(max(1e-8,(pair[:,:7500]**2).sum(axis=0).mean())))
            delays.append(np.argmax(env>.18*env.max())*1000/300)
            spectrum=np.linalg.norm(np.fft.rfft(np.hanning(len(y))*pair[:,:len(y)],131072),axis=0)
            f=np.fft.rfftfreq(131072,1/44100)
            peaks=find_peaks(spectrum,prominence=spectrum.max()*.035)[0]
            # Candidate fundamentals from prominent partials, including missing fundamentals.
            cand=np.unique(np.round((f[peaks,None]/np.arange(1,10)).ravel(),2))
            cand=cand[(cand>50)&(cand<2200)]
            h=np.arange(1,11)
            score=np.interp(cand[:,None]*h,f,spectrum)@(1/h**.46)
            hz=cand[np.argmax(score)]
            cents=1200*np.log2(hz/440)-(key-69)*100
            errors.append(abs(cents))
            if abs(cents)>45:outliers.append((key,round(cents)))
        print("ped",ped,"vel",vel,"pitch cents p50/p95",np.percentile(errors,[50,95]).round(1),
              "onset ms p95",round(np.percentile(delays,95),1),"RMS dB p10/50/90",np.percentile(amplitudes,[10,50,90]).round(1),"outliers",outliers[:20])
        assert not outliers and np.isfinite(notes).all()
        spectrum=np.linalg.norm(np.fft.rfft(raw[ped,[45,73,90,112].index(vel),69-21]*np.hanning(16384),524288),axis=0)
        freq=np.fft.rfftfreq(524288,1/44100)
        concert=freq[np.argmax(spectrum*(np.abs(freq-440)<12))]
        print("A4",round(concert,2),"Hz")
        assert abs(concert-440)<1.0
