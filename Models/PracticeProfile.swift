import Foundation

/// Evidence from completed attempts, never an event log. A task can
/// contribute to several skills, at most once to each skill per take.
struct PracticeProfile {
    static let key="practice.evidence.v1"
    enum Skill:String,Codable,CaseIterable {
        case keys,timing,reading,coordination,touch,harmony,pedal,balance
        var title:String {
            switch self {
            case .keys:return "找键"
            case .timing:return "节拍"
            case .reading:return "读谱"
            case .coordination:return "双手同步"
            case .touch:return "触键"
            case .balance:return "声部平衡"
            case .harmony:return "左手伴奏"
            case .pedal:return "换踏板"
            }
        }
        var lessons:[Study] {
            switch self {
            case .keys:return [.rightFive,.leftFive,.steps]
            case .timing:return [.pulse,.rest,.offbeat]
            case .reading:return [.steps,.intervals]
            case .coordination:return [.alternating,.together,.counterpoint]
            case .touch:return [.rightFive,.staccato,.voicing]
            case .balance:return [.voicing]
            case .harmony:return [.triads,.bassMap,.harmonize]
            case .pedal:return [.pedal,.change]
            }
        }
        init(_ issue:TrainingSkill) {
            switch issue {
            case .pitch:self = .keys
            case .sync:self = .coordination
            case .timing:self = .timing
            case .legato:self = .touch
            case .balance:self = .balance
            case .pedal:self = .pedal
            }
        }
    }
    struct Evidence:Codable {
        let date:Date,source:UInt64,skill:Skill,passed:Bool
        // Signed error direction only. No notes, file names or audio.
        let sign:Int
        let independent:Bool
    }
    private(set) var history:[Evidence]
    init(_ data:Data?=nil) {
        let rows=data.flatMap{try? JSONDecoder().decode([Evidence].self,from:$0)} ?? []
        history=Array(rows.filter{(-1...1).contains($0.sign)}.prefix(256))
    }
    mutating func observe(_ skill:Skill,pass:Bool,source:UInt64,at date:Date,
                          error:Int?=nil,independent:Bool=false) {
        history.insert(Evidence(date:date,source:source,skill:skill,passed:pass,
                                sign:(error ?? 0).signum(),independent:independent),at:0)
        if history.count>256 {history.removeLast()}
    }
    func save(_ store:UserDefaults?) {
        store?.set(try? JSONEncoder().encode(history),forKey:Self.key)
    }
    private func recent(_ skill:Skill,at date:Date)->[Evidence] {
        Array(history.lazy.filter {
            $0.skill==skill && (0...42*86400.0).contains(date.timeIntervalSince($0.date))
        }.prefix(10))
    }
    // Two different scores must exhibit the same directional problem.
    // Only the latest observation on each score counts.
    func recurring(_ skill:Skill,at date:Date)->String? {
        let line=recent(skill,at:date)
        guard let current=line.first,!current.passed else {return nil}
        var seen=Set<UInt64>()
        let count=line.filter {row in
            seen.insert(row.source).inserted && !row.passed && row.sign==current.sign
        }.count
        guard count>=2 else {return nil}
        let description:String
        switch (skill,current.sign) {
        case (.coordination,1):description="左手偏晚"
        case (.coordination,-1):description="右手偏晚"
        case (.timing,1):description="落键偏晚"
        case (.timing,-1):description="抢拍"
        case (.touch,1):description="连奏有空隙"
        case (.touch,-1):description="连奏重叠"
        default:description=skill.title+"容易出错"
        }
        return "近期 \(count) 首曲子里都出现过"+description
    }
    func focus(at date:Date)->Skill? {
        var best:Skill?,priority=0.0
        for skill in Skill.allCases {
            let line=recent(skill,at:date)
            guard line.filter({!$0.passed}).count>=2 else {continue}
            // A successful independent test is stronger evidence than a
            // guided repetition. Move on after two successes today.
            let today=line.prefix{Calendar.current.isDate($0.date,inSameDayAs:date)}
            guard today.count<4 && !today.prefix(2).contains(where:{$0.passed && $0.independent}) &&
                !(today.count>=2 && today.prefix(2).allSatisfy(\.passed)) else {continue}
            var weight=recurring(skill,at:date)==nil ? 0.0:0.8
            for (i,row) in line.enumerated() {
                weight += pow(0.78,Double(i))*(row.passed ? (row.independent ? -1.5:-0.65):1.0)
            }
            if weight>priority {best=skill;priority=weight}
        }
        return best
    }
}
