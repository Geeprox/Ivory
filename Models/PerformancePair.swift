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
    private(set) var adjustment:Expression.Adjustment?
    private(set) var landmark:Double?
    var next:ExpressionRetry?
    let target:Int
    let speed:Double
    let lead:Double
    struct Accent {
        let time:Double
        let level:Int,reference:Int
        let focus:Bool
    }
    let contour:[Accent]
    let lighterLeft:[Int:Int]

    private static func frame(_ time:Double,from start:Double)->Int32 {
        Int32(max(0,((time-start)*44100).rounded()))
    }

    // Keep nearby mistakes, not just the notes the matcher accepted.
    // Restore CC64 at the cut and close every remaining key and pedal.
    static func performance(_ take:Practice,window:Range<Double>)->Clip? {
        guard window.lowerBound.isFinite,window.upperBound.isFinite,
              !window.isEmpty,window.upperBound-window.lowerBound<=16 else {return nil}
        var steps=[IvoryStep](),held=Set<Int>(),level=0
        func add(_ time:Double,_ pitch:Int?,_ value:Int) {
            let frame=Self.frame(time,from:window.lowerBound)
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

    private static func adjusted(_ edit:Expression.Adjustment,player:Clip,take:Practice,
                                 cues:ArraySlice<Cue>,window:Range<Double>)->Clip? {
        let notes=cues.flatMap(\.notes),source=player.steps
        func sample(_ time:Double)->Int32 {frame(time,from:window.lowerBound)}
        // The clip may have closed a key at a reattack or a cut. Require
        // both physical events and exactly one matching stroke in the clip.
        func stroke(_ id:Int)->(on:Int32,off:Int)? {
            let keys=notes.filter{$0.id==id}
            guard keys.count==1,let key=keys.first,let touch=take.touches[id],
                  let release=touch.release,window.contains(touch.onset),window.contains(release) else {return nil}
            let on=sample(touch.onset),off=sample(release)
            guard on<off else {return nil}
            let raw=take.take.filter {
                $0.pitch==key.pitch && window.contains($0.time) && (on...off).contains(sample($0.time))
            }
            guard raw.count==2,raw.allSatisfy({$0.source == .player}),
                  let hit=raw.first(where:{$0.value>0}),sample(hit.time)==on,
                  touch.velocity==nil || touch.velocity==hit.value,
                  raw.contains(where:{$0.value==0 && sample($0.time)==off}) else {return nil}
            let pair=source.indices.filter {i in
                source[i].id==key.pitch && (on...off).contains(source[i].frame)
            }
            guard pair.count==2,let last=pair.last,source[last].frame==off,source[last].velocity==0 else {return nil}
            return (on,last)
        }
        guard let old=stroke(edit.old),let next=stroke(edit.next),old.on<next.on else {return nil}
        let key=source[old.off],end=source[next.off].frame,settle=Int32(IvoryRecatchFrames)
        guard key.pitch<90 else {return nil}
        var steps=source
        switch edit.move {
        case .release(let at):
            guard window.contains(at) else {return nil}
            let moved=sample(at),first=min(moved,key.frame),last=max(moved,key.frame)
            guard old.on<moved,moved<end,moved != key.frame,
                  !source.contains(where:{$0.id==key.id && $0.velocity>0 && (first...last).contains($0.frame)}),
                  (source.last(where:{$0.id<0 && $0.frame<first})?.velocity ?? 0)==0,
                  !source.contains(where:{$0.id<0 && $0.velocity>0 && $0.frame>=first && $0.frame<last+settle})
            else {return nil}
            steps[old.off].frame=moved
        case .releaseBeforeLift(let at,let lift,let press):
            guard window.contains(at),window.contains(lift),window.contains(press) else {return nil}
            let moved=sample(at),up=sample(lift),catchFrame=sample(press)
            guard moved==next.on,old.on<moved,moved<=up,up<key.frame,
                  up+settle<=catchFrame,catchFrame<end,
                  let prior=source.last(where:{$0.id<0 && $0.frame<moved}),prior.velocity>=64,
                  !take.take.contains(where:{$0.pitch==nil && $0.source != .player && $0.time<=press}) else {return nil}
            let changes=source.filter{$0.id<0 && (moved...catchFrame).contains($0.frame)}
            guard changes.count==2,changes[0].frame==up,changes[0].velocity==0,
                  changes[1].frame==catchFrame,changes[1].velocity>=64 else {return nil}
            steps[old.off].frame=moved
        case .pedal(let lift,let press):
            let start=min(next.on,key.frame)
            guard window.contains(lift),key.frame<end,key.id != source[next.off].id,
                  let down=source.last(where:{$0.id<0 && $0.frame<start}),down.velocity>=64,
                  !source.contains(where:{$0.id==key.id && $0.velocity>0 && $0.frame>=key.frame && $0.frame<end}),
                  !take.take.contains(where:{$0.pitch==nil && $0.source != .player && $0.time<window.upperBound &&
                      ($0.time<window.lowerBound || sample($0.time)<end)}) else {return nil}
            let up=sample(lift)
            guard up>=next.on,up>=key.frame,up<end else {return nil}
            let changes=source.indices.filter {
                source[$0].id<0 && (start..<end).contains(source[$0].frame)
            }
            if let i=changes.first {
                // Preserve depth and an already clean catch. Extra controller
                // samples could belong to a continuous half-pedal gesture.
                guard source[i].velocity<64,changes.count<=2 else {return nil}
                steps[i].frame=up
                if changes.count==2 {
                    let j=changes[1]
                    guard source[j].velocity>=64,source[i].frame<source[j].frame else {return nil}
                    if source[j].frame<up+settle {
                        guard let press,window.contains(press),sample(press)>=up+settle,sample(press)<end else {return nil}
                        steps[j].frame=sample(press)
                    }
                    guard source[i].frame != up || steps[j].frame != source[j].frame else {return nil}
                } else {
                    guard press==nil,source[i].frame != up,
                          !source.contains(where:{$0.id<0 && $0.velocity>=64 && $0.frame>=end && $0.frame<up+settle})
                    else {return nil}
                }
            } else {
                guard let press,window.contains(press),sample(press)>=up+settle,sample(press)<end else {return nil}
                steps.append(IvoryStep(frame:up,id:-1,pitch:0,velocity:0))
                steps.append(IvoryStep(frame:sample(press),id:-1,pitch:0,velocity:down.velocity))
            }
        }
        return Clip(steps.sorted{$0.frame<$1.frame})
    }

    static func example(_ source:[Note],target:Cue,finding:Expression?,plan:Coaching?,
                        rate:Double,take:Practice,balanced:([Int:Int])->Bool)->[Note] {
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
        guard let finding,finding.kind == .line else {return line}
        let ids=finding.melodyIDs
        let indices=ids.compactMap {id in line.firstIndex{$0.id==id}}
        let observed=ids.compactMap{take.touches[$0]?.velocity}
        let focus=Set(target.notes.map(\.id))
        let reference=indices.map{line[$0].velocity}
        guard Set(ids).count==ids.count,indices.count==ids.count,
              let arc=Swell(reference,played:observed),focus.contains(ids[arc.peak]) else {return []}
        let peak=arc.peak,amount=min(16,(profile?.span ?? 18)*0.75)
        let contour=reference.indices.map {i -> Double in
            let distance=Double(i-peak)/Double(i<peak ? peak:ids.count-1-peak)
            return max(-12,Double(reference[i]-reference[peak])*0.5)-amount*distance*distance
        }
        func clamped(_ value:Double)->Double {min(127,max(1,value))}
        let powerExponent=2.0*1.28
        let played=observed.reduce(0.0){$0+pow(Double($1),powerExponent)}
        func matched(_ scale:Double)->[Double] {
            let shape=contour.map{$0*scale}
            var low=1.0,high=127-(shape.min() ?? 0)
            for _ in 0..<14 {
                let mid=(low+high)/2
                let power=shape.reduce(0.0){$0+pow(clamped(mid+$1),powerExponent)}
                if power<played {low=mid} else {high=mid}
            }
            return shape.map{(low+high)/2+$0}
        }
        // Try a shallower arc before lifting the melody. The accompaniment
        // stays untouched and the estimated level change must stay below 0.8 dB.
        let curves=[1.0,0.8,0.6,0.5].map(matched)
        for lift in 0...8 {
            for curve in curves {
                let levels=curve.map{Int(clamped($0+Double(lift)).rounded())}
                let power=levels.reduce(0.0){$0+pow(Double($1),powerExponent)}
                guard abs(10*log10(power/played))<0.8,
                      Swell(reference,played:levels)?.shape == .shaped,
                      balanced(Dictionary(uniqueKeysWithValues:zip(ids,levels))) else {continue}
                for (index,level) in zip(indices,levels) {line[index].velocity=level}
                return line
            }
        }
        return []
    }

    init?(take:Practice,review:Review,cues:[Cue],range:Range<Double>,rate:Double,
          target:Int,span:Range<Int>,free:Bool,reference:[Note],pedal:PedalPlan,
          timing:PhraseClock,finding:Expression?,balanceLimit:Int?=nil) {
        guard span.contains(target),span.lowerBound>=0,span.upperBound<=cues.count,
              rate>0,let first=review.points.first,let last=review.points.last,
              let onset=take.take.lazy.filter({$0.pitch != nil && $0.value>0}).map(\.time).min(),
              let end=take.take.map(\.time).max() else {return nil}
        let start=cues[span.lowerBound].time
        let tail=cues[span.upperBound-1].time
        let boundary=span.upperBound<=last.id ? cues[span.upperBound].time:range.upperBound
        let stop=min(boundary,tail+3.2*rate,start+14*rate)
        guard stop>tail else {return nil}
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
            var pad:Double
            if span.lowerBound==first.id {pad=max(0.08,zero-onset+0.02)}
            else {pad=min(0.18,(start-cues[span.lowerBound-1].time)/(2*rate))}
            if finding?.kind == .line || balanceLimit != nil,
               let attack=cues[span.lowerBound].notes.compactMap({take.touches[$0.id]?.onset}).min() {
                pad=max(pad,zero-attack+0.02)
            }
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
        self.player=player;self.span=span;self.target=target
        self.finding=finding;self.speed=rate;self.lead=lead
        if let limit=balanceLimit {
            let attacks=cues[span].flatMap(\.notes).compactMap{take.touches[$0.id]?.onset}
            guard attacks.allSatisfy(window.contains),
                  review.points.first(where:{$0.id==target})?.issue == .balance else {return nil}
            var steps=player.steps,levels=[Int:Int](),used=Set<Int>()
            for point in review.points where span.contains(point.id) {
                guard let level=point.dynamics,level.difference>=limit else {continue}
                let softer=level.softer,left=level.softerLeft
                guard left<level.left else {continue}
                // MIDI order within a chord is arbitrary. Verify both hands
                // against the unedited take before changing any bass attacks.
                for n in point.cue.notes {
                    let velocity=level.leftLevels[n.id] ?? level.right
                    guard let touch=take.touches[n.id],touch.velocity==velocity else {return nil}
                    let frame=Self.frame(touch.onset,from:window.lowerBound)
                    let matches=player.steps.indices.filter {j in
                        let s=player.steps[j]
                        return s.frame==frame && s.id>=0 && s.pitch==n.pitch && s.velocity==velocity
                    }
                    guard matches.count==1,let j=matches.first,used.insert(j).inserted else {return nil}
                    if let value=softer[n.id] {steps[j].velocity=Int32(value)}
                }
                levels[point.id]=left
            }
            guard levels[target] != nil else {return nil}
            model=Clip(steps)
            lighterLeft=levels
            contour=[]
            return
        }
        lighterLeft=[:]
        if let change=finding?.adjustment,
           let clip=Self.adjusted(change,player:player,take:take,cues:cues[span],window:window) {
            model=clip
            adjustment=change
            landmark=take.touches[change.next].map{$0.onset-window.lowerBound}
            contour=[]
        } else if let finding,finding.kind == .line {
            var steps=player.steps,accents=[Accent]()
            let ids=Set(cues[target].notes.map(\.id))
            var prior = -1
            for id in finding.melodyIDs {
                guard let n=reference.first(where:{$0.id==id}),let touch=take.touches[id],
                      let level=touch.velocity,window.contains(touch.onset) else {return nil}
                let frame=Self.frame(touch.onset,from:window.lowerBound)
                let matches=steps.indices.filter {j in
                    let s=steps[j]
                    return s.frame==frame && s.id>=0 && s.pitch==n.pitch && s.velocity>0
                }
                guard matches.count==1,let j=matches.first,j>prior,steps[j].velocity==level else {return nil}
                prior=j
                steps[j].velocity=Int32(n.velocity)
                accents.append(Accent(time:Double(frame)/44100,level:level,reference:n.velocity,focus:ids.contains(id)))
            }
            guard accents.filter(\.focus).count==1 else {return nil}
            model=Clip(steps)
            contour=accents
        } else {
            var steps=Grand.sequence(reference,plan:pedal,from:start,within:start..<stop,timing:timing)
            guard steps.contains(where:{$0.velocity>0 && $0.id>=0}) else {return nil}
            for i in steps.indices {
                steps[i].frame=Int32((Double(steps[i].frame)/rate+lead*44100).rounded())
                steps[i].returnFrames=Int32((Double(steps[i].returnFrames)/rate).rounded())
            }
            model=Clip(steps)
            contour=[]
        }
    }
}
