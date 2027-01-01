import Foundation

/// A suggestion for a second interpretation. Only a missed change
/// in a timed pedal exercise also affects completion of that lesson.
/// Keep only a single comparison and the landmarks needed to test it again.
struct Expression {
    enum Kind {case line,link,breath,pedal}
    struct Adjustment {
        enum Move {
            case release(at:Double)
            case releaseBeforeLift(at:Double,lift:Double,press:Double)
            case pedal(lift:Double,press:Double?)
        }
        let old:Int,next:Int
        let move:Move
    }
    enum Exchange:Equatable {
        case early(Int),late(Int),caught(Int),held,missed,oldKey,clean(Int)
        var timedLift:Bool {
            switch self {
            case .early,.late,.clean:return true
            default:return false
            }
        }
        var label:String {
            switch self {
            case .early(let ms):return "提前 \(ms) ms 抬脚"
            case .late(let ms),.clean(let ms):return ms<0 ? "提前 \(-ms) ms 抬脚":"落键后 \(ms) ms 抬脚"
            case .caught(let ms):return "踏板只松开了 \(ms) ms"
            case .held:return "踏板未抬起"
            case .oldKey:return "旧键松得太晚"
            case .missed:return "未接住新音"
            }
        }
    }
    let kind:Kind
    let target:Int
    let span:Range<Int>
    let title:String
    let cue:String
    let measured:Int
    let aim:Int
    var previous:Int?
    var melodyIDs=[Int]()
    var shape:Swell.Shape?
    var returned=false
    var adjustment:Adjustment?
    var exchange:Exchange?
    var previousExchange:Exchange?

    var reached:Bool {
        switch kind {
        case .line:return shape == .shaped
        case .link:return measured<=aim && measured >= -100
        case .breath:return measured>=aim
        case .pedal:
            if case .clean=exchange {return true}
            return false
        }
    }
    var feedback:String {
        if returned && reached {return kind == .line ? "回到原句，也弹出了起伏":"回到原句，"+result}
        if returned && shape == .flat {return "连起来弹时，强弱又接近了"}
        if reached {return result}
        if previous != nil {
            if kind == .line {
                switch shape {
                case .accent:return "圈出的音突然重了"
                case .excess:return "这次的强弱反差有点大"
                case .entry:return "先轻一点，再慢慢加重"
                case .ending:return "句尾还没有收下来"
                case .uneven:return "试着让强弱变化更连贯"
                default:return title
                }
            }
            if kind == .link && measured < -100 {return "这次两个音重叠得有点久"}
        }
        return title
    }
    func action(returnToPassage:Bool)->String {
        if returned && reached && kind == .line {return "听听这次的高点和收尾，记住手上的轻重。"}
        if reached && !returnToPassage {return "再听一遍，记住刚才是怎么弹的。"}
        if reached {return "回到原来的乐句，试着再弹出这处变化。"}
        switch shape {
        case .accent:return "把圈出的音弹轻一点，前后几个音也跟着渐强、渐弱。"
        case .excess:return "保留这个起伏，把最响的几个音弹轻一点。"
        case .entry:return "让前面几个音逐渐变响，到圈出的音最响。"
        case .ending:return "过了圈出的音就逐渐收轻，最后一个音仍然弹满。"
        default:break
        }
        if kind == .link && measured < -100 {return "第二个音一响就松开前一个，听两音衔接处是否清楚。"}
        return cue
    }
    var change:String? {
        guard let previous else {return exchange?.label}
        let name:String
        switch kind {
        case .line:return nil
        case .link:
            func length(_ value:Int)->String {value<0 ? "重叠 \(abs(value)) ms":"间隔 \(value) ms"}
            return length(previous)+"  →  "+length(measured)
        case .breath:name="句间留白"
        case .pedal:
            guard let previousExchange,let exchange else {return nil}
            guard previousExchange.timedLift,exchange.timedLift,previousExchange != exchange else {return exchange.label}
            return previousExchange.label+"  →  "+exchange.label
        }
        return "\(name)  \(previous) → \(measured) ms"
    }
    var result:String {
        switch kind {
        case .line:return "听得出渐强和收尾了"
        case .link:return "这两个音接上了"
        case .breath:return "两句之间留出了呼吸"
        case .pedal:return "这次换踏更干净了"
        }
    }
}

