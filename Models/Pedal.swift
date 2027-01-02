import Foundation

/// Cross-performance regression over beat loudness, trained offline in BeatLearning.py.
/// The two outputs are relative log loudness and log time to the following beat.
struct PianistPhrasing:Decodable {
    let version:Int
    let level:[Double],duration:[Double]

    static let shared:Self? = {
        let url=Bundle.main.url(forResource:"Phrasing",withExtension:"json") ?? URL(fileURLWithPath:"Resources/Phrasing.json")
        guard let data=try? Data(contentsOf:url),
              let model=try? JSONDecoder().decode(Self.self,from:data),
              model.version==1,[model.level,model.duration].allSatisfy({ filter in
                  filter.count==9 && filter.allSatisfy{$0.isFinite && abs($0)<1}
              }) else {return nil}
        return model
    }()
}

/// One envelope for both hands. Estimate the player's intention from melody
/// accents, not from the number of simultaneous notes or the current pedal.
private struct PhraseShape {
    struct Point {
        var target=0.0, level=0.0, offset=0.0
    }
    private let values:[Point]
    private let origin:Int

    init?(_ line:[Note],score:Score) {
        guard line.count>=8,!score.tempos.isEmpty,score.study==nil,Voicing.supports(score),
              let model=PianistPhrasing.shared,let first=line.first,let last=line.last,
              line.contains(where:{$0.velocity != first.velocity}) else {return nil}
        let a=score.beat(at:first.start), b=score.beat(at:last.start)
        guard a.isFinite,b.isFinite,abs(a)<1e6,b-a>=3,b-a<20000 else {return nil}
        let start=Int(floor(a)), count=Int(ceil(b))-start+1
        origin=start
        var sum=[Double](repeating:0,count:count),weight=sum
        // Project non-quantized notes onto adjacent beats. Preserve their
        // actual timestamps. Short passing tones carry less weight.
        for n in line {
            let beat=score.beat(at:n.start)-Double(start)
            guard beat>=0,beat<=Double(count-1) else {return nil}
            let i=Int(beat)
            let length=(n.end+n.earlyLift-n.start)*score.tempo(at:n.start).bpm/60
            let loud=1.28*log(Double(max(1,n.velocity))/70)
            for j in i...min(i+1,count-1) {
                let w=(1-abs(beat-Double(j)))*max(0.3,min(1,length))
                sum[j]+=loud*w;weight[j]+=w
            }
        }
        var mean=sum
        for i in mean.indices {
            if weight[i]>0.001 {mean[i]/=weight[i]}
            else {mean[i]=i==0 ? 0:mean[i-1]}
        }
        func average(_ array:[Double],_ i:Int,_ radius:Int)->Double {
            var value=0.0
            for k in (i-radius)...(i+radius) {value+=array[max(0,min(count-1,k))]}
            return value/Double(2*radius+1)
        }
        let center=mean.indices.map{average(mean,$0,8)}
        let signal=mean.indices.map{max(-0.65,min(0.65,mean[$0]-center[$0]))}
        // Regression toward the other players' median reduces contrast.
        // Give a sustained rise unity gain, while still filtering isolated
        // spikes. Keep the timing response at its trained scale.
        let gain=max(0.55,model.level.reduce(0,+))
        var points=[Point](repeating:Point(),count:count),time=0.0,integral=mean
        for i in points.indices {
            var level=0.0,span=0.0
            for k in 0..<9 {
                let x=signal[max(0,min(count-1,i+k-4))]
                level+=model.level[k]*x
                span+=model.duration[k]*x
            }
            points[i].target=70*exp((center[i]+level/gain)/1.28)
            points[i].level=level
            integral[i]=time
            let pulse=score.time(beat:Double(start+i+1))-score.time(beat:Double(start+i))
            time+=max(-0.012,min(0.012,span*pulse*0.14))
        }
        // A local change of pace cannot accumulate across a long piece.
        for i in points.indices {
            points[i].offset=max(-0.009,min(0.009,integral[i]-average(integral,i,4)))
        }
        values=points
    }
    func at(_ beat:Double)->Point {
        let f=min(Double(values.count-1),max(0,beat-Double(origin)))
        let i=Int(f),a=values[i],b=values[min(i+1,values.count-1)]
        let u=f-Double(i),blend=u*u*(3-2*u)
        return Point(target:a.target+blend*(b.target-a.target),
                     level:a.level+blend*(b.level-a.level),offset:a.offset+blend*(b.offset-a.offset))
    }
}

