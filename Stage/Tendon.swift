import Foundation
import simd

// A reduced muscle-driven hand, in normalised fibre length and maximal
// isometric force. This is a controller for a rig, not clinical anatomy.
// References: Millard et al. (PMC3705831), finger force paths (PMC4121160).
// Positive q = flexion at MCP, PIP, DIP and ulnar deviation, respectively.
// The thumb uses its own CMC, MCP, IP and opposition moment arms.
struct MusclePath {
    private(set) var activation:Float=0.02
    private(set) var fibre:Float=1
    private(set) var tension:Float=0.02

    // A shortening muscle develops less force, a lengthening one more.
    // Solve for fibre velocity against an elastic series tendon. Implicit
    // tendon extension at the end of the step avoids stiff spring chatter.
    mutating func step(_ excitation:Float,excursion:Float,dt:Float)->Float {
        let drive=max(0,min(1,excitation))
        let tau:Float=drive>activation ? 0.027:0.068
        activation+=(drive-activation)*dt/(tau+dt)
        let stretch=1.011-excursion-fibre
        let d=fibre-1
        let active=activation/(1+6*d*d)
        let passive=max(0,d-0.045)
        let elastic=passive*passive*9
        let stride=dt*6
        // Normalised velocity in [-1,1]. Unilateral tendon, force-length,
        // force-velocity, and a parallel viscous element. Monotone residual.
        var v:Float=0
        for _ in 0..<4 {
            let s=max(0,stretch-stride*v)
            let k:Float=v<0 ? 3:2
            let denom=1+k*abs(v)
            let slope:Float=v<0 ? 4:0.95
            let force=active*(1+slope*v/denom)+elastic+0.22*v
            let deriv=active*slope/(denom*denom)+0.22+320*s*stride
            v=max(-1,min(1,v+(160*s*s-force)/deriv))
        }
        fibre=max(0.63,min(1.43,fibre+stride*v))
        let e=max(0,1.011-excursion-fibre)
        tension=min(1.4,160*e*e)
        return tension
    }
}

private struct DigitUnit {
    var deep=MusclePath(),superficial=MusclePath(),extensor=MusclePath()
    var intrinsic=MusclePath(),radial=MusclePath(),ulnar=MusclePath()
    var angle=V4.zero,velocity=V4.zero

    // The long tendons cross the wrist. Superficial flexion stops at
    // the middle phalanx. Intrinsics flex MCP but extend through the hood.
    // Joint state is a displacement about the captured low hand posture.
    mutating func integrate(thumb:Bool,drive:Float,unload:Float,contact:Float,
                            side:Float,shared:Float,wrist:Float,dt:Float)->Float {
        let f=thumb ? V4(0.04,0.104,0.11,0):V4(0.14,0.12,0.075,0)
        let s=thumb ? V4(0.04,0.112,0,0):V4(0.12,0.10,0,0)
        let e=thumb ? V4(-0.08,-0.09,-0.08,0):V4(-0.145,-0.093,-0.055,0)
        let h=thumb ? V4(0.12,0.045,0,0.06):V4(0.13,-0.085,-0.054,0)
        let u=V4(0,0,0,thumb ? 0.114:0.081)
        let cross=wrist*0.058
        let a=deep.step(0.026+drive*0.52+shared*0.12,excursion:simd_dot(f,angle)+cross,dt:dt)
        let b=superficial.step(0.022+drive*0.36+shared*0.08,excursion:simd_dot(s,angle)+cross,dt:dt)
        let c=extensor.step(0.041+unload*0.28+drive*0.09+shared*0.047,excursion:simd_dot(e,angle)-cross,dt:dt)
        let i=intrinsic.step(0.026+0.36*drive+0.23*shared,excursion:simd_dot(h,angle),dt:dt)
        let excursion=simd_dot(u,angle)
        let spread=ulnar.step(0.022+max(0,side),excursion:excursion,dt:dt)
            - radial.step(0.022+max(0,-side),excursion:-excursion,dt:dt)
        let pressure=V4(0.086,0.046,0.019,0)*contact
        let torque=f*a+s*b+e*c+h*i+u*spread-pressure
        // Passive interphalangeal coupling and damped joint limits.
        let lag=angle.z-0.56*angle.y
        let limit=V4(0.36,0.37,0.24,thumb ? 0.38:0.24)
        let residual=angle-simd_clamp(angle,-limit,limit)
        let restoring=angle*V4(0.29,0.22,0.18,0.17)+residual*2.4
        let load=torque-restoring+V4(0,0.56*lag,-lag,0)*0.34
        velocity=(velocity+load*(dt*3800))/(1+dt*57)
        angle=simd_clamp(angle+velocity*dt,-limit,limit)
        return 0.058*(a+b-c)
    }
}

