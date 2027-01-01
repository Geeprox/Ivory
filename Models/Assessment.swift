import Foundation

enum TrainingSkill:String,Codable,CaseIterable {
    case pitch,timing,sync,legato,pedal,balance
}

/// These limits are feedback goals for the built-in drills, in real milliseconds.
/// The wider recognition window determines which note a player intended.
struct Review {
    static let timingGoal=90, syncGoal=70, connectionGoal=120
    // Keep MIDI velocity separate from time offsets. Compare hands within
    // a strike, never relative to the level of the output device.
    struct Balance {
        static func limit(melody:Int?)->Int {melody==nil ? -6:8}
        let left:Int,right:Int
        let leftLevels:[Int:Int]
        var difference:Int {left-right}
        var softer:[Int:Int] {
            let scale=min(0.85,Double(max(1,right-12))/Double(left))
            return leftLevels.mapValues{max(1,Int((Double($0)*scale).rounded()))}
        }
        var softerLeft:Int {Self.median(softer)}

        private static func median(_ levels:[Int:Int])->Int {
            let sorted=levels.values.sorted()
            return (sorted[(sorted.count-1)/2]+sorted[sorted.count/2]+1)/2
        }

        init?(_ cue:Cue,take:Practice,melody:Int?=nil,replacing:[Int:Int]=[:]) {
            let notes=cue.notes
            guard (2...5).contains(notes.count),cue.pitches.count==notes.count,
                  let lead=notes.first(where:{!$0.left}),melody==nil || lead.track==melody else {return nil}
            var levels=[Int:Int]()
            var first=Double.infinity,last = -Double.infinity
            for n in notes {
                guard n.id==lead.id || (n.left && n.pitch<lead.pitch && n.track != melody),
                      n.reading?.check != true,levels[n.id]==nil,
                      let touch=take.touches[n.id],touch.onset.isFinite,
                      let played=touch.velocity,(1...127).contains(played) else {return nil}
                let level=replacing[n.id] ?? played
                guard (1...127).contains(level) else {return nil}
                levels[n.id]=level
                first=min(first,touch.onset)
                last=max(last,touch.onset)
            }
            guard last<=first+Double(Review.syncGoal)/1000,let top=levels.removeValue(forKey:lead.id) else {return nil}
            leftLevels=levels
            left=Self.median(levels)
            right=top
        }
    }
    var comparedDynamics=false
    var missingBalance=false
    struct Point:Identifiable {
        let id:Int, number:Int, cue:Cue
        var signed=[Int:Int]()
        var hits=Set<Int>()
        var heard:[Int]?
        var needsCheck:Bool {
            guard let heard else {return false}
            return heard != cue.pitches.sorted()
        }
        var keysToCheck:Set<Int> {
            guard let heard,needsCheck else {return []}
            let written=cue.pitches
            let counts=Dictionary(grouping:heard,by:{$0})
            let uncertain=written.filter{counts[$0]?.count != 1}
            // An unrelated extra sound cannot be assigned to a written key.
            return uncertain.isEmpty ? written:uncertain
        }
        var listeningTip:String {
            guard needsCheck,let heard,let first=cue.notes.first else {return ""}
            let written=cue.pitches,detected=Set(heard)
            if heard.isEmpty {
                return written.count==1 ? "先听 \(first.label)，再跟着弹一次。":"先听示范，再逐个弹出这组音。"
            }
            if detected==written,let (pitch,_)=zip(heard,heard.dropFirst()).first(where:{$0==$1}) {
                return "只弹一次 \(Keys.name(pitch))，听声音慢慢消失。"
            }
            if written.count==1 {
                guard heard.count==1,let pitch=heard.first,pitch != first.pitch else {return "单独弹 \(first.label)，和示范比一比。"}
                let side=first.pitch<pitch ? "左边":"右边"
                let distance=abs(first.pitch-pitch)==12 ? "一个八度":""
                return "\(first.label) 在 \(Keys.name(pitch)) \(side)\(distance)。"
            }
            let missing=written.subtracting(detected)
            if missing.count==1,detected.isSubset(of:written),let note=cue.notes.first(where:{missing.contains($0.pitch)}) {
                let both=note.finger>0 && cue.notes.contains{$0.finger>0 && $0.left != note.left}
                let position=note.pitch==written.min() ? "最低音":note.pitch==written.max() ? "最高音":"中间的"
                let part=both ? (note.left ? "左手的":"右手的"):position
                return "先弹\(part) \(note.label)，再把"+(written.count==2 ? "两个音":"这组音")+"合起来。"
            }
            return "跟着示范从低到高弹一遍，再合起来。"
        }
        var problems=[String]()
        var priority=0
        var issue:TrainingSkill?
        var measures=[TrainingSkill:Int]()
        var dynamics:Balance?
        private(set) var handTiming=[Bool:Int]()
        private(set) var syncPair:(left:Int,right:Int)?
        func offset(left:Bool,for skill:TrainingSkill)->Int? {
            switch skill {
            case .sync:return left ? syncPair?.left:syncPair?.right
            case .timing:return handTiming[left]
            default:return nil
            }
        }
        mutating func attack(_ ms:Int,left:Bool) {
            if let previous=handTiming[left],abs(previous)>=abs(ms) {return}
            handTiming[left]=ms
            observe(.timing,ms)
        }
        mutating func pair(_ left:Int,_ right:Int) {
            if let old=measures[.sync],abs(old)>=abs(left-right) {return}
            syncPair=(left,right)
            measures[.sync]=left-right
        }
        var notes:String {cue.notes.map(\.label).joined(separator:" + ")}
        var placement:String {
            cue.notes.map {n in
                let finger=n.finger>0 ? "\(n.finger) 指 ":""
                return (n.left ? "左手 ":"右手 ")+finger+n.label
            }.joined(separator:"    ")
        }
        var detail:String {
            if let heard {
                guard !heard.isEmpty else {return "没听清"}
                let names=heard.prefix(4).map(Keys.name).joined(separator:"、")
                return "听到 "+names+(heard.count>4 ? " 等 \(heard.count) 个音":"")
            }
            if !problems.isEmpty {return problems.joined(separator:" · ")}
            if signed.isEmpty {return hits.count==cue.notes.count ? "音高正确":"这组音还没弹完"}
            return cue.notes.map {n in
                guard let ms=signed[n.id] else {return n.label+" 待弹"}
                return n.label+" "+Review.describe(ms)
            }.joined(separator:"    ")
        }
        mutating func observe(_ skill:TrainingSkill,_ ms:Int) {
            if let old=measures[skill],abs(old)>=abs(ms) {return}
            measures[skill]=ms
        }
        mutating func flag(_ skill:TrainingSkill,_ description:String,_ rank:Int) {
            if rank>priority {
                issue=skill
                priority=rank
                problems.insert(description,at:0)
            }
            else if !problems.contains(description) {problems.append(description)}
        }
    }
    static func describe(_ ms:Int)->String {
        ms==0 ? "正拍":(ms<0 ? "早 ":"晚 ")+"\(abs(ms)) ms"
    }
    var points=[Point]()
    private(set) var pending:Int?
    var expressionTip:String?
    var pedalCorrection:Expression?
    var maxSync:Int?
    var maxGap:Int?
    var longestTransfer=0
    var finished=false
    var steady=false
    var focus:Point? {
        if let pending {return points.first{$0.id==pending}}
        if points.first?.heard != nil {return points.first(where:\.needsCheck) ?? points.first}
        return points.max{$0.priority<$1.priority}
    }
    var firstTime:Double {points.first?.cue.time ?? 0}
    var lastTime:Double {points.last?.cue.notes.map(\.end).max() ?? 0}

