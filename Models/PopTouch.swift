import Foundation

/// Shared by the offline trainer and the demonstrator. Each voice has
/// its own clock of attacks. Features use rhythm and relative movement,
/// never a song ID, a filename or the velocity/release being predicted.
struct PopContext {
    static let width=96
    let groups:[Cue]
    let beats:[Double]
    let heights:[Double]
    let pedal:[Bool]
    let lead:Bool
    let phrases:[Range<Int>]
    let passages:[Range<Int>]
    let partner:[Cue]

    init(_ notes:[Note],score:Score,lead:Bool,partner:[Note]=[]) {
        self.lead=lead
        self.partner=Cue.group(partner)
        let groups=Cue.group(notes)
        self.groups=groups
        var beats=[Double](),heights=[Double](),pedal=[Bool]()
        let events=score.pedalEvents
        var i=0,j=0
        for g in groups {
            while i+1<score.tempos.count && score.tempos[i+1].time<=g.time {i+=1}
            let mark=score.tempos[i]
            beats.append(mark.beat+(g.time-mark.time)*mark.bpm/60)
            heights.append(Double(g.notes.map(\.pitch).max()!))
            while j<events.count && events[j].time<=g.time+0.075 {j+=1}
            pedal.append(j>0 && events[j-1].down)
        }
        self.beats=beats
        self.heights=heights
        self.pedal=pedal
        // Prefer space in the line over a fixed bar count. In continuous
        // passages find the strongest breathing point in the next 8–28 beats.
        var ranges=[Range<Int>](),start=0
        while start<beats.count {
            var cut=beats.count,choice=start,best = -Double.infinity
            for k in start+1..<beats.count {
                let gap=beats[k]-beats[k-1],span=beats[k]-beats[start]
                if gap>=3.5 || (gap>=2.25 && span>=7) {cut=k;break}
                if span>28 {cut=choice>start ? choice:k;break}
                if span<8 {continue}
                let cost=abs(span-16)*0.065+abs(span/4-(span/4).rounded())*0.6
                if gap-cost>best {choice=k;best=gap-cost}
            }
            ranges.append(start..<cut)
            start=cut
        }
        phrases=ranges
        // Local phrasing can cut a continuous line. Only a real break in
        // attacks resets the wider context and the two-handed contour.
        var spans=[Range<Int>]()
        start=0
        for i in beats.indices.dropFirst() where beats[i]-beats[i-1]>=3.5 {
            spans.append(start..<i)
            start=i
        }
        if start<beats.count {spans.append(start..<beats.count)}
        passages=spans
    }

    /// All context windows are in beats and bounded by the same phrase.
    /// Rolling sums avoid quadratic work on long, densely voiced imports.
    func windows(_ range:Range<Int>,radius:Double,_ values:[Double])->[Double] {
        var a=range.lowerBound,b=a,total=0.0,out=[Double]()
        for i in range {
            while b<range.upperBound && beats[b]<=beats[i]+radius {total+=values[b];b+=1}
            while a<i && beats[a]<beats[i]-radius {total-=values[a];a+=1}
            out.append(total/Double(max(1,b-a)))
        }
        return out
    }

