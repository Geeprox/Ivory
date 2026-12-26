import Metal
import simd
import Foundation

// Bind-space coordinates in white-key widths. Positive Y faces the back of the hand.
// The source rig has a separate metacarpal for the thumb, not four identical fingers.
struct HandRig {
    static let roots=[14,2,5,11,8]
    static let bind:[V3]=[
        V3(-1.259,0.4,7.612),.zero,
        V3(-1.01,0.002,-3.861),V3(-1.192,-0.047,-5.309),V3(-1.252,-0.392,-6.16),
        V3(0.001,0.136,-3.644),V3(0.01,0.118,-5.452),V3(0.027,-0.264,-6.519),
        V3(1.728,-0.291,-3.541),V3(2.313,-0.387,-4.587),V3(2.638,-0.629,-5.229),
        V3(0.796,0.05,-3.528),V3(1.057,-0.007,-5.218),V3(1.172,-0.521,-6.159),
        V3(-0.699,-0.4,-0.981),V3(-1.896,-1.097,-2.352),V3(-2.41,-1.202,-3.322)]
    static let distal:[V3]=[V3(-0.554,-0.237,-0.798),V3(0.064,-0.369,-0.928),V3(0.062,-0.34,-0.939),V3(0.081,-0.369,-0.926),V3(0.336,-0.24,-0.911)].map{simd_normalize($0)}
    static let pads:[Float]=[0.72,0.51,0.675,0.625,0.415]
    static let radius:[Float]=[0.412,0.331,0.342,0.319,0.285]
    static let scale:Float=1.085
    static let segments:[V3] = roots.enumerated().map { j,i in
        V3(simd_distance(bind[i+1],bind[i]),simd_distance(bind[i+2],bind[i+1]),pads[j])*scale
    }
    // Angles in the palm frame, in radians. These are conservative rig
    // preferences for the teaching pose, not estimates of the player's ROM.
    static let splayLow:[Float]=[0,-0.51,-0.29,-0.26,-0.20]
    static let splayHigh:[Float]=[0,0.24,0.28,0.32,0.54]
    static let abduction:[Float]=[0,35,23,25,38]
    // Anticipate the edge with a smooth shoulder so the unloaded digit
    // does not snap up when its pad first reaches a black key.
    static func obstacle(_ pad:V4,travel:V2 = .zero)->Float {
        guard pad.z<4.95+travel.y else {return 0}
        let estimate=60+Int((pad.x*12/7).rounded())
        var h:Float=0
        for key in (estimate-3)...(estimate+3) where (21...108).contains(key) && Keys.black(key) {
            let dx=max(0,abs(pad.x-Keys.x(key))-0.275-travel.x)
            let dz=max(0,pad.z-4-travel.y)
            h=max(h,0.54*(1-smooth((hypot(dx,dz)-pad.w*0.24)/(pad.w+0.27))))
        }
        return h
    }
    // Support height for a round pad, relative to the unpressed white
    // surface. Include the front corners of the raised black keys.
    static func surface(_ pad:V4,keys:[V4]) -> Float? {
        guard pad.z>=0,pad.z<6.36,pad.x >= -23.5,pad.x<=28.5 else {return nil}
        let estimate=60+Int((pad.x*12/7).rounded())
        var y:Float = -1
        for key in max(21,estimate-2)...min(108,estimate+2) {
            let black=Keys.black(key)
            let dx=max(0,abs(pad.x-Keys.x(key))-(black ? 0.275:0.49))
            let dz=black ? max(0,pad.z-4):0
            let r2=pad.w*pad.w-dx*dx-dz*dz
            if r2<=0 {continue}
            let height:Float=(black ? 0.54:0)-keys[key].x*(black ? 0.059:0.042)*(pad.z+2.85)
            y=max(y,height+sqrt(r2)-pad.w)
        }
        return y > -1 ? y:nil
    }
    static func deepestKeyCorrection(_ pad:V4,keys:[V4])->V3 {
        guard pad.z>=0,pad.z<6.36,pad.x >= -23.5,pad.x<=28.5 else {return .zero}
        let estimate=60+Int((pad.x*12/7).rounded())
        var correction=V3.zero
        for key in max(21,estimate-2)...min(108,estimate+2) {
            let black=Keys.black(key)
            let half:Float=black ? 0.275:0.49
            let z=max(0,pad.z-(black ? 4:6.36))
            let x=pad.x-Keys.x(key)
            let dx=x-max(-half,min(half,x))
            if dx*dx+z*z>=pad.w*pad.w {continue}
            let y=pad.y-(black ? 0.54:0)+keys[key].x*(black ? 0.059:0.042)*(pad.z+2.85)
            let normal=V3(dx,max(0,y),z)
            let distance=simd_length(normal)
            if distance>=pad.w {continue}
            let lift=distance<0.0001 ? V3(0,pad.w-y,0):normal*((pad.w-distance)/distance)
            if simd_length_squared(lift)>simd_length_squared(correction) {correction=lift}
        }
        return correction
    }
    struct Vertex {
        var p,n,weights:V4
        var ids:SIMD4<UInt32>
    }
    // Blend rigid joint transforms before applying the reflection. Mixing
    // reflected matrices directly collapses skin at flexed knuckles.
    struct Joint {
        let real,dual:V4
        init(){real=V4(0,0,0,1);dual = .zero}
        init(_ m:simd_float4x4,left:Bool) {
            let mirror=V3(left ? -1:1,1,1)
            func unmirror(_ v:V4)->V3 {V3(v.x,v.y,v.z)*mirror}
            let basis=simd_float3x3(unmirror(m.columns.0)/HandRig.scale,
                                    unmirror(m.columns.1)/HandRig.scale,
                                    unmirror(m.columns.2)/HandRig.scale)
            let rotation=simd_quatf(basis).normalized
            let offset=simd_quatf(real:0,imag:unmirror(m.columns.3))
            real=rotation.vector
            dual=(offset*rotation).vector*0.5
        }
    }
    struct Mesh {
        var vertices:MTLBuffer
        var indices:MTLBuffer
        var count:Int
        var indexType:MTLIndexType = .uint16
        init(device:MTLDevice,url:URL) throws {
            if !FileManager.default.fileExists(atPath:url.path) {
                let (skin,faces)=HandRig.surfaceMesh()
                guard !skin.isEmpty,!faces.isEmpty,
                      let v=device.makeBuffer(bytes:skin,length:skin.count*MemoryLayout<Vertex>.stride),
                      let i=device.makeBuffer(bytes:faces,length:faces.count*MemoryLayout<UInt32>.stride)
                else {throw ImportError.bad("无法生成手部网格。")}
                vertices=v;indices=i;count=faces.count;indexType = .uint32
                return
            }
            let data=try Data(contentsOf:url)
            // Only the shipped GLB, never user-provided model files.
            guard data.count==1000448, data.prefix(4)==Data("glTF".utf8) else {throw ImportError.bad("手部模型数据不完整。")}
            let start=28+Int(data.withUnsafeBytes{$0.loadUnaligned(fromByteOffset:12,as:UInt32.self)})
            guard start+994560<=data.count else {throw ImportError.bad("手部网格读取失败。")}
            let mesh:[Vertex]=data.withUnsafeBytes { bytes in
                func vector(_ i:Int)->V3 {
                    let v=bytes.loadUnaligned(fromByteOffset:i,as:SIMD2<Float>.self)
                    return V3(v.x,v.y,bytes.loadUnaligned(fromByteOffset:i+8,as:Float.self))
                }
                func rotate(_ v:V3)->V3 {V3(v.x*0.975+v.y*0.223,-v.z,v.x*0.223-v.y*0.975)}
                return (0..<15655).map{i in
                    let p=rotate(vector(start+i*12)-V3(0.073,0.800,0.015))*10
                    let n=rotate(vector(start+187860+i*12))
                    let ids=bytes.loadUnaligned(fromByteOffset:start+500960+4*i,as:SIMD4<UInt8>.self)
                    let weights=bytes.loadUnaligned(fromByteOffset:start+563580+i*16,as:V4.self)
                    return Vertex(p:V4(p*HandRig.scale,1),n:V4(n,0),weights:weights,ids:SIMD4<UInt32>(truncatingIfNeeded:ids))
                }
            }
            guard let v=device.makeBuffer(bytes:mesh,length:mesh.count*MemoryLayout<Vertex>.stride),
                  let i=data.withUnsafeBytes({ptr in device.makeBuffer(bytes:ptr.baseAddress!+start+814060,length:179412)}) else {
                throw ImportError.bad("手部网格载入失败。")
            }
            vertices=v;indices=i;count=89706
        }
    }
}