/// Shared by the sample scheduler and the stage. Keep the lesson in score
/// seconds. A bounded, invertible tempo curve only affects solo demonstration.
struct PhraseClock {
    private var offset=[Double]()
    private static let hz=50.0
    init() {}
    init(_ notes:[Note],score:Score,contour:PopContour?=nil) {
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
        var direction=contour
        if direction==nil,PopTouch.applies(line,score),let model=PopTouch.shared {
            let ids=Set(line.map(\.id))
            direction=model.upper(line,other:notes.filter{!ids.contains($0.id)},score:score).1
        }
        let raw=offset
        let radius=14
        let shape=PhraseShape(line,score:score)
        var tempoIndex=0
        for i in 1..<end {
            var sum=0.0
            for j in max(0,i-radius)...min(end,i+radius) {
                sum+=raw[j]*Double(radius+1-abs(i-j))
            }
            offset[i]=sum*0.32/Double((radius+1)*(radius+1))
            let t=Double(i)/Self.hz
            let breath=direction?.at(t).offset
            if let breath {offset[i]=0.40*offset[i]+breath}
            if let shape {
                while tempoIndex+1<score.tempos.count && score.tempos[tempoIndex+1].time<=t {tempoIndex+=1}
                let p=score.tempos[tempoIndex]
                let response=shape.at(p.beat+(t-p.time)*p.bpm/60).offset
                offset[i]=breath==nil ? 0.70*offset[i]+response:offset[i]+0.18*response
            }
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
    private(set) var brushed=false
    private(set) var depths=[PedalEvent]()
    var playback:[PedalEvent] {depths.isEmpty ? events:depths}
    private(set) var gestures=[PedalEvent]()
    private(set) var refreshed=[Range<Double>]()
    var cues:[PedalEvent] {gestures.isEmpty ? events:gestures}

    private mutating func setDepths(_ points:[PedalEvent]) {
        depths=points
        gestures.removeAll()
        var last=0
        for e in points {
            let state=e.down ? 2:e.level==0 ? 0:1
            if state != last {gestures.append(e)}
            last=state
        }
    }

    private mutating func fitDepths(_ capacity:Int) {
        guard depths.count>capacity,capacity>=gestures.count else {return}
        let budget=capacity-gestures.count,count=depths.count-gestures.count
        var points=gestures,accumulator=0
        let edges=Set(gestures.map(\.time))
        for e in depths where !edges.contains(e.time) {
            accumulator+=budget
            if accumulator>=count {points.append(e);accumulator-=count}
        }
        depths=points.sorted{$0.time<$1.time}
    }

    // The generated two-hand reduction inherits CC64 from a different
    // performance. Preserve the recorded changes and long dry passages. Within
    // a short change, try lifting just after the incoming attack and
    // catching it again while the new chord is under the fingers.
    static func performance(_ keys:[Note],score:Score,focus:Set<Int>,natural:Bool=true)->Self {
        var result=make(keys,events:score.pedalEvents,focus:focus,duration:score.duration,bpm:score.tempos[0].bpm)
        guard natural,score.hasHarmony,focus==score.initialTracks,result.recorded,
              result.events.count>=2,!keys.isEmpty else {return result}
        let edges=result.events
        let binaryPickup=result.depths.isEmpty || (result.playbackIndex(edges[1].time)==2 && edges[1].level==0)
        let original=Dictionary(uniqueKeysWithValues:score.notes.map{($0.id,$0.end)})
        let groups=Cue.group(keys)
        // An unaccompanied pickup can end on a common tone of the
        // first chord. If the hand has to let go before the first CC64,
        // prepare the pedal for that tone, not for the later bass attack.
        // Never connect an explicit rest, repeat, or unrelated harmony.
        let firstDown=result.events[0].time
        if binaryPickup,let j=groups.firstIndex(where:{$0.time>=firstDown-0.018}),j>0,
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
            if !result.depths.isEmpty {
                guard edges[i].level==0,
                      result.playbackIndex(next)-result.playbackIndex(edges[i-1].time)==3 else {continue}
            }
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
        // The accompaniment's first CC64 starts at the bass. It says
        // nothing about the melodic pickup added by the reduction.
        if binaryPickup,let melody=score.melodyTrack,result.events[0].time==firstDown {
            result.supportPickup(groups,melody:melody,written:original)
        }
        if result.coordinated && !result.depths.isEmpty {
            let added=result.events.count-edges.count
            var points=Array(result.events.prefix(added)),i=0
            for e in result.depths {
                if i<edges.count && e.time==edges[i].time {
                    let point=PedalEvent(time:result.events[added+i].time,level:e.level)
                    result.events[added+i]=point
                    points.append(point)
                    i+=1
                } else {points.append(e)}
            }
            result.setDepths(points)
        }
        if result.depths.isEmpty {
            let capacity=16384-2*keys.count-2
            result.refreshBass(groups,beat:60/max(45,min(180,score.tempos[0].bpm)),written:original,
                               capacity:capacity)
            result.brushBass(groups,releases:releases,score:score,capacity:capacity)
        }
        return result
    }

    // An unchanged harmony can still collect several released strings.
    // Keep the binary track for chord boundaries and switch-only pedals.
    // The automatic demonstration and the depth guide share the extra
    // motion. Never ask a switch pedal to play a fractional gesture.
    private mutating func brushBass(_ groups:[Cue],releases:[Note],score:Score,capacity:Int) {
        var brushes=[PedalEvent](),first=0,release=0
        for i in stride(from:1,to:events.count,by:2) {
            if events.count+brushes.count+4>capacity {break}
            let start=events[i-1].time,stop=events[i].time
            let beat=60/max(45,min(180,score.tempo(at:start).bpm))
            guard stop-start>1.84*beat,events[i].level==0 else {continue}
            while first<groups.count && groups[first].time<start-0.18 {first+=1}
            var strings=[Int:Note](),best=0.0
            var stroke=[PedalEvent]()
            for j in first..<groups.count {
                let g=groups[j],t=g.time
                if t>=stop-0.52*beat {break}
                for n in g.notes where n.pitch<60 {
                    if n.left && n.end>start {strings[n.pitch]=n}
                    else {strings.removeValue(forKey:n.pitch)}
                }
                guard t-start>0.94*beat,g.notes.count>=3,g.notes.contains(where:{$0.left}),
                      g.notes.contains(where:{!$0.left}),
                      let landing=g.notes.map(\.start).max() else {continue}
                // Change after the last finger lands, then re-catch before
                // even the first key departs. Foot speed follows local tempo
                // more gently than the fingers do.
                // For a colour change within a harmony, let the hammer
                // attack bloom before moving the bass damper.
                let lift=landing+min(0.070,beat*0.08)
                let duration=0.084*sqrt(beat/0.68)
                let caught=lift+duration
                while release<releases.count && releases[release].end<lift-0.006 {release+=1}
                guard g.notes.allSatisfy({$0.end>caught+0.018}),
                      j+1==groups.count || groups[j+1].time>caught+0.012,
                      release==releases.count || releases[release].end>caught+0.012 else {continue}
                let old=strings.values.filter{$0.end<lift && t-$0.start<3}.sorted{$0.pitch<$1.pitch}
                // Allow a new bass time to bloom. Two short notes from
                // the same broken chord are not yet a sustained bass bed.
                guard old.count>=2,let bass=old.first,bass.pitch<=48,
                      t-bass.start>=0.90*beat else {continue}
                // Prefer inner-voice friction or the return of a chord over
                // a dense low register. A restrike replaces its predecessor.
                let arriving=g.notes.filter(\.left).map(\.pitch)
                // A short exposed melody needs the pedal to connect the
                // phrase. Only thin its support under a longer held tone
                // or when another right-hand finger carries the harmony.
                if arriving.count==g.notes.count-1,
                   let lead=g.notes.first(where:{!$0.left}),lead.end-landing<0.40*beat {continue}
                var energy=0.0
                for n in old {
                    let v=Double(n.velocity)/52
                    let clash=arriving.contains{[1,6,11].contains(abs($0-n.pitch)%12)}
                    let weight=n.pitch<49 ? 1.0:0.66
                    energy+=v*v*weight*exp(-(t-n.start)/2.4)*(clash ? 1.4:1)
                }
                let support=arriving.count>1 ? 1.3:1.0
                let rating=energy*support*min(1,(t-start)/(1.4*beat))
                guard rating>max(0.78,best) else {continue}
                best=rating
                let depth=max(52,Int((59-4*energy).rounded()))
                stroke=[PedalEvent(time:lift,level:60),
                        PedalEvent(time:lift+duration*0.20,level:depth),
                        PedalEvent(time:lift+duration*0.80,level:60),
                        PedalEvent(time:caught,down:true)]
            }
            brushes+=stroke
        }
        if !brushes.isEmpty {
            coordinated=true
            brushed=true
            setDepths((playback+brushes).sorted{$0.time<$1.time})
        }
    }

    // A binary pedal copied from the backing track can span several
    // harmonies in the reduction. A new bass is a candidate, not a grid:
    // count only released strings and replace (don't add) restruck keys.
    private mutating func refreshBass(_ groups:[Cue],beat:Double,written:[Int:Double],capacity:Int) {
        var changes=[PedalEvent](),cursor=0
        for i in stride(from:1,to:events.count,by:2) {
            let start=events[i-1].time,stop=events[i].time
            guard stop-start>4.5*beat else {continue}
            while cursor<groups.count && groups[cursor].time<start-0.15 {cursor+=1}
            var strings=[Int:Note](),base:Int?,since=start,strokes=0
            var protectedUntil=start,lastMelody = -Double.infinity
            let initialCount=changes.count
            while cursor<groups.count && groups[cursor].time<stop {
                let g=groups[cursor],t=g.time
                cursor+=1
                let low=g.notes.filter{$0.left && $0.pitch<=55 && $0.end>start}
                if let root=low.min(by:{$0.pitch<$1.pitch}),root.pitch<=48 {
                    let bass=root.pitch
                    let interval=abs(bass-(base ?? bass))%12
                    let up=t+0.012,down=t+0.116
                    if interval != 0,interval != 7,interval != 5,
                       t-since>1.65*beat,stop-t>0.72*beat,strokes>=3,
                       up>=protectedUntil,root.end>t+0.26*beat,
                       (t-lastMelody>beat || g.notes.contains(where:{!$0.left})),
                       g.notes.allSatisfy({$0.end>down+0.006}),
                       !groups[cursor...].prefix(while:{$0.time<t+0.6*beat && $0.time<stop})
                         .contains(where:{$0.notes.contains(where:{$0.left && $0.pitch<bass})}) {
                        let current=g.pitches
                        var residue=0.0,count=0
                        for pitch in strings.keys.sorted() where !current.contains(pitch) {
                            guard let n=strings[pitch],n.end<=up else {continue}
                            let force=Double(n.velocity)/48
                            residue+=force*force*exp(-(t-n.start)/2.4)
                            count+=1
                        }
                        // A partial change lets a lighter tail decay through
                        // the change. Only the heaviest accumulation clears
                        // fully. The incoming harmony is still held at catch.
                        if count>=2 && residue>0.42 && events.count+changes.count+2<=capacity {
                            let depth=Int(max(0,52-11*residue).rounded())
                            changes.append(PedalEvent(time:up,level:depth))
                            changes.append(PedalEvent(time:down,down:true))
                            since=down
                            strings.removeAll(keepingCapacity:true)
                            strokes=0
                            base=bass
                        }
                    }
                    if base==nil {base=bass}
                }
                for n in low {strings[n.pitch]=n;strokes+=1}
                for n in g.notes where !n.left {
                    lastMelody=max(lastMelody,n.end)
                    if let end=written[n.id],end>n.end {protectedUntil=max(protectedUntil,end)}
                }
            }
            if changes.count>initialCount {refreshed.append(start..<stop)}
        }
        guard !changes.isEmpty else {return}
        coordinated=true
        events=(events+changes).sorted{$0.time<$1.time}
        if changes.contains(where:{$0.level>0 && !$0.down}) {setDepths(events)}
    }

    // Catch only a connected, unaccompanied sweep of one major/minor
    // triad. The new bass and melody must still be held when we re-pedal.
    // This lets a repeated top note lift and strike again independently.
    private mutating func supportPickup(_ groups:[Cue],melody:Int,written:[Int:Double]) {
        guard let j=groups.prefix(7).firstIndex(where:{$0.notes.contains(where:{$0.left})}),
              j>=3,abs(events[0].time-groups[j].time)<0.11 else {return}
        let bass=groups[j],retake=bass.time+0.110
        guard events[1].time>retake+0.16,bass.time-groups[0].time<=2.4,
              bass.notes.allSatisfy({$0.end>=retake+0.025}),
              groups.count==j+1 || groups[j+1].time>retake else {return}
        let pickup=groups.prefix(j).flatMap(\.notes)
        guard pickup.count==j else {return}
        let rising=pickup[1].pitch>pickup[0].pitch
        for (i,n) in pickup.enumerated() {
            let next=groups[i+1].time
            guard n.track==melody,!n.left,let end=written[n.id],
                  (0.14...0.75).contains(next-n.start),
                  next-end<=min(0.085,(next-n.start)*0.24),
                  n.end>=n.start+0.09,n.end<=bass.time+0.01 else {return}
            if i>0 {
                let jump=(rising ? 1:-1)*(n.pitch-pickup[i-1].pitch)
                guard (3...7).contains(jump) else {return}
            }
        }
        let pcs=Set(pickup.map{$0.pitch%12})
        guard pcs.count==3,pcs.contains(where:{r in
            pcs.contains((r+7)%12) && (pcs.contains((r+3)%12) || pcs.contains((r+4)%12))
        }) else {return}
        // Lift only after the new attack. Keep the reset longer than
        // the engine's recapture window even at 1.5x.
        events[0]=PedalEvent(time:retake,down:true)
        events.insert(contentsOf:[PedalEvent(time:pickup[0].start+0.050,down:true),
                                  PedalEvent(time:bass.time+0.012,down:false)],at:0)
        coordinated=true
    }
    // Index of the first event strictly after t, also works after a seek.
    func nextIndex(_ t:Double)->Int {Self.upperBound(t,in:events)}
    func playbackIndex(_ t:Double)->Int {Self.upperBound(t,in:playback)}
    func cueIndex(_ t:Double)->Int {Self.upperBound(t,in:cues)}
    private static func upperBound(_ t:Double,in events:[PedalEvent])->Int {
        var lo=0,hi=events.count
        while lo<hi {
            let mid=(lo+hi)/2
            if events[mid].time<=t {lo=mid+1} else {hi=mid}
        }
        return lo
    }
    func down(_ t:Double)->Bool {
        level(t)>=64
    }
    func level(_ time:Double)->Int {
        let points=playback
        let i=Self.upperBound(time,in:points)
        return i==0 ? 0:points[i-1].level
    }
    static func make(_ notes:[Note],events raw:[PedalEvent],focus:Set<Int>,duration:Double,bpm:Double)->Self {
        let supplied=raw.filter{$0.track<0 || focus.contains($0.track)}.sorted{$0.time<$1.time}
        var events=[PedalEvent]()
        if !supplied.isEmpty {
            var levels=[Int:Int](),points=[PedalEvent]()
            for e in supplied where e.time<=duration {
                if e.level>0 {levels[e.track]=e.level} else {levels.removeValue(forKey:e.track)}
                let depth=levels.values.max() ?? 0
                if points.last?.time==e.time {points.removeLast()}
                if (points.last?.level ?? 0) != depth {points.append(PedalEvent(time:e.time,level:depth))}
            }
            if !levels.isEmpty {points.append(PedalEvent(time:duration,down:false))}
            for e in points where (events.last?.down ?? false) != e.down {events.append(e)}
            let continuous=points.contains{$0.level != 0 && $0.level != 127}
            var plan=Self(events:events,recorded:true)
            if continuous {
                plan.setDepths(points)
                plan.fitDepths(16384-2*notes.count-2)
            }
            return plan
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
    static func perform(_ notes:[Note],_ score:Score)->[Note] {plan(notes,score).notes}
    static func plan(_ notes:[Note],_ score:Score,pedal:PedalPlan?=nil)->(notes:[Note],contour:PopContour?) {
        guard supports(score),notes.count>=12 else {return (notes,nil)}
        let line=leaders(notes,score)
        guard line.count>=4 else {return (notes,nil)}
        if PopTouch.applies(line,score),let model=PopTouch.shared {
            let foot=pedal ?? PedalPlan.performance(notes,score:score,focus:score.initialTracks)
            let take=model.interpret(notes,line:line,score:score,sustained:foot.down)
            return (take.notes,take.contour)
        }
        return (standard(notes,line:line,score:score),nil)
    }
    private static func standard(_ notes:[Note],line:[Note],score:Score)->[Note] {
        let beat=60/max(30,min(220,score.tempos[0].bpm))
        let variation=Set(line.map(\.velocity)).count
        // A second accent for every dense chord and abrupt ducking at
        // each melody release exaggerated accents already in the score.
        let expressive=score.hasHarmony || variation>18
        let shape=PhraseShape(line,score:score)
        let mix=expressive ? 0.0:variation>6 ? 0.68:1.0
        var curve=[Double](repeating:0,count:line.count),start=0
        for i in line.indices where !expressive {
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
        let leaders=Dictionary(uniqueKeysWithValues:line.indices.map{(line[$0].id,$0)})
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
            let point=shape?.at(score.beat(at:t))
            for n in group.notes {
                guard let index=positions[n.id] else {continue}
                var v=Double(n.velocity)
                // A rolled chord may put the top note a little later
                // than this group's bass. Identify its role by ID.
                if let cursor=leaders[n.id] {
                    let next=min(line.count-1,cursor+1)
                    if let point {
                        let weight=score.hasHarmony ? 0.46:expressive ? 0.28:0.14
                        let previous=cursor>0 ? line[cursor-1]:nil
                        let opening=previous.map{n.start-$0.end-$0.earlyLift>0.20} ?? true
                        let marked=abs(point.target-v)>14 && n.end+n.earlyLift-t>beat*0.70
                        let delta=(point.target-v)*weight*(opening || marked ? 0.45:1.0)
                        v+=max(-8,min(8,delta))
                    }
                    v+=arc+mix*min(3,depth*1.6)
                    if cursor>0 {
                        let prev=line[cursor-1]
                        let gap=n.start-prev.end
                        // Keep short passing tones inside their phrase. Only
                        // ease isolated loud spikes between quieter neighbours.
                        // Spare beat accents, rests, leaps and deliberate peaks.
                        if !expressive,let profile,next>cursor,gap-prev.earlyLift<0.065,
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
                } else if expressive {
                    // Carry the melodic breath through held keys and rests.
                    // Don't gate the accompaniment when a finger lifts.
                    if let point {v+=max(-3,min(3,point.level*12))}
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
                if let j=leaders[n.id],n.earlyLift>0.025,j+1<line.count,n.pitch != line[j+1].pitch {
                    let next=j+1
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
