import Foundation

/// Shared by the offline trainer and the demonstrator. Each voice has
/// its own clock of attacks. Features use rhythm and relative movement,
/// never a song ID, a filename or the velocity/release being predicted.
struct PopContext {
    static let width=24
    let groups:[Cue]
    let beats:[Double]
    let heights:[Double]
    let pedal:[Bool]
    let lead:Bool
    let phrases:[Range<Int>]

    init(_ notes:[Note],score:Score,lead:Bool) {
        self.lead=lead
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

    func visit(_ consume:(Int,Note,[Float])->Void) {
        let counts=groups.map{Double($0.notes.count)}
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
                for note in g.notes {
                    let pitch=Double(note.pitch)
                    let position:[Double]=[note.pitch==low ? 1:0,pitch==heights[i] ? 1:0,
                                           limit((pitch-heights[i])/12),limit((pitch-60)/24)]
                    consume(i,note,(context+position).map(Float.init))
                }
            }
        }
    }
}

/// Trained offline on instrumental tracks of pop arrangements. Model outputs
/// are relative emphasis, phrase energy and a suggested fraction of the
/// interval to hold the key. Only the demonstrator uses these predictions.
struct PopTouch:Decodable {
    let version:Int,width:Int
    let hidden:[[Float]],output:[[Float]]
    struct Prediction {
        let accent:Double,energy:Double,gate:Float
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
              model.version==1, model.width==PopContext.width,
              valid(model.hidden,24,model.width+1), valid(model.output,3,25) else {return nil}
        return model
    }()

    static func applies(_ line:[Note],_ score:Score)->Bool {
        score.hasHarmony && score.study==nil && !score.isNight && score.printed==nil &&
            !score.tempos.isEmpty && line.count>=8 && shared != nil
    }

    func predict(_ features:[Float])->Prediction {
        func dot(_ weights:[Float],_ x:[Float])->Float {
            var y=weights[x.count]
            for i in x.indices {y+=weights[i]*x[i]}
            return y
        }
        let layer=hidden.map{tanh(dot($0,features))}
        let values=output.map{dot($0,layer)}
        return Prediction(accent:Double(values[0])*16,energy:Double(values[1])*16,
                          gate:min(1,max(0,values[2])))
    }

    func interpret(_ notes:[Note],line:[Note],score:Score)->[Note] {
        let index=Dictionary(uniqueKeysWithValues:notes.indices.map{(notes[$0].id,$0)})
        let melody=Set(line.map(\.id))
        // The reduction already contains a dynamic contour. Earlier hand
        // planning can create discontinuities by rebalancing isolated grips.
        // Re-anchor the backing to the written contour at its practice level.
        let written=Dictionary(uniqueKeysWithValues:score.notes.map{($0.id,$0.velocity)})
        let backing=notes.filter{$0.track != score.melodyTrack}
        let offsets=backing.compactMap{n in written[n.id].map{Double(n.velocity-$0)}}
        let trim=offsets.reduce(0,+)/Double(max(1,offsets.count))
        var result=notes
        for lead in [true,false] {
            let lane=PopContext(lead ? line:notes.filter{!melody.contains($0.id)},score:score,lead:lead)
            let groups=lane.groups
            guard groups.count>=3 else {continue}
            var predictions=[Int:Prediction]()
            var flow=[Double](repeating:0,count:groups.count)
            lane.visit { i,n,x in
                let p=predict(x)
                predictions[n.id]=p
                flow[i]+=p.energy/Double(groups[i].notes.count)
            }
            let levels=groups.map{Double($0.notes.map(\.velocity).reduce(0,+))/Double($0.notes.count)}
            let mean=levels.reduce(0,+)/Double(levels.count)
            let neutral=flow.reduce(0,+)/Double(flow.count)
            for phrase in lane.phrases {
                let envelope=lane.windows(phrase,radius:1.75,flow)
                let body=lane.windows(phrase,radius:2.5,levels)
                for i in phrase {
                    let k=i-phrase.lowerBound
                    let next=i+1<phrase.upperBound ? groups[i+1]:nil
                    // Use the actual score's larger-scale contrast as an
                    // anchor. Do not start a new crescendo at each chord.
                    let swell=(envelope[k]-neutral)*0.64+(body[k]-mean)*0.06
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
                        let soften=lead ? (marked ? 0.38:0.66):0.23
                        let accent=max(-4,min(4,p.accent*(lead ? 0.26:0.21)))
                        let voice=lead ? v:levels[i]
                        var delta=soften*(moving-voice)+accent+(lead ? 1:0.7)*swell
                        if !lead,n.track != score.melodyTrack,let mark=written[n.id] {
                            delta=0.62*(Double(mark)+trim-v)+0.8*delta
                        }
                        let limit=lead ? 9.0:7.0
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
                        if lead,i>phrase.lowerBound,hold>=0.13,
                           let prev=groups[i-1].notes.first,n.pitch != prev.pitch,
                           n.start-prev.start<1.15,let approach=predictions[prev.id] {
                            let gap=max(0,n.start-prev.end-prev.earlyLift)
                            let arrival=Float(max(0,min(1,(0.115-gap)/0.085)))
                            let handoff=arrival*(0.56+0.44*approach.gate)
                            result[j].connection=max(result[j].connection,handoff)
                        }
                        guard let next,!next.notes.contains(where:{$0.pitch==n.pitch}) else {continue}
                        let dt=next.time-n.start
                        guard (0.09...1.15).contains(dt),hold>=dt*0.56,dt-hold<0.125 else {continue}
                        let supported=Float(min(1,max(0,(hold/dt-0.55)/0.33)))
                        let carry=supported*(0.35+0.65*p.gate)
                        result[j].connection=max(result[j].connection,0.6*carry+0.4*n.connection)
                    }
                }
            }
        }
        return result
    }
}
