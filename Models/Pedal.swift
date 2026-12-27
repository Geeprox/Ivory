import Foundation

/// Shared by the sample scheduler and the stage. Keep the lesson in score
/// seconds. A bounded, invertible tempo curve only affects solo demonstration.
struct PhraseClock {
    private var offset=[Double]()
    private static let hz=50.0
    init() {}
    init(_ notes:[Note],score:Score) {
        guard score.duration>=0.1,score.duration<3600,score.study==nil else {return}
        let line:[Note]
        if score.hasHarmony,let track=score.melodyTrack {
            line=Cue.group(notes.filter{$0.track==track}).compactMap{$0.notes.max{$0.pitch<$1.pitch}}
        } else if Voicing.supports(score),notes.count>=12 {
            line=Voicing.leaders(notes,score)
        } else {return}
        guard line.count>3 else {return}
        let end=Int(ceil(score.duration*Self.hz))
        offset=Array(repeating:0,count:end+1)
        // A phrase leans forward through moving notes, then takes time
        // to arrive at a sustained tone. Neighbouring gestures overlap.
        func impulse(_ center:Double,_ radius:Double,_ amount:Double) {
            let a=max(1,Int((center-radius)*Self.hz)),b=min(end-1,Int((center+radius)*Self.hz))
            guard b>=a else {return}
            for j in a...b {
                let u=min(1,abs(Double(j)/Self.hz-center)/radius)
                offset[j]+=amount*(1-u*u*(3-2*u))
            }
        }
        for i in line.indices {
            let n=line[i],t=n.start
            let before=i>0 ? t-line[i-1].start:2
            let after=i+1<line.count ? line[i+1].start-t:2
            let opening=before>1.14 || (i>0 && t-line[i-1].end>0.52)
            let sustain=min(1,max(0,(after-0.38)/0.54))
            let stress=min(1,max(0,(Double(n.velocity)-70)/22))
            if opening {impulse(t,0.59,0.023)}
            if before<0.74 {
                let weight=0.65*sustain+0.35*stress
                impulse(t,0.48,0.030*weight)
                impulse(t-0.47,0.54,-0.024*weight)
                if after<0.55 {impulse(t,0.44,-min(1,before/0.41)*0.010)}
            }
            if after>1.12 {impulse(t+min(0.75,after*0.5),0.65,0.021)}
        }
        // Limit tempo variation (even for dense input) and return exactly
        // to the source duration. Linear interpolation is sample accurate
        // in both directions and avoids a second free-running clock.
        // Phrase-scale timing only. Closely spaced impulses must not make
        // successive sixteenths alternate between dragging and rushing.
        let raw=offset
        let radius=14
        for i in 1..<end {
            var sum=0.0
            for j in max(0,i-radius)...min(end,i+radius) {
                sum+=raw[j]*Double(radius+1-abs(i-j))
            }
            offset[i]=sum*0.32/Double((radius+1)*(radius+1))
        }
        let step=0.018/Self.hz
        for i in 1..<end {
            let last=offset[i-1]
            let bound=min(0.010,Double(end-i)*step)
            offset[i]=max(-bound,last-step,min(bound,last+step,offset[i]))
        }
    }
    func play(_ t:Double)->Double {
        let f=t*Self.hz
        guard f>=0,f<Double(offset.count-1) else {return t}
        let i=Int(f)
        return t+offset[i]+(f-Double(i))*(offset[i+1]-offset[i])
    }
    func score(_ t:Double)->Double {
        let f=t*Self.hz
        guard f>=0,f<Double(offset.count-1) else {return t}
        var i=Int(f)
        func stamp(_ j:Int)->Double {Double(j)/Self.hz+offset[j]}
        while i>0 && stamp(i)>t {i-=1}
        while i<offset.count-2 && stamp(i+1)<t {i+=1}
        return (Double(i)+(t-stamp(i))/(stamp(i+1)-stamp(i)))/Self.hz
    }
}

enum PedalMode:String,CaseIterable {
    case auto="自动示范",manual="自己踩",off="关闭"
}
struct PedalPlan {
    var events=[PedalEvent]()
    var recorded=false
    var coordinated=false

