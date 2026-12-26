"""Ivory vocal stem and singing transcription worker. 44.1 kHz stereo PCM only."""
import json, os, sys
from pathlib import Path
home=Path(sys.prefix).parent
os.environ.update(DEMUCS_MLX_NO_DOWNLOAD="1", HF_HUB_OFFLINE="1",
                  DEMUCS_MLX_CACHE_DIR=str(home/"models"))
import numpy as np

SR=44100

def isolate(stereo,progress):
    from demucs_mlx import Separator
    n=len(stereo)
    length=343980
    stride=SR*6
    overlap=length-stride
    stems=np.zeros((3,n),np.float32)
    with Separator(model="htdemucs_6s",shifts=0,split=False,batch_size=1,compile=False) as model:
        assert model.samplerate==SR and int(model.model.models[0].segment*SR)==length
        for i in range(0,n,stride):
            count=min(n-i,length)
            x=np.zeros((2,length),np.float32)
            x[:,:count]=stereo[i:i+count].T
            mid=x.mean(axis=0)
            scale=max(float(mid.std()),0.005)
            _,parts=model.separate_tensor((x-mid.mean())/scale)
            y=np.asarray([parts["vocals"],parts["bass"],parts["piano"]+parts["guitar"]+parts["other"]],np.float32).mean(axis=1)[:,:count]*scale
            if i:
                ramp=np.linspace(0,1,min(overlap,count),dtype=np.float32)
                fade=0.5-0.5*np.cos(np.pi*ramp)
                y[:,:len(fade)]=y[:,:len(fade)]*fade+stems[:,i:i+len(fade)]*(1-fade)
            stems[:,i:i+count]=y
            progress((i+count)/n)
            if i+count>=n:break
    if not np.isfinite(stems).all():raise ValueError("Non-finite samples")
    return stems

class Transcriber:
    def __init__(self):
        import onnxruntime as ort
        ort.disable_telemetry_events()
        folder=home.parent/"GAME-1.0.3"
        config=json.loads((folder/"config.json").read_text())
        assert config["samplerate"]==SR and config["loop"]
        options=ort.SessionOptions()
        options.intra_op_num_threads=3
        options.inter_op_num_threads=1
        options.log_severity_level=3
        self.models={key:ort.InferenceSession(str(folder/(key+".onnx")),sess_options=options,
                    providers=["CPUExecutionProvider"]) for key in ("encoder","segmenter","bd2dur","estimator")}

    def infer(self,x):
        def run(key,**kwargs):
            return self.models[key].run(None,kwargs)
        seg,est,mask=run("encoder",waveform=x[None,:],duration=np.array([len(x)/SR],np.float32))
        known=np.zeros_like(mask)
        prev=known
        threshold=np.array(.2,np.float32)
        for i in range(8):
            prev,=run("segmenter",x_seg=seg,language=np.array([0],np.int64),known_boundaries=known,
                      prev_boundaries=prev,t=np.array([i/8],np.float32),maskT=mask,
                      threshold=threshold,radius=np.array(2,np.int64))
        durations,maskN=run("bd2dur",boundaries=prev,maskT=mask)
        present,scores=run("estimator",x_est=est,boundaries=prev,maskT=mask,maskN=maskN,threshold=threshold)
        edges=np.r_[0,np.cumsum(durations[0],dtype=np.float64)]
        return [(float(a),float(b),float(p)) for a,b,p,v in zip(edges,edges[1:],scores[0],present[0]) if v and 30<p<95]

    def notes(self,voice,progress):
        stride=14*SR
        pad=2*SR
        events=[]
        for i in range(0,len(voice),stride):
            first=max(0,i-pad)
            last=min(len(voice),i+stride+pad)
            section=voice[first:last]
            if np.max(np.abs(section))>0.004:
                for a,b,p in self.infer(section):
                    a+=first/SR;b+=first/SR
                    if i/SR<=a<(i+stride)/SR:
                        events.append((round(a,3),round(b,3),round(p,3)))
            progress(min(1,(i+stride)/len(voice)))
        return events

def energy(x):
    n=len(x)//441
    return np.sqrt(np.mean(x[:441*n].reshape(-1,441)**2,axis=1))

