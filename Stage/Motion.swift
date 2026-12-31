import simd
import Foundation

/// A score-time path, independent of refresh rate, seeking and camera movement.
/// Each control pose is evaluated at rest and under load. Between control poses
/// we rotate the bones, then propagate their exact lengths out from the wrist.
struct Motion {
    struct Anchor {
        let t:Double
        var notes:[Note]
        var pose:Pose
        var clear:Pose
        var safe:Bool
        var flight=0.0
        var normalFlight=0.0
        var handoff=false
        var wrist:V3 {pose.wrist}

        func canConnect(to next:Anchor)->Bool {
            guard notes.count==1,next.notes.count==1,
                  let n=notes.first,let m=next.notes.first,next.t-t>=0.14,
                  next.t-n.end<0.065,simd_distance(wrist,next.wrist)<0.68,
                  (m.pitch-n.pitch)*(m.finger-n.finger)*(n.left ? -1:1)>0 else {return false}
            let j=n.finger-1,point=pose.tip(j)
            var held=next.pose
            let root=held.joints[4*j]
            let path=point-V3(root.x,root.y,root.z)
            let local=held.rotations[1].inverse.act(path*V3(n.left ? -1:1,1,1))
            let yaw=atan2(local.x,-local.z)
            guard simd_length(path)<HandRig.segments[j].sum()*0.995,
                  j==0 || (yaw>HandRig.splayLow[j] && yaw<HandRig.splayHigh[j]) else {return false}
            held.reach(j,point,left:n.left)
            guard simd_distance(held.tip(j),point)<0.01 else {return false}
            for other in 0..<5 where other != j {
                let distance=simd_distance(point,held.tip(other))
                if distance<held.joints[j*4+3].w+held.joints[other*4+3].w+0.04 {return false}
            }
            return true
        }
    }
    var left=[Anchor](),right=[Anchor]()
    // Upper bound before any hand-off shortens a held key. Parts and
    // loop selections can safely use this same search horizon.
    let longestNote:Double
    private var leftDrive=TendonPath([]),rightDrive=TendonPath([])
    /// A score's final dynamic is decided after reach and key releases.
    /// Feed it back into muscle excitation without replanning fingering.
    mutating func voice(_ notes:[Int:Note]) {
        func update(_ frames:inout [Anchor]) {
            for i in frames.indices {
                for j in frames[i].notes.indices {
                    guard let n=notes[frames[i].notes[j].id] else {continue}
                    frames[i].notes[j].velocity=n.velocity
                    frames[i].notes[j].connection=n.connection
                }
            }
        }
        guard !notes.isEmpty else {return}
        update(&left);update(&right)
        leftDrive=TendonPath(left);rightDrive=TendonPath(right)
    }
    static let maxSpeed:Float=55
    // Planning budgets, in white keys and seconds. For a cubic rest-to-
    // rest transfer, peak speed is 1.5d/T and peak acceleration is 6d/T².
    // A long jump needs time to brake as well as time to cover the span.
    private static func transferTime(_ d:Double,pad:Bool=false)->Double {
        max(1.5*d/(pad ? 72:48),sqrt(6*d/(pad ? 1720:820)))
    }
    private let maxSpan:Float
    var fingering=[Int:Int]()
    private(set) var omitted=Set<Int>()
    private(set) var reassigned=[Int:Bool]()
    var limitedNotes=Set<Int>()
    private var lifts=[Int:Double]()
    // Keep the unmodified score release and the original transfer. The
    // time a leap needs in seconds does not double at half tempo.
    private struct Transfer {
        let leave:Double,end:Double,release:Double
    }
    private var transfers=[Int:Transfer]()
    private(set) var practiceSpeed=1.0
    private var partial=false
    mutating func pace(_ rate:Double,after boundary:Double?=nil)->[Int:Note] {
        let speed=max(0.25,min(1,rate))
        guard !transfers.isEmpty,speed != practiceSpeed || (partial && boundary==nil) else {return [:]}
        let cutoff=boundary ?? -.infinity
        let sources=transfers
        var replacements=[Int:Note]()
        func adjust(_ frames:inout [Anchor]) {
            for i in frames.indices.dropLast() where frames[i].normalFlight>0 && frames[i].t>=cutoff {
                let arrive=frames[i+1].t
                var fraction=1.0
                for j in frames[i].notes.indices {
                    var n=frames[i].notes[j]
                    guard let source=sources[n.id] else {continue}
                    let gap=arrive-source.leave
                    // Keep a small score-time floor for key rebound and
                    // anticipatory motion even at quarter speed.
                    let travel=max(0.114,gap*max(0.44,speed))
                    let end=speed==1 ? source.leave:min(source.end,max(source.leave,arrive-travel))
                    fraction=min(fraction,(arrive-end)/gap)
                    if n.end==end {continue}
                    n.end=end
                    n.earlyLift=source.end-end
                    n.release=end<source.end ? min(source.release,end):source.release
                    frames[i].notes[j]=n
                    replacements[n.id]=n
                }
                frames[i].flight=frames[i].normalFlight*fraction
            }
        }
        adjust(&left);adjust(&right)
        for (id,n) in replacements {lifts[id]=n.earlyLift>0 ? n.end:nil}
        // The motor command still starts in anticipation of a leap.
        // Replan the actual load envelope at a new run, never reintegrate
        // 180 Hz muscle dynamics on every sample of the speed slider.
        if boundary==nil && (partial || !replacements.isEmpty) {
            leftDrive=TendonPath(left);rightDrive=TendonPath(right)
        }
        practiceSpeed=speed;partial=boundary != nil
        return replacements
    }
    func apply(_ source:[Note])->[Note] {
        source.compactMap{n in
            guard !omitted.contains(n.id) else {return nil}
            var v=n;v.finger=fingering[n.id] ?? n.finger;v.left=reassigned[n.id] ?? n.left
            if let end=lifts[n.id],end<n.end {
                v.earlyLift=n.end-end
                v.end=end
                v.release=min(v.release,end)
            }
            return v
        }
    }
    init(_ notes:[Note],fixed:Set<Int>=[],simplify:Bool=false,maxSpan:Float=7.05,pedalEvents:[PedalEvent]=[]) {
        longestNote=notes.reduce(0){max($0,$1.end-$1.start)}
        self.maxSpan=maxSpan
        let pedal=pedalEvents.isEmpty ? PedalPlan():PedalPlan.make(notes,events:pedalEvents,focus:Set(notes.map(\.track)),duration:.infinity,bpm:60)
        left=Self.make(notes.filter(\.left),left:true,fixed:fixed,simplify:simplify)
        right=Self.make(notes.filter{!$0.left},left:false,fixed:fixed,simplify:simplify)
        if simplify {
            let kept=Set((left+right).flatMap{$0.notes.map(\.id)})
            for cue in Cue.group(notes) {
                let lost=cue.notes.contains{!kept.contains($0.id)}
                // Prefer sharing a full octave with an interior voice if
                // one hand would otherwise have to take the whole grip.
                let wide=cue.notes.count>=3 && cue.notes.allSatisfy{$0.left==cue.notes[0].left} &&
                    (cue.notes.map(\.x).max()! - cue.notes.map(\.x).min()!)>=6.95
                if lost || wide {shareChord(cue,fixed:fixed)}
            }
        }
        // A key may not stay down after its finger has to leave. Calculate
        // the needed flight once and use the same release for audio, geometry,
        // keyboard travel and assessment. Chords with held voices are exempt.
        var dry=[Int:Transfer]()
        func prepare(_ anchors:inout [Anchor])->[Int:Double] {
            var corrected=[Int:Double]()
            for i in anchors.indices.dropLast() {
                let p=anchors[i],q=anchors[i+1]
                guard p.safe,q.safe,!p.notes.isEmpty,!q.notes.isEmpty,
                      p.notes.allSatisfy({$0.start==p.t && $0.end<=q.t}) else {continue}
                let d=Double(simd_distance(p.wrist,q.wrist))
                // Each depressed finger sets its own limit on how early
                // the palm can lead. The most constrained one wins.
                var available=min(q.t-p.t,0.26+d/Double(max(12,PlayingProfile.shared.travel)))
                if p.canConnect(to:q) {
                    anchors[i].handoff=true
                    anchors[i].flight=available
                    continue
                }
                let event=pedal.nextIndex(q.t.nextDown)
                let sustainedSince=pedal.recorded && event>0 && pedal.events[event-1].down
                    ? pedal.events[event-1].time:Double.infinity
                let leadTime=min(0.19,(q.t-p.t)*0.45,d*0.044)
                let carried=q.t-leadTime>=sustainedSince ? leadTime:0
                for (index,n) in p.notes.enumerated() {
                    let reuse=q.notes.contains{$0.finger==n.finger}
                    let padTravel=Double(simd_distance(p.pose.tip(n.finger-1),q.pose.tip(n.finger-1)))
                    // Budget acceleration as well as peak speed. Keep a
                    // minimum dwell for closely spaced repetitions.
                    // Lift earlier only when a pedal is already carrying a
                    // fast leap. Leave enough time for key travel itself.
                    let dwell=min(0.092,(q.t-p.t)*0.44)
                    let freeTime=max(0,q.t-p.t-dwell)
                    let flightBudget=max(freeTime,q.t-p.t-0.056)
                    let travel=min(flightBudget,Self.transferTime(max(0,d-0.32)))
                    let pass = !reuse && d<0.55 && padTravel<1.25 && !fixed.contains(n.id)
                    let recovery=reuse ? 0.070:pass ? 0.026:0.050
                    let padTime=Self.transferTime(max(0,padTravel-(reuse ? 0.08:0.92)),pad:true)
                    let minGap=min(flightBudget,max(recovery,1.70*max(0,d-0.25)/Double(Self.maxSpeed),
                                   min(0.132,padTime),carried))
                    let latest=min(n.end,q.t-minGap)
                    let proposed=min(latest,q.t-travel)
                    let supported=pedal.recorded && pedal.down(proposed) && pedal.nextIndex(proposed)==pedal.nextIndex(latest)
                    // A longer flight may use the recorded damper. Cap the
                    // change without it and preserve fixed exercises.
                    let extra = !simplify || fixed.contains(n.id) ? 0:supported ? travel:min(freeTime,travel,minGap+0.006)
                    let leave=max(p.t+0.032,min(latest,q.t-extra))
                    let j=n.finger-1
                    let tip=p.pose.tip(j)
                    let sign:Float=n.left ? -1:1
                    let base=HandRig.roots[j]
                    let length=(simd_distance(HandRig.bind[base],HandRig.bind[base+1]) +
                        simd_distance(HandRig.bind[base+1],HandRig.bind[base+2])+HandRig.pads[j])*HandRig.scale
                    let shift=(q.wrist.x-p.wrist.x)*sign
                    let trailing=j+(shift>0 ? -1:1)
                    var room:Float=0.68
                    if j>0 && (1...4).contains(trailing) {
                        let separation=abs(p.pose.tip(trailing).x-tip.x)
                        let radii=(HandRig.radius[trailing]+HandRig.radius[j])*HandRig.scale
                        room=min(room,max(0,separation-radii))
                    }
                    // Find the longest lead-in that can still reach the held
                    // key. Test the rotating knuckle, not just wrist distance.
                    let lead=available
                    var lo=min(q.t-leave,lead),hi=lead
                    for _ in 0..<12 {
                        let flight=(lo+hi)*0.5
                        let phase=Float(max(0,1-(q.t-leave)/flight))
                        let u=phase*phase*(3-2*phase)
                        let rot=simd_slerp(p.pose.rotations[1],q.pose.rotations[1],u)
                        let palm=simd_mix(p.wrist,q.wrist,V3(repeating:u))
                        let knuckle=palm+rot.act(HandRig.bind[base])*V3(sign,1,1)*HandRig.scale
                        let reach=simd_distance(knuckle+V3(0,4*u*(1-u)*Float(min(0.36,0.044+d*0.049)),0),tip)
                        let proximal=rot.inverse.act((tip-knuckle)*V3(sign,1,1))
                        let yaw=atan2(proximal.x,-proximal.z)
                        let sideSafe=j==0 || (yaw>HandRig.splayLow[j]-0.04 && yaw<HandRig.splayHigh[j]+0.04)
                        let ok=Double(u)*d<0.68 && u*abs(shift)<=room && reach<length*0.995 && sideSafe
                        if ok {lo=flight} else {hi=flight}
                    }
                    available=lo
                    if leave<n.end {
                        corrected[n.id]=leave
                        anchors[i].notes[index].end=leave
                        let nextEvent=pedal.nextIndex(leave)
                        let held=pedal.down(leave) && (nextEvent==pedal.events.count || pedal.events[nextEvent].time>=n.end)
                        if !held && q.t-leave>0.114 {
                            dry[n.id]=Transfer(leave:leave,end:n.end,release:n.release)
                            anchors[i].normalFlight=available
                        }
                    }
                }
                anchors[i].flight=available
                if anchors[i].normalFlight>0 {anchors[i].normalFlight=available}
            }
            return corrected
        }
        lifts=prepare(&left)
        lifts.merge(prepare(&right),uniquingKeysWith:min)
        transfers=dry
        leftDrive=TendonPath(left)
        rightDrive=TendonPath(right)
        for frame in left+right {
            for n in frame.notes {
                fingering[n.id]=n.finger
                if !frame.safe {limitedNotes.insert(n.id)}
            }
        }
        if simplify {omitted=Set(notes.map(\.id)).subtracting(fingering.keys)}
    }
    /// If a chord would lose a voice, try a neighbouring split with the other
    /// hand. Both wrists must have time to arrive, and both hands must fit
    /// together. Held notes, edits and the single-line transcription are intact.
    private mutating func shareChord(_ cue:Cue,fixed:Set<Int>) {
        let notes=cue.notes.sorted{$0.x<$1.x},t=cue.time
        guard notes.count>=3,notes.count<=10,notes.allSatisfy({!fixed.contains($0.id)}),
              notes.allSatisfy({$0.start==t}) || notes.allSatisfy({$0.left==notes[0].left}) else {return}
        let li=left.firstIndex{$0.t>=t} ?? left.count,ri=right.firstIndex{$0.t>=t} ?? right.count
        let oldSplit=notes.filter(\.left).count
        func check(_ hand:[Anchor],_ i:Int,_ candidate:Anchor)->Float? {
            guard candidate.safe else {return nil}
            let same=i<hand.count && hand[i].t==t
            if same && hand[i].notes.contains(where:{$0.start<t}) {return nil}
            let after=same ? i+1:i
            var cost:Float=0
            for (a,b) in [(i>0 ? hand[i-1]:nil,Optional(candidate)),(Optional(candidate),after<hand.count ? hand[after]:nil)] {
                guard let a,let b else {continue}
                let free=b.t-(a.notes.map(\.end).max() ?? a.t)
                let d=simd_distance(a.wrist,b.wrist)
                guard free>=0, b.t-a.t>=0.09+1.5*Double(d/Self.maxSpeed),
                      free>=min(0.09,Double(d/Self.maxSpeed)) else {return nil}
                cost+=d/max(0.25,Float(b.t-a.t))
            }
            return cost
        }
        func fit(_ group:ArraySlice<Note>,_ left:Bool)->Anchor? {
            let span=group.last!.x-group.first!.x
            guard span<=maxSpan else {return nil}
            let trial=group.enumerated().map { index,n in
                var note=n
                note.left=left
                let j=left ? group.count-1-index:index
                if group.count==1 {note.finger=Keys.black(n.pitch) ? 2:1}
                else {note.finger=1+Int((Float(j)*min(4,max(Float(group.count-1),span))/Float(group.count-1)).rounded())}
                return note
            }
            let anchors=Self.make(trial.sorted{$0.start<$1.start},left:left,fixed:[],simplify:false)
            return anchors.count==1 ? anchors.first:nil
        }
        var best:Float = .infinity,winning:(Anchor,Anchor)?
        for split in max(1,notes.count-5)...min(5,notes.count-1) where split != oldSplit {
            guard let l=fit(notes[..<split],true),let r=fit(notes[split...],false),
                  let lc=check(left,li,l),let rc=check(right,ri,r),r.wrist.x-l.wrist.x>=4.7 else {continue}
            var clearance:Float=10
            for a in l.pose.joints.prefix(20) {
                for b in r.pose.joints.prefix(20) {
                    let d=simd_length(V3(a.x-b.x,a.y-b.y,a.z-b.z))
                    clearance=min(clearance,d-a.w-b.w)
                }
            }
            let cost=lc+rc+Float(abs(split-oldSplit))*3
            if clearance>0.08 && cost<best {best=cost;winning=(l,r)}
        }
        guard let (l,r)=winning else {return}
        if li<left.count && left[li].t==t {left[li]=l} else {left.insert(l,at:li)}
        if ri<right.count && right[ri].t==t {right[ri]=r} else {right.insert(r,at:ri)}
        for n in l.notes+r.notes where notes.first(where:{$0.id==n.id})?.left != n.left {reassigned[n.id]=n.left}
    }
    private static func make(_ notes:[Note],left:Bool,fixed:Set<Int>,simplify:Bool)->[Anchor] {
        let groups=Cue.group(notes)
        var frames=[Anchor]()
        let sign:Float=left ? -1:1
        var held=[Note]()
        for (groupIndex,group) in groups.enumerated() {
            // Anticipate the thumb pass on either side of a specified scale
            // crossing. Maintain contact instead of translating a rigid hand.
            let lead=group.notes[0]
            let pass=group.notes.count==1 && [groupIndex-1,groupIndex+1].contains{idx in
                guard groups.indices.contains(idx),groups[idx].notes.count==1 else {return false}
                let partner=groups[idx].notes[0]
                return abs(partner.start-lead.start)<(fixed.contains(lead.id) ? 1.25:0.55) &&
                    abs(partner.x-lead.x)<=1.2 && min(lead.finger,partner.finger)==1 && max(lead.finger,partner.finger)>=3 &&
                    Float(lead.finger-partner.finger)*(lead.x-partner.x)*sign<0
            }
            let position=lead.x+Float(3-lead.finger)*sign
            let match=groups[max(0,groupIndex-4)...min(groups.count-1,groupIndex+4)].filter{neighbor in
                guard let other=neighbor.notes.first,neighbor.notes.count==1,abs(other.start-lead.start)<2.9 else {return false}
                return !Keys.black(other.pitch) && abs(other.x+Float(3-other.finger)*sign-position)<0.01
            }
            let aligned = !pass && match.count>=3 && !Keys.black(lead.pitch)
            let t=group.time
            // Average the implied wrist positions, not the struck keys. A
            // five-finger figure can then be played over a stationary palm.
            let contact=PlayingProfile.shared.offset
            var destination:Float=0,weight:Float=0,sideways:Float=0
            for item in groups[max(0,groupIndex-2)...min(groups.count-1,groupIndex+3)] where item.notes.count==1 {
                let n=item.notes[0],dt=Float(item.time-t)
                guard abs(dt)<0.57,(1...5).contains(n.finger) else {continue}
                let center=n.x-sign*contact[n.finger-1]
                let influence=exp(-abs(dt)*4.1)*(dt<0 ? 0.82:1)
                destination+=center*influence;weight+=influence
                if dt>0 {sideways+=influence*max(-1,min(1,(center-position)*sign))}
            }
            held.removeAll{$0.end<=t || group.pitches.contains($0.pitch)}
            let all=group.notes+held
            let chord=all.sorted{$0.x*sign<$1.x*sign}
            var depth=Array(repeating:V4.zero,count:128)
            for n in chord {depth[n.pitch].x=1}
            let onset=t+0.05
            let prev=frames.last
            var best:Float=Float.greatestFiniteMagnitude
            var bestPose:Pose?, bestWrist=Wrist(left:left,local:[],t:0,center:0)
            var selected=chord
            // If the thumb reaches forward to a black key, an inside finger
            // can fold back under its knuckle even when the pad is on target.
            let staggered=chord.count>=3 && chord.first.map{Keys.black($0.pitch)}==true &&
                chord.contains{!Keys.black($0.pitch)}
            @discardableResult
            func explore(_ candidate:[Note], _ penalty:Float,refine:Bool=false)->Bool {
                var keys=candidate
                for i in keys.indices {keys[i].start=t;keys[i].end=onset+1}
                var w=Wrist(left:left,local:keys,t:onset,center:0)
                if !aligned && !pass && keys.count==1 && weight>0 {
                    let ideal=destination/weight-sign*3.5*sin(w.yaw)
                    w.pos+=min(0.45,max(-0.45,ideal-w.pos))*0.74
                    w.yaw-=0.064*sideways
                    w.roll = -0.026*Float(lead.finger-3)-sideways*0.024
                }
                if aligned && keys.count==1 {
                    w.whiteCenter=position
                    w.pos=position
                }
                if pass && keys.count==1 {
                    w.passage=1
                    w.pos+=sign*(lead.finger==1 ? -1.34:0.65)
                    w.yaw=0.12
                    w.lift+=0.05
                }
                let x=w.pos
                let spread:Float=keys.count>1 ? 1.25:0.78
                let reach=abs((keys.last?.x ?? x)-(keys.first?.x ?? x))
                w.fan=refine && reach>=5.6 && best>90
                let relaxed=w.lift,turn=w.yaw
                let natural=zip(candidate,candidate.dropFirst()).allSatisfy{$0.finger<$1.finger}
                if !natural && bestPose != nil {return false}
                var viable=false
                // As the hand opens for a fifth or octave the wrist descends
                // and turns. Search the arm's placement before changing any finger.
                var turns:[(Float,Float)] = refine ?
                    [(-0.31,0.10),(-0.26,0.29),(-0.18,0.42),(0.30,0.08),(0.38,0.17),(0.31,0.35),(0.09,-0.26),(-0.08,-0.22),(0.26,-0.18),(0.06,0.48)] : reach>3.6 ?
                    [(turn,Float.zero),(0.04,0.19),(-0.11,0.29),(0.22,0.32),(-0.21,0.17),(0.0,0.41)] : [(turn,Float.zero)]
                // A small forearm rotation can bring a white-key finger
                // forward when the thumb has to reach a black key.
                let mixed=keys.contains{Keys.black($0.pitch)} && keys.contains{!Keys.black($0.pitch)}
                let shape=staggered && !refine && keys.first?.finger==1
                if shape {turns += [(-0.18,-0.10),(-0.29,0.06),(-0.12,0.04),(0.02,-0.16)]}
                for arch:Float in (refine && mixed ? [0.08,0.19,0.28,0]:shape ? [0,0.10]:[0]) {
                    w.arch=arch
                    for roll:Float in (refine ? [0,0.13,-0.13,0.23,-0.23]:shape ? [0,0.14,-0.14]:[w.roll]) {
                        w.roll=roll
                        let angles=refine && mixed ? turns+[(-0.36,-0.09),(-0.44,-0.12),(-0.22,-0.16),(-0.12,0.04)]:turns
                        for (angle,drop) in angles {
                            w.yaw=angle
                            w.lift=relaxed-drop
                            for shift:Float in [0,-0.23,0.23,-0.47,0.47,-0.72,0.72,-1.0,1.0] where abs(shift)<=spread {
                                w.pos=x+shift
                                for step:Float in (refine || shape ? [0,0.38,-0.39,0.75,1.02]:[0,0.38,-0.39]) {
                                    w.longitudinal=step
                                    let p=Pose(w,time:onset,height:depth,crowd:5.34)
                                    var cost=abs(shift-(pass || aligned ? 0:0.20*sign))*0.70+abs(step)*0.55+Float(p.unsupported.count)*120+penalty
                                    cost+=abs(angle-turn)*1.5+abs(drop)+abs(roll)*3+p.strain+arch*4
                                    if !natural {cost+=600}
                                    if let prev,t-prev.t<0.94 {
                                        cost+=min(7,simd_distance(p.wrist,prev.wrist))*0.55
                                        if !left,let n=candidate.last,let old=prev.notes.last,
                                           old.finger==n.finger,old.pitch != n.pitch,t-prev.t<0.53,
                                           abs(n.x-old.x)<=2.5 {
                                            cost+=2.8
                                        }
                                    }
                                    for n in candidate {
                                        if let tip=p.activeTips[n.id] {cost+=abs(tip.x-n.x)*6}
                                        else {cost+=200}
                                        if staggered && (2...4).contains(n.finger) && !Keys.black(n.pitch) {
                                            let k=(n.finger-1)*4
                                            let end=simd_normalize(p.joints[k+3]-p.joints[k+2])
                                            let proximal=simd_normalize(p.joints[k+1]-p.joints[k])
                                            let hook=max(0,end.z-0.28)
                                            let twist=abs(end.x-proximal.x)
                                            cost+=hook*hook*9+twist*twist*5
                                        }
                                    }
                                    if cost<90 && !p.crowdedPad {viable=true}
                                    if cost<best {best=cost;bestPose=p;bestWrist=w;selected=candidate}
                                }
                            }
                            if viable && !shape {break}
                        }
                        if viable && !shape {break}
                    }
                    if best<20 && bestPose?.crowdedPad != true {break}
                }
                return viable
            }
            func solve(_ chord:[Note]) {
                let initial=explore(chord,0)
                // If a chord used the finger assigned to the next key,
                // compare a neighbouring finger before committing to a jump.
                if simplify,!left,let prev,let old=prev.notes.last,let n=chord.first,
                   chord.count==1,prev.notes.count>1,!fixed.contains(n.id),
                   t-prev.t<0.53,n.pitch != old.pitch,abs(n.x-old.x)<=2.5,n.finger==old.finger {
                    for f in 1...5 where (n.x-old.x)*Float(f-old.finger)>0 {
                        var trial=n
                        trial.finger=f
                        explore([trial],0.40*Float(abs(f-n.finger)))
                    }
                }
                // Consider the middle and index on either side of the
                // central knuckle even if the first candidate is playable.
                if staggered && chord.count==3 {
                    for inner in [2,3] {
                        let digits=[1,inner,5]
                        var trial=chord,price:Float=0
                        for i in trial.indices where trial[i].finger != digits[i] {
                            if fixed.contains(trial[i].id) || trial[i].start<t {price=1000;break}
                            price+=0.28*Float(abs(trial[i].finger-digits[i]))
                            trial[i].finger=digits[i]
                        }
                        if price<100 && !(price>0 ? explore(trial,price):initial) {
                            explore(trial,price,refine:true)
                        }
                    }
                }
                guard (best>90 || bestPose?.crowdedPad==true) && chord.count<=5 else {return}
                for refine in [false,true] {
                    // A black key under the thumb and a distant white
                    // key under finger 5 can need forearm rotation even
                    // in a two-note chord. Keep the contact limits.
                    if refine && ((best<90 && bestPose?.crowdedPad != true) || chord.count<2) {break}
                    for mask in 1..<32 where mask.nonzeroBitCount==chord.count {
                        let fingers=(1...5).filter{(mask & (1<<($0-1))) != 0}
                        var trial=chord, price:Float=0
                        for i in trial.indices where trial[i].finger != fingers[i] {
                            if fixed.contains(trial[i].id) || trial[i].start<t {price=1000;break}
                            price+=Float(abs(trial[i].finger-fingers[i]))*0.66
                            trial[i].finger=fingers[i]
                        }
                        if price<100 && (price>0 || refine) {explore(trial,price,refine:refine)}
                    }
                }
            }
            solve(chord)
            // In a reduced part only, protect the bass, top note and every
            // user edit. Drop the least essential inner voice only if a
            // feasible hand position was actually found for the new voicing.
            if simplify && best>90 && chord.count>2 && held.isEmpty {
                let candidates=chord.dropFirst().dropLast().filter{!fixed.contains($0.id)}
                let order=candidates.sorted{a,b in
                    let pa=bestPose?.unsupported.contains(a.id)==true ? 0:1
                    let pb=bestPose?.unsupported.contains(b.id)==true ? 0:1
                    return (pa,a.velocity)<(pb,b.velocity)
                }
                let previous=(best,bestPose,bestWrist,selected)
                var removed=Set<Int>()
                for n in order where best>90 {
                    removed.insert(n.id)
                    solve(chord.filter{!removed.contains($0.id)})
                }
                if best>90 {(best,bestPose,bestWrist,selected)=previous}
            }
            held=Array(selected.prefix(5))
            let fit=best<90
            var active=bestPose!
            bestWrist.strikes=[:]
            bestWrist.lift+=0.095
            var ready=Pose(bestWrist,time:t,height:depth,crowd:5.34)
            var pressure=[Float](repeating:0,count:5)
            for n in selected where (1...5).contains(n.finger) {pressure[n.finger-1]=1}
            // Set the relaxed arch at the control poses, before the
            // trajectory filter. A quiet finger opens slightly through the
            // knuckle, instead of remaining hooked throughout a long tone.
            active.relax(left:left,pressure:pressure)
            ready.relax(left:left,pressure:pressure)
            frames.append(Anchor(t:t,notes:selected,pose:active,clear:ready,safe:fit && active.unsupported.isEmpty))
        }
        return frames
    }
    struct Sample {
        var pose:Pose
        var opacity:Float
        var warned:Bool
        var clearance=SIMD8<Float>.zero
        var gesture=FingerCoordination.Gesture()
        var support=HandSupport()
        var drive=HandDrive()
        var relaxedArc=[V3]()
        var pinned=SIMD8<Float>.zero
        var sweep=V2.zero
    }
    // Median progress around peak palm speed, separately for the proximal
    // arm, palm and fingertips. Integrate in pairs of 60 Hz bins. Offsets
    // refer to score time, so a scrub and a slow replay give the same pose.
    private static let transfer:[(Double,V3)] = {
        let url=Bundle.main.url(forResource:"trajectory",withExtension:"json") ?? URL(fileURLWithPath:"Resources/trajectory.json")
        guard let data=try? Data(contentsOf:url),let curves=try? JSONDecoder().decode([[Float]].self,from:data),
              curves.count==3,curves.allSatisfy({ $0.count==21 && $0.first==0 && $0.last==1 && $0==Array($0.sorted()) })
        else {return [(0.10,V3(repeating:0.18)),(0.035,V3(repeating:0.32)),(-0.035,V3(repeating:0.32)),(-0.10,V3(repeating:0.18))]}
        return stride(from:0,to:20,by:2).map { i in
            let w=curves.map{$0[i+2]-$0[i]}
            return (Double(9-i)/60,V3(w[0],w[1],w[2]))
        }
    }()
    func sample(_ isLeft:Bool,at t:Double,within range:Range<Double>?=nil,local:[Note]=[]) -> Sample? {
        guard var center=resolve(isLeft,at:t,within:range) else {return nil}
        // Penalise changes in velocity in a short physical-time window.
        // Evaluate from the score on both sides so scrubs and repeated
        // loops get identical poses, without a frame-dependent low pass.
        let h=0.0195
        guard center.opacity>0,!center.warned,
              let a=resolve(isLeft,at:t-h,within:range),let b=resolve(isLeft,at:t+h,within:range),
              a.opacity>0,b.opacity>0,!a.warned,!b.warned else {return center}
        let before=resolve(isLeft,at:t-2*h,within:range)
        let after=resolve(isLeft,at:t+2*h,within:range)
        var outer:(Pose,Pose)?
        if let before,let after,!before.warned,!after.warned,before.opacity>0,after.opacity>0 {
            outer=(before.pose,after.pose)
            if !local.isEmpty {
                center.relaxedArc=Array(repeating:.zero,count:5)
                for (index,s) in [before,a,b,after].enumerated() {
                    var neighbor=s
                    let offset=[-2.0,-1,1,2][index]
                    _=neighbor.relaxDigits(local,t+offset*h,left:isLeft,thumbRoom:1)
                    let weight:Float=abs(offset)==2 ? 0.17:0.33
                    for j in 1..<5 {center.relaxedArc[j]+=neighbor.pose.tip(j)*weight}
                }
            }
        }
        center.pose.balance(a.pose,b.pose,outer:outer,pinned:center.pinned,left:isLeft)
        return center
    }
    // When two successive strokes use different fingers, the resting pose
    // of the first digit can be far away by the next attack. Carry contact
    // across the change of anchor, then let the digit follow the palm.
    // A fast repeat instead shares the available time between two contacts.
    func guide(_ pose:inout Pose,left isLeft:Bool,time t:Double,range:Range<Double>?,
               free:[Float],keys:[V4])->SIMD8<Float> {
        let frames=isLeft ? left:right
        var landing=SIMD8<Float>.zero
        var lo=0,hi=frames.count
        while lo<hi {let mid=(lo+hi)/2;if frames[mid].t<t-0.18 {lo=mid+1} else {hi=mid}}
        var past=Array(repeating:V4(0,0,0,1),count:5),future=past
        for i in max(0,lo-1)..<frames.count {
            let frame=frames[i]
            if frame.t>t+0.155 {break}
            if !frame.safe || range?.contains(frame.t)==false {continue}
            for n in frame.notes {
                let j=n.finger-1
                guard free[j]>0 else {continue}
                let departing=t>=n.end
                let age=Float(departing ? t-n.end:n.start-t)
                let phase=age/(departing ? 0.138:0.122)
                guard phase>=0,phase<1 else {continue}
                var point=frame.pose.tip(j)
                let black=Keys.black(n.pitch)
                let y=Float(black ? 0.54:0)-keys[n.pitch].x*(black ? 0.059:0.042)*(point.z+2.85)
                point.y=y+pose.joints[4*j+3].w
                if departing && phase<=past[j].w {past[j]=V4(point,phase)}
                if !departing && phase<future[j].w {future[j]=V4(point,phase)}
            }
        }
        for j in 0..<5 {
            let a=past[j],b=future[j]
            if min(a.w,b.w)>=1 {continue}
            func weight(_ u:Float)->Float {(1-u)*(1-u)*(1+2*u)}
            let x=weight(a.w)*b.w*b.w,y=weight(b.w)*a.w*a.w
            if x+y<1e-10 {continue}
            let target=(a*x+b*y)/(x+y)
            let home=V3(target.x,target.y,target.z)
            let old=pose.tip(j)
            let w=max(weight(a.w),weight(b.w))
            let adjustment=home-old
            // Yield smoothly to a leap when the forearm is already moving.
            let extent=simd_length_squared(adjustment)
            // A different finger can land only a few milliseconds after
            // release. Keep following the rebounding key, independent of
            // the new attack. Yield horizontally on a long leap.
            let lateral=0.79*w/sqrt(1+extent*7.6)
            let pressure=0.91*w/sqrt(1+extent*4.7)
            var goal=old+adjustment*V3(0.69*lateral,pressure,0.82*lateral)
            let radius=pose.joints[j*4+3].w
            let edge=4+radius
            let front=min(edge,home.z)
            goal.z+=max(0,front-goal.z)*w
            let approach=weight(b.w)*y/(x+y)
            let gap=home-goal
            let travel=simd_length_squared(V2(gap.x,gap.z))
            let clear=b.z<4 ? 1:weight(min(1,max(0,(edge-goal.z)/(0.5*radius))))
            landing[j]=approach*clear/(1+4*travel)
            goal.y+=gap.y*landing[j]
            pose.reach(j,goal,left:isLeft)
        }
        return landing
    }
    private func resolve(_ isLeft:Bool,at t:Double,within range:Range<Double>?) -> Sample? {
        guard var live=direct(isLeft,at:t,within:range) else {return nil}
        if live.warned || live.opacity<0.001 {return live}
        live.drive=(isLeft ? leftDrive:rightDrive).sample(t,within:range)
        let frames=isLeft ? left:right
        var lo=0,hi=frames.count
        while lo<hi {let m=(lo+hi)/2;if frames[m].t<t-0.148 {lo=m+1} else {hi=m}}
        var contact=[Float](repeating:0,count:5)
        let retreat:Float=1.26
        var depth=retreat
        var scan=lo
        while scan>0 && frames[scan-1].t>t-0.88 {scan-=1}
        // A white key allows a shallower position. Budget the space
        // available to every held finger before moving the palm, including
        // time to return for a nearby thumb crossing or black key.
        for i in max(0,scan-1)..<frames.count {
            let k=frames[i]
            if k.t>t+0.47 {break}
            if let range,!range.contains(k.t) {continue}
            for n in k.notes {
                live.support.load(n,at:t)
                // A rolled chord may start a few milliseconds after the
                // anchor. Only carried notes precede the current group.
                if n.start>=k.t {live.support.lead(n,at:t)}
                let u=Float(min(1,max(0,max((n.start-t)/0.47,(t-n.end)/0.42))))
                let j=n.finger-1
                let p=k.pose.joints[j*4+3]-k.pose.joints[j*4]
                let r=HandRig.segments[j].sum()*0.982
                let spare=max(0,sqrt(max(0,r*r-p.x*p.x-p.y*p.y))+p.z-0.065)
                let allowed:Float=min(spare,Keys.black(n.pitch) ? 0.17:j==0 ? 0.88:1.09)
                depth=min(depth,allowed+(retreat-allowed)*u*u*(3-2*u))
            }
        }
        for i in max(0,lo-1)..<frames.count {
            let k=frames[i]
            if k.t>t+0.15 {break}
            if let range,!range.contains(k.t) {continue}
            for n in k.notes {
                let d=max(n.start-t,t-n.end)
                if k.handoff,t>=k.t,t<n.end+0.105,range?.contains(frames[i+1].t) != false {
                    let j=n.finger-1
                    let age=max(0,t-n.end)
                    let u=Float(age/0.105)
                    var point=k.pose.tip(j)
                    let rebound=Float(min(1,age/Keys.returnTime))
                    point.y+=(Keys.black(n.pitch) ? 0.059:0.042)*(point.z+2.85)*rebound*rebound*(3-2*rebound)
                    let target=simd_mix(point,live.pose.tip(j),V3(repeating:u*u*(3-2*u)))
                    live.pose.reach(j,target,left:isLeft)
                }
                let u=Float(min(1,max(0,d/(n.start>t ? 0.094:0.078))))
                contact[n.finger-1]=max(contact[n.finger-1],1-u*u*(3-2*u))
                let v=Float(min(1,max(0,d/0.029)))
                live.pinned[n.finger-1]=max(live.pinned[n.finger-1],1-v*v*(3-2*v))
            }
        }
        let exact=live.pose
        var center=V3.zero
        var turns=[V4](repeating:.zero,count:17)
        // A hand is a linked chain. Average rotations on one quaternion
        // hemisphere, never screen-space points or skinned vertices.
        for (dt,amount) in Self.transfer {
            let frame=direct(isLeft,at:t+dt*0.68,within:range)
            let pose:Pose
            if let frame,!frame.warned,frame.opacity>0 {pose=frame.pose} else {pose=exact}
            center+=pose.wrist*amount.x
            let delta=pose.wrist-exact.wrist
            live.sweep+=V2(abs(delta.x),abs(delta.z))*amount.x
            for j in 0..<5 {
                let h=HandRig.obstacle(pose.joints[j*4+3])
                live.clearance[j]+=h*h*amount.x
            }
            for k in 0..<17 {
                let v=pose.rotations[k].vector
                let w=amount[min(k,2)]
                turns[k]+=v*(simd_dot(v,exact.rotations[k].vector)<0 ? -w:w)
            }
        }
        // A phrase changes direction before a key is released. Bias the
        // forearm, hand and unloaded fingers toward a common future shape.
        // The asymmetric window crosses several attacks in a fast passage.
        var weight:Float=0,guide=V3.zero,forearm=V3.zero
        var torque:Float=0
        var shape=[V4](repeating:.zero,count:17)
        var start=lo
        while start>0 && frames[start-1].t>t-0.32 {start-=1}
        for i in start..<frames.count {
            let k=frames[i],dt=k.t-t
            if dt>=0.58 {break}
            if !k.safe || range?.contains(k.t)==false {continue}
            let u=Float(abs(dt-0.13)/0.45)
            let w=1-u*u*(3-2*u)
            // Muscle preparation builds before the hammer strike. Use
            // one envelope for the whole chord, with a smooth release.
            live.gesture.add(k.pose,notes:k.notes,side:isLeft ? -1:1,weight:w*w)
            // Torque about the wrist from the upcoming load. Opposite
            // fingers of a chord balance one another.
            var lever:Float=0,force:Float=0
            for n in k.notes {
                let strength=Float(n.velocity)
                lever+=Float(n.finger-3)*strength
                force+=strength
            }
            torque+=w*w*lever/max(80,force)
            weight+=w
            guide+=k.wrist*w
            let elbow=k.pose.joints[21]
            forearm+=V3(elbow.x,elbow.y,elbow.z)*w
            for b in 0..<17 {
                let q=k.pose.rotations[b].vector
                shape[b]+=q*(simd_dot(q,turns[b])<0 ? -w:w)
            }
        }
        let drift=(guide-center*weight)/(1+weight)
        center+=drift*(0.145/sqrt(1+simd_length_squared(drift)*0.7))
        for k in 0..<17 {
            let gain:Float=k==0 ? 0.50:k==1 ? 0.20:0.24
            turns[k]+=(shape[k]-turns[k]*weight)*(gain/(1+weight))
        }
        // Resolve inertia before pinning the fingers. This is evaluated
        // from score time, so seeking and frame drops cannot accumulate drift.
        var i=lo
        while i<frames.count && frames[i].t<=t {i+=1}
        let prev=i>0 && range?.contains(frames[i-1].t) != false ? frames[i-1]:nil
        let next=i<frames.count && range?.contains(frames[i].t) != false ? frames[i]:nil
        let age=t-(prev?.t ?? (t-5))
        let release=t-(prev?.notes.map(\.end).max() ?? (t-5))
        let lead=(next?.t ?? (t+5))-t
        let side:Float=isLeft ? -1:1
        func transition(_ x:Double)->Float {
            let u=Float(max(0,min(1,x)))
            return u*u*(3-2*u)
        }
        // Step response of a critically damped spring, from rest.
        func settle(_ elapsed:Double,_ tau:Double)->Float {
            let x=max(0,min(12,elapsed/tau))
            return Float(1-(1+x)*exp(-x))
        }
        let prepare=transition((lead-0.04)/0.38)
        let unloaded=settle(release,0.107)*prepare
        let elapsed=age/practiceSpeed
        let quiet=settle(elapsed,0.18)*prepare
        let load=Float(prev?.notes.map(\.velocity).max() ?? 0)/96
        let wrist=live.drive.wrist
        // A sustained isometric load still has a transient yield from the
        // forearm as weight settles into the key. Preserve that displacement
        // even after the wrist flexors and extensors reach equilibrium.
        let compression=(settle(age,0.055)-settle(age,0.20))*transition(lead/0.24)*load*0.90+wrist.z*0.29
        // A sustained note at practice tempo still transfers weight in
        // real time. Restart the clock only where the gesture vanishes.
        let driftTime=Float(t+elapsed-age)
        let torso=1.41*driftTime+0.28*sin(0.69*driftTime)
        // A common slow postural shift comes through the shoulders. Its
        // range is smaller under load and vanishes before the landing.
        let weightShift=quiet*0.057+unloaded*0.082
        let breathe=sin(torso)*weightShift
        let lateral=cos(torso+side*0.32)*weightShift
        let arc=live.support.wristArc
        center+=V3(lateral,0.098*unloaded-0.145*compression+0.68*breathe,
                   -0.12*unloaded-0.08*compression+0.83*breathe+0.58*arc.x)
        func turn(_ k:Int,_ angle:Float,_ axis:V3) {
            turns[k]=(simd_quatf(angle:angle,axis:axis)*simd_quatf(vector:turns[k])).vector
        }
        turn(0,0.042*unloaded-0.024*compression+0.18*lateral*side,V3(0,1,0))
        turn(0,0.10*breathe-0.023*compression,V3(1,0,0))
        let roll = -0.041*tanh(torque/(0.7+weight))-live.support.tilt*0.68-wrist.y*0.21
        turn(0,roll*0.78,V3(0,0,1))
        turn(1,roll,V3(0,0,1))
        turn(1,0.026*compression-0.019*unloaded-0.09*breathe+0.66*arc.y,V3(1,0,0))
        // Open vertical room at the knuckles. The wrist sinks slightly as
        // the MCPs rise, especially over a group of raised black keys.
        let arch=live.support.arch+0.056*max(0,min(1,10-center.z))+wrist.w*0.076-wrist.x*0.20
        turn(1,arch,V3(1,0,0))
        center.y-=arch*0.74+wrist.x*0.28
        for j in 1..<5 {
            let base=HandRig.roots[j]
            let curl=settle(release,0.080+0.016*Double(j))*prepare
            let flex=(0.052+Float(j)*0.007)*curl
            // Relax at the knuckle, curl the two distal joints together.
            turn(base,flex*0.46,V3(1,0,0))
            turn(base+1,-flex*0.62,V3(1,0,0))
            turn(base+2,-flex,V3(1,0,0))
        }
        live.sweep=V2(0.77*tanh(live.sweep.x*1.7),0.21*tanh(live.sweep.y*3))
        live.pose.follow(center,turns,contact:contact,left:isLeft,depth:depth)
        if weight>0.0001 {
            live.pose.leadArm(forearm/weight,strength:weight/(0.42+weight),left:isLeft)
        }
        return live
    }
    private func direct(_ isLeft:Bool,at t:Double,within range:Range<Double>?) -> Sample? {
        let frames=isLeft ? left:right
        guard !frames.isEmpty else {return nil}
        var a=0,b=frames.count
        while a<b {let k=(a+b)/2;if frames[k].t<=t {a=k+1} else {b=k}}
        let prev=a>0 && (range?.contains(frames[a-1].t) ?? true) ? frames[a-1]:nil
        let next=a<frames.count && (range?.contains(frames[a].t) ?? true) ? frames[a]:nil
        let lead=0.146
        func ease(_ y:Double)->Float {let v=Float(min(1,max(y,0)));return v*v*(3-2*v)}
        func single(_ k:Anchor,_ weight:Float,_ alpha:Float=1) -> Sample {
            let p=Pose.blend(k.clear,k.pose,u:weight,left:isLeft)
            return Sample(pose:p,opacity:k.safe ? alpha:0,warned:!k.safe && alpha>0.5)
        }
        if let p=prev,let q=next {
            let stay=p.notes.map(\.end).min() ?? p.t
            let dist=Double(simd_distance(p.wrist,q.wrist))
            let need=max(0.046,dist*1.50/Double(Self.maxSpeed))
            let start=max(p.t+0.028,min(stay,q.t-need))
            if !p.safe || !q.safe {
                if t<=start {return single(p,1)}
                let f=(t-start)/(q.t-start)
                let long=q.t-start>1.5
                if f<0.5 {
                    let alpha=long ? 1-ease((t-start)/0.4):1-ease(f*2)
                    var s=single(p,1-ease((t-start)/0.12),alpha)
                    s.warned = s.warned || !long
                    return s
                }
                let alpha=long ? ease(1-(q.t-t)/0.45):ease((f-0.5)*2)
                var s=single(q,ease(1-(q.t-t)/lead),alpha)
                s.warned = s.warned || !long
                return s
            }
            if q.t-stay>0.49 && q.t-stay>need+0.31 && p.notes.allSatisfy({$0.end<=stay+0.015}) {
                let leave=stay+0.136, arrive=q.t-lead
                if t<=leave {return single(p,1-ease((t-stay)/(leave-stay)))}
                if t>=arrive {return single(q,ease((t-arrive)/lead))}
                let phase=ease((t-leave)/(arrive-leave))
                let raise=sin(.pi*phase)*Float(min(0.47,dist*0.06))
                var ready=Pose.blend(p.clear,q.clear,u:phase,left:isLeft,lift:raise)
                if arrive-leave>0.9 {
                    let rest=ease(min(t-leave,arrive-t)/0.44)
                    ready.shift(V3((isLeft ? -1:1)*0.46,0.10,0.88)*rest)
                }
                return Sample(pose:ready,opacity:1,warned:false)
            }
            // The forearm leads a change of position. Budget a limited
            // stretch before release, then let the fingertip leave the key.
            let span=q.t-p.t
            let firstLift=p.notes.lazy.filter { n in !q.notes.contains{$0.id==n.id} }.map(\.end).min()
            let free=max(0.001,q.t-(firstLift ?? p.t))
            let preparation=min(span,0.24+dist/Double(max(12,PlayingProfile.shared.travel)))
            let room=min(0.90,0.58/max(0.1,dist))
            let flight=p.flight>0 ? p.flight:min(span,min(preparation,free/(1-0.53*sqrt(room))))
            let u=ease(1-(q.t-t)/flight)
            let arc=4*u*(1-u)
            let rise=arc*Float(min(0.36,0.044+dist*0.049))
            var pose=Pose.blend(p.pose,q.pose,u:u,left:isLeft,lift:rise,
                ready:(p.clear,q.clear),span:span,time:t,depart:p.handoff ? []:p.notes,arrive:q.notes,arrival:q.t)
            // A held key is a constraint in world space. Curl each finger
            // separately as the palm moves over it, including a tied voice.
            for n in p.notes where !p.handoff {
                let j=n.finger-1
                let next=q.notes.first{$0.finger==n.finger}
                let tie=next?.id==n.id
                let release=min(n.end,q.t-0.001)
                // Use the spare time of a small shift for a gentler lift.
                // In a leap the finger has to follow the palm earlier to
                // stay inside its lateral reach, especially the little finger.
                let spare=ease((4.5-dist)/2.5)*(j==4 ? 0.20:1.0)
                var clearance:Float=1
                for incoming in q.notes where abs(incoming.finger-n.finger)==1 {
                    let k=incoming.finger-1
                    let side:Float=(isLeft ? -1:1)*(k>j ? 1:-1)
                    let gap=side*(q.pose.tip(k).x-p.pose.tip(j).x)
                    let pads=(HandRig.radius[k]+HandRig.radius[j])*HandRig.scale
                    clearance=min(clearance,ease(Double((gap-pads)/pads)))
                }
                let room=Double(spare*clearance)
                let follow=min(0.072+0.019*Double(spare)+0.032*room,
                               (q.t-release)*(0.48+0.25*Double(spare)+0.19*room))
                let lag=tie ? 0:ease((t-release)/follow)
                let a=p.pose.tip(j)
                let destination=q.pose.tip(j)
                let travel=next == nil || tie ? 0:ease(Double(abs(destination.x-a.x)-1.5)/1.5)
                if lag>=1 && travel==0 {continue}
                var goal=simd_mix(a,tie ? destination:pose.tip(j),V3(repeating:tie ? u:lag*(1+0.33*(1-spare)*(1-lag))))
                if travel>0 && t>release {
                    let phase=ease((t-release)/(q.t-release))
                    goal.x+=(a.x+(destination.x-a.x)*phase-goal.x)*travel
                }
                pose.reach(j,goal,left:isLeft)
            }
            return Sample(pose:pose,opacity:1,warned:false)
        }
        if let q=next {return single(q,ease(1-(q.t-t)/lead),ease(1-(q.t-t-0.95)/0.55))}
        if let p=prev {
            let end=p.notes.map(\.end).max() ?? p.t
            return single(p,1-ease((t-end)/0.145),1-ease((t-end-0.35)/0.42))
        }
        return nil
    }
}