    // The generated two-hand reduction inherits CC64 from a different
    // performance. Keep the pedal count and the long dry passages. Within
    // a short change, try lifting just after the incoming attack and
    // catching it again while the new chord is under the fingers.
    static func performance(_ keys:[Note],score:Score,focus:Set<Int>,natural:Bool=true)->Self {
        var result=make(keys,events:score.pedalEvents,focus:focus,duration:score.duration,bpm:score.tempos[0].bpm)
        guard natural,score.hasHarmony,focus==score.initialTracks,result.recorded,
              result.events.count>=2,!keys.isEmpty else {return result}
        let original=Dictionary(uniqueKeysWithValues:score.notes.map{($0.id,$0.end)})
        let groups=Cue.group(keys)
        // An unaccompanied pickup can end on a common tone of the
        // first chord. If the hand has to let go before the first CC64,
        // prepare the pedal for that tone, not for the later bass attack.
        // Never connect an explicit rest, repeat, or unrelated harmony.
        let firstDown=result.events[0].time
        if let j=groups.firstIndex(where:{$0.time>=firstDown-0.018}),j>0,
           groups[j].time<=firstDown+0.105,groups[j-1].notes.count==1,
           let n=groups[j-1].notes.first,n.track==score.melodyTrack,
           let written=original[n.id],firstDown-n.end>0.025,written-n.end>0.035,
           groups[j].time-written<0.085,groups[j].time-n.start<1.18,
           groups[j].notes.contains(where:{$0.left && $0.pitch%12==n.pitch%12}),
           !groups[j].notes.contains(where:{$0.pitch==n.pitch}),
           !keys.contains(where:{$0.start<n.start && $0.end>=n.start}) {
            let prior=keys.prefix(while:{$0.start<n.start}).map(\.end).max() ?? 0
            // Let a preceding dry note settle before taking the pedal.
            let catchTime=max(prior+0.084,n.start-0.018)
            if catchTime<n.end-0.025 {
                result.events[0]=PedalEvent(time:catchTime,down:true)
                result.coordinated=true
            }
        }
        let releases=keys.sorted{$0.end<$1.end}
        var first=0,lower=0
        for i in stride(from:1,to:result.events.count-2,by:2) {
            let a=result.events[i].time,b=result.events[i+1].time
            guard b-a<=0.46 else {continue}
            while first<groups.count && groups[first].time<a-0.032 {first+=1}
            // Only a key-off inside the changed window (or the preceding
            // down interval) can change its effective damper time.
            let prev=result.events[i-1].time,next=result.events[i+2].time
            while lower<releases.count && releases[lower].end<prev {lower+=1}
            var upper=lower
            while upper<releases.count && releases[upper].end<min(next,b+0.22) {upper+=1}
            let nearby=releases[lower..<upper]
            func lost(_ n:Note,_ up:Double,_ down:Double)->Double {
                guard n.end>=prev,n.end<next,let written=original[n.id] else {return 0}
                let damper=n.end<up ? up:n.end<down ? n.end:next
                return max(0,written-damper)
            }
            var best=0.0
            for g in groups[first...] {
                if g.time>b+0.093 {break}
                guard g.time-prev>0.12,next-g.time>0.21,let leave=g.notes.map(\.end).min() else {continue}
                // Keep the reset longer than the 50 ms re-catch even at 1.5×.
                let up=g.time+0.012,down=max(g.time+0.095,min(g.time+0.118,leave-0.009))
                var gain = -0.007-0.038*abs(g.time-(a+b)*0.5)
                for n in nearby {
                    let delta=lost(n,a,b)-lost(n,up,down)
                    if delta < -0.009 {gain = -1;break}
                    gain+=delta*(n.track==score.melodyTrack ? 1.5:1)
                }
                if gain>best {
                    best=gain
                    result.events[i]=PedalEvent(time:up,down:false)
                    result.events[i+1]=PedalEvent(time:down,down:true)
                    result.coordinated=true
                }
            }
        }
        return result
    }
    // Index of the first event strictly after t, also works after a seek.
    func nextIndex(_ t:Double)->Int {
        var lo=0,hi=events.count
        while lo<hi {
            let mid=(lo+hi)/2
            if events[mid].time<=t {lo=mid+1} else {hi=mid}
        }
        return lo
    }
    func down(_ t:Double)->Bool {
        let i=nextIndex(t)
        return i>0 && events[i-1].down
    }
    static func make(_ notes:[Note],events raw:[PedalEvent],focus:Set<Int>,duration:Double,bpm:Double)->Self {
        let supplied=raw.filter{$0.track<0 || focus.contains($0.track)}.sorted{$0.time<$1.time}
        var events=[PedalEvent]()
        if !supplied.isEmpty {
            var held=Set<Int>()
            for e in supplied where e.time<=duration {
                let before=held.isEmpty
                if e.down {held.insert(e.track)} else {held.remove(e.track)}
                if before != held.isEmpty {events.append(PedalEvent(time:e.time,down:!held.isEmpty))}
            }
            if !held.isEmpty {events.append(PedalEvent(time:duration,down:false))}
            return Self(events:events,recorded:true)
        }
        // Short pedal for a singing line. Clear on a bass/harmony change
        // just after the new attack, while the new key is still held.
        let beat=60/max(45,min(180,bpm))
        var i=0
        while i<notes.count {
            let first=notes[i], start=first.start
            var last=first, end=first.end, pitches=Set<Int>(),j=i
            var sourceBass=first.reading?.bass, chord=first.reading?.harmony
            var change=false
            while j<notes.count {
                let n=notes[j],gap=n.start-last.start
                if n.start>start+0.055 {
                    let bass=n.left && n.pitch<58 && first.pitch != n.pitch && n.start-start>0.38
                    let dissonance=pitches.contains{let d=abs($0-n.pitch)%12;return d==1 || d==11}
                    let newBass=n.reading?.bass,newChord=n.reading?.harmony
                    let bassMove=sourceBass != nil && newBass != nil && sourceBass!%12 != newBass!%12
                    let chordMove=chord != nil && newChord != nil && chord != newChord
                    if (chordMove || bassMove) && n.start-start>=min(0.32,0.53*beat) {
                        change=true;break
                    }
                    if sourceBass==nil {sourceBass=newBass}
                    if chord==nil {chord=newChord}
                    if gap>max(0.50,beat*0.93) || n.start-end>0.28 {break}
                    if n.start-start>=beat*(chord != nil && chord==newChord ? 1.94:1.45) || bass || (dissonance && n.start-start>0.27) || (pitches.count>=4 && gap>0.05) {
                        change=true;break
                    }
                }
                pitches.insert(n.pitch);last=n;end=max(end,n.end);j+=1
            }
            let previousLift=events.last?.time ?? -1
            let planned=start+(previousLift>=start ? 0.100:0.044)
            let down=min(planned,first.end-0.012)
            let next=j<notes.count ? notes[j].start:duration
            let up=min(duration-0.03,change ? next+0.014:min(next-0.09,end+(j>i+1 ? 0.19:0.115)))
            if down>=start+0.020 && down>previousLift+0.030 && up-down>0.20 && (j>i+1 || first.end-start>0.34) {
                events.append(PedalEvent(time:down,down:true))
                events.append(PedalEvent(time:up,down:false))
            }
            i=max(j,i+1)
        }
        return Self(events:events)
    }
}

