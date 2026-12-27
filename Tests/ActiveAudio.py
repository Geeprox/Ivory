"""Read back the current bundle's Core Audio output. Never open a stream."""
import ctypes as c
import subprocess
import sys
from pathlib import Path

binary=Path(sys.argv[1]).resolve(strict=True)
lines=subprocess.check_output(["ps","-axo","pid=,comm="],text=True).splitlines()
pids=[int(row[0]) for row in (line.strip().split(None,1) for line in lines) if len(row)==2 and row[1]==str(binary)]
if len(pids)!=1:raise RuntimeError("Expected one running copy for this checkout")
pid=c.c_int(pids[0])
api=c.CDLL("/System/Library/Frameworks/CoreAudio.framework/CoreAudio")
u32=c.c_uint32
get=api.AudioObjectGetPropertyData
get.restype=c.c_int32
get.argtypes=[u32,c.POINTER(u32),u32,c.c_void_p,c.POINTER(u32),c.POINTER(u32)]
def read(obj,tag,qualifier=None):
    address=(u32*3)(int.from_bytes(tag,"big"),int.from_bytes(b"glob","big"),0)
    value=u32()
    size=u32(c.sizeof(value))
    args=(0,None) if qualifier is None else (c.sizeof(qualifier),c.byref(qualifier))
    status=get(obj,address,*args,c.byref(size),c.byref(value))
    if status or size.value!=c.sizeof(value):raise RuntimeError((tag,status,size.value))
    return value.value
process=read(1,b"id2p",pid)
if not process or read(process,b"ppid")!=pid.value:raise RuntimeError("No matching Core Audio process")
active=read(process,b"piro")
recording=read(process,b"piri")
print("Ivory PID",pid.value,"Core Audio process",process,"output running",active,"input running",recording)
if active!=1:raise RuntimeError("Output is inactive")
if "--startup" in sys.argv and recording:raise RuntimeError("Unexpected audio input at launch")