struct HandDrive {
    var thumb=V4.zero,index=V4.zero,middle=V4.zero,ring=V4.zero,little=V4.zero
    // Wrist flexion, roll, transferred load, opening of supported wide grips.
    var wrist=V4.zero

    func digit(_ j:Int)->V4 {
        switch j {case 0:return thumb;case 1:return index;case 2:return middle;case 3:return ring;default:return little}
    }
    static func interpolate(_ a:Self,_ b:Self,_ c:Self,_ d:Self,_ t:Float)->Self {
        func cubic(_ p:V4,_ q:V4,_ r:V4,_ s:V4)->V4 {
            let chord=(r-q)*(t*t*(3-2*t))
            let slopes=((r-p)*(1-t)-(s-q)*t)*(0.5*t*(1-t))
            return q+chord+slopes
        }
        return Self(thumb:cubic(a.thumb,b.thumb,c.thumb,d.thumb),
                    index:cubic(a.index,b.index,c.index,d.index),
                    middle:cubic(a.middle,b.middle,c.middle,d.middle),
                    ring:cubic(a.ring,b.ring,c.ring,d.ring),
                    little:cubic(a.little,b.little,c.little,d.little),
                    wrist:cubic(a.wrist,b.wrist,c.wrist,d.wrist))
    }
}

