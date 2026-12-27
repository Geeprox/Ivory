"""Bake Ivory's bind mesh with Blender 4.5 in background mode, without add-ons.

Input is the official Human Base Meshes 1.4.1 blend, not an artist's rig.
The hand landmark coordinates are millimetres in the source object's frame.
"""
from pathlib import Path
import hashlib
import struct
import sys

import bpy
import numpy as np


def geometry(path):
    digest = hashlib.sha256(path.read_bytes()).hexdigest()
    if digest != "3c121505651140ceb4d69fd1d8923f7788ffadd81672f5be14845a5f2c75c137":
        raise ValueError("Expected Blender Studio Human Base Meshes 1.4.1")
    with bpy.data.libraries.load(str(path)) as (_, dst):
        dst.objects = ["Hand  - Realistic"]
    obj, = dst.objects
    bpy.context.scene.collection.objects.link(obj)
    obj.modifiers[0].levels = 1
    obj.modifiers.new("Smooth silhouette", "SUBSURF").levels = 2
    graph = bpy.context.evaluated_depsgraph_get()
    graph.update()
    mesh = obj.evaluated_get(graph).data
    mesh.calc_loop_triangles()
    vertices = np.array([v.co[:] for v in mesh.vertices]) * 1000
    tris = np.array([t.vertices[:] for t in mesh.loop_triangles])
    return vertices, tris


# Joint centres followed by pad centres. The thumb starts at the CMC.
source = np.array([
    [[19, 10, -35], [56, 25, -75], [74, 23, -97], [86, 24, -107]],
    [[36, -1, -109], [46, 1, -149], [51, 8, -171], [52, 12, -184]],
    [[10, -3, -104], [14, -2, -150], [17, 7, -178], [19, 13, -194]],
    [[-15, -1, -102], [-14, 2, -145], [-13, 12, -171], [-12, 19, -185]],
    [[-36, 7, -99], [-46, 11, -131], [-49, 16, -148], [-50, 19, -159]]
], dtype=float)
roots = [14, 2, 5, 11, 8]
bind = np.array([
    [[-.699, -.4, -.981], [-1.896, -1.097, -2.352], [-2.41, -1.202, -3.322]],
    [[-1.01, .002, -3.861], [-1.192, -.047, -5.309], [-1.252, -.392, -6.16]],
    [[.001, .136, -3.644], [.01, .118, -5.452], [.027, -.264, -6.519]],
    [[.796, .05, -3.528], [1.057, -.007, -5.218], [1.172, -.521, -6.159]],
    [[1.728, -.291, -3.541], [2.313, -.387, -4.587], [2.638, -.629, -5.229]]
])
axis = np.array([[-.554,-.237,-.798], [.064,-.369,-.928], [.062,-.34,-.939],
                 [.081,-.369,-.926], [.336,-.24,-.911]])
tips = bind[:, 2] + axis * np.array([.72,.51,.675,.625,.415])[:, None]
target = np.concatenate((bind, tips[:, None]), axis=1)


def ramp(t):
    x = np.clip(t, 0, 1)
    return x*x*(3-2*x)


def register(points):
    # Smooth landmark warp, with the heel of the hand constrained at rest.
    src = np.vstack((source.reshape(-1, 3), [[0,0,-11], [-26,0,-11], [26,0,-11], [0,0,35]]))
    dst = np.vstack((target.reshape(-1, 3), [[0,0,0], [1,0,0], [-1,0,0], [-.26,0,1.76]]))
    def base(p):
        x,y,z = p.T * .038
        z = z + .42
        return np.c_[-x*.992-z*.127, -y, z*.992-x*.127]
    def radial(p):
        return np.exp(-np.sum((p[:,None]-src)**2,axis=2)/(2*29**2))
    delta = np.linalg.solve(radial(src)+np.eye(len(src))*.005, dst-base(src))
    v = base(points) + np.einsum('ij,jk->ik',radial(points),delta)
    # Extend the cropped forearm away from the wrist. Preserve the skin
    # thickness and taper through the transition to the elbow.
    x,y,z = points.T
    u = np.maximum(0, (z+11)/88)
    depth = 3.35*u+5.1*u*u
    arm = np.c_[-(x-3*u)*.038*(1+.44*u)-.16*depth,
                -(y+7*u)*.038*(1+.52*u)+.055*depth, depth]
    v += (arm-v)*ramp(u/.42)[:,None]
    return v


def influences(v, f):
    # Longitudinal joint envelopes, then diffusion along the skin. Using
    # triangle neighbours prevents nearby digits pulling each other's pads.
    w = np.zeros((len(v),17))
    w[:,0] = ramp((v[:,2]+.85)/1.95)
    w[:,1] = 1-w[:,0]
    distance = np.full(len(v), np.inf)
    for j, chain in enumerate(target):
        a,b,c,d = chain
        def unit(t):
            return t/np.linalg.norm(t)
        def span(x,y):
            t = np.clip(np.sum((v-x)*(y-x),axis=1)/np.sum((y-x)**2),0,1)
            return np.linalg.norm(v-x-t[:,None]*(y-x),axis=1)
        dist = np.minimum.reduce([span(a,b),span(b,c),span(c,d)]) / [1.17,1,1,.95,.86][j]
        mcp = ramp((np.sum((v-a)*unit(b-a),axis=1)+.42)/1.05)
        if j==0:
            mcp *= ramp((-v[:,0]-.40)/1.04)*ramp((.32-v[:,1])/1.07)
        pip = ramp((np.sum((v-b)*unit(c-a),axis=1)+.37)/.74)
        dip = ramp((np.sum((v-c)*unit(d-b),axis=1)+.30)/.60)
        use = (dist<distance) & (mcp>0) & (dist<1.1)
        distance[use] = dist[use]
        w[use] = 0
        w[use,1] = 1-mcp[use]
        w[use,roots[j]:roots[j]+3] = (mcp[:,None]*np.c_[1-pip,pip*(1-dip),pip*dip])[use]
    edges = np.concatenate([f[:,[0,1]],f[:,[1,2]],f[:,[2,0]]])
    i,k = edges.T
    degree = np.bincount(i)[:,None]
    assert degree.min()>0
    for _ in range(16):
        acc = np.column_stack([np.bincount(i,weights=channel[k]) for channel in w.T])
        w += .52*(acc/degree-w)
    ids = np.argsort(-w,axis=1,kind="stable")[:,:4]
    w = np.take_along_axis(w,ids,axis=1)
    return ids, w/w.sum(axis=1)[:,None]


def bake(src,out):
    p,f = geometry(src)
    v = register(p)
    ids,w = influences(v,f)
    normals = np.zeros_like(v)
    a,b,c = v[f].transpose(1,0,2)
    cross = np.cross(b-a,c-a)
    for index in f.T:
        np.add.at(normals,index,cross)
    normals /= np.linalg.norm(normals,axis=1)[:,None]
    assert len(v)<65536 and np.isfinite(normals).all() and np.isfinite(w).all()
    assert np.allclose(w.sum(axis=1),1) and set(ids[:,0])==set(range(17))
    # All attributes contiguous, little endian, no Blender scene or images.
    raw = struct.pack("<4sII", b"IVH1", len(v), f.size)
    raw += np.hstack((v,normals,w)).astype("<f4").tobytes()
    raw += ids.astype("u1").tobytes() + f.astype("<u2").tobytes()
    out.write_bytes(raw)
    print("Ivory hand",len(v),"vertices",len(f),"triangles",hashlib.sha256(raw).hexdigest())


if __name__=="__main__":
    bake(*(Path(arg) for arg in sys.argv[sys.argv.index("--")+1:]))