    // A dilated window of attacks, plus separate past/future summaries in
    // musical beats. Never look across rests or index into another song.
    private func surroundings(_ counts:[Double])->[[Double]] {
        var context=Array(repeating:[Double](),count:groups.count)
        let bottom=groups.map{Double($0.notes.map(\.pitch).min()!)}
        func limit(_ x:Double)->Double {max(-1,min(1,x))}
        var other=0
        for range in passages {
            for i in range {
                var row=[Double]()
                row.reserveCapacity(64)
                for d in [-8,-4,-2,-1,1,2,4,8] {
                    let j=i+d
                    if range.contains(j) {
                        let gap=abs(beats[j]-beats[j-(d>0 ? 1 : -1)])
                        row += [1,limit(gap/2),limit((heights[j]-heights[i])/12),
                                limit((bottom[j]-bottom[i])/12),limit((counts[j]-1)/3)]
                    } else {row += [0,0,0,0,0]}
                }
                let time=groups[i].time
                while other<partner.count && partner[other].time<time-0.043 {other+=1}
                let prev=other>0 ? time-partner[other-1].time:2
                let next=other<partner.count ? partner[other].time-time:2
                let together=abs(next)<0.043
                let chord=together ? partner[other].notes:[]
                let above=Double(chord.map(\.pitch).max() ?? 0)
                let below=Double(chord.map(\.pitch).min() ?? 0)
                row += [limit(prev/2),limit(next/2),together ? 1:0,limit(Double(chord.count)/4),
                        together ? limit((heights[i]-above)/24):0,together ? limit((bottom[i]-below)/24):0,
                        limit((heights[i]-bottom[i])/12),limit((bottom[i]-48)/24)]
                context[i]=row
            }
            // Rolling sums keep dense imported performances linear in length.
            for radius in [6.0,20.0] {
                for dir in [1,-1] {
                    var queue=range.lowerBound,end=range.lowerBound
                    var top=0.0,bass=0.0,size=0.0
                    for i in range {
                        let lo=dir==1 ? beats[i]-radius:beats[i]
                        let hi=dir==1 ? beats[i]:beats[i]+radius
                        while end<range.upperBound && beats[end]<=hi {
                            top+=heights[end];bass+=bottom[end];size+=counts[end];end+=1
                        }
                        while queue<i && beats[queue]<lo {
                            top-=heights[queue];bass-=bottom[queue];size-=counts[queue];queue+=1
                        }
                        let n=Double(end-queue)
                        context[i] += [limit((top/n-heights[i])/12),limit((bass/n-bottom[i])/12),
                                       limit((size/n-1)/3),limit(n/(radius*4))]
                    }
                }
            }
        }
        return context
    }

    func visit(_ consume:(Int,Note,[Float])->Void) {
        let counts=groups.map{Double($0.notes.count)}
        let sequence=surroundings(counts)
        for range in phrases {
            let begin=range.lowerBound,end=range.upperBound-1
            let span=max(0.5,beats[end]-beats[begin])
            let local=windows(range,radius:2,heights),wide=windows(range,radius:12,heights)
            let depth=windows(range,radius:3,counts)
            var left=begin,right=begin
            for i in range {
                let k=i-begin,t=beats[i],g=groups[i]
                while left<i && beats[left]<t-2 {left+=1}
                while right<end && beats[right+1]<=t+2 {right+=1}
                let previous=max(begin,i-1),next=min(end,i+1)
                let before=i==begin ? 2:t-beats[previous]
                let after=i==end ? 2:beats[next]-t
                let rise=heights[i]-heights[previous],fall=heights[i]-heights[next]
                let u=(t-beats[begin])/span
                let low=g.notes.map(\.pitch).min()!
                let phase=abs(t-t.rounded())
                func limit(_ x:Double)->Double {min(1,max(-1,x))}
                let context:[Double]=[
                    lead ? 1:0,pedal[i] ? 1:0,limit(before/2),limit(after/2),
                    limit(rise/8),limit(fall/8),rise==0 ? 1:0,fall==0 ? 1:0,
                    max(0,1-phase*6),max(0,1-abs(phase-0.5)*6),
                    limit((counts[i]-1)/3),limit((depth[k]-1)/3),
                    limit((heights[i]-local[k])/8),limit((local[k]-wide[k])/8),
                    limit(Double(right-left)/12),u,4*u*(1-u),
                    min(1,(t-beats[begin])/3),min(1,(beats[end]-t)/3),
                    limit(span/24)
                ]
                let pitches=g.notes.map(\.pitch).sorted()
                for note in g.notes {
                    let pitch=Double(note.pitch)
                    let position:[Double]=[note.pitch==low ? 1:0,pitch==heights[i] ? 1:0,
                                           limit((pitch-heights[i])/12),limit((pitch-60)/24)]
                    let rank=pitches.firstIndex(of:note.pitch)!
                    let below=rank>0 ? note.pitch-pitches[rank-1]:0
                    let above=rank+1<pitches.count ? pitches[rank+1]-note.pitch:0
                    let detail:[Double]=[Double(rank)/max(1,counts[i]-1),limit(Double(below)/12),
                        limit(Double(above)/12),limit((pitch-Double(low))/12),
                        limit((note.start-g.time)/0.043),min(1,max(0,before-after)),
                        min(1,max(0,after-before)),limit((t.rounded().truncatingRemainder(dividingBy:4))/3)]
                    consume(i,note,(context+position+sequence[i]+detail).map(Float.init))
                }
            }
        }
    }
}