// Original skin for a source-only build. Extract one continuous isosurface
// around the playing skeleton. The same skeletal motion and finger pressure
// drive this mesh and the optional local mesh.
extension HandRig {
    private struct Bone {
        let start:V3,axis:V3,length:Float,radius:Float,index:Int,section:Int
        func projection(_ p:V3)->Float {simd_dot(p-start,axis)}
        func distance(_ p:V3,_ t:Float)->Float {
            simd_length(p-start-axis*min(length,max(0,t)))
        }
    }
    static func surfaceMesh()->([Vertex],[UInt32]) {
        var bones=[Bone]()
        for (finger,root) in roots.enumerated() {
            for j in 0...2 {
                let a=bind[root+j]
                let v=j==2 ? distal[finger]*pads[finger]:bind[root+j+1]-a
                bones.append(Bone(start:a,axis:simd_normalize(v),length:simd_length(v),
                                  radius:radius[finger],index:root+j,section:j))
            }
        }
        func merge(_ a:Float,_ b:Float,_ r:Float)->Float {
            let w=max(0,r-abs(a-b))
            return min(a,b)-w*w/(4*r)
        }
        func field(_ p:V3)->Float {
            let t=min(1,max(0,(p.z+0.64)/8.25))
            let arm=p-V3(-1.26*t,0.4*t,8.25*t-0.64)
            let r=0.91+0.54*t
            var d=simd_length(arm*V3(1,1.31,1))-r
            if p.z>1 {return d}
            func oval(_ center:V3,_ size:V3)->Float {(simd_length((p-center)/size)-1)*size.y}
            d=merge(d,oval(V3(0.24,-0.06,-1.94),V3(1.66,0.66,1.85)),0.41)
            d=merge(d,oval(V3(0.31,-0.05,-2.99),V3(1.82,0.52,0.92)),0.32)
            d=merge(d,oval(V3(-0.78,-0.42,-1.65),V3(0.79,0.52,1.26)),0.25)
            if p.z > -0.18 || p.y>1.1 || p.y < -2.15 {return d}
            var digits:Float=10
            for b in bones {
                let u=b.projection(p)
                let f=min(1,max(0,u/b.length))
                let taper:Float=b.section==0 ? 1.24-0.16*f:b.section==1 ? 1.08-0.09*f:0.99+0.01*f
                digits=merge(digits,b.distance(p,u)-b.radius*taper,0.071)
            }
            return merge(d,digits,0.24)
        }
        func vertex(_ p:V3,_ n:V3)->Vertex {
            var pair=(1,0),weight=smooth((p.z+0.66)/1.46)
            if p.z < -0.48 {
                var closest:Float=1.59
                for b in bones {
                    let u=b.projection(p),distance=b.distance(p,u)/b.radius
                    guard distance<closest else {continue}
                    closest=distance
                    let blend=b.radius*1.05
                    if u<b.length/2 {
                        pair=(b.section==0 ? 1:b.index-1,b.index)
                        weight=smooth(0.5+u/(2*blend))
                    } else {
                        pair=(b.index,b.section==2 ? b.index:b.index+1)
                        weight=smooth(0.5+(u-b.length)/(2*blend))
                    }
                }
            }
            return Vertex(p:V4(p*scale,1),n:V4(n,0),weights:V4(1-weight,weight,0,0),
                          ids:SIMD4(UInt32(pair.0),UInt32(pair.1),1,1))
        }
        // Surface nets. Each straddling cell contributes one vertex.
        let step:Float=0.105,origin=V3(-4.2,-2.6,-8.4)
        let nx=79,ny=51,nz=182,plane=nx*ny
        let strides=[1,nx,plane]
        var values=[Float](repeating:0,count:plane*nz)
        var slots=[Int](repeating:-1,count:values.count)
        var vertices=[Vertex](),indices=[UInt32]()
        func point(_ x:Int,_ y:Int,_ z:Int)->V3 {origin+V3(Float(x),Float(y),Float(z))*step}
        for z in 0..<nz {for y in 0..<ny {for x in 0..<nx {
            values[z*plane+y*nx+x]=field(point(x,y,z))
        }}}
        let corners=[0,1,nx,1+nx,plane,plane+1,plane+nx,plane+nx+1]
        for z in 0..<nz-1 {for y in 0..<ny-1 {for x in 0..<nx-1 {
            let base=z*plane+y*nx+x
            let negative=values[base]<0
            guard corners.contains(where:{(values[base+$0]<0) != negative}) else {continue}
            var sum=V3.zero,gradient=V3.zero,count:Float=0
            for k in 0..<8 {
                let a=values[base+corners[k]]
                for j in 0..<3 where k & (1<<j)==0 {
                    let b=values[base+corners[k]+strides[j]]
                    gradient[j]+=b-a
                    if (a<0) != (b<0) {
                        var offset=V3(Float(k&1),Float((k>>1)&1),Float(k>>2))
                        offset[j]=a/(a-b)
                        sum+=offset;count+=1
                    }
                }
            }
            let normal=simd_length_squared(gradient)>1e-12 ? simd_normalize(gradient):V3(0,1,0)
            let i=UInt32(vertices.count)
            slots[base]=vertices.count
            vertices.append(vertex(point(x,y,z)+sum*(step/count),normal))
            for j in 0..<3 where (values[base+strides[j]]<0) != negative {
                let u=strides[(j+1)%3],v=strides[(j+2)%3]
                guard base>=u+v,slots[base-u]>=0,slots[base-v]>=0,slots[base-u-v]>=0 else {continue}
                let a=UInt32(slots[base-u]),b=UInt32(slots[base-u-v]),c=UInt32(slots[base-v])
                indices+=negative ? [i,a,b,i,b,c]:[i,c,b,i,b,a]
            }
        }}}
        return (vertices,indices)
    }
}

