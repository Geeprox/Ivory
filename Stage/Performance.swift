import Foundation
import simd

typealias V3 = SIMD3<Float>
typealias V4 = SIMD4<Float>
typealias V2 = SIMD2<Float>
enum CameraMode:String,CaseIterable {
    case player="演奏者", top="俯视", film="电影", overview="88 键全景"
    var next:Self {
        switch self {
        case .player:return .top
        case .top:return .film
        case .film:return .overview
        case .overview:return .player
        }
    }
    var icon:String {
        switch self {
        case .player:return "camera.viewfinder"
        case .top:return "square.3.layers.3d.top.filled"
        case .film:return "film"
        case .overview:return "rectangle.split.3x1"
        }
    }
}
struct ManualFraming {
    var center:Float,zoom:Float
}
enum Room:String,CaseIterable {
    case night="夜曲",studio="琴房",stage="音乐厅",moon="月光"
    var index:Float {Float(Self.allCases.firstIndex(of:self)!)}
    var mix:Float {[14,6,26,21][Int(index)]}
}
struct StageClock {
    var origin:Double,host:Double,speed:Double,limit:Double
    var timing=PhraseClock()
    func score(_ now:Double)->Double {min(limit,timing.score(timing.play(origin)+max(0,now-host)*speed))}
}
struct StageInput {
    var time:Double
    var notes:[Note]
    var motion:Motion?
    var pressed:Set<Int>=[]
    var targets:Set<Int>=[]
    var camera=CameraMode.player
    var room=Room.night
    var opacity:Float=0.91, zoom:Float=1, lead:Double=3.1
    var rolls=true, numbers=true, hints=true, names=false
    var pan:Float=0, solfege=false, labelsOn=true, follow=true
    var part=Part.both
    var interval:Range<Double>?
    var numberAll=false
    var clock:StageClock?
}

struct Lens {
    let eye:V3, right:V3, up:V3, forward:V3, center:Float
    let width:Float, height:Float, distance:Float, zoom:Float
    let size:V2
    let origin:Float
    init(size:V2,mid:Float,input:StageInput) {
        self.size=size
        let aspect=size.x/max(size.y,1)
        center=mid;zoom=input.zoom
        let film=input.camera == .film
        let overhead=input.camera == .top || input.camera == .overview
        let t=Float(input.time)
        // A slightly higher, longer player lens keeps distal joints
        // legible even when the hands are at opposite sides of the frame.
        let pitch:Float = overhead ? 1.57:film ? 0.54+0.075*sin(t*0.24):1.015
        let yaw:Float=film ? 0.42*cos(t*0.18):0
        right=V3(cos(yaw),0,-sin(yaw))
        forward=V3(-sin(yaw)*cos(pitch),-sin(pitch),-cos(yaw)*cos(pitch))
        up=simd_cross(right,forward)
        width=max(film ? 16:22,(overhead ? 16.5:14.9)*aspect) / input.zoom
        height=width/aspect
        distance=overhead ? 550:width*(film ? 0.91:1.77)
        origin=overhead ? 0.395:film ? 0.46:0.421
        eye=V3(mid,0,0)-forward*distance
    }
    func project(_ p:V3)->V2 {
        let d=p-eye
        let scale=distance/max(0.001,simd_dot(d,forward))
        return (V2(0.5,origin)+V2(simd_dot(d,right)/width,-simd_dot(d,up)/height)*scale)*size
    }
    func pick(_ pixel:V2) -> Int? {
        let n=pixel/size-V2(0.5,origin)
        let ray=forward*distance+right*n.x*width-up*n.y*height
        for black in [true,false] {
            let p=eye+ray*((Float(black ? 0.54:0)-eye.y)/ray.y)
            guard p.z>=0,p.z<=(black ? 4.03:6.36) else {continue}
            if let key=(21...108).first(where:{Keys.black($0)==black && abs(Keys.x($0)-p.x)<(black ? 0.29:0.5)}) {return key}
        }
        return nil
    }
}