def instrumental(stem,progress):
    """Basic Pitch frame and note re-attack heads on the drumless instrumental stem."""
    import onnxruntime as ort
    ort.disable_telemetry_events()
    opts=ort.SessionOptions()
    opts.intra_op_num_threads=3
    opts.inter_op_num_threads=1
    opts.add_session_config_entry("session.intra_op.allow_spinning","0")
    model=ort.InferenceSession(str(home.parent/"GAME-1.0.3/nmp.onnx"),opts,providers=["CPUExecutionProvider"])
    name=model.get_inputs()[0].name
    length=model.get_inputs()[0].shape[1]
    pad=15
    h=256
    kernel=np.sinc(0.46*np.arange(-12,13))*np.hanning(25)
    x=np.convolve(stem,(kernel/kernel.sum()).astype('f'),'same')[::2]
    x=np.pad(x,(pad*h,length))
    levels=[];attacks=[]
    pos=0
    while pos<len(x)-length-pad*h:
        outputs=model.run(["StatefulPartitionedCall:1","StatefulPartitionedCall:2"],{name:x[pos:pos+length].reshape(1,-1,1)})
        frame,on=[a[0,pad:-pad] for a in outputs]
        levels.append(frame);attacks.append(on)
        pos+=len(frame)*h
        if len(levels)%4==0:progress(min(1,pos/(len(x)-length)))
    frames=np.vstack(levels)
    onset=np.vstack(attacks)
    events=[]
    for j in range(10,75):
        amp=frames[:,j];att=onset[:,j]
        starts=np.flatnonzero(((att>=np.roll(att,1))&(att>np.roll(att,-1))&(att>.30)) | ((amp>.34)&(np.roll(amp,1)<=.34)))
        last=-10
        for i in starts:
            if i-last<9 or np.max(amp[i:i+9])<.34:continue
            end=i
            while end<len(amp) and end<i+260:
                if end-i>4:
                    if np.max(amp[end:end+5])<.16:break
                    if att[end]>.39 and att[end]>att[end-1] and att[end]>=att[min(len(att)-1,end+1)]:break
                end+=1
            if end-i<6:continue
            strength=.5*float(np.max(amp[i:min(end,i+15)]))+.3*float(np.mean(amp[i:end]))+.2*float(att[i])
            events.append((round(i*h/22050,4),round(end*h/22050,4),j+21,round(strength,3)))
            last=i
    return sorted(events)

def key_attacks(stem,singing,progress):
    """Get independent hammer attacks in instrumental breaks, with 1 s of context."""
    sys.path.insert(0,str(Path(__file__).resolve().parent))
    import Transcribe
    model=Transcribe.session()
    x=np.pad(stem[::2],(22050,220500))
    result=[]
    for start in range(0,len(stem)//SR+1,8):
        if all(any(a-0.7<=t<=b+0.7 and ratio>.4 for a,b,_,_,ratio in singing)
               for t in range(start,start+8)):continue
        pred=Transcribe.detect(model,x[start*22050:start*22050+220500])
        on,level,velocity=pred.transpose(2,0,1)
        hits=(on>=np.roll(on,1,0)) & (on>np.roll(on,-1,0)) & (on>.26)
        for i,p in zip(*np.nonzero(hits)):
            j=int(i+1)
            while j<800 and j-i<175 and level[j,p]>.27:j+=1
            result.append([round(start+i/100,3),round(start+j/100,3),int(p)+21,round(float(on[i,p]),3),round(float(velocity[i,p]),3)])
        progress(min(1,(start+8)*SR/len(stem)))
    return result

def features(stems,raw,progress):
    voice,bass,music=stems
    amp=energy(voice)
    other=energy(music)
    singing=[]
    for start,end,pitch in raw:
        sl=slice(round(start*100),round(end*100))
        if not amp[sl].size:continue
        level=float(np.percentile(amp[sl],75))
        ratio=level/(float(np.mean(other[sl]))+.001)
        singing.append((start,end,pitch,round(level,5),round(ratio,3)))
    info=dict(singing=singing,instruments=instrumental(music,lambda x:progress(.45*x)),
                keys=key_attacks(music,singing,lambda x:progress(.45+.55*x)),bass=bassline(bass))
    import Melody
    info["rise"]=Melody.corroborate(music,info)
    return info

def bassline(bass):
    # Isolate the lower partials in the bass stem. Avoid octave doubling.
    x=bass[::10]
    spectra=np.lib.stride_tricks.sliding_window_view(np.pad(x,441),882)[::441]
    peaks=np.abs(np.fft.rfft(spectra*np.hanning(882).astype('f'),n=4096))[:,:630]
    hz=440*2**((np.arange(26,58)-69)/12)
    def comp(k):
        return peaks[:,np.rint(hz*k*4096/4410).astype(int)]
    salience=comp(1)+.52*comp(2)+.25*comp(3)-.45*comp(.5)
    return [[int(p+26),round(float(v),3)] for p,v in zip(salience.argmax(axis=1),salience.max(axis=1))]

if __name__=="__main__":
    out=sys.stdout.buffer
    sys.stdout=sys.stderr
    def stage(n):
        out.write(bytes([n]))
        out.flush()
    audio=np.frombuffer(sys.stdin.buffer.read(),dtype="<f4").reshape(-1,2)
    stems=isolate(audio,lambda x:stage(4+int(18*x)))
    raw=Transcriber().notes(stems[0],lambda x:stage(22+int(48*x)))
    info=features(stems,raw,lambda x:stage(70+int(8*x)))
    out.write(b"\0"+json.dumps(info,separators=(',',':')).encode())