// Relative directions in the plane of the keys, in a frame running from
// wrist to knuckle centre. The camera data cannot supply key height.
struct FingerCoordination:Decodable {
    let neutral,turn,extend:[[Float]]
    static let shared:FingerCoordination? = {
        let url=Bundle.main.url(forResource:"synergy",withExtension:"json") ?? URL(fileURLWithPath:"Resources/synergy.json")
        guard let data=try? Data(contentsOf:url),let fit=try? JSONDecoder().decode(Self.self,from:data),
              fit.neutral.count==5,fit.neutral.allSatisfy({$0.count==2 && abs($0[0])<1 && (0.5...1).contains($0[1])}),
              [fit.turn,fit.extend].allSatisfy({$0.count==5 && $0.allSatisfy{$0.count==5 && $0.allSatisfy{abs($0)<1.5}}})
        else {return nil}
        return fit
    }()
    struct Gesture {
        var angle=SIMD8<Float>.zero,length=SIMD8<Float>.zero
        // The driving fingers come from solved contacts, never from the
        // displaced idle fingers. This keeps the prediction non-recursive.
        mutating func add(_ pose:Pose,notes:[Note],side:Float,weight:Float) {
            guard let fit=FingerCoordination.shared else {return}
            let forward=pose.forward(side)
            for note in notes where (1...5).contains(note.finger) {
                let j=note.finger-1
                let p=pose.joints[j*4+3]-pose.joints[j*4]
                let ray=V2(p.x*side,-p.z)
                let a=atan2(ray.x*forward.y-ray.y*forward.x,simd_dot(ray,forward))
                angle[j]+=0.42*tanh((a-fit.neutral[j][0])/0.42)*weight
                let d=simd_length(ray)/HandRig.segments[j].sum()
                length[j]+=0.25*tanh((d-fit.neutral[j][1])/0.25)*weight
            }
        }
    }
    func response(_ j:Int,_ gesture:Gesture)->V2 {
        var delta=V2.zero
        for k in 0..<5 where j != k {
            delta+=V2(turn[j][k]*gesture.angle[k],extend[j][k]*gesture.length[k])
        }
        return delta
    }
}

