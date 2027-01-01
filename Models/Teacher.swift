import Foundation

extension Review {
    private func balanceWindow(at i:Int)->[Balance]? {
        guard let target=points[i].dynamics else {return nil}
        let range=(i-3..<i+4).clamped(to:points.indices)
        let local=points[range].compactMap(\.dynamics)
        guard local.count>=3,local.contains(where:{$0.left != target.left || $0.right != target.right}) else {return nil}
        return local
    }
    func hasBalanceEvidence(at id:Int)->Bool {
        guard comparedDynamics,let i=points.firstIndex(where:{$0.id==id}) else {return false}
        return balanceWindow(at:i) != nil
    }

    mutating func compareVoices(_ take:Practice,melody:Int?,retry:Int?=nil,replacing:[Int:Int]=[:]) {
        guard steady,!take.acoustic,!take.interrupted,!take.inputLost,finished else {return}
        for i in points.indices {
            points[i].dynamics=Balance(points[i].cue,take:take,melody:melody,replacing:replacing)
        }
        comparedDynamics=false
        let limit=Balance.limit(melody:melody)
        for i in points.indices {
            guard let level=points[i].dynamics,let local=balanceWindow(at:i) else {continue}
            comparedDynamics=true
            // A single accent is only a problem when retesting that exact chord.
            guard level.difference>=limit,
                  points[i].id==retry || local.filter({$0.difference>=limit}).count*3>=local.count*2 else {continue}
            let reason=level.difference>=8 ? "左手更重，试着让伴奏轻一点":"两手力度接近，旋律还不够突出"
            points[i].flag(.balance,reason,200+level.difference)
            steady=false
        }
        if !comparedDynamics {
            for i in points.indices {points[i].dynamics=nil}
        }
        if let retry {missingBalance = !hasBalanceEvidence(at:retry)}
    }
    // The first and last few attacks have different neighbours in a short
    // drill. A suggested contour must work both alone and in the original.
    func keepsBalance(_ take:Practice,melody:Int?,span:Range<Int>,levels:[Int:Int])->Bool {
        guard let first=points.first else {return false}
        let section=(span.lowerBound-first.id)..<(span.upperBound-first.id)
        guard section.clamped(to:points.indices)==section else {return false}
        func balanced(_ bounds:Range<Int>)->Bool {
            var check=Review()
            check.finished=true;check.steady=true
            check.points=Array(points[bounds])
            check.compareVoices(take,melody:melody,replacing:levels)
            return check.steady
        }
        return balanced(section) && (section==points.indices || balanced(points.indices))
    }
    func balanceSummary(in span:Range<Int>,target:Point)->String? {
        let pairs=points.filter{span.contains($0.id)}.compactMap(\.dynamics)
        guard pairs.count>=3 else {return nil}
        let count=pairs.filter{$0.difference>=8}.count
        if count==1,let value=target.dynamics,value.difference>=8 {return "这一组的左手仍比旋律重"}
        guard count*3>=pairs.count*2 else {return "两手力度接近，旋律还不够突出"}
        if pairs.contains(where:{$0.leftLevels.count>1}) {
            return count==pairs.count ? "左手和弦比旋律重":"有 \(count) 处左手比旋律重"
        }
        return count==pairs.count ? "这 \(count) 组都是左手更重":"\(pairs.count) 组里有 \(count) 组左手更重"
    }
}

extension Coaching {
    func example(_ note:Note)->Note {
        guard skill == .balance,note.left else {return note}
        var copy=note
        copy.velocity=min(note.velocity,min(54,max(32,note.velocity-16)))
        return copy
    }
}

/// A hypothesis about observable playing, never a claim about unseen joints.
/// Use one vote per attack, even when a chord has several simultaneous notes.
struct PlayingPattern {
    enum Kind:String,Codable {case isolated,drift,offset,split,release,move,balance,contour}
    let kind:Kind
    var observation:String?
    var cue:String?
    var severity=0.0