/// Shared musical direction. Sample it at each hand's own attack time,
/// including between melody notes. A fast ornament gets less influence
/// than a sustained destination. Only the demonstration uses this curve.
struct PopContour {
    struct Point {
        var level=0.0,offset=0.0
    }
    let times:[Double],points:[Point]

    init(_ lane:PopContext,_ broad:[Double]) {
        times=lane.groups.map(\.time)
        let beats=lane.beats
        var result=Array(repeating:Point(),count:beats.count)
        let levels=lane.groups.map{Double($0.notes[0].velocity)}
        guard levels.count>=8 else {points=result;return}
        let center=levels.reduce(0,+)/Double(levels.count)
        let neutral=broad.reduce(0,+)/Double(broad.count)
        let weights=beats.indices.map { i -> Double in
            let n=lane.groups[i].notes[0]
            return min(1,max(0.26,(n.end+n.earlyLift-n.start)/0.55))
        }
        for span in lane.passages where span.count>=4 {
            // A normalized triangular kernel has no box-window steps when
            // a loud attack just enters/leaves the horizon. Two running
            // moments on either side avoid a scan per attack.
            func smooth(_ values:[Double],radius:Double)->[Double] {
                var left=span.lowerBound,right=left
                var out=[Double]()
                // Accumulate the weighted signal and its normalization
                // together, with their first moments in beat time.
                func sample(_ i:Int)->SIMD2<Double> {SIMD2(values[i],1)*weights[i]}
                var past=SIMD2<Double>.zero,future=past,pastMoment=past,futureMoment=past
                for i in span {
                    let t=beats[i]
                    while right<span.upperBound && beats[right]<=t+radius {
                        let pair=sample(right)
                        future+=pair;futureMoment+=pair*beats[right]
                        right+=1
                    }
                    while left<i && beats[left]<t-radius {
                        let pair=sample(left)
                        past-=pair;pastMoment-=pair*beats[left]
                        left+=1
                    }
                    let pair=sample(i)
                    past+=pair;pastMoment+=pair*t
                    future-=pair;futureMoment-=pair*t
                    let sum=(past*(radius-t)+pastMoment)+(future*(radius+t)-futureMoment)
                    out.append(sum.x/max(0.001,sum.y))
                }
                return out
            }
            let written=smooth(levels,radius:12),close=smooth(levels,radius:4)
            let expected=smooth(broad,radius:6)
            let local=smooth(lane.heights,radius:3),register=smooth(lane.heights,radius:12)
            let end=span.upperBound-1
            let depth=min(1,(beats[end]-beats[span.lowerBound])/10)
            for i in span {
                let j=i-span.lowerBound
                let line=0.38*(written[j]-center)+0.60*(expected[j]-neutral)
                let gesture=0.24*(close[j]-written[j])+0.18*(local[j]-register[j])
                let settle=max(0,1-(beats[end]-beats[i])/3)
                result[i].level=depth*5.8*tanh((line+gesture-2.2*settle*settle)/5.8)
            }
            // Time follows the approach to a peak, not a fixed percentage
            // of every phrase. Slow down on arrival and across real rests.
            var a=span.lowerBound,b=a
            for i in span {
                while a<i && beats[a]<beats[i]-3 {a+=1}
                while b<end && beats[b+1]<=beats[i]+3 {b+=1}
                let growth=result[b].level-result[a].level
                let settle=max(0,1-(beats[end]-beats[i])/3)
                result[i].offset=depth*(0.007*settle*settle-0.005*tanh(growth/2))
            }
        }
        points=result
    }