// Six low-motion 3D configurations. Drive their relative weights with
// smooth load envelopes. A chord contributes a mixture, not a switch to
// a different pose each time one note enters or leaves.
struct HandSupport {
    private static let shape:[[V3]] = {
        let url=Bundle.main.url(forResource:"poise",withExtension:"json") ?? URL(fileURLWithPath:"Resources/poise.json")
        guard let bytes=try? Data(contentsOf:url),let rows=try? JSONDecoder().decode([[[Float]]].self,from:bytes),
              rows.count==56,rows.enumerated().allSatisfy({i,row in row.count==4 && row.allSatisfy{
                  $0.count==3 && abs($0[0])<0.8 && abs($0[2])<0.7 &&
                  (i<6 ? (0.12...1.3).contains($0[1]):abs($0[1])<0.5)
              }}) else {return []}
        return rows.map{$0.map{V3($0[0],$0[1],$0[2])}}
    }()
    static var calibrated:Bool {!shape.isEmpty}
    private var weight=SIMD8<Float>.zero
    private var response=simd_float4x4(.zero,.zero,.zero,.zero)
    private var intensity:Float=0
    // Add the transient deviations around an attack once, even when a
    // tone is carried through several successive chord anchors.
    mutating func lead(_ note:Note,at t:Double) {
        let u=Float((t-note.start)*59.94/3+4)
        guard u>0,u<9,Self.calibrated else {return}
        let column=6+10*(note.finger-1)
        let i=Int(u),v=u-Float(i)
        let envelope=smooth(min(u,9-u)*0.42)*(0.45+Float(note.velocity)/190)
        intensity+=envelope
        for k in 0..<4 where note.finger != k+2 {
            let a=Self.shape[column+i][k],b=Self.shape[column+i+1][k]
            let da=(b-Self.shape[column+max(i-1,0)][k])*0.5
            let db=(Self.shape[column+min(i+2,9)][k]-a)*0.5
            let pos=a+(b-a)*smooth(v)+(da*(1-v)-db*v)*(v*(1-v))
            response[k]+=V4(pos,0)*envelope
        }
    }
    func movement(_ j:Int)->V3 {
        let v=response[j-1]
        return V3(v.x,v.y,v.z)/sqrt(1+intensity*intensity*0.48)
    }
    mutating func load(_ n:Note,at time:Double) {
        let j=n.finger-1
        // Analytic rise and decay of a critically damped response.
        // Start before the stroke. Let the neighbouring fingers follow
        // the unloading hand with different delays, even on a long hold.
        let age=time-n.start,after=time-n.end
        let level=Double(n.velocity)/127
        func response(_ x:Double)->Float {
            let u=min(12,max(0,x))
            return Float(1-(1+u)*exp(-u))
        }
        let build=response((age+0.215)/(0.073-0.02*level))
        let tail=response(after/0.077)
        weight[j]=max(weight[j],build*(1-tail)*Float(0.67+level*0.33))
    }
    func resting(_ j:Int)->V3 {
        guard Self.calibrated else {return V3(-0.16,0.53,0)}
        let table=Self.shape,neutral=table[5][j-1]
        var sum:Float=0,delta=V3.zero
        for i in 0..<5 where i != j {
            let w=weight[i]
            sum+=w
            delta+=(table[i][j-1]-neutral)*w
        }
        return neutral+delta/(1.18+sum*0.6)
    }
    // Let the thenar side carry the weight of the thumb. As load
    // transfers to the little finger, the hand rolls the opposite way.
    var arch:Float {
        0.064+0.057*weight[0]+0.020*weight[1]-0.028*weight[3]-0.046*weight[4]
    }
    var tilt:Float {0.036*(weight[0]-weight[4])+0.018*(weight[1]-weight[3])}
}