/// A reading of the accompaniment in a recorded damper window. This never
/// creates notes or drives playback. An incomplete or ambiguous set stays blank.
struct HarmonyGuide {
    struct Mark {
        var start:Double, end:Double
        let symbol:String, tones:String
    }
    private(set) var marks=[Mark]()
    private static let names=["C","D♭","D","E♭","E","F","F♯","G","A♭","A","B♭","B"]
    static func symbol(_ pitches:[Int])->String? {
        guard let bass=pitches.min().map({$0%12}) else {return nil}
        let pcs=Set(pitches.map{$0%12})
        guard (3...4).contains(pcs.count) else {return nil}
        var candidates=[String]()
        for root in pcs {
            let suffix:String
            switch pcs.map({($0+12-root)%12}).sorted() {
            case [0,4,7]:suffix=""
            case [0,3,7]:suffix="m"
            case [0,3,6]:suffix="dim"
            case [0,4,7,10]:suffix="7"
            case [0,4,7,11]:suffix="maj7"
            case [0,3,7,10] where bass==root:suffix="m7"
            case [0,4,7,9] where bass==root:suffix="6"
            case [0,3,6,10] where bass==root:suffix="m7♭5"
            case [0,3,7,9] where bass==root:suffix="m6"
            default:continue
            }
            candidates.append(names[root]+suffix+(bass==root ? "":"/"+names[bass]))
        }
        return candidates.count==1 ? candidates.first:nil
    }