    init() {}
    init(_ take:Practice,cues:[Cue],section:Range<Double>,study:Study?,finished:Bool,balanceTip:Bool=true,pending:Int?=nil) {
        self.finished=finished
        let ids=cues.indices.filter{section.contains(cues[$0].time)}
        guard !ids.isEmpty else {return}
        // Attach a wrong key to the chord that was nearest in score time.
        func nearest(_ t:Double)->Int {
            var l=0,r=ids.count
            while l<r {
                let m=(l+r)/2
                if cues[ids[m]].time<t {l=m+1} else {r=m}
            }
            if l==ids.count || (l>0 && t-cues[ids[l-1]].time<cues[ids[l]].time-t) {return ids[l-1]}
            return ids[l]
        }
        let wrong=Dictionary(grouping:take.miskeys){nearest($0.time)}
        if take.acoustic {
            for i in ids {
                let cue=cues[i]
                var heard=wrong[i]?.map(\.pitch) ?? []
                for n in cue.notes where take.touches[n.id] != nil {
                    heard.append(n.pitch)
                }
                if i==pending && !finished {self.pending=i}
                guard i==self.pending || !heard.isEmpty || cue.notes.contains(where:{take.omissions.contains($0.id)}) else {continue}
                var keys=Set<Int>()
                let written=Cue(time:cue.time,notes:cue.notes.filter{keys.insert($0.pitch).inserted})
                points.append(Point(id:i,number:i-ids[0]+1,cue:written,heard:heard.sorted()))
            }
            return
        }
        let legato=study == .rightScale || study == .leftScale || study == .together || study == .leftFive || study == .rightFive
        let foot=Dictionary(grouping:take.pedalErrors){nearest($0.time)}
        var prior=[Bool:(index:Int,note:Note,touch:Touch)]()
        for i in ids {
            let cue=cues[i]
            var pt=Point(id:i,number:i-ids[0]+1,cue:cue)
            for n in cue.notes {
                if take.omissions.contains(n.id) {pt.flag(.pitch,"漏了"+(n.left ? "左手 ":"右手 ")+n.label,800)}
                guard let t=take.touches[n.id] else {continue}
                pt.hits.insert(n.id)
                guard let delta=t.delta else {continue}
                let ms=Int((delta*1000).rounded())
                pt.signed[n.id]=ms
                pt.attack(ms,left:n.left)
                if abs(ms)>Self.timingGoal {pt.flag(.timing,n.label+" "+Self.describe(ms),100+abs(ms))}
                if legato && !take.interrupted {
                    if let old=prior[n.left],old.index==i-1,let release=old.touch.release {
                        let gap=Int(((t.onset-release)*1000).rounded())
                        pt.observe(.legato,gap)
                        maxGap=max(maxGap ?? 0,abs(gap))
                        let planned=old.note.earlyLift>0 ? Int(((n.start-old.note.end)*1000/old.touch.rate).rounded()):0
                        let limit=max(Self.connectionGoal,planned)
                        longestTransfer=max(longestTransfer,planned)
                        if gap > limit || gap < -Self.connectionGoal {
                            let pair=old.note.label+" → "+n.label
                            let followsAttack=abs(ms)>Self.timingGoal && (-Self.connectionGoal...limit).contains(gap-ms)
                            let rank=followsAttack ? 90:300+min(160,abs(gap)/2)
                            let reference=gap>0 && planned>Self.connectionGoal ? "，同速示范 \(planned) ms":""
                            pt.flag(.legato,pair+(gap>0 ? " 中间断了 ":" 重叠了 ")+"\(abs(gap)) ms"+reference,rank)
                        }
                    }
                    if finished && t.release==nil {pt.flag(.legato,n.label+" 一直没松开",320)}
                    prior[n.left]=(i,n,t)
                }
            }
            if wrong[i]==nil && pt.signed.count==cue.notes.count && cue.notes.count>1 {
                let left=cue.notes.filter(\.left).compactMap{pt.signed[$0.id]}
                let right=cue.notes.filter{!$0.left}.compactMap{pt.signed[$0.id]}
                for l in left {
                    for r in right {pt.pair(l,r)}
                }
            }
            if let sync=pt.measures[.sync] {
                let difference=abs(sync)
                maxSync=max(maxSync ?? 0,difference)
                if difference>Self.syncGoal {
                    pt.flag(.sync,(sync>0 ? "左手比右手晚 ":"右手比左手晚 ")+"\(difference) ms",500+min(150,difference))
                }
            }
            if let bad=wrong[i] {
                let played=bad.filter{$0.message==nil && !cue.pitches.contains($0.pitch)}.prefix(3).map{Keys.name($0.pitch)}.joined(separator:"、")
                if !played.isEmpty {
                    let uncertain=cue.notes.contains{$0.reading?.check==true}
                    let detail:String
                    if uncertain {detail="弹了 "+played+"，练习谱为 "+pt.notes+"，请核听"}
                    else if pt.hits.count==cue.notes.count {detail="多按了 "+played+"，只弹 "+pt.notes}
                    else {detail="弹成了 "+played+"，目标是 "+pt.notes}
                    pt.flag(.pitch,detail,900+bad.count)
                }
                for event in bad {
                    if let ms=event.offsetMS,let note=cue.notes.first(where:{$0.pitch==event.pitch}) {
                        pt.attack(ms,left:note.left)
                    }
                }
                let candidates=bad.filter{$0.message != nil || cue.pitches.contains($0.pitch)}
                if let event=candidates.max(by:{abs($0.offsetMS ?? 0)<abs($1.offsetMS ?? 0)}) {
                    pt.flag(event.offsetMS == nil ? .pitch:.timing,event.message ?? (Keys.name(event.pitch)+" 额外按了一次"),860)
                }
            }
            if let bad=foot[i] {pt.flag(.pedal,bad[0].detail,700+bad.count)}
            if !pt.hits.isEmpty || pt.priority>0 {points.append(pt)}
        }
        steady=finished && !take.interrupted && take.total>0 && take.wrong==0 && take.missed==0 &&
            take.pedalErrors.isEmpty && points.count==ids.count &&
            points.allSatisfy{$0.priority==0 && $0.signed.count==$0.cue.notes.count}
        guard steady,let study else {return}
        // Durations are measured in score seconds. Free play, microphone
        // guesses and extra/missed attacks cannot establish articulation.
        func held(_ n:Note)->Double? {
            guard let touch=take.touches[n.id],let off=touch.release else {return nil}
            return (off-touch.onset)*touch.rate/max(0.001,n.end-n.start)
        }
        if study == .staccato && cues.count==8 {
            let whole=ids.count==cues.count
            guard whole || TouchDrill.allCases.contains(where:{ids.elementsEqual($0.span)}) else {return}
            let durations=ids.flatMap{cues[$0].notes}.compactMap(held)
            guard durations.count==ids.count else {return}
            if ids.first==0 && durations.prefix(4).filter({$0<0.74}).count>=2 {
                expressionTip=whole ? "前四拍靠近下一音再松手":TouchDrill.joined.guide
            } else if ids.last==7 && durations.suffix(4).filter({$0>1.85}).count>=2 {
                expressionTip=whole ? "后四拍提早松手，听见音与音之间的空隙":TouchDrill.detached.guide
            }
            return
        }
        guard ids.count==cues.count else {return}
        if study == .heldBass || study == .broken {
            let long=cues.flatMap(\.notes).filter{$0.end-$0.start>1.8}.compactMap(held)
            if long.contains(where:{$0<0.76}) {expressionTip=study == .heldBass ? "让左手低音留到第四拍":"右手长音保持到小节末"}
        } else if study == .bassMap {
            let bass=cues.flatMap(\.notes).filter(\.left).compactMap(held)
            if bass.contains(where:{$0<0.74}) {expressionTip="把低音留到第四拍，再松手换下一个根音"}
        } else if balanceTip && (study == .voicing || study == .recital || study.teachesBass) {
            let pairs=cues.compactMap{Balance($0,take:take)}.map{$0.right-$0.left}
            if pairs.count>=4,Set(pairs).count>1,pairs.sorted()[pairs.count/2]<7 {
                expressionTip="先把左手弹轻，让右手的旋律唱出来"
            }
        }
    }
}