struct Swell {
    enum Shape {case flat,accent,entry,ending,excess,uneven,shaped}
    let peak:Int,measured:Int,aim:Int
    let shape:Shape

    init?(_ reference:[Int],played:[Int]) {
        let count=reference.count
        guard (5...16).contains(count),played.count==count,
              (reference+played).allSatisfy({(1...127).contains($0)}),
              let high=played.max(),let low=played.min(),high>low,
              let top=reference.max(),let k=reference.firstIndex(of:top) else {return nil}
        let long=count>=9
        let side=long ? 3:1
        guard k>=side,k<count-side,top-max(reference[0],reference[count-1]) >= (long ? 8:6) else {return nil}
        func contrast(_ v:[Int])->(rise:Int,fall:Int) {
            if !long {return (v[k]-v[0],v[k]-v[count-1])}
            let center=v[(k-1)...(k+1)].sorted()[1]
            return (center-(v[0]+v[1])/2,center-(v[count-1]+v[count-2])/2)
        }
        let model=contrast(reference)
        if long {
            guard min(model.rise,model.fall)>=5,top-min(reference[k-1],reference[k+1])<=7,
                  !reference.indices.contains(where:{abs($0-k)>2 && reference[$0]>=top-1}) else {return nil}
        }
        let actual=contrast(played)
        peak=k
        aim=min(12,max(long ? 4:5,min(model.rise,model.fall)*2/3))
        measured=min(actual.rise,actual.fall)
        if high-low<=5 && measured<aim {shape = .flat;return}
        let support=max(played[k-1],played[k+1])
        if played[k]-support>max(6,top-max(reference[k-1],reference[k+1])+3) ||
           (played[k]==high && support<=low+1) {
            shape = .accent;return
        }
        if actual.rise<aim {shape = .entry;return}
        if actual.fall<aim {shape = .ending;return}
        if measured>aim+18 {shape = .excess;return}
        if played[k]<high-5 {shape = .uneven;return}
        func gradual(_ notes:[Int])->Bool {
            guard notes.count>2 else {return true}
            let start=long ? (notes[0]+notes[1])/2:notes[0]
            let end=long ? notes.suffix(3).sorted()[1]:notes[notes.count-1]
            let margin=max(1,(end-start)/5)
            var previous=start,between=false
            for i in 1..<(notes.count-1) {
                let level=long ? notes[(i-1)...(i+1)].sorted()[1]:notes[i]
                if previous-level>4 {return false}
                previous=max(previous,level)
                if start+margin<=level && level<=end-margin {between=true}
            }
            return between
        }
        shape=gradual(Array(played[...k])) && gradual(Array(played[k...].reversed())) ? .shaped:.uneven
    }
}

struct ExpressionRetry {
    let finding:Expression
    let context:Coaching.Context
    let span:Range<Int>
    let conditions:Conditions
    let trial:TeachingPolicy.Trial?
    var returning=false
    var comparable=true

    struct Conditions:Equatable {
        let score:String,version:Arrangement,tracks:Set<Int>,part:Part,pedal:PedalMode
        let hands:HandDisplay,falling:FallingNotes,hints:Bool,names:Bool,clicks:Bool
    }
    var label:String {
        if returning {return context.wholeStudy ? "回到整课":"回到原句"}
        return trial?.method == .connect ? "连起来练":"重弹这段"
    }
}

/// Compare real key releases and controller state in *wall* time. The CC64
/// track is also needed for automatic pedal: don't call a sustained key a gap.
struct ExpressionReader {
    let take:Practice
    let pedal:PedalPlan
    let rate:Double
    let study:Study?
    let melody:Int?
    let single:Bool
    let manual:Bool
    let example:[Int:Note]
    private let foot:PedalPlan
    private let automaticEdges:Set<Int>