    init() {}
    init(notes:[Note],melodyTrack:Int,plan:PedalPlan) {
        guard plan.recorded else {return}
        let lead=Set(Cue.group(notes.filter{$0.track==melodyTrack}).compactMap{
            $0.notes.max{$0.pitch<$1.pitch}?.id
        })
        let backing=notes.filter{!lead.contains($0.id)}
        let events=plan.events
        for i in events.indices where events[i].down && i+1<events.count {
            // Include the held bass just before the foot goes down. Never
            // count an attack twice when a pedal change is very quick.
            let a=events[i].time,b=events[i+1].time
            let next=i+2<events.count ? events[i+2].time-0.125:b+0.045
            let stop=min(next,b+0.045)
            guard stop>a else {continue}
            let keys=backing[backing.lowerBound(a-0.125)..<backing.lowerBound(stop)].filter{$0.end>a-0.015}
            guard let first=keys.first,let last=keys.last,let name=Self.symbol(keys.map(\.pitch)) else {continue}
            let start=first.start,end=min(stop,last.end+1.1)
            guard end-start>=0.36 else {continue}
            var seen=Set<Int>()
            let tones=keys.map(\.pitch).sorted().compactMap{seen.insert($0%12).inserted ? Self.names[$0%12]:nil}
            marks.append(Mark(start:start,end:end,symbol:name,tones:tones.joined(separator:" · ")))
        }
    }
    func at(_ t:Double)->Mark? {
        var lo=0,hi=marks.count
        while lo<hi {
            let i=(lo+hi)/2
            if marks[i].start<=t {lo=i+1} else {hi=i}
        }
        return lo>0 && t<marks[lo-1].end ? marks[lo-1]:nil
    }
}