private func ease(_ p:Float)->Float {
    let t=max(0,min(1,p));return t*t*(3-2*t)
}
extension Motion.Sample {
    mutating func relaxDigits(_ local:[Note],_ t:Double,left:Bool,thumbRoom:Float)->[Float] {
        var free=[Float](repeating:1,count:5)
        var ready=[Float](repeating:0,count:5),pressure=ready
        var nearest=SIMD8<Float>(repeating:0.43)
        for n in local where n.left==left && (1...5).contains(n.finger) {
            let dt=max(n.start-t,t-n.end)
            let j=n.finger-1
            free[j]=min(free[j],ease(Float(dt/(n.start>t ? 0.195:0.182))))
            pressure[j]=max(pressure[j],1-ease(Float(dt/0.195)))
            let lead=Float(n.start-t)
            if lead>0 && lead<nearest[j] {
                nearest[j]=lead
                let weight=ease((Float(n.velocity)-72)/33)
                let lift=0.105*weight-0.037
                ready[j]=lift*ease((0.43-lead)/0.26)*ease(lead/0.12)
            }
        }
        pose.hover(left:left,free:free,ready:ready,pressure:pressure,load:pressure.max() ?? 0,
                   clearance:clearance,gesture:gesture,sweep:sweep,thumbRoom:thumbRoom,supports:support,drive:drive)
        return free
    }
}
struct Performance {
    var limited=false
    let lens:Lens
    var uniforms=[V4](), keyData=Array(repeating:V4.zero,count:128)
    var transforms=[simd_float4x4](), unavailable=Set<Int>(), tips=[Int:V3]()
    struct Caption {
        let id:Int, pitch:Int, position:V2, text:String, left:Bool, visibility:Float
    }
    var caption=[Caption](), guide=[(V2,String,Bool)]()
    let names:Bool
    // All sizes in logical points. Going from pause to play never
    // changes spacing, glyph size or whether a short note gets a label.
    let pixelsPerPoint:Float
    var articulation=[Float](repeating:0,count:34)
    var resting=[(V2,String,Bool)]()
    var joints=[V4](), bars=[V4](), labels=[(V2,String,Bool)]()
    func keyNameCoverage()->[Int:Float] {
        let opacity=uniforms[4].w
        guard opacity>0.01 else {return [:]}
        var covers=[Int:Float]()
        let scale=lens.size.x/lens.width
        for h in 0...1 {
            let density=uniforms[5][h+2]*min(1,opacity*1.6)
            if density<0.01 {continue}
            func projected(_ index:Int)->V2 {
                let p=joints[h*22+index]
                return lens.project(V3(p.x,p.y,p.z))
            }
            let wrist=projected(20),center=projected(8)
            var pads=[(V2,Float)]()
            for i in 0..<20 {
                let p=projected(i)
                pads.append((p,i%4==0 ? 0.72:0.54))
                if i%4==0 {
                    pads.append((simd_mix(wrist,p,V2(repeating:0.55)),1.14))
                } else {pads.append(((p+projected(i-1))*0.5,0.56))}
            }
            pads.append((wrist,1.42))
            for n in 21...108 where !Keys.black(n) {
                let p=lens.project(V3(Keys.x(n),0.02,5.95))
                if abs(center.x-p.x)>scale*9 {continue}
                var cover:Float=0
                for (point,radius) in pads {
                    let d=simd_distance(point,p)/scale
                    cover=max(cover,1-ease((d-radius)/0.47))
                }
                covers[n]=max(covers[n] ?? 0,cover*density)
            }
        }
        return covers
    }
    init(_ input:StageInput,size:V2,pixelsPerPoint:Float=1) {
        self.pixelsPerPoint=pixelsPerPoint
        names=input.names
        let t=input.time
        let notes=input.notes
        let span=input.motion?.longestNote ?? notes.reduce(0){max($0,$1.end-$1.start)}
        let begin=notes.lowerBound(t-1.5)
        let end=notes.lowerBound(t+max(3.7,input.lead))
        var local=Array(notes[begin..<end])
        if begin>0 && span>1.14 {
            // Keep the release envelope of a long tone alive. Removing
            // it on the note-off frame freed the finger in a single draw.
            local.insert(contentsOf:notes[notes.lowerBound(t-span-0.36)..<begin].filter{$0.end>t-0.36},at:0)
        }
        if let interval=input.interval {local.removeAll{!interval.contains($0.start)}}
        for n in local {
            let dt=Float(n.start-t)
            let depth=ease((0.064-dt)/0.064)*(1-ease(Float((t-n.end)/Keys.returnTime)))
            let pending=input.targets.contains(n.pitch)
            let hint:Float = input.hints && dt>0 ? 0.36*(1-ease(dt/0.51)):0
            let brightness=max(hint,pending && input.hints ? 0.85:depth)
            let other=keyData[n.pitch]
            let controls=depth>other.x || (depth==other.x && brightness>other.y)
            keyData[n.pitch]=V4(max(depth,other.x),max(brightness,other.y),controls ? (n.left ? -1:1):other.z,0)
        }
        for p in input.pressed where (21...108).contains(p) {keyData[p]=V4(1,1,2,0)}
        // The framing interval contains the whole preview in BOTH adjacent anchor shots.
        // Fit near corners in perspective as well as the strike line, even in a wide window.
        let overview=input.camera == .overview
        func framing(_ block:Int) -> V2 {
            let a=Double(block)*2.5
            let loTime=max(a-2.65,input.interval?.lowerBound ?? 0)
            let hiTime=max(loTime,min(a+2.65+input.lead,input.interval?.upperBound ?? .infinity))
            // The bounds belong to the *shot*, not this frame. Using the
            // current held pitches here changes both ends of a pan in one
            // frame when a long note ends. Include overlapping durations.
            let lower=notes.lowerBound(input.interval?.lowerBound ?? 0)
            let first=max(lower,notes.lowerBound(loTime-span))
            let end=notes.lowerBound(hiTime)
            var low:Float=99, high:Float = -99
            if overview {
                low=Keys.x(21);high=Keys.x(108)
            } else {
                for n in notes[first..<end] where n.end>=loTime {
                    low=min(low,n.x);high=max(high,n.x)
                }
                if low>high {
                    // During a silent block hold a deterministic framing,
                    // including when the same frame is reached via seek.
                    let upper=notes.lowerBound(input.interval?.upperBound ?? .infinity)
                    let x=lower<upper ? notes[min(upper-1,max(lower,end-1))].x:0
                    low=x;high=x
                }
            }
            let center=(low+high)*0.5
            var test=input
            if overview {test.zoom=1}
            for _ in 0..<6 {
                let c=Lens(size:size,mid:center,input:test)
                var factor:Float=1
                for x in [low-1.2,high+1.2] {
                    for p in [V3(x,0,0),V3(x,-0.42,6.4),V3(x,1.8,6.5)] {
                        let screen=c.project(p)/size
                        factor=max(factor,abs(screen.x-0.5)/0.445,(screen.y-c.origin)/(0.824-c.origin))
                    }
                }
                if factor<=1.0001 {break}
                test.zoom/=min(factor,4)
            }
            return V2(center,1/test.zoom)
        }
        let block=Int(t/2.5)
        let segment=framing(block)
        let blend=ease(Float(t-Double(block)*2.5)/2.5)
        let fit=overview ? segment:segment+(framing(block+1)-segment)*blend
        var scene=input
        let auto=input.follow || overview
        let center=auto ? fit.x:input.pan
        if auto {scene.zoom=1/fit.y}
        lens=Lens(size:size,mid:center,input:scene)
        uniforms=[V4(lens.eye,lens.distance),V4(lens.right,lens.width),V4(lens.up,lens.height),V4(lens.forward,lens.origin),
                  V4(size.x,size.y,Float(t),input.opacity),V4(input.room.index,center,0,0)]
        let motion=input.motion ?? Motion(local)
        let live=local.filter{$0.start<=t+0.00001 && $0.end>t}
        var samples=[input.part == .right ? nil:motion.sample(true,at:t,within:input.interval,local:local),
                     input.part == .left ? nil:motion.sample(false,at:t,within:input.interval,local:local)]
        // A unison passed between hands needs a prompt lateral release.
        // Give the departing hand a dedicated arc instead of alternating
        // which hand is faded during the few frames between attacks.
        if samples[0] != nil && samples[1] != nil {
            for n in local where t>=n.end-0.12 && t<n.end+0.32 {
                guard let other=local.first(where:{$0.pitch==n.pitch && $0.left != n.left && $0.start>=n.end && $0.start<n.end+0.12}) else {continue}
                let free=local.filter{$0.left==n.left && $0.start>n.start}.map(\.start).min() ?? (n.end+0.45)
                let until=min(free,n.end+0.32)
                guard until>other.start+0.04,t<until else {continue}
                let last=local.lazy.filter{$0.left==other.left && $0.start<other.start}.map(\.end).max() ?? (other.start-0.16)
                let approach=max(last,other.start-0.14)
                if approach<t && t<other.start && other.start-approach>0.04 {
                    let u=Float((t-approach)/(other.start-approach))
                    let arc=sin(.pi*u)
                    samples[other.left ? 0:1]?.pose.shift(V3(other.left ? -0.40:0.40,0.54,-0.22)*(arc*arc))
                }
                guard t>=n.end && !live.contains(where:{$0.left==n.left}) else {continue}
                let gap=other.start-n.end
                let u=min(1,Float((t-n.end)/max(0.048,gap)))
                let lead:Float=n.finger==1 && other.finger==1 ? 0.48*ease(Float((0.087-gap)/0.04)):0
                let lift=ease(u+lead*u*(1-u))
                let back=ease(Float((until-t)/min(0.21,until-other.start)))
                samples[n.left ? 0:1]?.pose.shift(V3(n.left ? -1.38:1.38,0.36,0.34)*lift*back)
            }
        }
        // Tuck an idle thumb towards its own palm before a hand-off. Ease in
        // by wrist separation and continuously relinquish the thumb for play.
        if let l=samples[0]?.pose,let r=samples[1]?.pose {
            let close=ease((7.6-(r.wrist.x-l.wrist.x))/2.6)
            if close>0 {
                for h in 0...1 {
                    var free:Float=1
                    for n in local where n.left==(h==0) && n.finger==1 {
                        free=min(free,ease(Float(max(n.start-t,t-n.end)/0.155)))
                    }
                    let tip=(h==0 ? l:r).tip(0)
                    let offset=V3(h==0 ? -1.28:1.28,h==0 ? -0.19:0.89,h==0 ? 0.54:0.06)*close*free
                    samples[h]?.pose.reach(0,tip+offset,left:h==0)
                }
            }
        }
        // A free hand can give the playing hand space. Move the entire rig
        // on a shallow arc and return before the next attack.
        if let l=samples[0]?.pose,let r=samples[1]?.pose {
            func free(_ left:Bool)->Float {
                var available:Float=1
                for n in local where n.left==left {
                    let before=Float(n.start-t)
                    let after=Float(t-n.end)
                    available=min(available,ease(max(before/0.24,after/0.18)))
                }
                return available
            }
            let leftFree=free(true),rightFree=free(false)
            let extent=max(0,min(7.8,6.82-(r.wrist.x-l.wrist.x)))
            // Account for the space occupied by the actual digits. Close
            // hand-offs can have enough wrist room and still catch a thumb.
            var extra:Float=0
            if r.wrist.x-l.wrist.x<7.5 && leftFree+rightFree>0 {
                for a in l.joints.prefix(20) {
                    for b in r.joints.prefix(20) where b.x-a.x<1.5 {
                        let yz=simd_length_squared(V2(a.y-b.y,a.z-b.z))
                        let width=a.w+b.w+0.12
                        if yz<width*width {
                            extra=max(extra,min(2.35,a.x-b.x+sqrt(width*width-yz)))
                        }
                    }
                }
            }
            let available=leftFree+rightFree
            let total=max(available,1)
            for i in 0...1 {
                let dx=max(extent/total,extra/max(0.65,available))*(i==0 ? leftFree:rightFree)
                if dx>0.001 {samples[i]?.pose.shift(V3(i==0 ? -dx:dx,min(0.98,dx*0.30),dx*0.12))}
            }
        }
        let thumbRoom:Float
        if let l=samples[0]?.pose,let r=samples[1]?.pose {
            thumbRoom=ease((r.wrist.x-l.wrist.x-6.9)/2.15)
        } else {thumbRoom=1}
        var freedom=[[Float]](repeating:[],count:2)
        var landing=Array(repeating:SIMD8<Float>.zero,count:2)
        for h in 0...1 where samples[h] != nil {
            if var sample=samples[h] {
                let free=sample.relaxDigits(local,t,left:h==0,thumbRoom:thumbRoom)
                var hand=sample.pose
                // Smooth the solved unloaded arc, including avoidance of
                // raised keys. Loaded digits never participate.
                for (j,target) in sample.relaxedArc.enumerated() where j>0 && free[j]>0 {
                    let wide=ease(sample.drive.wrist.w*1.65)
                    let u=sqrt(free[j])*(0.73+0.27*wide)*(1-0.23*wide*(1-free[j]))
                    let delta=target-hand.tip(j)
                    let scale=0.84*u/sqrt(1+simd_length_squared(delta)*5)
                    hand.reach(j,hand.tip(j)+delta*scale,left:h==0)
                }
                landing[h]=motion.guide(&hand,left:h==0,time:t,range:input.interval,free:free,keys:keyData)
                hand.alignHinges(left:h==0,free:free)
                freedom[h]=free
                samples[h]?.pose=hand
            }
        }
        if let l=samples[0]?.pose,let r=samples[1]?.pose,r.wrist.x-l.wrist.x<8.5 {
            // Share the clearance between the two unloaded thumbs. Let
            // local finger and key constraints run after this adjustment.
            let lf=freedom[0][0],rf=freedom[1][0]
            var turn:Float=0
            for a in l.joints[1...3] {
                for b in r.joints[1...3] {
                    let delta=V3(b.x-a.x,b.y-a.y,b.z-a.z)
                    let d=simd_length(delta)
                    let room=max(0,a.w+b.w+0.10-d)
                    let lever=max(0,l.joints[0].z-a.z)*lf+max(0,r.joints[0].z-b.z)*rf
                    turn=max(turn,(room-0.04*tanh(room/0.04))/max(1.0,lever))
                }
            }
            if turn>0 {
                let angle=0.13*tanh(turn/0.13)
                samples[0]?.pose.tuckThumb(angle:angle*lf,left:true)
                samples[1]?.pose.tuckThumb(angle:angle*rf,left:false)
            }
        }
        for h in 0...1 {
            samples[h]?.pose.makeRoom(left:h==0,free:freedom[h],keys:keyData,landing:landing[h])
        }
        var alpha=samples.map{$0?.opacity ?? 0}
        if let l=samples[0]?.pose,let r=samples[1]?.pose,alpha[0]*alpha[1]>0 {
            let separation=r.wrist.x-l.wrist.x
            var pad:Float=10
            for li in 1...3 {
                for ri in 1...3 {
                    pad=min(pad,simd_distance(l.joints[li],r.joints[ri]))
                }
            }
            // Close wrists are common in hand-offs. Keep both hands visible
            // when the digits are demonstrably clear of one another.
            var clearance=min(ease((separation-3.89)/0.81),ease((pad-0.9)/0.47))
            if clearance<1 {
                var gap:Float=10
                for a in l.joints.prefix(20) {
                    for b in r.joints.prefix(20) where abs(a.x-b.x)<1.3 {
                        gap=min(gap,simd_length(V3(a.x-b.x,a.y-b.y,a.z-b.z))-a.w-b.w)
                    }
                }
                if separation>3.6 {clearance=ease((gap+0.14)/0.175)}
            }
            if clearance<1 {
                let passive=live.last?.left==false ? 0:1
                alpha[passive]*=clearance
                if live.contains(where:{$0.left==(passive==0)}) {limited=true}
            }
        }
        for (index,sample) in samples.enumerated() {
            let left=index==0
            guard let sample else {
                joints+=Array(repeating:V4(999,999,999,0),count:22)
                transforms+=Array(repeating:matrix_identity_float4x4,count:17)
                continue
            }
            let hand=sample.pose
            joints+=hand.joints
            transforms+=hand.transforms
            limited=limited || sample.warned
            for n in live where n.left==left {
                let j=hand.joints[n.finger*4-1]
                let p=V3(j.x,j.y,j.z)
                tips[n.id]=p
                if abs(p.x-n.x)>0.13 || hand.unsupported.contains(n.id) {
                    unavailable.insert(n.id)
                    limited=true
                }
                if input.numbers && input.opacity>0 && alpha[index]>0.48 && !unavailable.contains(n.id) {
                    let knuckle=hand.joints[n.finger*4-2]
                    let pad=simd_mix(p,V3(knuckle.x,knuckle.y,knuckle.z),V3(repeating:0.55))
                    labels.append((lens.project(pad+V3(0,0.43,0)),String(n.finger),left))
                }
            }
            if input.hints || input.numbers {
                for n in local where n.left==left && t>=n.start-0.088 && t<=n.end+0.064 && !unavailable.contains(n.id) {
                    let weight:Float=t<n.start ? ease(Float((t-n.start+0.088)/0.088)):t<n.end ? 1:ease(Float((n.end+0.064-t)/0.064))
                    let j=index*17+HandRig.roots[n.finger-1]
                    for k in 0...2 {articulation[j+k]=max(articulation[j+k],weight*[0.63,0.94,1][k])}
                }
            }
            if input.numberAll && input.numbers && input.opacity>0 && alpha[index]>0.65 {
                let active=Set(live.filter{$0.left==left}.map(\.finger))
                for finger in 1...5 where !active.contains(finger) {
                    let j=hand.joints[finger*4-1]
                    let pos=lens.project(V3(j.x,j.y+0.69,j.z))
                    if pos.y<size.y*0.77 {resting.append((pos,String(finger),left))}
                }
            }
            if input.hints,let ahead=local.first(where:{$0.left==left && $0.start>t+0.04 && $0.start<t+1.45}),
               let previous=local.last(where:{$0.left==left && $0.start<=t}),
               abs(ahead.x-previous.x)>4.9 {
                let direction=ahead.x>previous.x
                let p=lens.project(V3(ahead.x,0,0))
                let x=min(size.x-65,max(65,p.x))
                guide.append((V2(x,p.y+size.y*0.063),(direction ? "→ ":"← ")+ahead.label,left))
            }
        }
        uniforms[5].z=alpha[0];uniforms[5].w=alpha[1]
        if input.rolls {
            for n in local where n.start-t<input.lead && n.end>t-0.12 {
                let a=lens.project(V3(n.x,Keys.black(n.pitch) ? 0.55:0.04,0.02))
                let travel=size.y*0.52/Float(input.lead)
                let foot=a.y-Float(max(0,n.start-t))*travel
                let head=min(foot-8*pixelsPerPoint,a.y-Float(n.end-t)*travel)
                let width=max(5*pixelsPerPoint,size.x/lens.width*(Keys.black(n.pitch) ? 0.38:0.51))
                bars.append(V4(a.x,head,foot,width))
                let fade=ease(Float((input.lead-n.start+t)/0.11))*ease(Float((n.end+0.12-t)/0.12))
                if input.labelsOn {
                    let text=input.solfege ? Keys.syllable(n.pitch):n.label
                    let y=head+(foot-head)*0.53
                    let visible=fade*ease((y/size.y-0.092)/0.052)*ease(Float((n.end+0.052-t)/0.11))
                    caption.append(Caption(id:n.id,pitch:n.pitch,position:V2(a.x,y),text:text,left:n.left,visibility:visible))
                }
                let now=Float(max(0,min(1,(t-n.start+0.09)/0.09)))*Float(max(0,min(1,(n.end+0.12-t)/0.12)))
                bars.append(V4((n.left ? -1:1)*fade,Float(n.velocity)/127,now,a.y))
                if bars.count>=800 {break}
            }
        }
    }
}
