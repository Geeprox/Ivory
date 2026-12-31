import MetalKit

#if MOVEMENT && !CORE_TEST
@main
#endif
enum Movement {
    static func checkCamera() {
        let edges=[Note(id:0,track:0,pitch:21,velocity:70,start:0,end:0.8,release:0.8,left:true,finger:5),
                   Note(id:1,track:0,pitch:108,velocity:74,start:0,end:0.8,release:0.8,left:false,finger:5)]
        let arms=Motion(edges)
        for size in [V2(920,610),V2(1440,900),V2(1920,720),V2(980,1200)] {
            for cam in CameraMode.allCases {
                for zoom:Float in [0.9,1.35] {
                    let f=Performance(StageInput(time:0.04,notes:edges,motion:arms,camera:cam,zoom:zoom),size:size)
                    for n in edges {
                        for dx:Float in [-0.5,0.5] {
                            for z:Float in [0.1,6.4] {
                                let u=f.lens.project(V3(n.x+dx,-0.42,z))/size
                                precondition(u.x>0.01 && u.x<0.99 && u.y>0.06 && u.y<0.84)
                            }
                        }
                        precondition(f.lens.pick(f.lens.project(V3(n.x,0,5.8)))==n.pitch)
                    }
                }
            }
        }
        print("A0 and C8 in frame at both zoom levels for all camera modes and window sizes")
    }
    #if MOVEMENT
    static func approachError(_ note:Note,_ pad:V4,_ depth:Float)->Float {
        let black=Keys.black(note.pitch)
        let y=Float(black ? 0.54:0)-depth*(black ? 0.059:0.042)*(pad.z+2.85)
        let dx=max(0,abs(pad.x-note.x)-(black ? 0.275:0.49))
        let dz=max(0,pad.z-(black ? 4:6.36),-pad.z)
        return simd_length(V3(dx,pad.y-pad.w-y,dz))
    }
    // A hint is an optical cue. It must never move a key or a fingertip.
    static func checkTransition() throws {
        let repeatKey=[Note(id:0,track:0,pitch:60,velocity:76,start:0.25,end:0.50,release:0.50,finger:2),
                       Note(id:1,track:0,pitch:60,velocity:78,start:0.72,end:1.04,release:1.04,finger:2)]
        let motion=Motion(repeatKey,fixed:[0,1])
        var depth:Float=0,tip:Float=0
        for i in 48...96 {
            let t=Double(i)/120
            func sample(_ hint:Bool,_ pending:Bool)->Performance {
                Performance(StageInput(time:t,notes:repeatKey,motion:motion,targets:pending ? [60]:[],hints:hint),size:V2(1440,900))
            }
            let original=sample(false,false)
            for f in [sample(true,false),sample(true,true)] {
                depth=max(depth,abs(f.keyData[60].x-original.keyData[60].x))
                tip=max(tip,simd_distance(f.joints[29],original.joints[29]))
            }
        }
        print("Repeated key 120 Hz, max hint-dependent depth",depth,"tip",tip)
        guard depth<0.0001,tip<0.0001 else {throw ImportError.bad("Hint changed a physical contact")}
        // Staggered attacks and lifts can share the same chord pose.
        // Check the contact transitions, including the short interval
        // when another digit is already loading this hand.
        for pitches in [[60,64,67],[61,65,68],[60,65,72],[60,64,72],[60,72]] {
            var notes=[Note]()
            for j in pitches.indices {
                let start=0.40+0.020*Double(j),end=0.70+0.030*Double(j)
                let fingers=pitches.count==2 ? [1,5]:[1,3,5]
                notes.append(Note(id:j,track:0,pitch:pitches[j],velocity:74,start:start,end:end,release:end,finger:fingers[j]))
            }
            let original=notes
            let grip=Motion(notes,simplify:true)
            notes=grip.apply(notes)
            var breach:Float=0,error:Float=0,speed:Float=0,overlap:Float=0
            var approach=[Float]()
            var previous=[Int:V4]()
            var count=0
            for i in 36...105 {
                let t=Double(i)/120
                let f=Performance(StageInput(time:t,notes:notes,motion:grip),size:V2(1440,900))
                for note in notes {
                    let pad=f.joints[(note.left ? 0:22)+4*(note.finger-1)+3]
                    if let p=previous[note.id] {speed=max(speed,simd_distance(p,pad))}
                    previous[note.id]=pad
                    if t<note.start && f.keyData[note.pitch].x>=0.25 {
                        approach.append(approachError(note,pad,f.keyData[note.pitch].x))
                    }
                    guard let surface=HandRig.surface(pad,keys:f.keyData) else {continue}
                    let gap=pad.y-pad.w-surface
                    overlap=max(overlap,simd_length(HandRig.deepestKeyCorrection(pad,keys:f.keyData)))
                    if note.start<=t && t<note.end {error=max(error,abs(gap));count+=1}
                    else {breach=max(breach,-gap)}
                }
            }
            print("Staggered",pitches,"contacts",count,"held gap",error,"vertical clearance deficit",breach,"overlap",overlap,"max step",speed,"limited",grip.limitedNotes.count,"omitted",grip.omitted.count,"moved",grip.reassigned.count)
            print("Key descent",pitches,"peak error",approach.max() ?? .infinity)
            guard !approach.isEmpty,approach.allSatisfy({$0<0.025}) else {
                print("FAIL: fingertip detached during key descent")
                exit(1)
            }
            guard grip.limitedNotes.isEmpty,grip.omitted.isEmpty,notes.map(\.start)==original.map(\.start),
                  notes.map(\.pitch)==pitches,count>0,error<0.06,speed<0.30,overlap<0.30 else {
                print("FAIL: staggered hand contact")
                exit(1)
            }
        }
    }
    static func checkHandoffs() {
        checkTransfers()
        for (name,pitch,finger,end) in [("held",72,5,1.12),("overlap",72,5,0.712),("step",62,2,0.70),
                                        ("rest",62,2,0.54),("repeat",60,1,0.70),("leap",79,5,0.70)] {
            let input=[Note(id:0,track:0,pitch:60,velocity:82,start:0.40,end:end,release:end,finger:1),
                       Note(id:1,track:0,pitch:pitch,velocity:88,start:0.70,end:1.03,release:1.03,finger:finger)]
            let motion=Motion(input,fixed:[0,1]),notes=motion.apply(input)
            var history=[[V4]](),wrist:Float=0,digit:Float=0,contact:Float=0
            var step:Float=0,lag:Float=0
            for i in 55...106 {
                let t=Double(i)/120
                let f=Performance(StageInput(time:t,notes:notes,motion:motion),size:V2(1440,900))
                let frame=f.joints
                for n in notes where n.start<=t && t<n.end {
                    let pad=frame[21+4*n.finger]
                    let black=Keys.black(n.pitch)
                    let surface=Float(black ? 0.54:0)-f.keyData[n.pitch].x*(black ? 0.059:0.042)*(pad.z+2.85)
                    contact=max(contact,abs(pad.y-pad.w-surface))
                }
                if history.count==2 {
                    func change(_ k:Int)->Float {simd_length(frame[k]-2*history[1][k]+history[0][k])}
                    wrist=max(wrist,change(42))
                    for j in 1...5 {
                        let k=21+j*4
                        digit=max(digit,change(k))
                        step=max(step,simd_distance(frame[k],history[1][k]))
                    }
                    history.removeFirst()
                }
                history.append(frame)
                if i==78 {lag=simd_distance(frame[42],motion.right[1].pose.joints[20])}
            }
            let gap=notes[1].start-notes[0].end
            print("Handoff",name,"gap ms",gap*1000,"wrist",wrist,"digit",digit,"step",step,"contact",contact,"remaining at -50ms",lag,"limited",motion.limitedNotes.count)
            let expected=["held":(-0.421 ... -0.419),"overlap":(-0.013 ... -0.011),"step":(-0.0001 ... 0.0001),
                          "rest":(0.159 ... 0.161),"repeat":(0.05 ... 0.09),"leap":(0.13 ... 0.25)]
            guard motion.limitedNotes.isEmpty,contact<0.025,expected[name]!.contains(gap),
                  notes.map(\.finger)==input.map(\.finger),
                  name=="leap" || (wrist<0.02 && digit<0.18 && step<0.19) else {
                print("FAIL: discontinuous motion or wrong articulation",name)
                exit(1)
            }
        }
        let repeated=[Note(id:0,track:0,pitch:64,velocity:110,start:0.65,end:0.78,release:0.78,finger:3),
                      Note(id:1,track:0,pitch:64,velocity:105,start:0.87,end:1.05,release:1.05,finger:3)]
        let motion=Motion(repeated,fixed:[0,1])
        func fingertip(_ t:Double)->V4 {
            Performance(StageInput(time:t,notes:repeated,motion:motion),size:V2(1440,900)).joints[33]
        }
        let jump=simd_distance(fingertip(0.4399),fingertip(0.4401))
        print("Repeat preview boundary",jump)
        guard jump<0.002 else {print("FAIL: repeat preview moved the previous finger");exit(1)}
        // An adjacent attack must neither stretch a written rest nor cut a held note short.
        for end in [0.70,0.66,0.54] {
            var score=Study.rightFive.score
            score.study=nil
            score.notes=[Note(id:0,track:0,pitch:60,velocity:82,start:0.40,end:end,release:end),
                         Note(id:1,track:0,pitch:62,velocity:88,start:0.70,end:1.03,release:1.03)]
            let edits=[0:Assignment(left:false,finger:1),1:Assignment(left:false,finger:2)]
            let keys=Fingering.arrange(score,tracks:[0],version:.playable,edits:edits)
            let pair=Motion(keys,fixed:[0,1],simplify:true).apply(keys)
            guard pair.count==2,abs(pair[0].end-end)<0.0001 else {
                print("FAIL: written release",end,pair.map(\.end))
                exit(1)
            }
        }
        let exercise=Study.staccato.score.notes
        let played=Motion(exercise,fixed:Set(exercise.map(\.id))).apply(exercise)
        let beat=exercise[1].start-exercise[0].start
        let lengths=played.map{($0.end-$0.start)/beat}
        print("Fixed exercise, held percent of beat",lengths.map{Int(($0*100).rounded())})
        // The wrist may need a little lead time for the 4→1 return. It must
        // keep a connected first half and the exact written short releases.
        guard played.count==exercise.count,zip(played,exercise).allSatisfy({$0.start==$1.start && $0.finger==$1.finger}),
              lengths[TouchDrill.joined.span].allSatisfy({$0>=0.90 && $0<=0.971}),
              lengths[TouchDrill.detached.span].allSatisfy({abs($0-0.34)<0.0001}) else {
            print("FAIL: teaching contrast lost to hand motion")
            exit(1)
        }
        for hand in [false,true] {
            let score=(hand ? Study.leftFive:Study.rightFive).score
            let keys=score.notes,planned=Motion(keys,fixed:Set(keys.map(\.id))).apply(keys)
            let gap=zip(planned,planned.dropFirst()).map{$1.start-$0.end}
            print("Five-finger",hand ? "LH":"RH","gaps ms",gap.map{Int(($0*1000).rounded())})
            guard zip(keys,planned).allSatisfy({$0.finger==$1.finger && $0.end >= $1.end-1e-6}),
                  gap.filter({$0<0.02}).count>=4 else {print("FAIL: five-finger line shortened");exit(1)}
        }
    }
    static func checkTransfers() {
        for shift in [2,5,7] {
            func transfer(_ early:Double,_ pedal:Bool,reset:Bool=false)->(gap:Double,tip:Float,wrist:Float,overlap:Float) {
                let end=0.95-early
                var events=pedal ? [PedalEvent(time:0.64,down:true),PedalEvent(time:1.2,down:false)]:[]
                if reset {events.insert(contentsOf:[PedalEvent(time:0.82,down:false),PedalEvent(time:0.92,down:true)],at:1)}
                var notes=[Note]()
                for i in 0..<4 {
                    let until=i<2 ? end:1.4
                    notes.append(Note(id:i,track:0,pitch:(i%2==0 ? 60:64)+(i<2 ? 0:shift),velocity:76,
                                      start:i<2 ? 0.35:0.95,end:until,release:pedal && i<2 ? 1.2:until,finger:i%2==0 ? 1:3))
                }
                let path=Motion(notes,fixed:[0,1,2,3],simplify:true,pedalEvents:events)
                let played=path.apply(notes)
                guard played.count==notes.count,path.limitedNotes.isEmpty,played.map(\.finger)==notes.map(\.finger)
                else {print("FAIL: test chord could not be played using the specified fingers",shift);exit(1)}
                var previous=[V4](),speed:Float=0,overlap:Float=0,wrist:Float=0
                for i in 72...120 {
                    let input=StageInput(time:Double(i)/120,notes:played,motion:path)
                    let f=Performance(input,size:V2(1440,900))
                    if !previous.isEmpty {
                        wrist=max(wrist,simd_distance(f.joints[42],previous[42])*120)
                        for k in stride(from:25,through:41,by:4) {
                            let p=f.joints[k]
                            speed=max(speed,simd_distance(p,previous[k])*120)
                            overlap=max(overlap,simd_length(HandRig.deepestKeyCorrection(p,keys:f.keyData)))
                        }
                    }
                    previous=f.joints
                }
                return (1000*(0.95-played[0].end),speed,wrist,overlap)
            }
            let a=transfer(0,false),b=transfer(0.001,false),c=transfer(0,true),d=transfer(0,true,reset:true)
            print("Chord transfer",shift,"ms, tip/s, wrist/s, pad deficit: dry",a,"1 ms earlier",b,"pedal",c)
            guard abs(a.gap-b.gap)<=1.01,abs(d.gap-a.gap)<=1.01,c.gap>=a.gap,
                  [a,b,c,d].allSatisfy({$0.tip<78 && $0.wrist<Motion.maxSpeed && $0.overlap<0.30}) else {
                print("FAIL: inconsistent damper support or implausible jump",shift,d)
                exit(1)
            }
        }
    }
    static func checkRig() throws {
        guard HandSupport.calibrated else {throw ImportError.bad("Missing 3D hand profile")}
        guard let fit=FingerCoordination.shared else {throw ImportError.bad("Missing digit profile")}
        var input=FingerCoordination.Gesture()
        input.angle[2]=0.15
        precondition(fit.response(3,input).x>0.03 && fit.response(2,input) == .zero)
        let notes=[Note(id:0,track:0,pitch:48,velocity:72,start:0.25,end:2.5,release:2.5,left:true,finger:3),
                   Note(id:1,track:0,pitch:76,velocity:72,start:0.25,end:2.5,release:2.5,left:false,finger:3)]
        let motion=Motion(notes,fixed:[0,1])
        func frame(_ t:Double)->Performance {
            Performance(StageInput(time:t,notes:notes,motion:motion),size:V2(1600,1000))
        }
        let first=frame(2.4999),last=frame(2.5001)
        let release=zip(first.joints,last.joints).map{simd_distance($0,$1)}.max()!
        // A long hold crosses the renderer's local search horizon.
        guard release<0.05,first.tips.count==2,last.tips.isEmpty,
              frame(2.4999).joints==first.joints else {throw ImportError.bad("Discontinuous release")}
        var error:Float=0
        for (i,m) in first.transforms.enumerated() {
            let j=HandRig.Joint(m,left:i<17)
            let q=simd_quatf(vector:j.real)
            let d=simd_quatf(vector:j.dual)
            let mirror=V3(i<17 ? -1:1,1,1)
            let point=HandRig.bind[i%17]
            let original=m*V4(point,1)
            let posed=(q.act(point*HandRig.scale)+(d*q.inverse).imag*2)*mirror
            error=max(error,simd_distance(V4(posed,1),original))
        }
        guard error<0.0001 else {throw ImportError.bad("Wrong hand transform")}
        print("Replayed long hold: release step",release,"skin transform error",error)
        try checkSupport()
    }
    static func checkSupport() throws {
        var actuator=MusclePath()
        let dt:Float=1/180
        for _ in 0..<90 {_=actuator.step(0.02,excursion:0,dt:dt)}
        let initial=actuator.tension
        let onset=actuator.step(0.74,excursion:0,dt:dt)
        for _ in 0..<72 {_=actuator.step(0.74,excursion:0,dt:dt)}
        let holdForce=actuator.tension
        let unloading=actuator.step(0,excursion:0,dt:dt)
        for _ in 0..<160 {_=actuator.step(0,excursion:0,dt:dt)}
        guard initial<onset,onset<holdForce,unloading>holdForce*0.80,
              actuator.tension<initial,actuator.tension>=0 else {throw ImportError.bad("Tendon activation")}
        let pair=[Note(id:0,track:0,pitch:60,velocity:70,start:0.4,end:1.15,release:1.15,finger:1),
                  Note(id:1,track:0,pitch:72,velocity:84,start:0.4,end:1.15,release:1.15,finger:5)]
        let chord=Motion(pair,fixed:[0,1])
        let plan=TendonPath(chord.right)
        let before=plan.sample(0.36,within:nil),during=plan.sample(0.8,within:nil)
        let after=plan.sample(1.18,within:nil)
        guard before.wrist.w>0,during.wrist.w>0.9,after.wrist.z>0.01,
              plan.sample(1.85,within:nil).wrist.w<0.01,
              during.ring==plan.sample(0.8,within:nil).ring else {throw ImportError.bad("Wide grip or recovery")}
        print("Tendon ramp",initial,onset,holdForce,unloading,actuator.tension,"span",before.wrist.w,during.wrist.w,after.wrist.w)
        // Isolate a white-key thumb hold, then a whole-hand rest. The
        // other hand has no notes, so it cannot mask a poor hand shape.
        let hold=Note(id:0,track:0,pitch:60,velocity:70,start:0.40,end:1.6,release:1.6,left:false,finger:1)
        var support=HandSupport()
        support.lead(hold,at:hold.start)
        let response=(1...4).map{support.movement($0)}
        guard response.allSatisfy({simd_length($0)>0.001}),
              simd_distance(response[2],response[3])>0.01 else {throw ImportError.bad("Uniform digit motion")}
        let line=[hold,Note(id:1,track:0,pitch:64,velocity:64,start:2.8,end:3.5,release:3.5,left:false,finger:3)]
        let motion=Motion(line,fixed:[0,1])
        for t in [0.85,2.12] {
            let f=Performance(StageInput(time:t,notes:line,motion:motion),size:V2(1600,1000))
            guard !f.limited,f.tips.count==(t<1.6 ? 1:0),f.uniforms[5].w>0.9 else {
                throw ImportError.bad("Lost hand during release")
            }
            let inc=(1...4).map { j -> Float in
                let k=22+4*j
                return asin(simd_normalize(f.joints[k+1]-f.joints[k]).y)*180 / .pi
            }
            print("Thumb study",t,"free digit angles",inc)
            guard inc.reduce(0,+)<0,inc.max()!<6 else {throw ImportError.bad("Unloaded fingers extending")}
        }
    }
    static func main() throws {
        setbuf(stdout,nil)
        try checkRig()
        try checkTransition()
        checkHandoffs()
        checkCamera()
        let root=URL(fileURLWithPath:CommandLine.arguments[1])
        if CommandLine.arguments.contains("--voicing") {
            let score=try MIDIReader.read(PracticeFiles.midi)
            let notes=Fingering.arrange(score,tracks:score.initialTracks,version:.playable)
            let motion=Motion(notes,simplify:true)
            print("Allocation",notes.count,"omitted",motion.omitted.count,"unreachable",motion.limitedNotes.count,"shared",motion.reassigned.count)
            let arranged=motion.apply(notes)
            var faint=0,missing=0
            for n in arranged {
                let t=n.start+0.013
                let frame=Performance(StageInput(time:t,notes:arranged,motion:motion),size:V2(1440,900))
                let alpha=frame.uniforms[5][n.left ? 2:3]
                if alpha<0.20 {faint+=1}
                guard alpha<=0.48 else {continue}
                missing+=1
                let keys=arranged.filter{$0.start<=t && $0.end>t}
                let shapes=keys.map {($0.left ? -1:1)*$0.finger}
                let j=frame.joints
                var gap:Float=10,pair=[Int]()
                for i in 0..<20 {
                    for k in 22..<42 {
                        let d=simd_length(V3(j[i].x-j[k].x,j[i].y-j[k].y,j[i].z-j[k].z))-j[i].w-j[k].w
                        if d<gap {gap=d;pair=[i,k-22]}
                    }
                }
                print("Obscured",String(format:"%.3f",t),n.left,alpha,shapes,"wrists",j[42].x-j[20].x,"gap",gap,pair)
            }
            print("Faint contacts",faint,"with suppressed guidance",missing)
            for cue in Cue.group(notes) where cue.notes.contains(where:{motion.omitted.contains($0.id)}) {
                let ordered=cue.notes.sorted{$0.x<$1.x}
                let x=ordered.first!.x
                let offsets=ordered.map{Int(($0.x-x)*10)}
                let parts=ordered.map{($0.left ? -1:1)*$0.finger}
                let gaps=[motion.left,motion.right].map { line -> [Int] in
                    let prev=line.last{$0.t<cue.time}
                    let next=line.first{$0.t>cue.time}
                    return [Int(1000*(cue.time-(prev?.notes.map(\.end).max() ?? 0))),Int(1000*((next?.t ?? score.duration)-(cue.notes.map(\.end).max() ?? cue.time)))]
                }
                print("Inner loss",String(format:"%.2f",cue.time),parts,offsets,gaps)
                for side in [true,false] where ordered.contains(where:{$0.left==side && motion.omitted.contains($0.id)}) {
                    let keys=ordered.filter{$0.left==side}
                    let native=Motion(keys)
                    for a in (side ? native.left:native.right) {
                        let errors=a.notes.map { n -> [Int] in
                            let k=n.finger*4-1,pad=a.pose.joints[k]
                            let dark=Keys.black(n.pitch)
                            let y:Float=(dark ? 0.54:0)-(dark ? 0.059:0.042)*(pad.z+2.85)
                            return [dark ? -n.finger:n.finger,Int(100*(pad.x-n.x)),Int(100*(pad.y-pad.w-y)),Int(100*pad.z)]
                        }
                        print("Residual",side,a.safe,errors)
                    }
                }
            }
            return
        }
        if CommandLine.arguments.contains("--grip") {
            let hard=[49,52,61].enumerated().map { i,p in
                Note(id:i,track:0,pitch:p,velocity:76,start:0.25,end:1,release:1,left:true,finger:[5,4,1][i])
            }
            for fixed in [Set<Int>(),Set(hard.map(\.id))] {
                let motion=Motion(hard,fixed:fixed,simplify:true)
                print("fixed",fixed,"omitted",motion.omitted,"limited",motion.limitedNotes,"moved",motion.reassigned)
                for hand in [motion.left,motion.right] {
                    for a in hand {print("grip",a.notes.map{($0.pitch,$0.finger)},a.wrist,a.safe)}
                }
            }
            return
        }
        if CommandLine.arguments.count>2 {
            for path in CommandLine.arguments.dropFirst(2) where path != "--strict" {
                let score=try MIDIReader.read(URL(fileURLWithPath:path))
                let keys=Fingering.arrange(score,tracks:score.initialTracks,version:.playable)
                var motion=Motion(keys,simplify:true,pedalEvents:score.pedalEvents)
                motion.voice(Dictionary(uniqueKeysWithValues:Voicing.perform(motion.apply(keys),score).map{($0.id,$0)}))
                if let rate=ProcessInfo.processInfo.environment["IVORY_SLOW"].flatMap(Double.init),rate>=0.25,rate<1 {
                    let normal=motion.apply(keys)
                    _=motion.pace(rate)
                    let slow=motion.apply(keys)
                    precondition(slow.count==normal.count && zip(normal,slow).allSatisfy{
                        $0.id==$1.id && $0.pitch==$1.pitch && $0.start==$1.start && $0.end<=$1.end
                    })
                    if score.hasHarmony {precondition(motion.limitedNotes.isEmpty && motion.omitted.isEmpty)}
                    print(path,"Real-time phrase clock at",rate)
                    audit(slow,motion,timing:PhraseClock(slow,score:score),rate:rate)
                    continue
                }
                print(path,keys.count,"notes",motion.limitedNotes.count,"limited",motion.omitted.count,"omitted")
                let played=motion.apply(keys)
                print("Staggered onsets",(motion.left+motion.right).reduce(0){ count,anchor in
                    count+anchor.notes.filter{$0.start>anchor.t}.count
                })
                if let head=ProcessInfo.processInfo.environment["IVORY_HANDOFF"].flatMap(Double.init) {
                    let assigned=Dictionary(uniqueKeysWithValues:keys.map{($0.id,$0.finger)})
                    let grips=motion.right
                    let transitions=zip(grips,grips.dropFirst()).filter { a,b in
                        guard let x=a.notes.last,let y=b.notes.last,b.notes.count==1,b.t-a.t<=0.5 else {return false}
                        return x.pitch != y.pitch && abs(x.x-y.x)<=2.5 && x.finger==y.finger
                    }
                    print("RH same-finger changes",transitions.count)
                    for a in grips where abs(a.t-head)<2.5 {
                        print("proposed / performed",a.t,a.notes.map{($0.label,assigned[$0.id] ?? 0,$0.finger)},a.wrist.x)
                    }
                }
                if let t=ProcessInfo.processInfo.environment["IVORY_INSPECT"].flatMap(Double.init),
                   let grip=motion.right.last(where:{$0.t<=t}),grip.notes.count==3 {
                    let context=keys.filter{!$0.left && $0.start>=t-4 && $0.start<t+1.5}
                    let ids=grip.notes.map(\.id)
                    for option in [[1,2,5],[1,3,5],[2,3,5]] {
                        let scenario=context.map{ n -> Note in
                            var v=n
                            if let j=ids.firstIndex(of:n.id) {v.finger=option[j]}
                            return v
                        }
                        let test=Motion(scenario,fixed:Set(ids))
                        precondition(test.apply(scenario).filter{ids.contains($0.id)}.allSatisfy{$0.finger==option[ids.firstIndex(of:$0.id)!]})
                        guard let i=test.right.firstIndex(where:{$0.t==grip.t}),i+1<test.right.count else {continue}
                        let a=test.right[i],p=test.right[max(0,i-1)],q=test.right[i+1],j=option[1]-1
                        let v=a.pose.joints[j*4+3]-a.pose.joints[j*4+2]
                        let proximal=a.pose.joints[j*4+1]-a.pose.joints[j*4]
                        print("candidate",option,"safe",a.safe,"strain",a.pose.strain,"tip z",a.pose.tip(j).z,"distal direction",v,"proximal",proximal,"wrist travel",simd_distance(p.wrist,a.wrist),simd_distance(a.wrist,q.wrist))
                    }
                }
                if score.hasHarmony && CommandLine.arguments.contains("--strict") {
                    precondition(motion.limitedNotes.isEmpty && motion.omitted.isEmpty && played.count==score.notes.count)
                }
                for n in keys where motion.omitted.contains(n.id) || motion.limitedNotes.contains(n.id) {
                    print("unresolved",n.start,n.left,n.pitch,keys.filter{$0.start==n.start && $0.left==n.left}.map{($0.pitch,$0.finger)})
                }
                let reference=Dictionary(uniqueKeysWithValues:score.notes.map{($0.id,$0)})
                let arranged=Dictionary(uniqueKeysWithValues:keys.map{($0.id,$0)})
                let pedal=PedalPlan.performance(played,score:score,focus:score.initialTracks)
                if let stamp=ProcessInfo.processInfo.environment["IVORY_TRANSFER"].flatMap(Double.init) {
                    for group in [motion.left,motion.right] {
                        guard let i=group.lastIndex(where:{$0.t<stamp}),i+1<group.count else {continue}
                        let a=group[i],b=group[i+1]
                        print("Transfer at",a.t,b.t,"travel",simd_distance(a.wrist,b.wrist),"flight",a.flight,
                              "releases",a.notes.map{($0.finger,arranged[$0.id]!.end,arranged[$0.id]!.release,$0.end)},
                              "pedal",score.pedalEvents.filter{abs($0.time-stamp)<0.86}.map{($0.time,$0.down)})
                    }
                }
                for left in [false,true] {
                    let line=played.filter{$0.left==left}
                    let cuts=line.compactMap{n -> Double? in
                        guard let original=reference[n.id] else {return nil}
                        precondition(n.pitch==original.pitch && abs(n.start-original.start)<0.002)
                        return original.end-n.end
                    }
                    print(left ? "LH":"RH",line.count,"cut >40 ms",cuts.filter{$0>0.04}.count,"total cut seconds",cuts.reduce(0,+),"shorter than 90 ms",line.filter{$0.end-$0.start<0.09}.count)
                    let before=line.filter{(reference[$0.id]?.end ?? 0)-(arranged[$0.id]?.end ?? 0)>0.04}
                    let after=line.filter{(arranged[$0.id]?.end ?? 0)-$0.end>0.04}
                    print("Separate cuts >40 ms, arrangement",before.count,"movement",after.count)
                    let uncovered=line.compactMap { n -> Double? in
                        guard let original=reference[n.id],n.end<original.end else {return nil}
                        let i=pedal.nextIndex(n.end)
                        let damped=pedal.down(n.end) && i<pedal.events.count ? pedal.events[i].time:n.end
                        return max(0,original.end-damped)
                    }
                    print("Uncovered cuts >40 ms",uncovered.filter{$0>0.04}.count,"total seconds",uncovered.reduce(0,+))
                }
                audit(played,motion)
                if ProcessInfo.processInfo.environment["IVORY_TIMED"]=="1" {
                    print("Real-time phrase clock at 1×")
                    audit(played,motion,timing:PhraseClock(played,score:score))
                }
            }
            return
        }
        let rows=try JSONDecoder().decode([[Double]].self,from:Data(contentsOf:root.appendingPathComponent("line.json")))
        var score=Score.demo
        score.study=nil;score.isAudio=true;score.isolatedPiano=Data();score.duration=226.627
        score.notes=rows.enumerated().map{i,n in Note(id:i,track:0,pitch:Int(n[2]),velocity:Int(n[3]),start:n[0],end:n[1],release:n[1])}
        let excerpt=score.exercise!
        for reach in [Reach.octave,.seventh,.sixth] {
            let input=Fingering.arrange(score,tracks:[0],version:.line,technique:Technique(reach:reach))
            let motion=Motion(input,fixed:Set(input[excerpt].map(\.id)),maxSpan:reach.width)
            let human=motion.apply(input)
            print(reach,human.count,"attacks",motion.limitedNotes.count,"limited")
            precondition(human[excerpt].map(\.finger)==[1,3,2,1,5] && motion.limitedNotes.isEmpty)
            assess(human,motion)
        }
    }
    static func audit(_ notes:[Note],_ motion:Motion,timing:PhraseClock=PhraseClock(),rate:Double=1) {
        var frozen=0, moving=0
        for (left,anchors) in [(true,motion.left),(false,motion.right)] {
            for i in anchors.indices.dropFirst().dropLast() {
                let a=anchors[i-1],b=anchors[i],c=anchors[i+1]
                // Ignore rests, tiny moves and reversals requiring a stop.
                let incoming=b.wrist-a.wrist,outgoing=c.wrist-b.wrist
                guard c.t-b.t<0.6,b.t-a.t<0.6,simd_length(incoming)>0.3,simd_length(outgoing)>0.3,
                      simd_dot(simd_normalize(incoming),simd_normalize(outgoing))>0.25,
                      let u=motion.sample(left,at:b.t-0.001),let v=motion.sample(left,at:b.t+0.001) else {continue}
                moving+=1
                if simd_distance(u.pose.wrist,v.pose.wrist)<0.0004 {frozen+=1}
            }
        }
        print("Near stops at through-going attacks (<0.2 keys/s)",frozen,"of",moving)
        if CommandLine.arguments.contains("--strict") && moving>100 {precondition(frozen*10<moving)}
        var spread=Array(repeating:[Float](),count:4),wristAngle=[Float]()
        var worst=Float(0),worstTime=0.0,wide=0,kink=0
        var closest:Float=100,closestTime=0.0,pair=0,crowded=0
        var lastAngle=[Int:Float](),angleStep:Float=0
        let inspect=ProcessInfo.processInfo.environment["IVORY_INSPECT"].flatMap(Double.init)
        if let t=inspect {
            for a in motion.right where abs(a.t-t)<0.6 {
                print("grip",a.t,a.notes.map{($0.pitch,$0.finger,$0.end)},a.wrist,a.flight)
            }
        }
        var history=[[V4]](),steps=[Float](),changes=[Float](),tips=[Float]()
        var forearm=[Float](),digits=[Float]()
        var phases=Array(repeating:[Float](),count:4)
        var fastest=[(Float,Double,Int)]()
        // Count 200 ms spans at rest and while sustaining a key separately.
        // Test the actual joints after two-hand clearance, excluding fades.
        var samples=[(joints:[V4],opacity:V4)]()
        var still=[0,0],windows=[0,0],travel=[[Float](),[Float]()]
        let lines=[notes.filter(\.left),notes.filter{!$0.left}]
        var cursor=[0,0],until=[-1.0,-1.0]
        var visible=V4.zero
        var unsupported=0,dark=0,slipped=0,count=0,flashes=0,vertical=0,previous=V4.zero
        var peak:Float=0,at=0.0,peakTip:Float=0,tipAt=0.0,peakFinger=0
        var deepest=(amount:Float(0),t:0.0,k:0)
        var boneError:Float=0
        var hover=Array(repeating:[Float](),count:5)
        let restingKeys=Array(repeating:V4.zero,count:128)
        var highPads=[(gap:Float,pressed:Bool,edge:Bool,wide:Bool)]()
        var highest=(gap:Float(0),time:0.0,hand:0,digit:0,surface:Float(0),obstacle:Float(0))
        // Whole hand between notes vs unused fingers on a loaded hand.
        // Measure the final skinning skeleton, not just the control points.
        var loose=Array(repeating:[Float](),count:8)
        var wideFlex=[Float](),wideBase=[Float](),wideSplay=[Float](),wideMotion=[Float]()
        var strikeMotion=[Float](),releaseMotion=[Float](),overlap=[Float](),underLoad=[Float]()
        var approach=[Float]()
        var liftAxes=Array(repeating:[Float](),count:3)
        var releaseSlices=Array(repeating:[Float](),count:6)
        var curls=[Float](),raised=[Float](),reach=[Float](),tail=[Float](),idleChange=[Float]()
        var lastKeys=[V4]()
        for i in 0...Int(60*timing.play(notes.map(\.end).max()!)/rate) {
            let t=timing.score(Double(i)*rate/60)
            let f=Performance(StageInput(time:t,notes:notes,motion:motion),size:V2(1600,1000))
            let now=f.joints,alpha=f.uniforms[5]
            samples.append((now,alpha))
            if samples.count>13 {samples.removeFirst()}
            for h in 0...1 {
                let line=lines[h]
                while cursor[h]<line.count && line[cursor[h]].start<=t {
                    until[h]=max(until[h],line[cursor[h]].end)
                    cursor[h]+=1
                }
                guard samples.count==13,samples.allSatisfy({$0.opacity[h+2]>0.92}),
                      cursor[h]>0,line[cursor[h]-1].start<=t-0.20 else {continue}
                let group=until[h]<=t-0.20 ? 0:1
                if group==1 && until[h]<t {continue}
                let joint=22*h+20,origin=samples[0].joints[joint]
                let distance=samples.map{simd_distance(origin,$0.joints[joint])}.max()!
                windows[group]+=1
                if distance<0.01 {still[group]+=1}
                travel[group].append(distance)
            }
            if f.limited {
                if unsupported<24 {
                    for n in notes where f.unavailable.contains(n.id) {
                        let j=(n.left ? 0:22)+4*(n.finger-1)
                        let tip=now[j+3]-now[j]
                        print("Contact limit",t,n.left ? "L":"R",n.finger,"dx",now[j+3].x-n.x,
                              "reach",simd_length(V3(tip.x,tip.y,tip.z))/HandRig.segments[n.finger-1].sum())
                    }
                }
                unsupported+=1
            }
            for h in 0...1 {
                let w=22*h+20
                if alpha[h+2]>0.5 {
                    for j in 0..<5 {
                        let root=HandRig.roots[j]
                        let pad=now[22*h+4*j+3],line=lines[h],at=cursor[h]
                        let local=line[max(0,at-10)..<min(line.count,at+6)]
                        if j>0 && !local.contains(where:{$0.finger==j+1 && $0.start<t+0.12 && $0.end>t-0.12}),
                           let surface=HandRig.surface(pad,keys:f.keyData) {
                            let isQuiet = !local.contains(where:{$0.start<t+0.12 && $0.end>t-0.12})
                            if isQuiet || local.contains(where:{$0.start<=t && $0.end>t}) {
                                let base=22*h+4*j,b=isQuiet ? 0:4
                                let p=now[base+1]-now[base]
                                loose[b].append(pad.y-pad.w-surface)
                                loose[b+1].append(asin(min(1,max(-1,p.y/simd_length(p))))*180/Float.pi)
                                loose[b+2].append(abs(now[22*h+19].x-now[22*h+7].x))
                                loose[b+3].append(pad.y-pad.w)
                            }
                        }
                        if local.contains(where:{$0.start<=t && $0.end>t}),
                           !local.contains(where:{$0.finger==j+1 && $0.start<t+0.12 && $0.end>t-0.12}),
                           let surface=HandRig.surface(pad,keys:f.keyData) {
                            let gap=pad.y-pad.w-surface
                            if gap < -0.05 && hover[j].filter({$0 < -0.05}).count<3 {
                                print("below",t,h,j,pad,gap,local.filter{$0.finger==j+1}.map{($0.start-t,$0.end-t)})
                            }
                            hover[j].append(gap)
                            if j>0 {
                                let base=22*h+4*j
                                func v(_ i:Int)->V3 {
                                    let d=now[base+i+1]-now[base+i]
                                    return simd_normalize(V3(d.x,d.y,d.z))
                                }
                                curls.append(acos(max(-1,min(1,simd_dot(v(0),v(1)))))*180/Float.pi)
                                raised.append(asin(min(1,max(-1,v(0).y)))*180/Float.pi)
                                tail.append(v(2).z)
                                reach.append((now[base].z-pad.z)/HandRig.scale)
                                let held=local.filter{$0.start<=t && $0.end>t}
                                let span=(held.map(\.x).max() ?? 0)-(held.map(\.x).min() ?? 0)
                                if gap>0.45 {
                                    let obstacle=HandRig.obstacle(pad)
                                    let unloaded=HandRig.surface(pad,keys:restingKeys) ?? surface
                                    let pressed=unloaded-surface>0.01
                                    highPads.append((gap,pressed,!pressed && obstacle>0.01,span>=4.75))
                                    if gap>highest.gap {highest=(gap,t,h,j+1,surface,obstacle)}
                                }
                                if j<4,span>=4.75 {
                                    wideFlex.append(curls.last!)
                                    wideBase.append(raised.last!)
                                    wideSplay.append(abs(now[22*h+15].x-now[22*h+7].x))
                                    if history.count==2 {
                                        wideMotion.append(simd_length(pad-2*history[1][base+3]+history[0][base+3]))
                                    }
                                }
                                if history.count==2 && previous[h+2]>0.5 && visible[h+2]>0.5 {
                                    idleChange.append(simd_length(pad-2*history[1][base+3]+history[0][base+3]))
                                }
                            }
                        }
                        for b in 0..<3 {
                            let k=22*h+4*j+b
                            let expected=b==2 ? HandRig.pads[j]:simd_distance(HandRig.bind[root+b],HandRig.bind[root+b+1])
                            let err=abs(simd_distance(now[k],now[k+1])-expected*HandRig.scale)
                            boneError=max(boneError,err)
                        }
                    }
                    let palm=f.transforms[h*17+1]
                    func unit(_ a:V4)->V3 {simd_normalize(V3(a.x,a.y,a.z))}
                    let axis=unit(palm.columns.0),back=unit(palm.columns.2)
                    let deviation=acos(min(1,max(-1,simd_dot(back,unit(now[w+1]-now[w])))))*180/Float.pi
                    wristAngle.append(deviation)
                    if deviation>30 {kink+=1}
                    var angles=[Int]()
                    for j in 1..<5 {
                        let k=h*22+j*4
                        let angle=asin(max(-1,min(1,simd_dot(axis,unit(now[k+1]-now[k])))))*180/Float.pi
                        if let prev=lastAngle[k] {angleStep=max(angleStep,abs(prev-angle))}
                        lastAngle[k]=angle
                        // Probe adjacent phalanges at their knuckles and
                        // midpoints, including the thumb passing below.
                        var spacing:Float=10
                        for a in 2...6 {
                            let ai=k-4+a/2
                            let pa=a%2==0 ? now[ai]:(now[ai]+now[ai+1])*0.5
                            for b in 2...6 {
                                let bi=k+b/2
                                let pb=b%2==0 ? now[bi]:(now[bi]+now[bi+1])*0.5
                                let delta=pa-pb
                                let d=simd_length(V3(delta.x,delta.y,delta.z))/(pa.w+pb.w)
                                spacing=min(spacing,d)
                            }
                        }
                        if spacing<closest {closest=spacing;closestTime=t;pair=h*5+j}
                        if spacing<0.6 {
                            if crowded<5 {
                                let frames=h==0 ? motion.left:motion.right
                                if let r=frames.firstIndex(where:{$0.t>t}),r>0 {
                                    let p=frames[r-1],q=frames[r]
                                    let dx=simd_distance(p.wrist,q.wrist)
                                    let lifted=p.notes.map{($0.finger,Int(1000*(t-$0.end)))}
                                    print("Close fingers",h,j,j+1,t,spacing,"travel",dx,"time",p.flight,
                                          "lifted ms",lifted,"arriving ms",Int(1000*(q.t-t)),q.notes.map(\.finger),
                                          "tip gap before/now/after",p.pose.tip(j).x-p.pose.tip(j-1).x,
                                          now[k+3].x-now[k-1].x,q.pose.tip(j).x-q.pose.tip(j-1).x)
                                }
                            }
                            crowded+=1
                        }
                        spread[j-1].append(abs(angle))
                        if abs(angle)>worst {worst=abs(angle);worstTime=t}
                        if abs(angle) > ([Float(35),23,25,38][j-1]) {wide+=1}
                        if inspect != nil {angles.append(Int(angle.rounded()))}
                    }
                    if h==1,let stamp=inspect,abs(t-stamp)<0.15 {
                        print("inspect",i,String(format:"%.3f",t),angles,"wrist",Int(deviation.rounded()))
                        if abs(t-stamp)<0.009 {
                            print("palm",now[w])
                            for j in 0..<5 {
                                let k=h*22+j*4
                                print("finger",j+1,now[k],now[k+3],"incline",asin(unit(now[k+1]-now[k]).y)*180/Float.pi)
                            }
                        }
                    }
                } else {
                    for j in 1..<5 {lastAngle.removeValue(forKey:h*22+j*4)}
                }
                if abs(alpha[h+2]-previous[h+2])>0.45 && i>0 {
                    flashes+=1
                    if flashes<=12 {
                        print("fade",t,h,previous[h+2],alpha[h+2],"wrists",now[20].x,now[42].x,
                              "live",notes.filter{$0.start<=t && t<$0.end}.map{($0.pitch,$0.finger)})
                    }
                }
                if history.count==2 && alpha[h+2]>0.5 && previous[h+2]>0.5 {
                    let step=simd_distance(now[w],history[1][w])
                    if step>peak {peak=step;at=t}
                    steps.append(step)
                    if visible[h+2]>0.5 {
                        let middle=timing.score(Double(i-1)*rate/60)
                        func accel(_ k:Int)->Float {simd_length(now[k]-2*history[1][k]+history[0][k])}
                        changes.append(accel(w))
                        if changes.last!>0.19 {fastest.append((changes.last!,t,h))}
                        forearm.append(accel(w+1))
                        for j in 1...5 {
                            let k=h*22+j*4-1
                            digits.append(accel(k))
                            let at=cursor[h],line=lines[h]
                            let area=line[max(0,at-12)..<min(line.count,at+5)]
                            let last=area.last{$0.finger==j && $0.start<=t}
                            let next=area.first{$0.finger==j && $0.start>t}
                            let offset=t-(last?.end ?? -10)
                            if offset>=0,let next,next.start-t<0.064,f.keyData[next.pitch].x>=0.25,
                               f.keyData[next.pitch].x>lastKeys[next.pitch].x {
                                approach.append(approachError(next,now[k],f.keyData[next.pitch].x))
                            }
                            if offset<0 || offset<0.055 || (next?.start ?? .infinity)-t<0.055 {
                                let deficit=simd_length(HandRig.deepestKeyCorrection(now[k],keys:f.keyData))
                                if offset<0 {underLoad.append(deficit)} else {overlap.append(deficit)}
                                if offset>=0 && deficit>deepest.amount {deepest=(deficit,t,k)}
                            }
                            let index=offset<0 ? 0:offset<0.12 ? 1:(next?.start ?? .infinity)-t<0.12 ? 2:3
                            phases[index].append(accel(k))
                            if area.contains(where:{$0.finger==j && abs(middle-$0.start)<0.055}) {
                                strikeMotion.append(accel(k))
                            }
                            if let note=area.first(where:{$0.finger==j && abs(middle-$0.end)<0.055}) {
                                releaseMotion.append(accel(k))
                                let second=now[k]-2*history[1][k]+history[0][k]
                                for c in 0..<3 {liftAxes[c].append(abs(second[c]))}
                                let slice=Int(floor((middle-note.end)*60/rate))+2
                                if releaseSlices.indices.contains(slice) {releaseSlices[slice].append(accel(k))}
                            }
                            if accel(k)>0.80 && ProcessInfo.processInfo.environment["IVORY_DIGITS"]=="1" {
                                print("rapid",String(format:"%.4f",t),h,j,accel(k),"off",offset,"on",(next?.start ?? 0)-t,history[0][k],history[1][k],now[k])
                            }
                        }
                    }
                    for j in 1...5 {
                        let k=h*22+j*4-1
                        let d=simd_distance(now[k],history[1][k])
                        if d>peakTip {peakTip=d;tipAt=t;peakFinger=k}
                        tips.append(d)
                    }
                }
            }
            visible=previous
            lastKeys=f.keyData
            previous=alpha
            history.append(now)
            if history.count==3 {history.removeFirst()}
            for n in notes[notes.lowerBound(t-10)..<notes.lowerBound(t+0.0000001)] where n.end>t {
                let k=(n.left ? 0:22)+n.finger*4-1
                count+=1
                let black=Keys.black(n.pitch)
                let keyY:Float=(black ? 0.54:0)-(black ? 0.059:0.042)*(now[k].z+2.85)
                if abs(now[k].y-now[k].w-keyY)>0.15 {
                    if vertical<3 {print("key height",t,n.pitch,n.finger,n.start,n.end,now[k],keyY)}
                    vertical+=1
                }
                if alpha[n.left ? 2:3]<=0.48 {
                    if dark<1 {
                        for a in 0..<20 {for b in 22..<42 where simd_distance(now[a],now[b])<now[a].w+now[b].w+0.05 {print("close",t,a,b,now[a],now[b])}}
                    }
                    dark+=1
                }
                if abs(now[k].x-n.x)>0.15 {
                    if slipped<2 {print("slip",n.pitch,n.finger,t-n.start,n.end-t,n.x,now[k])}
                    slipped+=1
                }
            }
        }
        for (name,time,k) in [("speed",tipAt,peakFinger),("overlap",deepest.t,deepest.k)] where k>0 {
            let hand=k<22 ? motion.left:motion.right
            let j=(k%22)/4
            guard let i=hand.lastIndex(where:{$0.t<=time}),i+1<hand.count else {continue}
            let p=hand[i],q=hand[i+1]
            let leave=p.notes.first{$0.finger==j+1}?.end
            let arrive=q.notes.first{$0.finger==j+1}?.start
            print("Extreme",name,time,k<22 ? "L":"R",j+1,"wrist",simd_distance(p.wrist,q.wrist),
                  "pad",simd_distance(p.pose.tip(j),q.pose.tip(j)),"flight",p.flight,"off",leave.map{time-$0} ?? -1,"in",arrive.map{$0-time} ?? -1)
            if name=="overlap" {
                let contact=(p.notes+q.notes).filter{$0.finger==j+1}.min {
                    min(abs($0.start-time),abs($0.end-time))<min(abs($1.start-time),abs($1.end-time))
                }
                if let n=contact {
                    let frame=Performance(StageInput(time:time,notes:notes,motion:motion),size:V2(1600,1000))
                    let pad=frame.joints[k]
                    let delta=HandRig.deepestKeyCorrection(pad,keys:frame.keyData)
                    print("Pad at extreme","black",Keys.black(n.pitch),"dx",pad.x-n.x,"bottom",pad.y-pad.w,
                          "z",pad.z,"key depth",frame.keyData[n.pitch].x,"correction",delta)
                }
            }
        }
        func stats(_ a:[Float])->String {
            let s=a.sorted()
            return [0.95,0.99,1].map{String(format:"%.3f",s[Int($0*Double(s.count-1))])}.joined(separator:"/")
        }
        print("60 Hz second difference p95/99/max: arm",stats(forearm),"wrist",stats(changes),"tip",stats(digits))
        if !approach.isEmpty {
            print("Key descent error p95/99/max",stats(approach),"over 0.15",approach.filter{$0>0.15}.count,"of",approach.count)
        }
        print("Hold/release/attack/free",phases.filter{!$0.isEmpty}.map(stats))
        for b in [0,4] where !loose[b].isEmpty {
            let rows=loose[b...b+3].map { values in
                let ordered=values.sorted()
                return [5,50,95].map{String(format:"%.3f",ordered[$0*(ordered.count-1)/100])}.joined(separator:"/")
            }
            print(b==0 ? "Unloaded":"Supporting",loose[b].count,"gap, inclination, 2-5 spread, absolute height",rows,"below",loose[b].filter{$0 < -0.05}.count)
        }
        if !idleChange.isEmpty {
            func shape(_ v:[Float])->String {
                let s=v.sorted()
                return [5,50,95].map{String(format:"%.3f",s[$0*(s.count-1)/100])}.joined(separator:"/")
            }
            print("Idle 2-5 p05/50/95: PIP",shape(curls),"base pitch",shape(raised),"distal Z",shape(tail),"forward",shape(reach),"acc",shape(idleChange))
            print("Idle 2-5 high knuckle >10 degrees",raised.filter{$0>10}.count,"curled tip >0.2",tail.filter{$0>0.2}.count,"of",raised.count)
            let high=[Float(0.45),0.65].map { threshold in
                let group=highPads.filter{$0.gap>threshold}
                let pressed=group.filter(\.pressed).count,edge=group.filter(\.edge).count
                return ">\(threshold) \(group.count)/\(raised.count) [\(pressed),\(edge),\(group.count-pressed-edge)] wide \(group.filter(\.wide).count)"
            }
            let peakPad=highPads.isEmpty ? "none":"\(highest.time) \(highest.hand==0 ? "LH":"RH")\(highest.digit) gap \(highest.gap) surface \(highest.surface) obstacle \(highest.obstacle)"
            print("High pads 2-5 [pressed,edge,air]",high.joined(separator:" "),"peak",peakPad)
            if !wideMotion.isEmpty {
                print("Span 4.75",wideFlex.count,"PIP",shape(wideFlex),"MCP",shape(wideBase),"2–4",shape(wideSplay),"tip",stats(wideMotion))
            }
            if !strikeMotion.isEmpty && !releaseMotion.isEmpty {
                print("Contact ±55 ms on",stats(strikeMotion),"off",stats(releaseMotion))
                print("Release XYZ",liftAxes.map(stats),"relative frame -2...3",releaseSlices.filter{!$0.isEmpty}.map(stats))
                if !overlap.isEmpty && !underLoad.isEmpty {
                    print("Pad overlap p95/99/max under load",stats(underLoad),"approach/lift",stats(overlap))
                }
            }
        }
        for k in 0...1 where windows[k]>0 {
            let sorted=travel[k].sorted()
            print(k==0 ? "Rest":"Hold","wrist under .01 key / 200ms",still[k],"of",windows[k],"median",sorted[sorted.count/2])
        }
        if ProcessInfo.processInfo.environment["IVORY_KINEMATICS"] != nil {
            for (magnitude,t,h) in fastest.sorted(by:{$0.0>$1.0}).prefix(5) {
                let a=h==0 ? motion.left:motion.right
                guard let i=a.lastIndex(where:{$0.t<=t-rate/60}),i+1<a.count else {continue}
                let p=a[i],q=a[i+1]
                print("peak",magnitude,t,h,"jump",simd_distance(p.wrist,q.wrist),"flight",p.flight,"start",p.t,"end",p.notes.map(\.end),"ped",p.notes.map(\.release),"next",q.t)
            }
        }
        print("Max bone length error",boneError,"peak wrist keys/s",peak*60,"peak tip keys/s",peakTip*60)
        for (j,heights) in (hover+[hover.flatMap{$0}]).enumerated() where !heights.isEmpty {
            let sorted=heights.sorted()
            print("Hover",j+1,"p50",sorted[heights.count/2],"p95",sorted[heights.count*95/100],
                  "over 0.65",sorted.filter{$0>0.65}.count,"of",sorted.count,"below -0.05",sorted.filter{$0 < -0.05}.count)
        }
        print("closest",closest,"at",closestTime,"pair",pair,"crowded",crowded,"max angle step",angleStep)
        print("spread p95/99/max",spread.map(stats),"worst at",worstTime,"outside",wide,"wrist angle",stats(wristAngle),"outside",kink)
        print("60 Hz p95/99/max wrist",stats(steps),"peak at",at,"second difference",stats(changes),"tips",stats(tips),"contact",count,"slips",slipped,"vertical",vertical,"dark",dark,"flashes",flashes,"limited frames",unsupported)
        if !notes.isEmpty && CommandLine.arguments.contains("--strict") {
            precondition(boneError<0.0001)
            if windows[0]>200 {precondition(still[0]*20<windows[0])}
            if windows[1]>200 {precondition(still[1]*10<windows[1])}
            if ProcessInfo.processInfo.environment["IVORY_TIMED"]=="1" {
                // Regression thresholds for long samples, not teaching
                // rules for individual chords or an anatomical limit.
                if raised.count>10000 {
                    if wideMotion.count>200 {
                        precondition(wideMotion.sorted()[wideMotion.count*95/100]<0.105)
                        precondition(wideBase.sorted()[wideBase.count/2] < -3)
                    }
                    if strikeMotion.count>1000 && releaseMotion.count>1000 {
                        precondition(strikeMotion.sorted()[strikeMotion.count*95/100]<0.24)
                        precondition(releaseMotion.sorted()[releaseMotion.count*95/100]<0.35)
                    }
                    precondition(raised.filter{$0>10}.count*100<raised.count)
                    precondition(curls.sorted()[curls.count*95/100]<42)
                    for b in [0,4] where loose[b].count>1000 {
                        let mid=loose[b].count/2
                        precondition(loose[b].sorted()[mid]<0.14)
                        precondition(loose[b+1].sorted()[mid] < -3)
                        precondition(loose[b].allSatisfy{$0 >= -0.05})
                    }
                }
                let relaxed=hover.flatMap{$0}
                precondition(relaxed.allSatisfy{$0 >= -0.05})
                precondition(relaxed.filter{$0>0.65}.count*50<=relaxed.count)
                // Regression budgets at 1× for the final rendered chain,
                // including the collision response and display sampling.
                precondition(peak*60<Motion.maxSpeed && peakTip*60<78)
            }
            guard wide==0,kink==0,crowded==0 else {
                print("FAIL: excessive finger abduction, wrist bend or finger crowding",wide,kink,crowded)
                exit(1)
            }
            precondition(peak<1 && slipped==0 && vertical==0 && dark==0 && unsupported==0 && flashes==0)
        }
    }
    #endif