/// A single overlay for the demonstration and the student's excerpt replay.
/// Score time, key lifetimes, pedal, fingering, and the assessment stay intact.
enum Voicing {
    static func supports(_ score:Score)->Bool {
        guard score.study==nil,!score.isNight,score.printed==nil,!score.tempos.isEmpty else {return false}
        return score.isCover || (!score.isAudio && score.tracks.filter{score.initialTracks.contains($0.id)}.allSatisfy{$0.instrument == .piano})
    }
    static func leaders(_ notes:[Note],_ score:Score)->[Note] {
        let treble=notes.filter{n in score.melodyTrack.map{n.track==$0} ?? !n.left}
        return Cue.group(treble).compactMap{$0.notes.max{$0.pitch<$1.pitch}}
    }
    static func perform(_ notes:[Note],_ score:Score)->[Note] {
        guard supports(score),notes.count>=12 else {return notes}
        let line=leaders(notes,score)
        guard line.count>=4 else {return notes}
        let beat=60/max(30,min(220,score.tempos[0].bpm))
        let variation=Set(line.map(\.velocity)).count
        // Leave expressive recordings room. Harmony arrangements already
        // have a touch profile, so only apply the longer musical arc here.
        let mix=score.hasHarmony ? 0.46:variation>18 ? 0.34:variation>6 ? 0.68:1.0
        var curve=[Double](repeating:0,count:line.count),start=0
        for i in line.indices {
            let split=i+1==line.count || line[i+1].start-line[i].end>beat*0.56 ||
                line[i+1].start-line[start].start>beat*14 ||
                (line[i].start-line[start].start>=beat*6 && line[i+1].start-line[i].start>beat*1.2)
            guard split else {continue}
            defer {start=i+1}
            let a=line[start].start,b=line[i].start
            guard i-start>=3,b>a else {continue}
            func importance(_ j:Int)->Double {
                let n=line[j]
                let hold=min(1.4,(n.end-n.start)/beat)
                let u=(n.start-a)/(b-a)
                return Double(n.pitch)*0.52+Double(n.velocity)*0.26+hold*3-abs(u-0.62)*5
            }
            let summit=(start+1..<i).max{importance($0)<importance($1)}!
            let peak=line[summit].start
            for j in start...i {
                let t=line[j].start
                let u=j<=summit ? (t-a)/max(0.001,peak-a):(b-t)/max(0.001,b-peak)
                let energy=u*u*(3-2*u)
                curve[j]=mix*(energy*8-(j<=summit ? 1.2:2.6))
            }
        }
        var result=notes
        let positions=Dictionary(uniqueKeysWithValues:notes.indices.map{(notes[$0].id,$0)})
        let profile=PianistProfile.shared
        var cursor=0
        for group in Cue.group(notes) {
            let t=group.time
            while cursor+1<line.count && line[cursor+1].start<=t+0.025 {cursor+=1}
            let lead=line[cursor],next=min(line.count-1,cursor+1)
            let u=max(0,min(1,(t-lead.start)/max(0.001,line[next].start-lead.start)))
            let arc=curve[cursor]+(curve[next]-curve[cursor])*u
            // Accompaniment notes under a sustained tone should not be
            // mistaken for new melody attacks. Let the bass keep its shape.
            let active=t>=lead.start-0.025 && t<lead.end+0.045
            let bass=group.notes.min{$0.pitch<$1.pitch}?.id
            let depth=min(3,Double(group.notes.count-1))
            for n in group.notes {
                guard let index=positions[n.id] else {continue}
                var v=Double(n.velocity)
                if n.id==lead.id {
                    v+=arc+mix*min(3,depth*1.6)
                    if cursor>0 {
                        let prev=line[cursor-1]
                        let gap=n.start-prev.end
                        // Keep short passing tones inside their phrase. Only
                        // ease isolated loud spikes between quieter neighbours.
                        // Spare beat accents, rests, leaps and deliberate peaks.
                        if let profile,next>cursor,gap-prev.earlyLift<0.065,
                           line[next].start-n.end-n.earlyLift<0.065,
                           line[next].start-n.start<beat*0.8,n.start-prev.start<beat*0.8,
                           abs(n.pitch-prev.pitch)<5,abs(line[next].pitch-n.pitch)<5,
                           abs(score.beat(at:n.start)-score.beat(at:n.start).rounded())>0.12 {
                            let ceiling=max(prev.velocity,line[next].velocity)
                            let excess=Double(n.velocity-ceiling)-profile.touch(abs(n.pitch-prev.pitch)).delta
                            if excess>0 && excess<profile.span {
                                v-=min(4,excess*0.55)*min(1,mix+0.26)
                            }
                        }
                        if gap<0.072 && prev.pitch != n.pitch && n.end-n.start>0.13 {
                            let carry=Float(min(0.78,max(0,(0.072-gap)/0.1)))
                            result[index].connection=max(n.connection,carry)
                        }
                    }
                } else if active {
                    let base=n.id==bass && n.pitch<55
                    let fading=min(1,max(0,t-lead.start)/max(beat,0.35))
                    let reduction=base ? 3+depth:6+1.8*depth+3*fading
                    v+=arc*0.35-mix*reduction
                }
                // An early release for the next hand position must not
                // turn a connected line into a row of short staccatos.
                // Increase only the string's decay shoulder. Never hold
                // the key longer, move a pedal or bridge a written rest.
                if n.id==lead.id,n.earlyLift>0.025,next>cursor,n.pitch != line[next].pitch {
                    let space=line[next].start-(n.end+n.earlyLift)
                    if space<=0.07,n.end+n.earlyLift-n.start>=0.16 {
                        let carry=Float(min(1,n.earlyLift/0.105)*min(1,(0.08-space)/0.06))
                        result[index].connection=max(result[index].connection,carry)
                    }
                }
                result[index].velocity=max(1,min(127,Int(v.rounded())))
            }
        }
        return result
    }
}