// Integrate once at 180 Hz. Playback only reads a C1 path at score time,
// independent of display cadence. A rest longer than the settling time
// starts a new span, avoiding a dense cache over hours of silence.
struct TendonPath {
    private struct Section {
        let start:Double
        var frames:[HandDrive]
    }
    private var sections=[Section]()
    private static func ramp(_ u:Double)->Float {
        let t=Float(max(0,min(1,u)))
        return t*t*(3-2*t)
    }
    init(_ anchors:[Motion.Anchor]) {
        var strokes=[Note](),known=Set<Int>()
        for a in anchors where a.safe {
            for n in a.notes where (1...5).contains(n.finger) && known.insert(n.id).inserted {
                strokes.append(n)
            }
        }
        strokes.sort{$0.start<$1.start}
        var lo=0,stored=0
        while lo<strokes.count {
            let start=strokes[lo].start-0.50
            var end=strokes[lo].end,hi=lo+1
            while hi<strokes.count && strokes[hi].start<end+1.4 {
                end=max(end,strokes[hi].end);hi+=1
            }
            let duration=end+0.88-start
            // Keep the geometric solver available on malformed or
            // exceptionally long imports without unbounded allocations.
            guard duration.isFinite,duration>0,duration<=3600,stored+Int(duration*60)<216000 else {
                sections=[];return
            }
            var frames=[HandDrive]()
            frames.reserveCapacity(Int(duration*60)+2)
            var digits=Array(repeating:DigitUnit(),count:5)
            var flexor=MusclePath(),extensor=MusclePath(),radial=MusclePath(),ulnar=MusclePath()
            var wrist=V4.zero,speed=V4.zero
            var tail=lo,active=[Int]()
            let dt:Float=1/180
            for k in 0...Int(ceil(duration*60))*3 {
                let t=start+Double(k)/180
                active.removeAll{strokes[$0].end<t-0.21}
                while tail<hi && strokes[tail].start<t+0.22 {active.append(tail);tail+=1}
                var drive=SIMD8<Float>.zero,load=drive,unload=drive,side=drive
                var open:Float=0
                for m in active.indices {
                    let n=strokes[active[m]],j=n.finger-1
                    let age=t-n.start,off=t-n.end
                    let strike=Self.ramp((age+0.135)/0.118)*(1-Self.ramp((off+0.025)/0.088))
                    let level=Float(n.velocity)/127
                    let weight=strike*(0.49+0.44*level)
                    drive[j]=max(drive[j],weight*(1-0.32*Self.ramp(age/0.16)))
                    load[j]=max(load[j],Self.ramp((age+0.042)/0.064)*(1-Self.ramp(off/0.062))*(0.51+0.38*level))
                    let lift=Self.ramp((off+0.064)/0.108)*(1-Self.ramp((off-0.044)/0.134))
                    unload[j]=max(unload[j],lift*(1-strike*0.65))
                    // Only simultaneously supported fingers create a span.
                    // Do not arch the palm across two successive single notes.
                    for l in (m+1)..<active.count {
                        let other=strokes[active[l]]
                        let width=abs(n.x-other.x)
                        let finish=min(n.end,other.end)
                        guard width>3.45,finish>other.start+0.018 else {continue}
                        let envelope=Self.ramp((t-other.start+0.21)/0.19)*(1-Self.ramp((t-finish)/0.18))
                        let amount=envelope*Self.ramp(Double(width-3.45)/2.1)
                        open=max(open,amount)
                        side[min(j,other.finger-1)]=min(side[min(j,other.finger-1)],-amount*0.42)
                        side[max(j,other.finger-1)]=max(side[max(j,other.finger-1)],amount*0.42)
                    }
                }
                var net:Float=0,force:Float=0,lever:Float=0
                for j in 0..<5 {
                    // Greater common drive between the middle, ring and
                    // little fingers, less across the independent thumb.
                    let inside=j>0 ? drive[j-1]*(j==1 ? 0.32:0.71):0
                    let outside=j<4 ? drive[j+1]*(j<2 ? 0.46:0.74):0
                    let shared=(inside+outside)*0.59+open*0.46
                    net+=digits[j].integrate(thumb:j==0,drive:drive[j],unload:unload[j],contact:load[j],
                                             side:side[j],shared:shared,wrist:wrist.x,dt:dt)
                    force+=load[j]
                    lever+=load[j]*Float(j-2)*0.5
                }
                let mass=force/(1+0.62*force)
                let roll=lever/(1+0.50*force)
                let f=flexor.step(0.045+0.31*mass,excursion:0.17*wrist.x,dt:dt)
                let e=extensor.step(0.045+0.10*mass+0.28*open,excursion:-0.17*wrist.x,dt:dt)
                let r=radial.step(0.036+max(0,-roll)*0.55,excursion:-0.16*wrist.y,dt:dt)
                let u=ulnar.step(0.036+max(0,roll)*0.55,excursion:0.16*wrist.y,dt:dt)
                let moment=V4((f-e)*0.17+net*0.32-mass*0.039,(u-r)*0.16,mass,open)
                let target=moment*V4(2.6,3.5,1,1)
                speed=(speed+(target-wrist)*(dt*780))/(1+dt*52)
                wrist+=speed*dt
                if k%3==0 {
                    frames.append(HandDrive(thumb:digits[0].angle,index:digits[1].angle,
                        middle:digits[2].angle,ring:digits[3].angle,little:digits[4].angle,wrist:wrist))
                }
            }
            sections.append(Section(start:start,frames:frames))
            stored+=frames.count;lo=hi
        }
    }
    func sample(_ t:Double,within range:Range<Double>?)->HandDrive {
        var lo=0,hi=sections.count
        while lo<hi {let mid=(lo+hi)/2;if sections[mid].start<=t {lo=mid+1} else {hi=mid}}
        guard lo>0 else {return HandDrive()}
        let section=sections[lo-1],a=section.frames
        let u=(t-section.start)*60
        guard u>=0,u<Double(a.count-1) else {return HandDrive()}
        let j=Int(u)
        let pose=HandDrive.interpolate(a[max(0,j-1)],a[j],a[j+1],a[min(j+2,a.count-1)],Float(u-Double(j)))
        // Fade at isolated phrase boundaries to avoid priming a different
        // exercise with an impulse from just outside it.
        let rest=HandDrive()
        let limit=min(t-section.start,Double(a.count-1)/60-(t-section.start))
        let margin=range.map{min(t-$0.lowerBound,$0.upperBound-t)} ?? 1
        let weight=Self.ramp(min(limit,margin)/0.16)
        return weight>=1 ? pose:HandDrive.interpolate(rest,rest,pose,pose,weight)
    }
}