extension Pose {
    // Let the elbow travel in the direction of the phrase, avoiding a
    // separate forearm swing for each note. Only change its direction,
    // maintaining both the forearm length and wrist attachment.
    mutating func leadArm(_ ahead:V3,strength:Float,left:Bool) {
        let side:Float=left ? -1:1,mirror=V3(side,1,1)
        let arm=rotations[0].act(HandRig.bind[0])*HandRig.scale
        let correction=(ahead-wrist)*mirror-arm
        let scale=0.72*strength/sqrt(1+simd_length_squared(correction)*0.65)
        let next=simd_normalize(arm+correction*scale)
        let turn=simd_quatf(from:simd_normalize(arm),to:next)*rotations[0]
        let elbow=wrist*mirror+next*simd_length(arm)
        bind(0,turn,elbow,side)
        joints[21]=V4(elbow*mirror,joints[21].w)
    }
    mutating func balance(_ before:Pose,_ after:Pose,outer:(Pose,Pose)?,pinned:SIMD8<Float>,left:Bool) {
        // Bound the wrist correction by the shortest remaining reach of
        // any supporting finger. Solve the intersection with its reach
        // sphere before moving any bone, including the forearm.
        // Binomial-like five-point kernel in world space. Preserve a
        // constant-velocity crossing and pin held pads independently.
        var step=(before.wrist+after.wrist-2*wrist)*(outer==nil ? 0.303:0.235)
        if let (a,b)=outer {step+=(a.wrist+b.wrist-2*wrist)*0.11}
        let speed2=simd_length_squared(step)
        var factor:Float=1
        if speed2>1e-10 {
            for j in 0..<5 where pinned[j]>0 {
                let root=joints[j*4],r=HandRig.segments[j].sum()*0.999
                let d=tip(j)-V3(root.x,root.y,root.z)
                let along=simd_dot(step,d)
                let extra=max(0,r*r-simd_length_squared(d))
                let limit=(along+sqrt(along*along+speed2*extra))/speed2
                factor=min(factor,1-pinned[j]*max(0,1-limit))
            }
        }
        let move=step*factor
        shift(move)
        // Damp elbow direction independently of translation. Recompute the
        // forearm from its rest length so the wrist seam stays closed.
        let side:Float=left ? -1:1,mirror=V3(side,1,1)
        let baseline=rotations[0].vector
        func arm(_ pose:Pose)->V4 {
            let q=pose.rotations[0].vector
            return simd_dot(q,baseline)<0 ? -q:q
        }
        var axis=baseline*0.30+(arm(before)+arm(after))*0.235
        if let (a,b)=outer {axis+=(arm(a)+arm(b))*0.115}
        let turn=simd_quatf(vector:simd_normalize(axis))
        let elbow=wrist*mirror+turn.act(HandRig.bind[0])*HandRig.scale
        bind(0,turn,elbow,side)
        joints[21]=V4(elbow*mirror,joints[21].w)
        for j in 0..<5 {
            let here=tip(j)-move
            var smooth=(before.tip(j)+after.tip(j)-2*here)*(outer==nil ? 0.28:0.25)
            if let (a,b)=outer {smooth+=(a.tip(j)+b.tip(j)-2*here)*0.068}
            let goal=here+smooth*(1-pinned[j])
            reach(j,goal,left:left)
        }
    }
    // Distribute motion over the whole musical gesture. Limit how far the
    // wrist can travel while loaded and re-solve the contacts in world space.
    mutating func follow(_ center:V3,_ turns:[V4],contact:[Float],left:Bool,depth:Float) {
        let side:Float=left ? -1:1,s=HandRig.scale,mirror=V3(side,1,1)
        let active=contact.max() ?? 0
        let delta=center-wrist
        var q=turns.map{simd_quatf(vector:simd_normalize($0))}
        // A nearly straight finger has little spare reach, especially the
        // thumb on a black key. Reduce the lead only in the loaded direction.
        var load=simd_length_squared(delta)/0.046
        for j in 0..<5 where contact[j]>0 {
            let base=HandRig.roots[j]
            let target=tip(j)
            let root=joints[4*j]
            let d=simd_distance(target,V3(root.x,root.y,root.z))
            let forecast=center+q[1].act(HandRig.bind[base])*mirror*s
            let span=(simd_distance(HandRig.bind[base],HandRig.bind[base+1]) +
                      simd_distance(HandRig.bind[base+1],HandRig.bind[base+2])+HandRig.pads[j])*s
            let spare=max(0.056,span-d+0.056)
            let stress=max(0,simd_distance(forecast,target)-d)/spare
            load=max(load,stress*stress*contact[j])
        }
        let mobility=1-active+active/sqrt(1+load)
        var origin=(wrist+delta*mobility)*mirror
        q[0]=simd_slerp(rotations[0],q[0],0.82+mobility*0.18)
        q[1]=simd_slerp(rotations[1],q[1],mobility)
        var room=depth
        for j in 0..<5 where contact[j]>0 {
            let diff=tip(j)*mirror-origin-q[1].act(HandRig.bind[HandRig.roots[j]])*s
            let length=HandRig.segments[j].sum()*0.992
            let available=max(0,sqrt(max(0,length*length-diff.x*diff.x-diff.y*diff.y))+diff.z)
            room=min(room,depth+min(0,available-depth)*contact[j])
        }
        origin.z+=room*0.975
        // The anticipated palm rotation can exhaust a held thumb's reach
        // even if translation alone was safe. Keep the base inside the
        // thumb's reach as it loads, without stretching a bone.
        if contact[0]>0 {
            let root=origin+q[1].act(HandRig.bind[HandRig.roots[0]])*s
            let d=tip(0)*mirror-root,span=HandRig.segments[0].sum()*0.997
            let distance=simd_length(d)
            if distance>span {
                origin+=d*((distance-span)/distance*contact[0])
            }
        }
        // Aim toward a seated elbow. Do not flare both forearms out
        // toward opposite ends of the piano during wide passages.
        let arm=q[0].act(HandRig.bind[0]),back=q[1].act(V3(0,0,1))
        let shoulder=atan((5.5-origin.x)/15.5)
        let yaw=atan2(back.x,back.z)
        let target=yaw+0.218*tanh((shoulder-yaw)/0.35)
        let offset=target-atan2(arm.x,arm.z)
        q[0]=simd_quatf(angle:offset*0.80,axis:V3(0,1,0))*q[0]
        let elbow=origin+q[0].act(HandRig.bind[0])*s
        bind(0,q[0],elbow,side)
        bind(1,q[1],origin,side)
        joints[20]=V4(origin*mirror,1.15)
        joints[21]=V4(elbow*mirror,1.47)
        for j in 0..<5 {
            let base=HandRig.roots[j],locked=contact[j],target=tip(j)
            var point=origin+q[1].act(HandRig.bind[base])*s
            for k in 0...2 {
                let i=base+k
                let angle=simd_slerp(q[i],rotations[i],max(locked*locked*locked,(1-mobility)*0.24))
                bind(i,angle,point,side)
                joints[4*j+k]=V4(point*mirror,HandRig.radius[j]*s)
                let d=k<2 ? HandRig.bind[i+1]-HandRig.bind[i]:HandRig.distal[j]*HandRig.pads[j]
                point+=angle.act(d)*s
            }
            joints[4*j+3]=V4(point*mirror,HandRig.radius[j]*s)
            if locked>0 {reach(j,simd_mix(point*mirror,target,V3(repeating:locked)),left:left)}
        }
    }
    var wrist:V3 {let p=joints[20];return V3(p.x,p.y,p.z)}
    mutating func shift(_ offset:V3) {
        let delta=V4(offset,0)
        for i in joints.indices {joints[i]+=delta}
        for i in transforms.indices {transforms[i].columns.3+=delta}
    }
    func tip(_ j:Int)->V3 {
        let p=joints[j*4+3]
        return V3(p.x,p.y,p.z)
    }
    // A relaxed finger stays close to the local key bed, with room for
    // the next stroke. Use the full chain, never translate an isolated pad.
    mutating func relax(left:Bool,pressure:[Float]) {
        for j in 0..<5 where pressure[j]==0 {
            let k=j*4+3
            var pad=joints[k]
            let open:Float=[0.04,0.065,0.07,0.08,0.07][j]
            pad.z-=open
            let gap:Float=[0.17,0.145,0.14,0.155,0.17][j]
            let h=HandRig.obstacle(pad)+pad.w+gap
            let y=pad.y+min(0.32,max(-0.47,h-pad.y))
            reach(j,V3(pad.x,y,pad.z),left:left)
        }
    }
    mutating func hover(left:Bool,free:[Float],ready:[Float],pressure:[Float],load:Float,
                        clearance:SIMD8<Float>,gesture:FingerCoordination.Gesture,sweep:V2,thumbRoom:Float,supports:HandSupport,
                        drive:HandDrive) {
        let side:Float=left ? -1:1
        let f=forward(side)
        for j in 0..<5 where free[j]>0 {
            let tendon=drive.digit(j),wide=drive.wrist.w
            let pad=joints[j*4+3],point=tip(j)
            let projected=sqrt(clearance[j])
            let obstacle=HandRig.obstacle(pad)
            let support=max(projected,obstacle-0.12)
            let coupling:Float=j==0 ? 0:j==3 ? 0.068:0.042
            let neighbor=max(j>0 ? pressure[j-1]:0,j<4 ? pressure[j+1]:0)
            let neutral:Float=[0.09,0.076,0.059,0.068,0.051][j]
            let gap=max(0.035,neutral+0.018*(1-load)-coupling*neighbor*0.53+ready[j])
            let bottom=pad.y-pad.w
            let delta=support+gap-bottom
            let amount=delta>0 ? min(delta,0.65) : max(delta*0.27,-0.18)
            // Keep the clearance arc during a free lateral flight.
            let steer=amount>0 ? 1:0.27+0.73*load
            // Allow the free pad to settle over the whole approach. Reserve
            // the faster correction for clearance from an actual edge.
            let correction=max(amount*steer,obstacle+0.032-bottom)
            var goal=point+V3(0,correction,0)
            if j==0 {
                // Let the thumb unfold in its own opposition plane. Back
                // off when it has to pass under the hand or clear the other.
                let root=joints[0],length=HandRig.segments[0].sum()
                let spread=(root.x-point.x)*side
                let opening=max(0,min(1,(spread-0.67)/0.48))*thumbRoom
                let spare=max(0,length*0.955-simd_distance(point,V3(root.x,root.y,root.z)))
                goal+=V3(-side,0,-0.38)*opening*min(0.52,spare*1.22)*(1-tendon.w*0.44)
                goal.z+=0.32*tendon.y
                goal.z-=max(0,goal.z-6.04)*opening*0.85
            } else if let fit=FingerCoordination.shared {
                let root=joints[j*4],base=V3(root.x,root.y,root.z)
                let phase=fit.response(j,gesture)
                // Blend in the horizontal plane. Camera depth estimates
                // must never displace the finger vertically through a key.
                let change=supports.movement(j)
                let relaxed=supports.resting(j)+change*0.86
                let spread=relaxed.z*(0.46-0.22*wide)+0.026+0.122*tanh(phase.x/0.29)+0.31*tendon.w
                let yaw=atan2(f.x,f.y)+spread
                let old=atan2((point.x-base.x)*side,base.z-point.z)
                // A free digit between two supporting fingers follows
                // their span. This avoids leaving two upright prongs
                // over a staggered chord with a thumb on a black key.
                var orientation=old+0.54*tanh((yaw-old)*1.78)
                let forwardYaw=atan2(f.x,f.y)+Float(j-2)*0.018
                // A digit released between loaded neighbours drifts back
                // toward the palm's axis, particularly the ring finger.
                let tether:Float=(j==3 ? 0.20:0.11)*neighbor*(1-wide)
                orientation+=(0.075+0.49*wide+tether)*tanh(forwardYaw-orientation)
                if j<4 {
                    let bracket=min(pressure[j-1],pressure[j+1])
                    let middle=(tip(j-1).x+tip(j+1).x)*0.5
                    let desired=atan2((middle-base.x)*side,max(1.6,HandRig.segments[j].sum()*0.79))
                    orientation+=0.25*tanh((desired-orientation)*3.5)*bracket
                }
                let direction=V3(side*sin(orientation),0,-cos(orientation))
                let length=HandRig.segments[j]
                // A low tip alone can leave the proximal phalanx pointing
                // upwards. Choose an arch first, then solve for horizontal
                // reach. More vertical room permits more flexion.
                let extensionBias=(fit.neutral[j][1]-0.86)*0.4+0.07*tanh(phase.y/0.12)
                func placement(_ height:Float,curl:Float=0)->V3 {
                    let drop=base.y-height
                    // Fit the downhill direction at the MCP and the
                    // measured bend of this finger together. A high black
                    // key reduces vertical room. Release flexion before
                    // letting the base of the finger tilt upward.
                    let fraction=drop/length.sum()
                    let limit=max(0.29,(fraction+0.52*relaxed.x-0.23*tendon.x)*1.78)
                    let target=relaxed.y-0.058+0.17*(fraction-0.45)-extensionBias
                    let flex=max(0.24,min(limit,target+0.025+0.16*wide+0.58*tendon.y+0.20*tendon.z+curl))
                    let dx=length.x+length.y*cos(flex)+length.z*cos(1.54*flex)
                    let dy=length.y*sin(flex)+length.z*sin(1.54*flex)
                    let span=sqrt(max(0.16,dx*dx+dy*dy-drop*drop))
                    return base+direction*span-V3(0,drop,0)
                }
                // Sweep the pad over the upcoming transfer. Keep one low
                // arc over a row of black keys instead of dipping between
                // each pair. The wrist carries the fingers during a leap.
                // Let the interphalangeal joints fold a little further
                // when an unloaded pad can settle in front of a black key.
                // Follow the swept row, never chase individual key edges.
                let rest=placement(pad.w+gap)
                let front=(rest.z-4.16)/0.62
                let room=1/(1+front*front*front*front)
                let calm=1/(1+6*simd_length_squared(sweep))
                let curl=0.076*room*calm*free[j]*(1-0.48*wide)
                let probe=placement(pad.w+gap,curl:curl)
                let floor=HandRig.obstacle(V4(probe,pad.w),travel:sweep)
                let lift=max(0,base.y-2.49)*0.14
                let height=pad.w+max(0.032,gap+change.x*0.86)+floor+lift
                let target=placement(height,curl:curl)
                let edge=HandRig.obstacle(V4(target,pad.w))
                let settle=load*free[j]/(1+13*simd_length_squared(sweep))
                let spare=max(0,floor-edge)
                let relief=0.25*spare*spare/(0.15*0.15+spare*spare)
                let drop=base.y-height+settle*relief
                let span=sqrt(max(0.16,simd_length_squared(target-base)-drop*drop))
                let rested=base+direction*span-V3(0,drop,0)
                goal=simd_mix(goal,rested,V3(repeating:0.98))
            }
            var proposed=simd_mix(point,goal,V3(repeating:free[j]))
            let floor=HandRig.obstacle(V4(proposed,pad.w))
            proposed.y=max(proposed.y,point.y+free[j]*(floor+0.032-bottom))
            let tendonBalance=(tendon.z-0.54*tendon.y)*free[j]
            reach(j,proposed,left:left,distalBias:min(0.075,max(-0.075,tendonBalance)))
        }
    }
    mutating func alignHinges(left:Bool,free:[Float]) {
        // The PIP and DIP flex together, roughly in the plane spanned by
        // the metacarpal-to-pad ray and the dorsal normal. A large reach
        // can swivel that plane sideways even when the tip is accurate.
        // Rotate about the entire ray. Both endpoints and all lengths are
        // invariant. Opposition of the thumb has a separate plane.
        let side:Float=left ? -1:1,mirror=V3(side,1,1)
        let up=rotations[1].act(V3(0,1,0))
        func xyz(_ p:V4)->V3 {V3(p.x,p.y,p.z)*mirror}
        for j in 1..<5 {
            let k=j*4,b=HandRig.roots[j],base=xyz(joints[k])
            let ray=simd_normalize(xyz(joints[k+3])-base)
            let pip=xyz(joints[k+1])-base
            let bow=pip-ray*simd_dot(ray,pip)
            let normal=up-ray*simd_dot(up,ray)
            let radius=simd_length(bow)
            guard radius>0.001,simd_length_squared(normal)>0.04 else {continue}
            let theta=atan2(simd_dot(ray,simd_cross(bow,normal)),simd_dot(bow,normal))
            // A supporting finger cannot rotate about a planted finger pad.
            // Yield near the lateral limit instead of driving a joint outward.
            let sideFlex=abs(simd_dot(simd_normalize(pip),rotations[1].act(V3(1,0,0))))
            let budget=max(0,min(1,(sin(HandRig.abduction[j]*Float.pi/180)-sideFlex)/0.18))
            let limit:Float=0.19
            let angle=limit*tanh(theta*0.6/limit)*min(1,radius/0.24)*free[j]*budget
            let q=simd_quatf(angle:angle,axis:ray)
            for i in 0...2 {
                let point=base+q.act(xyz(joints[k+i])-base)
                bind(b+i,q*rotations[b+i],point,side)
                joints[k+i]=V4(point*mirror,joints[k+i].w)
            }
        }
    }
    // A pair of opposing thumbs can meet at the IP joints even with
    // separated pads. Adduct the whole free thumb about its basal joint.
    // Yaw in the mirrored rig keeps height, segment lengths and flexion.
    mutating func tuckThumb(angle:Float,left:Bool) {
        guard angle>0.00001 else {return}
        let side:Float=left ? -1:1,mirror=V3(side,1,1),root=HandRig.roots[0]
        let turn=simd_quatf(angle:-angle,axis:V3(0,1,0))
        func xyz(_ v:V4)->V3 {V3(v.x,v.y,v.z)*mirror}
        let pivot=xyz(joints[0])
        for i in 0...3 {
            let p=pivot+turn.act(xyz(joints[i])-pivot)
            if i<3 {bind(root+i,turn*rotations[root+i],p,side)}
            joints[i]=V4(p*mirror,joints[i].w)
        }
    }
    // A free finger yields to its neighbour during a transition. Rotate
    // its entire chain about the MCP so all hinge angles and lengths survive.
    mutating func makeRoom(left:Bool,free:[Float],keys:[V4],landing:SIMD8<Float>) {
        let side:Float=left ? -1:1,mirror=V3(side,1,1)
        func xyz(_ p:V4)->V3 {V3(p.x,p.y,p.z)}
        func probe(_ j:Int,_ i:Int)->V4 {
            let k=j*4+i/2
            return i%2==0 ? joints[k]:(joints[k]+joints[k+1])*0.5
        }
        for j in 1...4 where free[j-1]+free[j]>0 {
            var gap:Float=0
            var axis=V3.zero,centers=[V3.zero,V3.zero]
            for a in 2...6 {
                let p=probe(j-1,a)
                for b in 2...6 {
                    let q=probe(j,b),delta=xyz(q-p)
                    // The thumb opposes the other digits. It can pass
                    // beneath the index, but the pads still need clearance.
                    let limit=(p.w+q.w)*(j==1 ? 0.81:0.94)
                    let d2=simd_length_squared(delta)
                    if d2<limit*limit && d2>0.00001 && limit-sqrt(d2)>gap {
                        gap=limit-sqrt(d2)
                        axis=delta/sqrt(d2)
                        centers=[xyz(p),xyz(q)]
                    }
                }
            }
            if gap<=0 {continue}
            let available=free[j-1]+free[j]
            // If a middle finger is landing as its neighbour releases,
            // let the free finger do more of the clearance work.
            let weight=max(available,sqrt(available*(j==1 ? 0.5:0.36)))
            for f in (j-1)...j where free[f]>0 {
                let k=f*4,root=HandRig.roots[f],base=xyz(joints[k])
                let arm=centers[f-j+1]-base
                let swing=simd_cross(arm*mirror,axis*mirror)*(f==j ? 1:-1)
                let magnitude=simd_length(swing)
                if magnitude<0.04 {continue}
                // During a crossing, one digit may have to clear the full
                // gap when its neighbour is still bearing weight.
                let budget=min(0.225,0.13+max(0,gap-0.11)*0.62)
                let allowance=j==1 ? min(budget,0.105):budget
                let theta=min(allowance,gap/max(0.8,magnitude))*free[f]/weight
                let turn=simd_quatf(angle:theta,axis:swing/magnitude)
                for bone in 0...3 {
                    let point=base*mirror+turn.act((xyz(joints[k+bone])-base)*mirror)
                    if bone<3 {bind(root+bone,turn*rotations[root+bone],point,side)}
                    joints[k+bone]=V4(point*mirror,joints[k+bone].w)
                }
            }
        }
        // The collision response can itself push a relaxed proximal
        // phalanx too far sideways. Turn the complete finger in the palm
        // frame, preserving length, hinge angles and loaded contacts.
        let lateral=rotations[1].act(V3(1,0,0))
        for j in 1..<5 where free[j]>0 {
            let k=j*4,base=HandRig.roots[j],origin=xyz(joints[k])*mirror
            let ray=simd_normalize(xyz(joints[k+1])*mirror-origin)
            let dot=simd_dot(ray,lateral)
            let limit=HandRig.abduction[j]*Float.pi/180
            if abs(dot)<sin(limit-0.05) {continue}
            let magnitude=asin(min(1,abs(dot)))
            let room=max(0,magnitude-(limit-0.05))
            // The allowable angular correction grows with elapsed time.
            // The pose weight is quadratic immediately after release.
            let correction=min(room-0.05*tanh(room/0.05),sqrt(free[j])*0.30)
            let a=simd_cross(ray,lateral)
            if simd_length_squared(a)<0.001 {continue}
            let swing=simd_quatf(angle:dot>0 ? -correction:correction,axis:simd_normalize(a))
            for b in 1...3 {
                let pt=origin+swing.act(xyz(joints[k+b])*mirror-origin)
                joints[k+b]=V4(pt*mirror,joints[k+b].w)
                bind(base+b-1,swing*rotations[base+b-1],xyz(joints[k+b-1])*mirror,side)
            }
        }
        // A sideways correction may push a pad onto the corner of a black
        // key. Resolve the remaining normal component after all neighbours.
        // Preserve key depression through the entire loaded interval.
        for j in 0..<5 where free[j]>0 {
            let p=joints[4*j+3]
            let delta=HandRig.obstacle(p)+p.w+0.024-p.y
            let u=min(1,free[j]*1.55)*(1-landing[j])
            let rest=max(0,delta)*u*u*(3-2*u)
            var correction=HandRig.deepestKeyCorrection(p,keys:keys)
            let softness:Float=0.032
            correction *= min(1,free[j]*22)*softness/sqrt(softness*softness+simd_length_squared(correction))
            correction.y=max(rest,correction.y)
            if simd_length_squared(correction)>0.000001 {
                reach(j,xyz(p)+correction,left:left)
            }
        }
        // Key clearance can widen an already extended finger. Roll its
        // bend plane around the MCP-to-pad axis, preserving the contact
        // and both hinge angles, including during the loaded transition.
        for j in 1..<5 {
            let k=4*j,root=HandRig.roots[j],a=xyz(joints[k])*mirror
            let ray=simd_normalize(xyz(joints[k+1])*mirror-a)
            let offset=simd_dot(ray,lateral)
            let soft=(HandRig.abduction[j]-0.85)*Float.pi/180
            guard abs(offset)>sin(soft) else {continue}
            let axis=simd_normalize(xyz(joints[k+3])*mirror-a)
            let slope=simd_dot(simd_cross(axis,ray),lateral)
            let excess=abs(offset)-sin(soft)
            let steer=excess*excess/(excess+0.004)
            let amount=(offset>0 ? -steer:steer)*slope/(slope*slope+0.0016)
            let roll=simd_quatf(angle:0.10*tanh(amount/0.10),axis:axis)
            for i in 0...2 {
                let point=a+roll.act(xyz(joints[k+i])*mirror-a)
                bind(root+i,roll*rotations[root+i],point,side)
                joints[k+i]=V4(point*mirror,joints[k+i].w)
            }
        }
    }
    // Keep all phalanx lengths and the bend plane. Solve a single coupled
    // flexion angle, then swing the chain towards the contact without twist.
    mutating func reach(_ j:Int,_ goal:V3,left:Bool,distalBias:Float=0) {
        let side:Float=left ? -1:1,mirror=V3(side,1,1)
        let root=HandRig.roots[j],k=4*j
        func at(_ n:Int)->V3 {let v=joints[k+n];return V3(v.x,v.y,v.z)*mirror}
        let base=at(0),d=goal*mirror-base
        let length=simd_length(d)
        guard length>0.3,simd_distance(tip(j),goal)>0.0001 else {return}
        let first=at(1)-base,mid=at(2)-at(1),end=at(3)-at(2)
        let axis=simd_cross(first,mid)
        guard simd_length(axis)>0.0001 else {return}
        let normal=simd_normalize(axis)
        let bend=atan2(simd_length(axis),simd_dot(first,mid))
        let ext:Float=j==0 ? 1.64:1.54
        var lo:Float=0.025,hi:Float=j==0 ? 1.16:1.47
        func adjust(_ a:Float)->simd_quatf {simd_quatf(angle:a,axis:normal)}
        func offset(_ a:Float)->V3 {first+adjust(a-bend).act(mid)+adjust((a-bend)*ext+distalBias).act(end)}
        for _ in 0..<12 {
            let a=(lo+hi)*0.5
            if simd_length(offset(a))>length {lo=a} else {hi=a}
        }
        let angle=(lo+hi)*0.5
        let swing=simd_quatf(from:simd_normalize(offset(angle)),to:d/length)
        var point=base
        for (i,segment) in [first,mid,end].enumerated() {
            let turn=swing*adjust((angle-bend)*[0,1,ext][i]+(i==2 ? distalBias:0))
            bind(root+i,turn*rotations[root+i],point,side)
            point+=turn.act(segment)
            joints[k+i+1]=V4(point*mirror,joints[k+i+1].w)
        }
    }
    static func blend(_ a:Pose,_ b:Pose,u:Float,left:Bool,lift:Float=0,
                      ready:(Pose,Pose)?=nil,span:Double=1,time:Double=0,depart:[Note]=[],arrive:[Note]=[],arrival:Double=0)->Pose {
        if u<=0 && ready==nil {return a}
        if u>=1 {return b}
        var p=a
        p.labels=[];p.activeTips=[:]
        let side:Float=left ? -1:1,s=HandRig.scale, mirror=V3(side,1,1)
        let origin=(simd_mix(a.wrist,b.wrist,V3(repeating:u))+V3(0,lift,0))*mirror
        var q=zip(a.rotations,b.rotations).map{simd_slerp($0,$1,u)}
        let elbow=origin+q[0].act(HandRig.bind[0])*s
        p.bind(0,q[0],elbow,side);p.bind(1,q[1],origin,side)
        p.joints[20]=V4(origin*mirror,1.15)
        p.joints[21]=V4(elbow*mirror,1.47)
        for j in 0..<5 {
            let base=HandRig.roots[j]
            if let (restA,restB)=ready {
                func ramp(_ x:Double)->Float {
                    let v=Float(min(1,max(0,x)))
                    return v*v*(3-2*v)
                }
                let outgoing=depart.first{$0.finger==j+1}
                let incoming=arrive.first{$0.finger==j+1}
                let release=min(outgoing?.end ?? time,arrival-0.001)
                let dur=arrival-time
                let phase=Float(1-dur/span)
                let off=outgoing==nil ? 1:ramp((time-release)/min(0.105,arrival-release))
                let weight=Double(incoming?.velocity ?? 72)/127
                let on=incoming==nil ? 0:ramp(1-dur/min(span,0.148-0.055*weight))
                let follow=ramp(Double(phase))
                for k in base...base+2 {
                    let start=outgoing==nil ? a:restA,finish=incoming==nil ? b:restB
                    let rest=simd_slerp(start.rotations[k],finish.rotations[k],0.8*u+0.2*follow)
                    var angle=simd_slerp(a.rotations[k],rest,off)
                    if incoming != nil {angle=simd_slerp(angle,b.rotations[k],on)}
                    q[k]=angle
                }
            }
            var point=origin+q[1].act(HandRig.bind[base])*s
            for k in 0...2 {
                let i=base+k
                p.bind(i,q[i],point,side)
                p.joints[4*j+k]=V4(point*mirror,HandRig.radius[j]*s)
                let d=k<2 ? HandRig.bind[i+1]-HandRig.bind[i]:HandRig.distal[j]*HandRig.pads[j]
                point+=q[i].act(d)*s
            }
            p.joints[4*j+3]=V4(point*mirror,HandRig.radius[j]*s)
        }
        return p
    }
}
