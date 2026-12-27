import Foundation

/// Both sides are expressed in real 44.1 kHz frames and sent to the same
/// instrument at 1x. Only the score side has to be stretched to practice speed.
struct PerformancePair {
    struct Stroke {
        let start:Double,end:Double
        let level:Int
        let pitch:Int?
    }
    struct Clip {
        let steps:[IvoryStep]
        let strokes:[Stroke]
        let length:Double
        init(_ steps:[IvoryStep]) {
            self.steps=steps
            length=Double(steps.last?.frame ?? 0)/44100
            var held=[Int32:IvoryStep](),bars=[Stroke]()
            for step in steps {
                if let start=held.removeValue(forKey:step.id) {
                    bars.append(Stroke(start:Double(start.frame)/44100,end:Double(step.frame)/44100,
                        level:Int(start.velocity),pitch:step.id<0 ? nil:Int(start.pitch)))
                }
                if step.velocity>0 {held[step.id]=step}
            }
            strokes=bars
        }
    }
    let player:Clip,model:Clip
    let span:Range<Int>
    let finding:Expression?
    let target:Int
    let speed:Double
    let lead:Double
    struct Accent {
        let time:Double,referenceTime:Double
        let level:Int,reference:Int
        let focus:Bool
    }
    let contour:[Accent]

    // Keep nearby mistakes, not just the notes the matcher accepted.
    // Restore CC64 at the cut and close every remaining key and pedal.
    static func performance(_ take:Practice,window:Range<Double>)->Clip? {
        guard window.lowerBound.isFinite,window.upperBound.isFinite,
              !window.isEmpty,window.upperBound-window.lowerBound<=16 else {return nil}
        var steps=[IvoryStep](),held=Set<Int>(),level=0
        func add(_ time:Double,_ pitch:Int?,_ value:Int) {
            let frame=Int32(max(0,((time-window.lowerBound)*44100).rounded()))
            steps.append(IvoryStep(frame:frame,id:Int32(pitch ?? -1),pitch:Int32(pitch ?? 0),velocity:Int32(value)))
        }
        let ordered=take.take.sorted{$0.time<$1.time}
        for event in ordered {
            if event.time<window.lowerBound {
                if event.pitch==nil {level=event.value}
                continue
            }
            if event.time>=window.upperBound {break}
            if steps.isEmpty && level>0 {add(window.lowerBound,nil,level)}
            if let key=event.pitch {
                if event.value>0 {
                    if !held.insert(key).inserted {add(event.time,key,0)}
                } else if held.remove(key)==nil {continue}
            } else {level=event.value}
            add(event.time,event.pitch,event.value)
        }
        guard steps.contains(where:{$0.id>=0 && $0.velocity>0}) else {return nil}
        for key in held.sorted() {add(window.upperBound,key,0)}
        if level>0 {add(window.upperBound,nil,0)}
        return Clip(steps)
    }

    static func example(_ source:[Note],target:Cue,finding:Expression?,plan:Coaching?,
                        melody:Int?,rate:Double,take:Practice)->[Note] {
        var line=source.map{plan?.example($0) ?? $0}
        let profile=PianistProfile.shared
        if finding?.kind == .link || plan?.skill == .legato {
            for key in target.notes {
                guard let index=line.lastIndex(where:{$0.left==key.left && $0.start<target.time-0.04}),
                      key.pitch != line[index].pitch,line[index].earlyLift==0,
                      key.finger==0 || key.finger != line[index].finger,
                      abs(key.pitch-line[index].pitch)<=7,
                      key.start-line[index].end<0.12 else {continue}
                let seconds=(key.start-line[index].start)/rate
                let overlap=profile?.overlap(seconds) ?? 0.024
                line[index].end=key.start+min(overlap*rate,(key.end-key.start)/3)
                line[index].connection=0.9
            }
        }
        if finding?.kind == .line {
            // Deliberately make the existing rise and fall easier to hear.
            // Don't invent a new peak or change the accompaniment.
            let oneHand=Set(line.map(\.left)).count==1
            let indices=line.indices.filter{i in oneHand || (melody.map{line[i].track==$0} ?? !line[i].left)}
            if let peak=indices.firstIndex(where:{target.notes.map(\.id).contains(line[$0].id)}),
               peak>0,peak<indices.count-1 {
                let amount=min(26,(profile?.span ?? 18)*1.22)
                let observed=indices.compactMap{take.touches[line[$0].id]?.velocity}
                var proposed=[Double]()
                for (i,index) in indices.enumerated() {
                    let weight=i<=peak ? Double(i)/Double(peak):Double(indices.count-1-i)/Double(indices.count-1-peak)
                    let gain=amount*(weight*weight*(3-2*weight)-0.5)
                    proposed.append(max(1,Double(line[index].velocity)+gain))
                }
                // Grand uses gain proportional to v^1.28. Match estimated
                // phrase energy, not every attack or the loudest peak.
                let played=observed.reduce(0.0){$0+pow(Double($1),2.56)}
                let total=proposed.reduce(0.0){$0+pow($1,2.56)}
                let scale=observed.count==indices.count ? pow(played/total,1/2.56):1
                for (i,index) in indices.enumerated() {
                    line[index].velocity=min(127,max(1,Int((proposed[i]*min(1.3,max(0.65,scale))).rounded())))
                }
            }
        }
        return line
    }