    func at(_ time:Double)->Point {
        guard let a=times.first,let b=times.last,time>=a-1.5,time<=b+1.5 else {return Point()}
        var lo=0,hi=times.count
        while lo<hi {
            let mid=(lo+hi)/2
            if times[mid]<time {lo=mid+1} else {hi=mid}
        }
        let l=max(0,lo-1),r=min(times.count-1,lo)
        let gap=times[r]-times[l]
        func ease(_ x:Double)->Double {
            let t=min(1,max(0,x))
            return t*t*(3-2*t)
        }
        let x=gap>0 ? ease((time-times[l])/gap):1
        if l==r {
            let weight=ease(1-abs(time-times[l])/1.5)
            return Point(level:weight*points[l].level,offset:weight*points[l].offset)
        }
        // In a long rest let the accompaniment return to its own line.
        let w1=gap<=1.5 ? 1-x:ease(1-(time-times[l])/1.5)
        let w2=gap<=1.5 ? x:ease(1-(times[r]-time)/1.5)
        return Point(level:w1*points[l].level+w2*points[r].level,
                     offset:w1*points[l].offset+w2*points[r].offset)
    }
}

/// A separate beat-scale estimate from recorded solo performances. The
/// input is an energy proxy, not MIDI velocity or a new metronome grid.
struct BeatDynamics:Decodable {
    let version:Int,neighbour:Double
    static let shared:Self? = {
        let url=Bundle.main.url(forResource:"BeatDynamics",withExtension:"json") ??
                URL(fileURLWithPath:"Resources/BeatDynamics.json")
        guard let data=try? Data(contentsOf:url),
              let model=try? JSONDecoder().decode(Self.self,from:data),
              model.version==1,model.neighbour>0,model.neighbour<0.5 else {return nil}
        return model
    }()

    func corrections(_ notes:[Note],score:Score)->[Int:Double] {
        // Split off-beat onsets between their neighbours. Use total power:
        // a melody note with three backing voices is not a solo attack.
        var energy=[Int:Double]()
        var tempo=0
        for n in notes {
            while tempo+1<score.tempos.count && score.tempos[tempo+1].time<=n.start {tempo+=1}
            let p=score.tempos[tempo]
            let t=p.beat+(n.start-p.time)*p.bpm/60,b=Int(floor(t)),u=t-Double(b)
            let power=pow(Double(n.velocity)/80,2.56) // square of Grand's gain
            energy[b,default:0]+=power*(1-u)
            if u>0 {energy[b+1,default:0]+=power*u}
        }
        var shifts=[Int:Double]()
        for (b,level) in energy where level>0.01 {
            guard let left=energy[b-1],let right=energy[b+1],
                  min(left,right)>0.01 else {continue}
            // A symmetric two-neighbour prediction around the local mean.
            // Reduce its influence on accents, rests and large texture changes.
            let mean=(left+level+right)/3
            let target=mean+neighbour*(left+right-2*mean)
            let logGain=log(target/level)/2.56
            shifts[b]=0.036*tanh(logGain/0.15)
        }
        return shifts
    }