    init(take:Practice,pedal:PedalPlan,rate:Double,study:Study?,melody:Int?,single:Bool,
         manual:Bool,example:[Int:Note]) {
        self.take=take;self.pedal=pedal;self.rate=rate;self.study=study
        self.melody=melody;self.single=single;self.manual=manual;self.example=example
        let changes=take.take.filter{$0.pitch==nil && $0.source != .cleanup}.sorted{$0.time<$1.time}
        var events=[PedalEvent]()
        var automatic=Set<Int>()
        for e in changes {
            if (e.value>=64) == (events.last?.down ?? false) {
                if e.source == .player {automatic.remove(events.count-1)}
                continue
            }
            if e.source == .automatic {automatic.insert(events.count)}
            events.append(PedalEvent(time:e.time,level:e.value))
        }
        foot=PedalPlan(events:events)
        automaticEdges=automatic
    }
    private func catches(_ interval:Double)->Bool {
        (interval*44100).rounded()<Double(IvoryRecatchFrames)
    }
    private func damp(_ release:Double,_ plan:PedalPlan,speed:Double=1)->Double {
        var i=plan.nextIndex(release)
        var closing=release
        var down=i>0 && plan.events[i-1].down
        while i<plan.events.count {
            let e=plan.events[i]
            if !down && !catches((e.time-closing)/speed) {break}
            down=e.down
            if !down {closing=e.time}
            i+=1
        }
        return down ? .infinity:closing
    }

    // Score times decide where a change belongs. The recorded key edges
    // and pedal motion decide what actually happened at that change.
    private func exchange(from old:Note,to note:Note,span:Range<Int>,retry:Expression?)->Expression? {
        guard old.pitch<90,old.pitch%12 != note.pitch%12,
              (note.start-old.start)/rate<5,pedal.down(old.end),
              let prior=take.touches[old.id],let key=take.touches[note.id],prior.onset<key.onset,
              let end=key.release ?? take.take.last?.time,end>key.onset else {return nil}
        let released=prior.release ?? .infinity
        let reset=pedal.nextIndex(old.end)
        guard reset<pedal.events.count else {return nil}
        let scheduled=pedal.events[reset].time
        let lag=(scheduled-note.start)/rate
        guard abs(lag)<=0.16 else {return nil}
        let next=reset+1
        let press=next<pedal.events.count && pedal.events[next].time<note.end ?
            key.onset+(pedal.events[next].time-note.start)/rate:nil
        // Find the pedal that was carrying the previous harmony, even
        // when the old key was still held during the player's lift.
        let anchor=min(released,prior.onset+(old.end-old.start)/rate,key.onset)
        let up=foot.nextIndex(anchor)
        guard up>0,foot.events[up-1].down,!automaticEdges.contains(up-1) else {return nil}
        let lift=up<foot.events.count ? foot.events[up].time:Double.infinity
        let down=up+1<foot.events.count ? foot.events[up+1].time:Double.infinity
        guard !automaticEdges.contains(up),!automaticEdges.contains(up+1) else {return nil}
        let offset=Int((max(-5,min(5,lift-key.onset))*1000).rounded())
        let goal=max(120,Int((lag*1000).rounded())+75)
        let state:Expression.Exchange,title:String,cue:String
        let change="弹下 "+note.label+"，手指先别松，抬起右踏板再踩下。"
        if lift>=end {
            state = .held
            title=old.label+" 的余音带进了 "+note.label
            cue=change
        } else if released>=end || (released>lift && catches(down-released) && !catches(down-lift)) {
            state = .oldKey
            title="换踏时，"+old.label+" 还按得太久"
            cue="弹下 "+note.label+"，松开 "+old.label+"，让脚抬起时旧音能收住。"
        } else if catches(down-lift) {
            state = .caught(Int(((down-lift)*1000).rounded()))
            title="踏板踩回得太快，旧音还没收住"
            cue="按住 "+note.label+"，让右脚多松一瞬，听到旧音收住再踩下。"
        } else if offset<min(-70,Int(lag*1000)) {
            state = .early(-offset)
            title=old.label+" 到 "+note.label+" 之间抬踏早了"
            cue="让踏板托住 "+old.label+"，听到 "+note.label+" 再抬脚。"
        } else if offset>goal {
            state = .late(offset)
            title=old.label+" 的余音带进了 "+note.label
            cue=change
        } else if press != nil && down>=end {
            state = .missed
            title="踏板没接住 "+note.label
            cue="抬脚后按住 "+note.label+"，等踏板重新踩下再松手。"
        } else {
            guard retry != nil else {return nil}
            state = .clean(offset)
            title="这次换踏更干净了"
            cue=change
        }
        var f=Expression(kind:.pedal,target:span.upperBound-1,span:span,title:title,cue:cue,
                         measured:offset,aim:goal,previous:retry?.measured)
        f.exchange=state
        f.previousExchange=retry?.exchange
        if state == .oldKey {
            f.adjustment = .init(old:old.id,next:note.id,
                move:.releaseBeforeLift(at:key.onset,lift:lift,press:down))
        } else if !f.reached {
            let corrected=max(key.onset+max(0.025,lag),released+0.01)
            f.adjustment = .init(old:old.id,next:note.id,move:.pedal(lift:corrected,press:press))
        }
        return f
    }

