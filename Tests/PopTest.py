"""Compare style tokens on the same 24 windows from the source."""
from pathlib import Path
import sys,io,subprocess,time
sys.path.insert(0,str(Path('Resources').resolve()))
import Cover as worker
import mido,numpy as np
from transformers import Pop2PianoForConditionalGeneration,Pop2PianoTokenizer
import torch
generate=Pop2PianoForConditionalGeneration.generate
tokenizer=Pop2PianoTokenizer(vocab=str(Path(sys.prefix).parent/"model/vocab.json"))
def compare(model,input_features,**kwargs):
    for n in range(1,22):
        result=generate(model,input_features=input_features,composer=f'composer{n}').numpy()
        notes=tokenizer.relative_batch_tokens_ids_to_notes(result,0,2,12)
        groups={}
        for a,b,p,v in notes:groups.setdefault(a,set()).add(p)
        top=[int(max(groups[i])) for i in sorted(groups) if max(groups[i])>=58]
        print(n,len(notes),len(groups),len(top),sum(p==q for p,q in zip(top,top[1:])),sum(abs(p-q)>=9 for p,q in zip(top,top[1:])),sum(len(g)>3 for g in groups.values()),top[7:17],flush=True)
    raise StopIteration()
Pop2PianoForConditionalGeneration.generate=compare
for filename in sys.argv[2:]:
    pcm=subprocess.check_output(["/opt/homebrew/bin/ffmpeg","-v","error","-ss","76","-t","56","-i",filename,"-f","f32le","-ar","44100","-ac","1","-"])
    try:worker.arrange(np.frombuffer(pcm,dtype="<f4"),lambda n:None)
    except StopIteration:pass
