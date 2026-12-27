import Foundation

/// A suggestion for a second interpretation, independent of lesson grades.
/// Keep only a single comparison and the landmarks needed to test it again.
struct Expression {
    enum Kind {case line,link,breath,pedal}
    let kind:Kind
    let target:Int
    let span:Range<Int>
    let title:String
    let cue:String
    let measured:Int
    let aim:Int
    var previous:Int?

    var reached:Bool {
        switch kind {
        case .line:return measured>=aim && measured<=aim+18
        case .link:return measured<=aim && measured >= -100
        case .breath:return measured>=aim
        case .pedal:return measured<=aim
        }
    }
    var feedback:String {
        if reached {return result}
        if previous != nil {
            if kind == .line {
                if measured>aim+18 {return "这次重音有点突出"}
                return "把力度变化连成一条线"
            }
            if kind == .link && measured < -100 {return "这次两个音重叠得有点久"}
        }
        return title
    }
    var action:String {
        if reached {return "把这处变化放回原来的乐句里，再听一遍。"}
        if kind == .line && measured>aim+18 {return "保留起伏，把最响的音弹轻一点。听听它和前后两音能否连成一句。"}
        if kind == .link && measured < -100 {return "第二个音一响就松开前一个，听两音衔接处是否清楚。"}
        return cue
    }
    var change:String? {
        guard let previous else {return nil}
        let units=kind == .line ? "":" ms"
        let name:String
        switch kind {
        case .line:name="重音与两端的力度差"
        case .link:
            func length(_ value:Int)->String {value<0 ? "重叠 \(abs(value)) ms":"间隔 \(value) ms"}
            return length(previous)+"  →  "+length(measured)
        case .breath:name="句间留白"
        case .pedal:name="旧音延续"
        }
        return "\(name)  \(previous) → \(measured)\(units)"
    }
    var result:String {
        switch kind {
        case .line:return "旋律的强弱拉开了"
        case .link:return "这两个音接上了"
        case .breath:return "两句之间留出了呼吸"
        case .pedal:return "这次换踏更干净了"
        }
    }
}

struct ExpressionRetry {
    let finding:Expression
    let context:Coaching.Context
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