    // An unrelated timing error may suppress a listening suggestion.
    // It cannot turn a failed change elsewhere into a successful one.
    func pedalFinding(_ review:Review,retry:Expression?=nil)->Expression? {
        guard manual,review.finished,!take.acoustic,!take.interrupted,!foot.events.isEmpty,
              retry==nil || retry?.kind == .pedal else {return nil}
        var previous:(Review.Point,Note)?
        let rows=review.points
        for row in rows {
            guard let n=row.cue.notes.filter({$0.left || study == .change}).min(by:{$0.pitch<$1.pitch}) else {continue}
            defer {previous=(row,n)}
            guard let (old,key)=previous,row.id-old.id<=5,old.hits.contains(key.id),row.hits.contains(n.id),
                  key.reading?.check != true,n.reading?.check != true else {continue}
            let span=old.id..<(row.id+1)
            if let retry,retry.span != span {continue}
            if let result=exchange(from:key,to:n,span:span,retry:retry) {return result}
        }
        return nil
    }
    private func voice(_ row:Review.Point)->Note? {
        let keys=row.cue.notes
        if single {return keys.count==1 ? keys.first:nil}
        let line=keys.filter{n in melody.map{n.track==$0} ?? !n.left}
        return line.count==1 ? line.first:nil
    }