    // Keep the short-scale balance separate from the learned beat model.
    // Count the accompanying keys at the actual attack, not in the entire
    // beat. A rolled chord or a bass during a rest should stay independent.
    static func balance(_ notes:[Note],melody:Set<Int>)->[Int:Double] {
        let attacks=Cue.group(notes).filter{$0.notes.contains{melody.contains($0.id)}}
        let power=attacks.indices.map { i -> Double in
            let cue=attacks[i]
            let sum=cue.notes.reduce(0.0){$0+pow(Double($1.velocity)/80,2.56)}
            // At an exposed entrance the soundboard and sustained voices
            // have yet to build up. Discount the estimated level, not the
            // performed velocity, so a full opening chord isn't suppressed
            // while its resonance is credited to the following note.
            // A melody with a single bass has no inner voices. Reserve
            // the extra adjustment for fuller chords and bound clusters.
            let innerVoices=min(2,max(0,cue.notes.count-2))
            let buildup=0.40+0.12*Double(innerVoices)
            if i==0 {return (1-buildup)*sum}
            let previous=attacks[i-1]
            let end=previous.notes.filter{melody.contains($0.id)}
                .map{$0.end+$0.earlyLift}.max() ?? previous.time
            let rest=max(0,min(1,(cue.time-end-0.125)/0.38))
            return sum*(1-buildup*rest)
        }
        var answer=[Int:Double]()
        for i in attacks.indices {
            let cue=attacks[i]
            var sum=0.0,count=0.0
            for j in [i-1,i+1] where attacks.indices.contains(j) {
                let a=attacks[min(i,j)],b=attacks[max(i,j)]
                guard b.time-a.time<0.68,
                      let top=a.notes.first(where:{melody.contains($0.id)}),
                      b.time-top.end-top.earlyLift<0.125 else {continue}
                let difference=log(power[j]/power[i])/2.56
                sum+=difference;count+=1
            }
            guard count>0 else {continue}
            let offset=0.08*tanh(sum/(0.19*count))
            for n in cue.notes {answer[n.id]=offset}
        }
        return answer
    }
}

/// Trained offline on instrumental tracks of pop arrangements.
struct PopTouch:Decodable {
    let version:Int,width:Int
    let hidden:[[Float]],context:[[Float]],output:[[Float]]
    struct Prediction {
        let accent:Double,energy:Double,gate:Float
        let broad:Double,balance:Double
    }

    static let shared:Self? = {
        let url=Bundle.main.url(forResource:"PopTouch",withExtension:"json") ??
                URL(fileURLWithPath:"Resources/PopTouch.json")
        func valid(_ matrix:[[Float]],_ rows:Int,_ columns:Int)->Bool {
            matrix.count==rows && matrix.allSatisfy{row in
                row.count==columns && row.allSatisfy{$0.isFinite && abs($0)<32}
            }
        }
        guard let data=try? Data(contentsOf:url),
              let model=try? JSONDecoder().decode(Self.self,from:data),
              model.version==2, model.width==PopContext.width,
              valid(model.hidden,48,model.width+1),valid(model.context,24,49),
              valid(model.output,5,25) else {return nil}
        return model
    }()

    static func applies(_ line:[Note],_ score:Score)->Bool {
        let concert=score.isCover && score.tracks.first?.sourceName.hasPrefix("Ivory Score Concert ")==true
        return (score.hasHarmony || concert) && score.study==nil && !score.isNight && score.printed==nil &&
            !score.tempos.isEmpty && line.count>=8 && shared != nil
    }

    func predict(_ features:[Float])->Prediction {
        func dot(_ weights:[Float],_ x:[Float])->Float {
            var y=weights[x.count]
            for i in x.indices {y+=weights[i]*x[i]}
            return y
        }
        let layer=hidden.map{tanh(dot($0,features))}
        let combined=context.map{tanh(dot($0,layer))}
        let values=output.map{dot($0,combined)}
        return Prediction(accent:Double(values[0])*16,energy:Double(values[1])*16,
                          gate:min(1,max(0,values[2])),broad:Double(values[3])*16,balance:Double(values[4])*16)
    }