    init(take:Practice,pedal:PedalPlan,rate:Double,study:Study?,melody:Int?,single:Bool,
         manual:Bool,example:[Int:Note]) {
        self.take=take;self.pedal=pedal;self.rate=rate;self.study=study
        self.melody=melody;self.single=single;self.manual=manual;self.example=example
        let changes=take.take.filter{$0.pitch==nil}.sorted{$0.time<$1.time}
        var events=[PedalEvent]()
        for e in changes where (e.value>=64) != (events.last?.down ?? false) {
            events.append(PedalEvent(time:e.time,down:e.value>=64))
        }
        foot=PedalPlan(events:events)
    }
    private func damp(_ release:Double,_ plan:PedalPlan)->Double {
        guard plan.down(release) else {return release}
        let i=plan.nextIndex(release)
        return i<plan.events.count ? plan.events[i].time:.infinity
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
                      _ measured:Int,_ aim:Int,_ score:Double) {
            if let retry {
                guard retry.kind==kind,retry.target==target,retry.span==span else {return}
            } else if score<=weight {return}
            best=Expression(kind:kind,target:target,span:span,title:title,cue:cue,
                            measured:measured,aim:aim,previous:retry?.measured)
            weight=score
        }
        // Only a planned pedal reset at an actual change of bass (or the
        // explicit pedal lesson) can trigger a warning about old harmony.
        if manual,!foot.events.isEmpty {
            var previous:(Review.Point,Note)?
            for row in rows {
                guard let n=row.cue.notes.filter({$0.left || study == .change}).min(by:{$0.pitch<$1.pitch}) else {continue}
                defer {previous=(row,n)}
                guard let (old,key)=previous,n.pitch%12 != key.pitch%12,
                      row.id-old.id<=5,(n.start-key.start)/rate<5,
                      let off=take.touches[key.id]?.release,let next=take.touches[n.id],off<=next.onset+0.09,
                      pedal.down(key.end) else {continue}
                let scheduled=damp(key.end,pedal)
                guard abs(scheduled-n.start)<=0.16*rate else {continue}
                let bleed=Int((max(0,min(2,damp(off,foot)-next.onset))*1000).rounded())
                let goal=max(120,Int((scheduled-n.start)*1000/rate)+75)
                consider(.pedal,row.id,old.id..<(row.id+1),key.label+" 的余音带进了 "+n.label,
                         "听换音后旧音消失的时刻。弹下 "+n.label+"，手指先别松，抬起右踏板再踩下。",
                         bleed,goal,bleed>goal+70 ? 5:0)
            }
        }
        guard review.steady,review.expressionTip==nil,
              study==nil || single || melody != nil || study == .voicing || study == .recital || study == .waltz || study == .heldBass
        else {return best}
        var line=[(id:Int,n:Note,t:Touch)]()
        for row in rows {
            guard let n=voice(row),let t=take.touches[n.id] else {
                if single || row.cue.notes.contains(where:{!$0.left}) {line.removeAll(keepingCapacity:true)}
                continue
            }
            if let old=line.last {
                let interval=(n.start-old.n.start)/rate
                let space=(n.start-damp(old.n.end,pedal))/rate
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
                                 max(0,gap),goal,gap<goal/2 ? 3:0)
                    } else if study != .staccato,n.pitch != old.n.pitch,connected>=0.88,space >= -0.08,space<=0.11,
                              old.n.earlyLift<0.045,abs(n.pitch-old.n.pitch)<=7,
                              old.n.finger==0 || n.finger != old.n.finger {
                        let goal=max(85,Int(space*1000)+45)
                        consider(.link,row.id,span,names+" 之间提前松手了",
                                 "听两音之间有没有断开。让 "+old.n.label+" 多留一会儿，弹下 "+n.label+" 时再松开。",
                                 gap,goal,gap>goal+70 ? 2+min(0.8,Double(gap)/1000):0)
                    }
                }
                if interval>2.2 || n.start-old.n.end>0.24 || n.left != old.n.left ||
                    n.start<old.n.end-0.12 {line.removeAll(keepingCapacity:true)}
            }
            line.append((row.id,n,t))
            if line.count>7 {line.removeFirst()}
            guard line.count>=5,study==nil || study == .voicing || study == .recital || study == .waltz || study == .song else {continue}
            // Require a supported interior summit, not just the highest
            // pitch. Compare relative dynamics, irrespective of input gain.
            for width in 5...line.count {
                let window=Array(line.suffix(width))
                guard let a=window.first,let b=window.last,b.id-a.id<9,
                      (b.n.start-a.n.start)/rate<=6.6 else {continue}
                let levels=window.compactMap{$0.t.velocity}
                guard levels.count==width,Set(levels).count>1,levels.allSatisfy({(1...127).contains($0)}) else {continue}
                let model=window.map{example[$0.n.id]?.velocity ?? $0.n.velocity}
                guard let k=model.indices.max(by:{model[$0]<model[$1]}),k>0,k<width-1 else {continue}
                let rise=model[k]-max(model[0],model[width-1])
                guard rise>=6 else {continue}
                let delta=levels[k]-(levels[0]+levels[width-1])/2
                let spread=(levels.max() ?? 0)-(levels.min() ?? 0)
                let goal=min(12,max(5,rise*2/3))
                let key=window[k].n.label
                let who=window[k].n.left ? "左手":"右手"
                let strength=spread<=5 && delta<goal-1 ? 1+Double(rise+width)/100:0
                consider(.line,window[k].id,a.id..<(b.id+1),who+"这几个音几乎一样响",
                         "听第 \(k+1) 个音 "+key+"。从 "+a.n.label+" 轻轻起步，渐强到 "+key+"，再收轻到 "+b.n.label+"。",
                         delta,goal,strength)
            }
        }
        return best
    }
}