    static func diagnose(_ line:[Review.Point],target:Review.Point,skill:TrainingSkill)->Self {
        guard let index=line.firstIndex(where:{$0.id==target.id}) else {return Self(kind:.isolated)}
        let start=max(0,min(index-7,line.count-15))
        let local=Array(line.dropFirst(start).prefix(15))
        if skill == .balance,let pair=target.dynamics {
            return Self(kind:.balance,observation:target.problems.first,
                        severity:min(1,Double(max(0,pair.difference+7))/30))
        }
        let goal=skill == .sync ? Review.syncGoal:skill == .legato ? Review.connectionGoal:Review.timingGoal
        let magnitude=Double(abs(target.measures[skill] ?? goal))/Double(goal)
        let density=Double(local.filter{$0.issue==skill}.count)/Double(max(1,local.count))
        let severity=min(1,max(0,magnitude-1)*0.45+density*0.65)
        let single=Self(kind:.isolated,severity:severity)
        func median(_ list:[Double])->Double {
            let sorted=list.sorted()
            return (sorted[sorted.count/2]+sorted[(sorted.count-1)/2])/2
        }
        if skill == .pitch || skill == .timing {
            // Compare errors at changes of position with errors elsewhere.
            // Don't infer a fingering from a MIDI note.
            var prior=[Bool:Note](),leaps=0,failed=0,other=0,small=0
            var side:Bool?
            for p in local {
                guard p.cue.notes.count==1,let n=p.cue.notes.first else {prior.removeAll();continue}
                defer {prior[n.left]=n}
                guard let old=prior[n.left] else {continue}
                if abs(n.pitch-old.pitch)>=5 {
                    leaps+=1
                    if p.issue==skill {failed+=1}
                    if target.id==p.id {side=n.left}
                } else {
                    small+=1
                    if p.issue==skill {other+=1}
                }
            }
            if let side,failed>=2,2*failed>=leaps,small>=2,failed*small>other*leaps {
                return Self(kind:.move,observation:"\(leaps) 次大跳里有 \(failed) 次没接稳",
                            cue:(side ? "左手":"右手")+"落下前一个音时，眼睛先找下一键。",severity:severity)
            }
        }
        guard skill == .sync || skill == .timing || skill == .legato else {return single}
        var rows=[(t:Double,x:Double)]()
        for p in local where p.hits.count==p.cue.notes.count {
            if skill == .timing {
                guard p.signed.count==p.hits.count,!p.signed.isEmpty,p.issue != .pitch,
                      abs(p.measures[.sync] ?? 0)<=Review.syncGoal else {continue}
                rows.append((p.cue.time,median(p.signed.values.map(Double.init))))
            } else if let v=p.measures[skill],skill != .legato || p.issue == .legato {
                rows.append((p.cue.time,Double(v)))
            }
        }
        guard rows.count>=3,let value=target.measures[skill] else {return single}
        if skill == .timing,rows.count>=5,let first=rows.first,let last=rows.last,last.t-first.t>0.45 {
            // Theil–Sen fit resists a single late chord. Reject an isolated
            // mistake or a constant device offset masquerading as a trend.
            var slopes=[Double]()
            for i in rows.indices {
                for j in rows.indices where j>i && rows[j].t>rows[i].t {
                    slopes.append((rows[j].x-rows[i].x)/(rows[j].t-rows[i].t))
                }
            }
            let slope=median(slopes),change=slope*(last.t-first.t)
            let intercept=median(rows.map{$0.x-slope*($0.t-first.t)})
            let residual=median(rows.map{abs($0.x-intercept-slope*($0.t-first.t))})
            let count=rows.filter{abs($0.x)>Double(goal) && $0.x*change>0}.count
            if abs(change)>95,residual<min(32,abs(change)*0.23),count>=2,
               abs(intercept+change)>abs(intercept)+55,Double(value)*change>0 {
                let slower=change>0
                return Self(kind:.drift,observation:(slower ? "越弹越慢":"越弹越快")+"，前后相差约 \(Int(abs(change).rounded())) ms",
                            cue:slower ? "把每拍分成两半，后半拍就准备下一个音。":"数「一、和、二、和」，后半拍数满再落键。",severity:severity)
            }
        }
        let same=rows.map(\.x).filter{abs($0)>Double(goal) && $0*Double(value)>0}
        guard same.count>=3,same.count*3>=rows.count*2 else {return single}
        let ms=Int(abs(median(same)).rounded())
        switch skill {
        case .sync:
            let side=value>0 ? "左手":"右手"
            return Self(kind:.split,observation:"\(rows.count) 组里 \(same.count) 组\(side)偏晚，约 \(ms) ms",
                        cue:side+"先贴住键面，听见拍点再让两手一起落下。",severity:severity)
        case .timing:
            let center=median(same)
            let scatter=median(rows.map{abs($0.x-center)})
            guard scatter<=35 else {return single}
            return Self(kind:.offset,observation:"\(same.count) 组都"+(value>0 ? "晚":"早")+"约 \(ms) ms，间隔较稳",
                        cue:"保持音与音的间隔，先对齐预备拍后的第一音。",severity:severity)
        case .legato:
            return Self(kind:.release,observation:"有 \(same.count) 处"+(value>0 ? "断开":"重叠")+"约 \(ms) ms",
                        cue:value>0 ? "听着旧音，让下一指接住声音再松手。":"下一指刚刚弹响，前一指就松开。",severity:severity)
        default:return single
        }
    }
}