extension Pose {
    func forward(_ side:Float)->V2 {
        let knuckles=(joints[4]+joints[8]+joints[12]+joints[16])*0.25-joints[20]
        return simd_normalize(V2(side*knuckles.x,-knuckles.z))
    }
}

private typealias Q=simd_quatf
private func rotate(_ angle:Float,_ axis:V3)->Q {Q(angle:angle,axis:axis)}
private func smooth(_ x:Float)->Float {let t=min(1,max(0,x));return t*t*(3-2*t)}
private func xyz(_ v:V4)->V3 {V3(v.x,v.y,v.z)}
private let lateral=V3(1,0,0), vertical=V3(0,1,0)

// A wrist plan is computed from overlapping windows, not from a nearest-note jump.
struct Wrist {
    var arch:Float=0
    var fan=false
    var longitudinal:Float=0
    var roll:Float=0
    var passage:Float=0
    var whiteCenter:Float?
    var left:Bool
    var pos:Float, depth:Float, lift:Float, yaw:Float
    var strikes=[Int:(Note,Float,Float)]()
    static let rest:[Float]=[-2.27,-1.13,0.04,1.16,2.42]
    init(left:Bool,local:[Note],t:Double,center:Float) {
        self.left=left
        let sign:Float=left ? -1:1
        var sum:Float=0,weight:Float=0,black:Float=0,force:Float=0
        var lower:Float = -100, upper:Float=100, thumb:Float=0
        for n in local where n.left==left {
            let dt=Float(n.start-t), after=Float(t-n.end)
            let approach=1-smooth((dt-0.058)/0.36)
            let fade=1-smooth((after-0.015)/0.27)
            let settle=(1-smooth((dt-0.022)/0.097))*(1-smooth(after/0.079))
            let w=approach*fade+0.44*(1-smooth((dt-0.05)/0.73))*(1-smooth(after/0.55))+settle
            guard w>0 else {continue}
            let j=n.finger-1, ideal=n.x-sign*Self.rest[j]
            weight+=w;sum+=ideal*w
            let amount=Keys.black(n.pitch) ? (j==0 ? 1.27:1.0):0
            black=max(black,Float(amount)*approach*fade)
            if j==0 {thumb=max(thumb,approach*fade)}
            let play=(1-smooth((dt-0.008)/0.091))*(1-smooth(after/0.135))
            force=max(force,play*Float(n.velocity)/127)
            let reach:Float=[1.25,0.92,0.86,0.88,1.02][j]+(1-settle)*54
            lower=max(lower,ideal-reach);upper=min(upper,ideal+reach)
            if let old=strikes[j] {
                let newPriority = n.start<=t && t<n.end
                let oldPriority = old.0.start<=t && t<old.0.end
                if !newPriority && (oldPriority || old.2>play || (old.2==play && old.1>approach*fade)) {continue}
            }
            strikes[j]=(n,approach*fade,play)
        }
        let base=center+sign*3.48
        let estimated=sum/max(weight,0.001)
        let desired=base+(estimated-base)*smooth(weight/0.46)
        pos=lower<=upper ? max(lower,min(upper,desired)):0.5*(lower+upper)
        depth=black
        yaw=0.18-0.042*black
        lift=0.155*(1-force)-0.08*thumb+0.14*black
    }
}