    func read(_ review:Review,retry:Expression?=nil)->Expression? {
        guard review.finished,!take.acoustic,!take.interrupted,take.missed+take.wrong==0,
              !take.take.isEmpty,take.scoreOrigin != nil,
              review.points.allSatisfy({$0.hits.count==$0.cue.notes.count &&
                  $0.signed.count==$0.cue.notes.count && ($0.issue==nil || $0.issue == .pedal) &&
                  !$0.cue.notes.contains{$0.reading?.check==true}}) else {return nil}
        let rows=review.points
        guard let first=rows.first,let last=rows.last,rows.count==last.id-first.id+1 else {return nil}
        var best:Expression?,weight=0.0
        func consider(_ kind:Expression.Kind,_ target:Int,_ span:Range<Int>,_ title:String,_ cue:String,
                      _ measured:Int,_ aim:Int,_ score:Double,adjustment:Expression.Adjustment?=nil) {
            if let retry {
                guard retry.kind==kind,retry.target==target,retry.span==span else {return}
            } else if score<=weight {return}
            best=Expression(kind:kind,target:target,span:span,title:title,cue:cue,
                            measured:measured,aim:aim,previous:retry?.measured)
            if best?.reached==false {best?.adjustment=adjustment}
            weight=score
        }
        // Only a planned pedal reset at an actual change of bass (or the
        // explicit pedal lesson) can trigger a warning about old harmony.
        if manual,retry==nil,let correction=review.pedalCorrection {return correction}
        if let result=pedalFinding(review,retry:retry) {
            if result.reached,let other=review.pedalCorrection {return other}
            return result
        }
        guard review.steady,review.expressionTip==nil,
              study==nil || single || melody != nil || study == .voicing || study == .recital || study == .waltz || study == .heldBass
        else {return best}
        var line=[(id:Int,n:Note,t:Touch)](),phrases=[Int:Expression]()
        for row in rows {
            guard let n=voice(row),let t=take.touches[n.id] else {
                if single || row.cue.notes.contains(where:{!$0.left}) {line.removeAll(keepingCapacity:true)}
                continue
            }
            if let old=line.last {
                let interval=(n.start-old.n.start)/rate
                let space=(n.start-damp(old.n.end,pedal,speed:rate))/rate
                if let release=old.t.release,interval>0.15,interval<=3.5,
                   old.n.left==n.left,row.id-old.id<=4,old.n.pitch<90 {
                    let distance=t.onset-damp(release,foot)
                    let gap=Int((max(-2,min(3,distance))*1000).rounded())
                    let span=old.id..<(row.id+1)
                    let names=old.n.label+" → "+n.label
                    let connected=(old.n.end-old.n.start)/(n.start-old.n.start)
                    if space>=0.21,(n.start-old.n.end)>=0.18,connected<0.84,
                       study == nil || study == .rest || study == .echo || study == .recital {
                        let goal=Int(min(0.36,space*0.6)*1000)
                        let action=manual && foot.down(release) ? "松开 "+old.n.label+" 时一起抬踏板":"提早松开 "+old.n.label
                        consider(.breath,row.id,span,names+" 之间的休止被填满了",
                                 "听示范里那一小段安静。"+action+"，心里继续数拍，准时落下 "+n.label+"。",
                                 max(0,gap),goal,gap<goal/2 ? 3:0,
                                 adjustment:.init(old:old.n.id,next:n.id,move:.release(at:t.onset-space)))
                    } else if study != .staccato,n.pitch != old.n.pitch,connected>=0.88,space >= -0.08,space<=0.11,
                              old.n.earlyLift<0.045,abs(n.pitch-old.n.pitch)<=7,
                              old.n.finger==0 || n.finger != old.n.finger {
                        let goal=max(85,Int(space*1000)+45)
                        let physical=Int(((t.onset-release)*1000).rounded())
                        let covered=physical>goal && gap<=goal
                        let title=covered ? "踏板接住了声音，手指还可以多留一会儿":names+" 之间提前松手了"
                        let prompt=covered ? "先不踩踏板，按住 "+old.n.label+" 弹下 "+n.label+" 再松开。":
                            "听两音之间有没有断开。让 "+old.n.label+" 多留一会儿，弹下 "+n.label+" 时再松开。"
                        let overlap=PianistProfile.shared?.overlap(interval) ?? 0.024
                        let until=t.onset+min(overlap,max(0,(t.release ?? t.onset)-t.onset)/3)
                        consider(.link,row.id,span,title,prompt,physical,goal,
                                 gap>goal+70 ? 2+min(0.8,Double(gap)/1000):0,
                                 adjustment:.init(old:old.n.id,next:n.id,move:.release(at:until)))
                    }
                }
                if interval>2.2 || n.start-old.n.end>0.24 || n.left != old.n.left ||
                    (study == .recital && row.id-old.id>1) ||
                    n.start<old.n.end-0.12 {line.removeAll(keepingCapacity:true)}
            }
            line.append((row.id,n,t))
            if line.count>16 {line.removeFirst()}
            guard best==nil,line.count>=5,retry==nil || retry?.kind == .line,
                  study==nil || study == .voicing || study == .recital || study == .waltz || study == .song else {continue}
            for width in 5...line.count {
                let window=Array(line.suffix(width))
                guard let a=window.first,let b=window.last else {continue}
                var end=b.id+1
                if study == .recital,end<=last.id,rows[end-first.id].cue.notes.allSatisfy(\.left),
                   retry.map({$0.span.upperBound==end+1}) ?? (end==last.id) {end+=1}
                // A held melody note can ring past a bass attack omitted on retry.
                // Limit the distance between attacks, independent of that next cue.
                guard (rows[end-1-first.id].cue.time-rows[a.id-first.id].cue.time)/rate<=13.4 else {continue}
                let levels=window.compactMap{$0.t.velocity}
                let model=window.map{example[$0.n.id]?.velocity ?? $0.n.velocity}
                guard let arc=Swell(model,played:levels) else {continue}
                let peak=window[arc.peak],span=a.id..<end
                if let retry {
                    guard retry.target==peak.id,retry.span==span,retry.melodyIDs==window.map({$0.n.id}) else {continue}
                } else if let old=phrases[peak.id],old.melodyIDs.count>=width {continue}
                let who=peak.n.left ? "左手":"右手"
                phrases[peak.id]=Expression(kind:.line,target:peak.id,span:span,title:who+"这句的强弱很接近",
                    cue:"从 "+a.n.label+" 轻轻起步，渐强到圈出的 "+peak.n.label+"，再收轻到 "+b.n.label+"。",
                    measured:arc.measured,aim:arc.aim,previous:retry?.measured,melodyIDs:window.map{$0.n.id},shape:arc.shape)
            }
        }
        if let best {return best}
        if let retry {return phrases[retry.target]}
        return phrases.values.filter{$0.shape == .flat}.max {
            ($0.melodyIDs.count,$0.aim,-$0.target)<($1.melodyIDs.count,$1.aim,-$1.target)
        }
    }
}