enum Listen:String {
    case player="我的演奏",example="示范",piano="分离钢琴",focus="听这一段"
    case check="听这一组"
    case compare="对比听",takeClip="我弹的",modelClip="片段示范"
    var paired:Bool {self == .compare || self == .takeClip || self == .modelClip}
}

struct ReviewTrack {
    let events:[PerformanceEvent]
    let duration:Double
    private var lead=0.0
    func contentTime(_ progress:Double)->Double {max(0,progress*duration-lead)}
    init(scheduled:Double) {
        events=[]
        duration=scheduled+0.85
    }
    init(clip:[IvoryStep],scheduled:Bool) {
        lead=scheduled ? Double(IvoryComparisonLead)/44100:0
        duration=Double(clip.last?.frame ?? 0)/44100+0.78+lead
        events=scheduled ? []:clip.map {
            PerformanceEvent(time:Double($0.frame)/44100,pitch:$0.id<0 ? nil:Int($0.pitch),value:Int($0.velocity))
        }
    }
    init(_ source:[PerformanceEvent]) {
        let ordered=source.sorted{$0.time<$1.time}
        let offset=ordered.first?.time ?? 0
        events=ordered.map{PerformanceEvent(time:$0.time-offset,pitch:$0.pitch,value:$0.value)}
        duration=(events.last?.time ?? 0)+0.85
    }
    init?(check cue:Cue) {
        let pitches=cue.pitches.filter{(21...108).contains($0)}.sorted()
        guard !pitches.isEmpty else {return nil}
        var events=[PerformanceEvent]()
        func sound(_ pitch:Int,at start:Double,for length:Double) {
            events.append(PerformanceEvent(time:start,pitch:pitch,value:64))
            events.append(PerformanceEvent(time:start+length,pitch:pitch,value:0))
        }
        var start=0.0
        if pitches.count>1 {
            let spacing=min(0.42,3.0/Double(pitches.count))
            for pitch in pitches {
                sound(pitch,at:start,for:spacing*0.8)
                start+=spacing
            }
            start+=0.22
        }
        for pitch in pitches {sound(pitch,at:start,for:0.74)}
        self.init(events)
    }
    init(_ review:Review,pedal:PedalPlan?,rate:Double,voiced:[Int:Note]=[:],timing:PhraseClock=PhraseClock()) {
        var events=[PerformanceEvent]()
        for point in review.points {
            for key in point.cue.notes {
                let n=voiced[key.id] ?? key
                events.append(PerformanceEvent(time:timing.play(n.start)/rate,pitch:n.pitch,value:n.velocity))
                events.append(PerformanceEvent(time:timing.play(n.end)/rate,pitch:n.pitch,value:0))
            }
        }
        if let pedal {
            let start=review.firstTime,end=pedal.playback.last(where:{$0.time>=review.lastTime && $0.time<review.lastTime+1.8 && $0.level==0})?.time ?? (review.lastTime+0.36)
            let initial=pedal.level(start)
            if initial>0 {events.append(PerformanceEvent(time:timing.play(start)/rate,pitch:nil,value:initial))}
            for e in pedal.playback where e.time>start && e.time<=end {
                events.append(PerformanceEvent(time:timing.play(e.time)/rate,pitch:nil,value:e.level))
            }
            if pedal.level(end)>0 {events.append(PerformanceEvent(time:timing.play(end)/rate,pitch:nil,value:0))}
        }
        self.init(events)
    }
}