    init?(take:Practice,review:Review,cues:[Cue],range:Range<Double>,rate:Double,
          target:Int,span:Range<Int>,free:Bool,reference:[Note],pedal:PedalPlan,
          timing:PhraseClock,finding:Expression?,melody:Int?) {
        guard span.contains(target),span.lowerBound>=0,span.upperBound<=cues.count,
              rate>0,let first=review.points.first,let last=review.points.last,
              let onset=take.take.lazy.filter({$0.pitch != nil && $0.value>0}).map(\.time).min(),
              let end=take.take.map(\.time).max() else {return nil}
        let start=cues[span.lowerBound].time
        let tail=cues[span.upperBound-1].time
        let boundary=span.upperBound<=last.id ? cues[span.upperBound].time:range.upperBound
        let stop=min(boundary,tail+3.2*rate)
        guard stop>tail,(stop-start)/rate<=14 else {return nil}
        let window:Range<Double>
        let lead:Double
        if free {
            // A guided take has no global clock. Crop at the matched
            // attacks on either side, retaining the pauses between them.
            let attacks=cues[span].flatMap(\.notes).compactMap{take.touches[$0.id]?.onset}
            let begin=span.lowerBound==first.id ? onset:attacks.min()
            let following=span.upperBound<=last.id ? cues[span.upperBound].notes.compactMap{take.touches[$0.id]?.onset}.min():nil
            guard let begin else {return nil}
            let finish=following ?? (end+0.05)
            guard finish>begin,finish-begin<=13 else {return nil}
            lead=0.08
            window=(begin-lead)..<finish
        } else {
            guard let origin=take.scoreOrigin,origin.isFinite else {return nil}
            let zero=origin+start/rate
            let pad:Double
            if span.lowerBound==first.id {pad=max(0.08,zero-onset+0.02)}
            else {pad=min(0.18,(start-cues[span.lowerBound-1].time)/(2*rate))}
            lead=pad
            let finish:Double
            if span.upperBound>last.id {finish=min(origin+stop/rate+0.18,end+0.05)}
            else {
                let following=cues[span.upperBound].notes.compactMap{take.touches[$0.id]?.onset}.min()
                finish=min(origin+stop/rate,following ?? .infinity)
            }
            guard pad<=2.5,finish>zero-pad else {return nil}
            window=(zero-pad)..<finish
        }
        guard let player=Self.performance(take,window:window) else {return nil}
        var steps=Grand.sequence(reference,plan:pedal,from:start,within:start..<stop,timing:timing)
        guard steps.contains(where:{$0.velocity>0 && $0.id>=0}) else {return nil}
        for i in steps.indices {
            steps[i].frame=Int32((Double(steps[i].frame)/rate+lead*44100).rounded())
            steps[i].returnFrames=Int32((Double(steps[i].returnFrames)/rate).rounded())
        }
        self.player=player;self.model=Clip(steps);self.span=span;self.target=target
        self.finding=finding;self.speed=rate;self.lead=lead
        var accents=[Accent]()
        if finding?.kind == .line {
            let solo=Set(reference.map(\.left)).count==1
            let ids=Set(cues[target].notes.map(\.id))
            for n in reference where solo || (melody.map{n.track==$0} ?? !n.left) {
                guard let touch=take.touches[n.id],let level=touch.velocity,
                      let step=steps.first(where:{$0.id==n.id && $0.velocity>0}) else {continue}
                accents.append(Accent(time:touch.onset-window.lowerBound,referenceTime:Double(step.frame)/44100,
                    level:level,reference:n.velocity,focus:ids.contains(n.id)))
            }
        }
        contour=accents
    }
}
