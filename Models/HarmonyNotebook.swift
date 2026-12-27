import Foundation

/// All positions refer to the fingerprint of an exact arrangement.
struct HarmonyNotebook {
    static let key="practice.accompaniment.v1"
    enum Task:Codable,Equatable {
        case decide(Int)
        case play(start:Double,end:Double,pattern:String,hand:Part,rate:Double,generated:Bool)
        var title:String {
            switch self {
            case .decide:return "先听旋律，再弹和弦"
            case let .play(_,_,pattern,hand,rate,_):
                return String(format:"%@ · %@ · %g×",pattern,hand.rawValue,rate)
            }
        }
        var valid:Bool {
            switch self {
            case .decide(let i):return (0..<1_000_000).contains(i)
            case let .play(start,end,pattern,hand,rate,_):
                return start.isFinite && start>=0 && end.isFinite && end>start && Accompaniment.Pattern(rawValue:pattern) != nil &&
                    hand != .right && (0.25...1.5).contains(rate)
            }
        }
        func matches(_ other:Self)->Bool {
            if case let .play(t,e,p,h,_,g)=self,case let .play(u,v,q,j,_,f)=other {
                return abs(t-u)<0.002 && abs(e-v)<0.002 && p==q && h==j && g==f
            }
            return self==other
        }
    }
    struct Card:Codable {
        let source:UInt64,task:Task,last:Date,stage:Int
        var due:Date {last.addingTimeInterval(RecallSpacing.delay(stage))}
    }
    struct Entry:Codable {
        let source:UInt64,index:Int,symbol:String
    }
    struct Pages:Codable {
        var cards=[Card]()
        var edits=[Entry]()
        var studies=0
        var lastStudy:Date?
        var transferWins=0
    }
    private(set) var pages:Pages
    init(_ data:Data?=nil) {
        var saved=data.flatMap{try? JSONDecoder().decode(Pages.self,from:$0)} ?? Pages()
        saved.cards=Array(saved.cards.filter{$0.task.valid && RecallSpacing.days.indices.contains($0.stage)}.prefix(128))
        saved.edits=Array(saved.edits.filter{(0..<1_000_000).contains($0.index) && $0.symbol.count<=12}.prefix(512))
        saved.studies=min(1_000_000,max(0,saved.studies))
        saved.transferWins=min(saved.studies,max(0,saved.transferWins))
        pages=saved
    }
    func save(_ store:UserDefaults?) {
        store?.set(try? JSONEncoder().encode(pages),forKey:Self.key)
    }
    func due(_ source:UInt64?,at date:Date)->Card? {
        pages.cards.filter{$0.source==source && $0.due<=date}.min{$0.due<$1.due}
    }
    @discardableResult mutating func pass(_ task:Task,source:UInt64,at date:Date)->String? {
        guard task.valid else {return nil}
        let previous=pages.cards.first{$0.source==source && $0.task.matches(task)}
        if let previous {
            guard previous.due<=date else {return nil}
            if case .play(_,_,_,_,let speed,_)=previous.task,
               case .play(_,_,_,_,let actual,_)=task,actual<speed {return nil}
        }
        pages.cards.removeAll{$0.source==source && $0.task.matches(task)}
        let stage=previous.map{$0.stage+1} ?? 0
        if stage<RecallSpacing.days.count {
            pages.cards.insert(Card(source:source,task:task,last:date,stage:stage),at:0)
            pages.cards=Array(pages.cards.prefix(128))
        }
        return previous.map{RecallSpacing.message(after:$0.stage)} ?? "明天再试一次伴奏。"
    }
    mutating func edit(_ source:UInt64,index:Int,choice:String?) {
        pages.edits.removeAll{$0.source==source && $0.index==index}
        if let choice {
            pages.edits.insert(Entry(source:source,index:index,symbol:choice),at:0)
            pages.edits=Array(pages.edits.prefix(512))
        }
        // Changing the exercise invalidates its performance tests, not
        // the learner's separate harmony decisions or other scores.
        pages.cards.removeAll {card in
            if case .play(_,_,_,_,_,true)=card.task {return card.source==source}
            return false
        }
    }
    func apply(to guide:MelodyHarmony,source:UInt64?)->MelodyHarmony {
        let list=pages.edits.filter{$0.source==source}
        var changes=[Int:MelodyHarmony.Chord]()
        for row in list.reversed() where guide.decisions.indices.contains(row.index) {
            changes[row.index]=guide.choices.first{$0.symbol==row.symbol}
        }
        return guide.replacing(changes)
    }
    mutating func beginStudy(at date:Date)->Int {
        let n=pages.studies
        pages.studies+=1;pages.lastStudy=date
        return n
    }
    mutating func markTransfer() {pages.transferWins=min(pages.studies,pages.transferWins+1)}
}