    struct Lane {
        let source:PopContext
        let predictions:[Int:Prediction]
        let energy:[Double],broad:[Double]
    }
    func read(_ lane:PopContext)->Lane {
        var predictions=[Int:Prediction]()
        var energy=[Double](repeating:0,count:lane.groups.count),broad=energy
        lane.visit { i,n,x in
            let p=predict(x)
            predictions[n.id]=p
            let count=Double(lane.groups[i].notes.count)
            energy[i]+=p.energy/count
            broad[i]+=p.broad/count
        }
        return Lane(source:lane,predictions:predictions,energy:energy,broad:broad)
    }
    func upper(_ line:[Note],other:[Note],score:Score)->(Lane,PopContour) {
        let lane=read(PopContext(line,score:score,lead:true,partner:other))
        return (lane,PopContour(lane.source,lane.broad))
    }
    func interpret(_ notes:[Note],line:[Note],score:Score,
                   sustained:(Double)->Bool)->(notes:[Note],contour:PopContour) {
        let index=Dictionary(uniqueKeysWithValues:notes.indices.map{(notes[$0].id,$0)})
        let melody=Set(line.map(\.id))
        let other=notes.filter{!melody.contains($0.id)}
        let (treble,contour)=upper(line,other:other,score:score)
        let shifts=BeatDynamics.shared?.corrections(notes,score:score) ?? [:]
        let balance=BeatDynamics.balance(notes,melody:melody)
        // The reduction already contains a dynamic contour. Earlier hand
        // planning can create discontinuities by rebalancing isolated grips.
        // Re-anchor the backing to the written contour at its practice level.
        let written=Dictionary(uniqueKeysWithValues:score.notes.map{($0.id,$0.velocity)})
        let backing=notes.filter{$0.track != score.melodyTrack}
        let offsets=backing.compactMap{n in written[n.id].map{Double(n.velocity-$0)}}
        let trim=offsets.reduce(0,+)/Double(max(1,offsets.count))
        var result=notes
        for part in [treble,read(PopContext(other,score:score,lead:false,partner:line))] {
            let lane=part.source,lead=lane.lead
            let groups=lane.groups
            guard groups.count>=3 else {continue}
            let predictions=part.predictions,flow=part.energy
            let levels=groups.map{Double($0.notes.map(\.velocity).reduce(0,+))/Double($0.notes.count)}
            // Keep the short and long heads from counting the same swell
            // twice. Only the local residual belongs to the individual hand.
            let detail=zip(flow,part.broad).map(-)
            let neutral=detail.reduce(0,+)/Double(detail.count)
            for phrase in lane.passages {
                let envelope=lane.windows(phrase,radius:1.75,detail)
                let body=lane.windows(phrase,radius:2.5,levels)
                for i in phrase {
                    let k=i-phrase.lowerBound
                    let next=i+1<phrase.upperBound ? groups[i+1]:nil
                    let arc=contour.at(groups[i].time).level
                    let beat=Int(floor(lane.beats[i])),f=lane.beats[i]-Double(beat)
                    let shift=(1-f)*(shifts[beat] ?? 0)+f*(shifts[beat+1] ?? 0)
                    let swell=(envelope[k]-neutral)*0.45
                    // Center inner-voice predictions within the chord so
                    // adding notes does not turn a voicing into a new accent.
                    let chord=groups[i].notes
                    let middle=chord.reduce(0.0){$0+(predictions[$1.id]?.balance ?? 0)}/Double(chord.count)
                    // A box window can replace both neighbours at once.
                    // Weight nearby attacks by their distance in score beats.
                    var value=0.0,total=0.0
                    for j in max(i-8,phrase.lowerBound)...min(i+8,phrase.upperBound-1) {
                        let t=abs(lane.beats[i]-lane.beats[j])/1.65
                        let w=t<1 ? (1-t*t)*(1-t*t):0
                        value+=w*levels[j];total+=w
                    }
                    let moving=0.70*value/total+0.30*body[k]
                    for n in groups[i].notes {
                        guard let j=index[n.id],let p=predictions[n.id] else {continue}
                        let v=Double(n.velocity)
                        let marked=abs(v-moving)>14 && n.end+n.earlyLift-n.start>0.44
                        let soften=lead ? (marked ? 0.36:0.72):0.20
                        let relative=chord.count>1 ? p.balance-middle:0
                        let accent=max(-4,min(4,(p.accent-relative)*(lead ? 0.22:0.15)))
                        let voice=lead ? v:levels[i]
                        var delta=soften*(moving-voice)+accent+(lead ? 1:0.6)*swell
                        if !lead,n.track != score.melodyTrack,let mark=written[n.id] {
                            delta=0.69*(Double(mark)+trim-v)+0.74*delta
                        }
                        delta+=max(-2.5,min(2.5,0.34*relative))
                        delta+=lead ? 1.24*arc:0.66*arc
                        if !marked {
                            // The melody keeps its own line. Most of a
                            // change in texture belongs to the accompaniment.
                            delta+=v*shift*(lead ? 0.32:1)
                            delta+=v*(balance[n.id] ?? 0)*(lead ? 0.42:1.12)
                        }
                        let limit=lead ? 9.0:7.0
                        result[j].singing=lead && !marked
                        result[j].velocity=min(127,max(1,Int((v+max(-limit,min(limit,delta))).rounded())))
                        // A statistical key gate informs the hammer and damper
                        // envelope only. The hand planner still owns release
                        // times. Respect repetitions, rests and detached notes.
                        // A long held note may outlast several harmony
                        // changes. Give back its natural decay shoulder when
                        // the hand has to move before the written release.
                        let hold=n.end+n.earlyLift-n.start
                        // A restrike can land on a sustained singing tone.
                        // Let the hammer speak again, then carry that second
                        // stroke through the moving accompaniment. Short
                        // repeated pulses keep their original articulation.
                        if lead,i>0,let prev=groups[i-1].notes.first,prev.pitch==n.pitch,
                           prev.end<=n.start,n.start-prev.end-prev.earlyLift<0.10,
                           n.start-prev.start<0.75,hold>0.52 {
                            let sustain=Float(min(1,(hold-0.52)/0.45))
                            result[j].connection=max(result[j].connection,sustain*(0.72+0.26*p.gate))
                        }
                        if n.earlyLift>0.025,hold>0.16 {
                            let travel=Float(min(1,n.earlyLift/0.12))
                            result[j].connection=max(result[j].connection,travel*(0.8+0.20*p.gate))
                        }
                        // A destination note inherits the previous transfer
                        // even if it lasts a whole bar and has no successor.
                        // A detached pickup or repeated key must still speak.
                        let separated=next.map{hold<($0.time-n.start)*0.52 && $0.time-n.start-hold>0.14} ?? false
                        if lead,i>phrase.lowerBound,hold>=0.13,!separated,
                           let prev=groups[i-1].notes.first,n.pitch != prev.pitch,
                           n.start-prev.start<1.15,let approach=predictions[prev.id] {
                            let gap=max(0,n.start-prev.end-prev.earlyLift)
                            let overlap=PianistProfile.shared?.overlap(n.start-prev.start) ?? 0.03
                            let arrival=Float(max(0,min(1,(0.115-gap)/max(0.06,0.115-overlap))))
                            let handoff=arrival*(0.56+0.44*approach.gate)
                            result[j].connection=max(result[j].connection,handoff)
                        }
                        guard let next,!next.notes.contains(where:{$0.pitch==n.pitch}) else {continue}
                        let dt=next.time-n.start
                        guard (0.09...1.15).contains(dt),hold>=dt*0.56,dt-hold<0.125 else {continue}
                        let supported=Float(min(1,max(0,(hold/dt-0.55)/0.33)))
                        // Let the hand connect dry notes. Under an already
                        // sustained chord preserve clarity of inner attacks.
                        let dry=lead && !sustained(n.end) ? Float(0.15):0
                        let carry=supported*(0.35+dry+(0.65-dry)*p.gate)
                        result[j].connection=max(result[j].connection,0.6*carry+0.4*n.connection)
                    }
                }
            }
        }
        return (result,contour)
    }
}