struct Pose {
    var joints=[V4]()
    var labels=[(V3,String,Bool)]()
    var rotations=Array(repeating:simd_quatf(angle:0,axis:V3(1,0,0)),count:17)
    var transforms=Array(repeating:matrix_identity_float4x4,count:17)
    var unsupported=Set<Int>()
    var activeTips=[Int:V3]()
    var strain:Float=0
    var crowdedPad=false
    mutating func bind(_ i:Int,_ q:simd_quatf,_ point:V3,_ hand:Float) {
        rotations[i]=q
        let basis=simd_float3x3(q)
        let scale=V3(hand,1,1)*HandRig.scale
        let shift=(point-q.act(HandRig.bind[i])*HandRig.scale)*V3(hand,1,1)
        transforms[i]=simd_float4x4(V4(basis.columns.0*scale,0),V4(basis.columns.1*scale,0),V4(basis.columns.2*scale,0),V4(shift,1))
    }
    init(_ w:Wrist, time:Double, height:[V4], crowd:Float) {
        let sign:Float=w.left ? -1:1, size=HandRig.scale
        let yaw=w.yaw
        var origin=V3(w.pos*sign+3.5*sin(yaw),1.68+w.lift,10.07-1.13*w.depth+w.longitudinal)
        let main=rotate(yaw,vertical)*rotate(0.055+0.018*w.depth+w.arch,lateral)*rotate(-0.036+w.roll,V3(0,0,1))
        // Solve the longitudinal wrist position against every held note, including octaves.
        for (j,(n,reach,_)) in w.strikes where reach>0 {
            let i=HandRig.roots[j]
            let base=main.act(HandRig.bind[i])*size
            let root=origin+base
            let black=Keys.black(n.pitch)
            let keyY:Float=(black ? 0.16:-0.4)+HandRig.radius[j]*size
            let span=size*(simd_distance(HandRig.bind[i],HandRig.bind[i+1])+simd_distance(HandRig.bind[i+1],HandRig.bind[i+2])+HandRig.pads[j])
            let dz=sqrt(max(0.1,sq(span*0.991)-sq(n.x*sign-root.x)-sq(keyY-root.y)))
            let end:Float=black ? (j==0 ? 3.76:3.62):j==0 ? 6.0:5.74
            origin.z=min(origin.z,end+dz-base.z+(1-reach)*3.4)
        }
        origin.z=max(7.94,origin.z)
        // Both forearms point back towards their own elbow. The angle
        // follows register, key depth and pressure instead of sliding in parallel.
        let natural=atan((7.5-origin.x)*0.038)
        let elbow=yaw+0.24*tanh((natural-yaw)/0.39)
        strain+=max(0,abs(natural-yaw)-0.17)*3
        let axis=simd_normalize(V3(tan(elbow),-0.035-w.lift*0.10,1))
        let fore=rotate(w.roll*0.72,axis)*Q(from:simd_normalize(HandRig.bind[0]),to:axis)
        bind(0,fore,origin+fore.act(HandRig.bind[0])*size,sign)
        bind(1,main,origin,sign)
        let contactZ:[Float]=[5.96,4.43,4.34,4.42,4.94]
        var aims=[V3](), weights=[Float]()
        for j in 0..<5 {
            var x=w.pos*sign+Wrist.rest[j]
            let restReach:[Float]=[4.56,6.91,7.26,6.96,6.02]
            var z=origin.z-restReach[j]
            var y:Float=j==0 ? 0.76+w.depth*0.23:1.03+w.depth*0.115
            if let center=w.whiteCenter {x=center*sign+Float(j-2)}
            if w.passage>0 {
                // Keep the thumb on the player's side of the long fingers.
                // The metacarpal moves inward under the arch, never through it.
                if j==0 {x+=1.13*w.passage;z+=0.36*w.passage;y-=0.14*w.passage}
                if j==1 || j==2 {y+=0.17*w.passage;z-=0.16*w.passage}
            }
            if j==0 && w.whiteCenter==nil {x+=min(0.65,max(0,6.5-crowd)*0.5);z+=0.16*max(0,6.5-crowd)}
            let (n,push,play)=w.strikes[j].map{(Optional($0.0),$0.1,$0.2)} ?? (nil,0,0)
            if let n {
                let black=Keys.black(n.pitch)
                let pre=min(1,play+0.035)
                let dx=n.x*sign-x
                x+=dx*min(push,max(pre,1-smooth((abs(dx)-0.55)*0.72)))
                z+=((black ? (j==0 ? 3.46:3.15):contactZ[j])-z)*push
                let keyY:Float=(black ? 0.54:0)-height[n.pitch].x*(black ? 0.059:0.042)*(z+2.85)
                y+=(keyY+HandRig.radius[j]*size-y)*play+sin(.pi*push)*0.18
            }
            aims.append(V3(x,y,z));weights.append(push)
        }
        for _ in 0..<4 {
            for j in 1..<5 {
                let a=1-weights[j-1],b=1-weights[j]
                let diff=aims[j]-aims[j-1]
                let room:Float=j==1 ? 0.91-w.passage*min(1.24,abs(diff.z)*0.78):0.82
                let overlap=max(0,room-diff.x)
                aims[j-1].x-=a*overlap/max(0.001,a+b)
                aims[j].x+=b*overlap/max(0.001,a+b)
            }
        }
        for j in 0..<5 {
            let index=HandRig.roots[j]
            let rest=HandRig.bind
            let root=origin+main.act(rest[index])*size
            var dest=aims[j]
            let first=rest[index+1]-rest[index],second=rest[index+2]-rest[index+1]
            let L=V3(simd_length(first),simd_length(second),HandRig.pads[j])*size
            let total=L.x+L.y+L.z
            // Slide along the key before asking the hand to move. No bone is scaled to bridge a gap.
            let side=dest.x-root.x, drop=dest.y-root.y
            let horizontal=sqrt(max(0,sq(total*0.992)-sq(side)-sq(drop)))
            dest.z=max(dest.z,root.z-horizontal)
            dest.z=min(dest.z,j==0 ? 6.01:5.91)
            if let (n,_,play)=w.strikes[j],play>0.985 && Keys.black(n.pitch) {dest.z=min(dest.z,3.67)}
            // Keep joint flexion in the forward hemisphere. A tucked thumb and
            // a black-key strike use different ranges. Never aim backwards at the wrist.
            let ratio:Float=j==0 ? 1.64:1.54
            let maxFlex:Float=j==0 ? 1.16:1.47
            let short=sq(L.x+L.y*cos(maxFlex)+L.z*cos(maxFlex*ratio))+sq(L.y*sin(maxFlex)+L.z*sin(maxFlex*ratio))
            let maxZ=root.z-sqrt(max(0.25,short-sq(side)-sq(drop)))
            let black=w.strikes[j].map{Keys.black($0.0.pitch) && $0.2>0.8} ?? false
            // The entire pad has to fit in front of the black key, not
            // just its centre. Leave room for the small roll under load.
            let front:Float=black || weights[j]<0.96 ? 0.8:4+HandRig.radius[j]*size+0.05
            // Let unloaded fingers follow their neighbours in a low,
            // rounded arch, rather than pointing out past the black keys.
            // A quiet index or middle finger can open further than the
            // shorter outside digits. A loaded finger keeps its solved arc.
            let resting:Float=[0.85,0.83,0.81,0.90,0.98][j]
            let playing:Float=w.fan && (j==1 || j==4) ? 0.45:1
            let optimal=j==0 ? resting:resting+(playing-resting)*weights[j]
            let ideal2=sq(L.x+L.y*cos(optimal)+L.z*cos(optimal*ratio))+sq(L.y*sin(optimal)+L.z*sin(optimal*ratio))
            let bestZ=root.z-sqrt(max(0.36,ideal2-sq(side)-sq(drop)))
            let back:Float=black ? (j==0 ? 3.77:3.65):j==0 ? 6.07:5.92
            dest.z=min(root.z-0.49,max(front,min(back,max(root.z-horizontal,min(maxZ,bestZ)))))
            if let (note,_,play)=w.strikes[j],play>0.98 {
                dest.y=(black ? 0.54:0)-height[note.pitch].x*(black ? 0.059:0.042)*(dest.z+2.85)+HandRig.radius[j]*size
            }
            let offset=dest-root
            let dist=max(0.001,simd_length(offset))

            let pole=j==0 ? V3(-0.82,0.38,0.08):V3(0,1,-0.18)

            // Solve linked PIP/DIP flexion. The thumb abducts in its own plane.
            var lo:Float=0, hi:Float=maxFlex
            for _ in 0..<12 {
                let a=(lo+hi)/2
                let d2=sq(L.x+L.y*cos(a)+L.z*cos(a*ratio))+sq(L.y*sin(a)+L.z*sin(a*ratio))
                if d2>sq(dist) {lo=a} else {hi=a}
            }
            let flex=(lo+hi)*0.5
            let angle=atan2(L.y*sin(flex)+L.z*sin(flex*ratio),L.x+L.y*cos(flex)+L.z*cos(flex*ratio))
            // All three phalanges bend in a common plane. Limit lateral spread
            // at the base only. PIP and DIP have no independent lateral rotation.
            var local=j==0 ? offset:main.inverse.act(offset)
            let outward=(HandRig.abduction[j]-2)*Float.pi/180
            let minYaw=j==0 ? -1.28:w.fan && j==1 ? -outward:HandRig.splayLow[j]
            let maxYaw=j==0 ? -0.065+w.passage*0.29:w.fan && j==4 ? outward:HandRig.splayHigh[j]
            // When a finger is curled almost vertically, the tip's X/Z
            // ratio is a poor proxy for abduction. A slight inclination of
            // the entire hinge plane resolves the residual sideways offset.
            var plane=main
            if j>0 && w.arch>0 && local.y < -1.0 {
                let dx=local.x-min(-local.z*tan(maxYaw),max(-local.z*tan(minYaw),local.x))
                let tilt=min(0.135,max(-0.135,dx/(-local.y)))
                let q=rotate(tilt,V3(0,0,1))
                plane=main*q
                local=q.inverse.act(local)
            }
            let requested=atan2(local.x,-local.z)
            let azimuth=min(maxYaw,max(minYaw,requested))
            let radial=V3(sin(azimuth),0,-cos(azimuth))
            let incline=atan2(-local.y,max(0.01,hypot(local.x,local.z)))
            let baseAngle=min(1.12,max(-0.28,incline-angle))
            if j>0 && weights[j]>0.9 {
                let rest=(minYaw+maxYaw)*0.5
                let extent=abs((azimuth-rest)*2/(maxYaw-minYaw))
                strain+=extent*extent*0.64+abs(flex-0.9)*0.45
            }
            func direction(_ x:Float)->V3 {
                if j==0 {
                    let a=radial*cos(incline)-vertical*sin(incline)
                    let b=simd_normalize(pole-a*simd_dot(pole,a))
                    return a*cos(angle-x)+b*sin(angle-x)
                }
                // A curled fingertip can point back toward the player on
                // a white key under an arch spanning a nearby black key.
                let pitch=min(2.53,baseAngle+x)
                return plane.act(radial*cos(pitch)-vertical*sin(pitch))
            }
            var point=root
            let restDirections=[simd_normalize(first),simd_normalize(second),HandRig.distal[j]]
            let r=HandRig.radius[j]*size
            for k in 0..<3 {
                let unit=direction([0,flex,flex*ratio][k])
                let q=Q(from:simd_normalize(main.act(restDirections[k])),to:unit)*main
                bind(index+k,q,point,sign)
                joints.append(V4(point*V3(sign,1,1),r))
                point+=unit*L[k]
            }
            let actual=point*V3(sign,1,1)
            joints.append(V4(actual,r))
            if let (n,push,play)=w.strikes[j],push>0.97 {
                if play>0.98 {
                    activeTips[n.id]=actual
                    // A fully depressed key tilts. Verify the actual pad
                    // position on its surface after solving the finger.
                    let black=Keys.black(n.pitch)
                    let surface:Float=(black ? 0.54:0)-height[n.pitch].x*(black ? 0.059:0.042)*(actual.z+2.85)
                    if w.fan && j>0 && abs(main.inverse.act(direction(0)).x)>sin(outward) {unsupported.insert(n.id)}
                    if !black && actual.z<4+r {
                        let overlap=simd_length(HandRig.deepestKeyCorrection(V4(actual,r),keys:height))
                        if overlap>0.002 {crowdedPad=true}
                        strain+=min(32,overlap*340)
                    }
                    strain+=abs(actual.y-r-surface)*16
                    if abs(n.x-actual.x)>0.13 || abs(dest.y-actual.y)>0.13 ||
                        abs(actual.y-r-surface)>0.13 || actual.z<(black ? 0.4:4.15) ||
                        actual.z>(black ? 3.8:6.21) {unsupported.insert(n.id)}
                }
                if time<=n.end && !unsupported.contains(n.id) {labels.append((actual+V3(0,0.76,0),String(j+1),w.left))}
            }
        }
        joints.append(V4(origin*V3(sign,1,1),1.15))
        joints.append(V4((origin+fore.act(HandRig.bind[0])*size)*V3(sign,1,1),1.47))
    }
}
private func sq(_ a:Float)->Float {a*a}