    static func assess(_ human:[Note],_ motion:Motion) {
        var last:[SIMD4<Float>]=[],slips=Set<Int>(),obscured=Set<Int>()
        var near=0,dim=0
        var peakSpeed:Float=0,collisions=0,visibleFrames=0,activeFrames=0,drifting=0,clipped=0
        for i in Int((human.first!.start-0.4)*60)...Int(human.last!.end*60) {
            let t=Double(i)/60
            let frame=Performance(StageInput(time:t,notes:human,motion:motion),size:V2(1280,800))
            let now=frame.joints
            if !last.isEmpty {
                for wrist in [20,42] where now[wrist].x<500 && last[wrist].x<500 {
                    let speed=simd_distance(now[wrist],last[wrist])*60
                    if speed>85 && speed>peakSpeed {print("fast wrist",wrist,t,last[wrist].x,now[wrist].x)}
                peakSpeed=max(peakSpeed,speed)
                }
            }
            last=now
            let colors=frame.uniforms[5]
            if let l=motion.left.first,let r=motion.right.first,t>max(l.t,r.t),t<min(motion.left.last!.t,motion.right.last!.t) {
                if min(colors.z,colors.w)<0.45 {dim+=1}
                visibleFrames+=1
                var close=false
                for l in 0..<20 {
                    for r in 22..<42 where abs(now[l].x-now[r].x)<0.88 {
                        let a=now[l],b=now[r]
                        let d=simd_length(V3(a.x-b.x,a.y-b.y,a.z-b.z))
                        if d<(a.w+b.w)*0.97 {close=true}
                    }
                }
                if close {near+=1;if min(colors.z,colors.w)>0.45 {collisions+=1};if near==1 || near%12==0 {print("near",t,now[20].x,now[42].x,motion.sample(true,at:t)!.pose.wrist.x,motion.sample(false,at:t)!.pose.wrist.x)}}
            }
            let j=human.lowerBound(t+0.000001)-1
            if j<0 {continue}
            let n=human[j]
            if n.end<=t {continue}
            activeFrames+=1
            let u=frame.lens.project(V3(n.x,0,6.4))/V2(1280,800)
            if u.x<0.01 || u.x>0.99 || u.y>0.84 {clipped+=1}
            if colors[n.left ? 2:3]<0.40 {obscured.insert(n.id)}
            if abs(now[n.finger*4-1+(n.left ? 0:22)].x-n.x)>0.18 {
                if slips.count<6 {print("slide",n.id,n.label,n.finger,t-n.start,n.end-t)};slips.insert(n.id);drifting+=1
            }
        }
        print("60 Hz active frames",activeFrames,"clipped",clipped,"dimmed",obscured.count,"drift",drifting,"on",slips.count,"both",visibleFrames,"collisions",collisions,"peak speed",peakSpeed,"dim passive",dim,"total near",near)
        precondition(clipped==0 && obscured.isEmpty && drifting==0 && collisions==0 && near==0 && dim==0)
        precondition(peakSpeed<60)
    }
}
