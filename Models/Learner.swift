import Foundation

/// Delays are relative to the last successful, unassisted retrieval.
/// Missing stage in a v1 record is the existing next-day test.
enum RecallSpacing {
    static let days=[1,3,7,21]
    static func delay(_ stage:Int?)->TimeInterval {
        Double(days[min(days.count-1,max(0,stage ?? 0))])*86400
    }
    static func advance(_ stage:Int?)->Int? {
        let i=min(days.count-1,max(0,stage ?? 0))+1
        return days.indices.contains(i) ? i:nil
    }
    static func message(after stage:Int?)->String {
        guard let next=advance(stage) else {return "四次复测通过，换一段新旋律试试。"}
        return "复测通过，\(days[next]) 天后再试。"
    }
}

struct StudyReview:Codable,Equatable {
    static let key="practice.revisit.v1"
    let lesson:Int
    let group:Int
    let skill:TrainingSkill
    let speed:Double
    var passed:Date?
    var stage:Int?

    static func decode(_ data:Data?)->[StudyReview] {
        let saved=data.flatMap{try? JSONDecoder().decode([Self].self,from:$0)} ?? []
        var seen=Set<Int>()
        return saved.filter {item in
            guard let study=Study(rawValue:item.lesson),seen.insert(item.lesson).inserted,
                  (0.25...2).contains(item.speed) else {return false}
            return (1...Cue.group(study.score.notes).count).contains(item.group)
        }
    }
    func due(_ date:Date)->Bool {
        guard let passed else {return true}
        return date.timeIntervalSince(passed)>=RecallSpacing.delay(stage)
    }
    var topic:String {"第 \(group) 组 · "+skill.title}
}

struct Learner {
    static let key="practice.skills.v1"
    struct Trace:Codable {
        let id:UInt64
        var mastery=0.5
        var lastRate:Double?
        var lastMS:Int?

        mutating func observe(correct:Bool,rate:Double,ms:Int?) {
            let slip=0.12,guess=0.20,learn=0.16
            let known=mastery*(correct ? 1-slip:slip)
            let unknown=(1-mastery)*(correct ? guess:1-guess)
            let posterior=known/(known+unknown)
            mastery=posterior+(1-posterior)*learn
            lastRate=rate;lastMS=ms
        }
    }

    private(set) var traces:[Trace]
    init(_ data:Data?=nil) {
        let saved=data.flatMap{try? JSONDecoder().decode([Trace].self,from:$0)} ?? []
        traces=Array(saved.filter{(0...1).contains($0.mastery) && ($0.lastMS ?? 0) != Int.min}.prefix(128))
    }
    func previous(_ id:UInt64)->Trace {traces.first{$0.id==id} ?? Trace(id:id)}
    mutating func save(_ trace:Trace,store:UserDefaults?) {
        traces.removeAll{$0.id==trace.id}
        traces.insert(trace,at:0)
        if traces.count>128 {traces.removeLast()}
        store?.set(try? JSONEncoder().encode(traces),forKey:Self.key)
    }
}

extension TrainingSkill {
    var title:String {
        switch self {
        case .pitch:return "找准键位"
        case .timing:return "稳住节拍"
        case .sync:return "双手一起落键"
        case .legato:return "连好两个音"
        case .balance:return "让右手旋律浮出来"
        case .pedal:return "练手脚配合"
        }
    }
    func prompt(_ ms:Int?,change:Bool,opening:Bool)->String {
        switch self {
        case .pitch:return "先找到亮起的音，再连起来弹。"
        case .balance:return "右手保持原来的力度，左手贴着键面轻轻弹。"
        case .timing:
            if opening {return "手指先就位，听两拍预备。"}
            return (ms ?? 0)>0 ? "前一音还在响时，先移到下一键。":"前一音数足拍，再落键。"
        case .sync:
            let side=(ms ?? 0)>0 ? "左手":"右手"
            return side+"先贴键，两手一起落下。"
        case .legato:
            guard let ms else {return "下一指落下时，松开前一指。"}
            return ms>0 ? "新音响起时，再松前一指。":
                "新音一响就松开前一指。"
        case .pedal:
            return change ? "按住新音，再抬脚、踩回去。":"按住琴键再踩，松手听余音。"
        }
    }
    var retryMode:Mode {
        switch self {case .pitch,.pedal:return .wait;case .timing,.sync,.legato,.balance:return .tempo}
    }
}

struct Coaching {
    struct Context {
        let section:Segment
        let wholeStudy:Bool
        let mode:Mode
        let rate:Double
    }
    enum Step {case drill,confirm,restore}
    let context:Context
    let skill:TrainingSkill
    let target:Int
    let span:Range<Int>
    let rate:Double
    let step:Step
    let prompt:String
    let evidence:String
    var diagnosis:String?
    var trial:TeachingPolicy.Trial?
    var heading:String {
        switch step {
        case .drill:return skill.title
        case .confirm:return "这段弹对了，再试一次"
        case .restore:
            if context.section.recital != nil {return "把刚才这处接回前后乐句"}
            return "短练已稳，放回"+(context.wholeStudy ? "整课":"原句")
        }
    }
    var action:String {
        switch step {
        case .drill:
            let name=trial?.method == .pulse ? "分拍练":trial?.method == .connect ? "连起来练":skill.retryMode == .wait ? "慢练":"跟拍练"
            return name+" \(span.count) 组"
        case .confirm:return "再练一遍"
        case .restore:return context.section.recital?.title ?? (context.wholeStudy ? "回到整课":"回到原句")
        }
    }
}
