import MetalKit

/// Render the same physical keyboard at native and reference sample densities.
/// No recording, sound playback, system preferences or wall clock involved.
@main enum Projection {
    static let notes=[
        Note(id:1,track:0,pitch:33,velocity:82,start:0,end:6.3,release:6.3,left:true,finger:5),
        Note(id:2,track:0,pitch:72,velocity:70,start:5.6,end:7,release:7,finger:3),
        Note(id:3,track:0,pitch:74,velocity:70,start:7.2,end:8,release:8,finger:4)]
    static let size=V2(1600,1000)
    // Measure actual surface strain as well as fingertip placement. Mirror
    // the shader's dual quaternion blend without the final rigid reflection.
    static func skinStretch(_ mesh:HandRig.Mesh,_ frame:Performance)->(Float,Float,Int) {
        let count=mesh.vertices.length/MemoryLayout<HandRig.Vertex>.stride
        let v=mesh.vertices.contents().bindMemory(to:HandRig.Vertex.self,capacity:count)
        let faces=mesh.indices.contents().bindMemory(to:UInt16.self,capacity:mesh.count)
        var peak:Float=0,over=0,web:Float=0
        for hand in 0...1 where frame.uniforms[5][hand+2]>=0.001 {
            let joints=(0..<17).map{HandRig.Joint(frame.transforms[hand*17+$0],left:hand==0)}
            var posed=[V3]()
            posed.reserveCapacity(count)
            for i in 0..<count {
                let vert=v[i],reference=joints[Int(vert.ids.x)].real
                var q=V4.zero,d=V4.zero
                for j in 0..<4 {
                    let bone=joints[Int(vert.ids[j])]
                    let w=simd_dot(reference,bone.real)<0 ? -vert.weights[j]:vert.weights[j]
                    q+=bone.real*w;d+=bone.dual*w
                }
                let length=simd_length(q)
                let rotation=simd_quatf(vector:q/length)
                let shift=(simd_quatf(vector:d/length)*rotation.conjugate).imag*2
                posed.append(rotation.act(V3(vert.p.x,vert.p.y,vert.p.z))+shift)
            }
            for i in 0..<mesh.count {
                let a=Int(faces[i]),b=Int(faces[i%3==2 ? i-2:i+1])
                let p=v[a].p,rest=simd_distance(p,v[b].p)
                guard rest>0.005 else {continue}
                let ratio=simd_distance(posed[a],posed[b])/rest
                peak=max(peak,ratio)
                if p.x < -1 && p.z < -1 && p.z > -4.4 {web=max(web,ratio)}
                if ratio>2.0 {over+=1}
            }
        }
        return (peak,web,over)
    }
    static func main() {
        do {try run()} catch {print(error);exit(1)}
    }
    static func run() throws {
        let args=CommandLine.arguments
        let out=URL(fileURLWithPath:args[1])
        let label=args[2]
        guard let device=MTLCreateSystemDefaultDevice() else {throw ImportError.bad("GPU missing")}
        let renderer=try Renderer(device,source:URL(fileURLWithPath:"Resources/Ivory.metal"))
        let motion=Motion(notes)
        var input=StageInput(time:6.3,notes:notes,motion:motion,opacity:0,numbers:false,hints:false)
        var comparisons=[(String,StageInput)]()
        func frame(_ t:Double)->Performance {
            var test=input; test.time=t
            return Performance(test,size:size)
        }
        let a=frame(6.3-1e-5),b=frame(6.3+1e-5)
        let jump=simd_distance(a.lens.project(V3(7,0,0)),b.lens.project(V3(7,0,0)))
        let barJump=abs(a.bars[a.bars.count-2].x-b.bars[b.bars.count-2].x)
        print("held release shift px",jump,"falling note",barJump)
        guard jump<0.1 && barJump<0.1 else {throw ImportError.bad("Held-key camera discontinuity")}
        // More strikes than the former 100-event lookback, with one
        // long bass. The rail stays registered if cue labels are toggled.
        let rapid=(0..<134).map{j -> Note in
            let t=1+Double(j)*0.04
            return Note(id:5+j,track:0,pitch:63,velocity:65,start:t,end:t+0.03,release:t+0.03,finger:2)
        }
        let voices=[notes[0]]+rapid
        let rapidPath=Motion(voices)
        let dense=Performance(StageInput(time:6.1,notes:voices,motion:rapidPath,names:true),size:size)
        guard dense.caption.contains(where:{$0.id==1}),dense.keyData[33].x>0.9 else {throw ImportError.bad("Lost long bass")}
        var samples=0,marks=0,maximum:Float=0
        for (index,path) in args.dropFirst(3).enumerated() {
            let score=try MIDIReader.read(URL(fileURLWithPath:path))
            let keys=Fingering.arrange(score,tracks:score.initialTracks,version:.playable)
            var route=Motion(keys,simplify:true,pedalEvents:score.pedalEvents)
            let track=route.apply(keys)
            route.voice(Dictionary(uniqueKeysWithValues:Voicing.perform(track,score).map{($0.id,$0)}))
            let timing=PhraseClock(track,score:score)
            if label=="hands" {
                // Reuse identical score instants and player lens for the
                // two tempos. Keep diagnostic stills inside the task cache.
                var slow=route
                let adjusted=slow.pace(0.5)
                let slowTrack=slow.apply(keys)
                var widest:Float=0,fastest:Float=0,rest=0.0
                var examples=[String:Double]()
                for side in [route.left,route.right] {
                    for frame in side {
                        let x=frame.notes.map(\.x)
                        if let lo=x.min(),let hi=x.max(),hi-lo>widest {
                            widest=hi-lo;examples["grip"]=frame.t+0.025
                        }
                    }
                    for (a,b) in zip(side,side.dropFirst()) {
                        let end=a.notes.map(\.end).max() ?? a.t
                        let speed=simd_distance(a.wrist,b.wrist)/Float(max(0.01,b.t-a.t))
                        if speed>fastest {
                            fastest=speed;examples["leap"]=(end+b.t)*0.5
                        }
                        if b.t-end>rest {
                            rest=b.t-end;examples["rest"]=(end+b.t)*0.5
                        }
                    }
                }
                if let hold=track.max(by:{(adjusted[$0.id]?.end ?? $0.end)-$0.end < (adjusted[$1.id]?.end ?? $1.end)-$1.end}),
                   let longer=adjusted[hold.id] {examples["hold"]=(hold.end+longer.end)*0.5}
                for (kind,t) in examples.sorted(by:{$0.key<$1.key}) {
                    let prefix="-\(index)-"+kind
                    comparisons.append((prefix+"-1",StageInput(time:t,notes:track,motion:route,rolls:false)))
                    comparisons.append((prefix+"-05",StageInput(time:t,notes:slowTrack,motion:slow,rolls:false)))
                }
            }
            let pitches=Dictionary(uniqueKeysWithValues:track.map{($0.id,$0.pitch)})
            var last=[Int:V2]()
            for i in 0..<Int(score.duration*60) {
                let time=timing.score(Double(i)/60)
                let view=StageInput(time:time,notes:track,motion:route,lead:3.6,names:true)
                let f=Performance(view,size:size,pixelsPerPoint:1.25)
                guard f.bars.count==2*f.caption.count else {throw ImportError.bad("Unpaired bar")}
                var now=[Int:V2]()
                for (j,mark) in f.caption.enumerated() {
                    let pos=mark.position,bar=f.bars[2*j]
                    guard let pitch=pitches[mark.id],pitch==mark.pitch,mark.text==Keys.name(pitch),
                          pos.x==bar.x,pos.y>=bar.y,pos.y<=bar.z else {throw ImportError.bad("Wrong name or position")}
                    if let prior=last[mark.id] {maximum=max(maximum,simd_distance(prior,pos))}
                    now[mark.id]=pos;marks+=1
                }
                last=now
                for slot in f.keyLegends() {
                    let anchor=f.lens.project(V3(Keys.x(slot.pitch),0.02,5.95))
                    guard slot.position==anchor,(0...1).contains(slot.alpha) else {throw ImportError.bad("Key alignment")}
                }
                samples+=1
            }
            print("Scanned",score.title,samples,"frames",marks,"pitch labels, max movement px/frame",maximum)
        }
        guard maximum<32 else {throw ImportError.bad("Abrupt motion")}
        for mode in CameraMode.allCases {
            for width:Float in [820,1280,1720] {
                let ui=V2(width,800)
                var view=StageInput(time:5.832,notes:notes,motion:motion,camera:mode,names:true,solfege:true)
                let full=Performance(view,size:ui*2,pixelsPerPoint:2)
                view.labelsOn=false
                let reduced=Performance(view,size:ui,pixelsPerPoint:1)
                guard full.caption.allSatisfy({$0.text==Keys.syllable($0.pitch)}),reduced.caption.isEmpty,
                      full.keyLegends().map(\.pitch)==reduced.keyLegends().map(\.pitch),
                      zip(full.keyLegends(),reduced.keyLegends()).allSatisfy({$0.position==2*$1.position}) else {
                    throw ImportError.bad("Display scale or solfege mismatch")
                }
            }
        }
        // Exercise a moving lens with no active key, no ink, and no shadow.
        input.time=1.8; input.camera = .player;input.follow=false;input.pan=1.217
        input.rolls=false;input.notes=[];input.motion=Motion([])
        func still(_ scale:Int,_ suffix:String) throws {
            let w=Int(size.x)*scale,h=Int(size.y)*scale
            let desc=MTLTextureDescriptor.texture2DDescriptor(pixelFormat:.bgra8Unorm,width:w,height:h,mipmapped:false)
            desc.usage=[.renderTarget,.shaderRead]
            let f=Performance(input,size:size*Float(scale))
            guard let tex=device.makeTexture(descriptor:desc),let cmd=renderer.encode(f,to:tex),
                let ctx=CGContext(data:nil,width:w,height:h,bitsPerComponent:8,bytesPerRow:4*w,space:CGColorSpaceCreateDeviceRGB(),
                bitmapInfo:CGImageAlphaInfo.premultipliedFirst.rawValue|CGBitmapInfo.byteOrder32Little.rawValue) else {throw ImportError.bad("Render setup")}
            cmd.commit();cmd.waitUntilCompleted()
            if let error=cmd.error {throw error}
            tex.getBytes(ctx.data!,bytesPerRow:w*4,from:MTLRegionMake2D(0,0,w,h),mipmapLevel:0)
            if input.camera == .overview {
                func brightness(_ x:Float,_ z:Float)->Int {
                    let xy=f.lens.project(V3(x,0,z))
                    let pixel=ctx.data!.assumingMemoryBound(to:UInt8.self).advanced(by:(Int(xy.y)*w+Int(xy.x))*4)
                    return Int(pixel[0])+Int(pixel[1])+Int(pixel[2])
                }
                for key in 21...108 {
                    let black=Keys.black(key)
                    let point=V3(Keys.x(key),black ? 0.54:0,black ? 2:5)
                    guard f.lens.pick(f.lens.project(point))==key else {throw ImportError.bad("Key hit test \(key)")}
                }
                for pitch in [21,108] {
                    let x=Keys.x(pitch),side:Float=pitch==21 ? -1:1
                    let outer=brightness(x+side*0.32,2),middle=brightness(x,2)
                    let block=brightness(x+side*1.24,2)
                    print("Endpoint",Keys.name(pitch),outer,middle,"side block",block)
                    guard outer*10>middle*8,block>32,block*2<outer,
                          f.lens.pick(f.lens.project(V3(x+side*1.24,0.45,2)))==nil else {
                        throw ImportError.bad("Shadow, missing block or extra key at \(pitch)")
                    }
                }
            }
            guard let image=ctx.makeImage(),let png=NSBitmapImageRep(cgImage:image).representation(using:.png,properties:[:]) else {throw ImportError.bad("PNG")}
            try png.write(to:out.appendingPathComponent(label+suffix+".png"))
        }
        try still(1,"-keys")
        if label=="before" {try still(3,"-reference")}
        input.names=true;input.rolls=true;input.notes=notes;input.motion=motion;input.time=6.17
        try still(1,"-labels")
        input.notes=[];input.motion=Motion([]);input.names=false;input.rolls=false
        input.camera = .overview
        try still(1,"-overview")
        for mode in [CameraMode.player,.film] {
            input.camera=mode
            for pitch in [21,108] {
                input.pan=Keys.x(pitch)+(pitch==21 ? 3:-3)
                try still(1,"-\(mode.rawValue)-\(pitch)")
            }
        }
        if !comparisons.isEmpty {
            let began=CFAbsoluteTimeGetCurrent()
            let mesh=try HandRig.Mesh(device:device,url:URL(fileURLWithPath:"Resources/Pianist.ivh"))
            print("Mesh setup ms",(CFAbsoluteTimeGetCurrent()-began)*1000)
            for (name,pose) in comparisons {
                input=pose
                let (peak,web,over)=skinStretch(mesh,frame(input.time))
                print("Stretch",name,peak,"web",web,"over",over)
                try still(1,name)
                guard web.isFinite,peak.isFinite,peak<3 else {throw ImportError.bad("Excessive skin stretch "+name)}
            }
        }
        print("device",device.name,"frames ready, hand comparisons",comparisons.count/2)
    }
}