/// Local contextual bandit. A recency-weighted beta posterior estimates the
/// chance of getting back through the ORIGINAL passage with each intervention.
/// Similar passages share evidence. A short drill cannot earn its own reward.
struct TeachingPolicy {
    enum Method:String,Codable {case focus,connect,pulse}
    struct Situation:Codable {
        let skill:TrainingSkill?
        let pattern:PlayingPattern.Kind
        let severity:Double
        let speed:Double
        let blind:Bool
        let combined:Bool
    }
    struct Trial:Codable {
        let situation:Situation
        let method:Method
    }
    struct Outcome:Codable {
        let trial:Trial
        let passed:Bool
    }
    static let key="practice.intervention.v1"
    static let phraseKey="practice.phrasing.v1"
    private let phrases:Bool
    private(set) var history:[Outcome]
    init(_ data:Data?=nil,phrases:Bool=false) {
        self.phrases=phrases
        let rows=data.flatMap{try? JSONDecoder().decode([Outcome].self,from:$0)} ?? []
        history=Array(rows.filter{Self.accepts($0.trial,phrases:phrases)}.prefix(96))
    }
    private static func accepts(_ trial:Trial,phrases:Bool)->Bool {
        let x=trial.situation
        guard (0.25...2).contains(x.speed),(0...1).contains(x.severity) else {return false}
        if phrases {return x.pattern == .contour && x.skill==nil && trial.method != .pulse}
        return x.pattern != .contour && x.skill != nil
    }
    mutating func observe(_ trial:Trial,passed:Bool,store:UserDefaults?) {
        guard Self.accepts(trial,phrases:phrases) else {return}
        history.insert(Outcome(trial:trial,passed:passed),at:0)
        if history.count>96 {history.removeLast()}
        store?.set(try? JSONEncoder().encode(history),forKey:phrases ? Self.phraseKey:Self.key)
    }
    func choose(_ x:Situation,repeated:Bool,canPulse:Bool)->Trial {
        let preferred:Method
        switch x.pattern {
        case .drift:preferred=canPulse ? .pulse:.connect
        case .offset,.release,.balance:preferred = .connect
        default:preferred = .focus
        }
        let options:[Method]=canPulse ? [.focus,.connect,.pulse]:[.focus,.connect]
        func utility(_ method:Method)->Double {
            var n=3.0,success=method==preferred ? 2.1:1.55
            for (age,row) in history.enumerated() where row.trial.method==method {
                let y=row.trial.situation
                guard y.skill==x.skill else {continue}
                let distance=abs(x.speed-y.speed)*2+abs(x.severity-y.severity)
                let weight=exp(-distance-Double(age)/42)*(x.pattern==y.pattern ? 1:0.38)
                    * (x.blind==y.blind ? 1:0.6)*(x.combined==y.combined ? 1:0.6)
                n+=weight
                if row.passed {success+=weight}
            }
            return success/n+0.10/sqrt(n)
        }
        let chosen=repeated ? Method.focus:options.max{utility($0)<utility($1)} ?? preferred
        return Trial(situation:x,method:chosen)
    }
}
