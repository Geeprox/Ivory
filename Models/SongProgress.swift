import Foundation

/// Only practice positions and outcomes are persisted. The score, MIDI
/// events, audio and file names never enter this store.
struct SongProgress:Codable {
    struct Selection:Codable,Equatable {
        let score:UInt64
        let version:Arrangement
        let tracks:Set<Int>
    }
    struct Position:Codable,Equatable {
        let phrase:Int
        let hand:Part
        let rate:Double
        var valid:Bool {phrase>=0 && phrase<1_000_000 && (0.25...1.5).contains(rate)}
        func matches(_ other:Self)->Bool {phrase==other.phrase && hand==other.hand}
        var title:String {String(format:"第 %d 句 · %@ · %g×",phrase+1,hand.rawValue,rate)}
    }
    struct Goal:Codable {
        let position:Position
        var issue:TrainingSkill?
        var group:Int?
        var recall:Date?
        var stage:Int?
        func due(_ date:Date)->Bool {
            guard let recall else {return false}
            return date.timeIntervalSince(recall)>=RecallSpacing.delay(stage)
        }
    }
    struct Journey:Codable {
        var phrases=[Int:Double]()
        var sections=[Int:Double]()
        var wholeRate:Double?
        var completed:Date?
        var pending:RecitalScope?
        var speed=1.0

        static func block(_ id:Int,count:Int)->Range<Int> {
            var start=id/4*4
            if start>0 && count-start==1 {start-=4}
            return start..<(count-start<=5 ? count:start+4)
        }
        func nextBlock(after block:Range<Int>,count:Int)->Range<Int>? {
            if block.count>1,sections[block.lowerBound]==nil,block.allSatisfy({phrases[$0] != nil}) {return block}
            return stride(from:0,to:count,by:4).lazy.map{Self.block($0,count:count)}.first {
                $0.count>1 && sections[$0.lowerBound]==nil
            }
        }
    }
    let key:UInt64
    var source:UInt64?
    var selection:Selection?
    var last:Position
    var guided:Bool?
    var bass:Position?
    var goals=[Goal]()
    var journey:Journey?

    func next(at date:Date)->(position:Position,goal:Goal?) {
        if let due=goals.filter({$0.due(date)}).min(by:{
            ($0.recall ?? date).addingTimeInterval(RecallSpacing.delay($0.stage)) <
            ($1.recall ?? date).addingTimeInterval(RecallSpacing.delay($1.stage))
        }) {return (due.position,due)}
        let weak=goals.first{$0.issue != nil && $0.position.matches(last)}
        return (last,weak)
    }
    mutating func record(_ position:Position,issue:TrainingSkill?,group:Int?,recalled:Bool,at date:Date) -> String? {
        let previous=goals.first{$0.position.matches(position)}
        // A slower attempt can still help, but must not lower the test speed.
        if let previous,position.rate+0.0001<previous.position.rate {return nil}
        if let issue,let group {
            if (bass != nil || journey?.pending != nil) && previous?.due(date)==true && !position.matches(last) {
                last=position
                bass=nil
            }
            goals.removeAll{$0.position.matches(position)}
            goals.insert(Goal(position:position,issue:issue,group:group),at:0)
        } else if recalled {
            if let previous,previous.due(date) {
                goals.removeAll{$0.position.matches(position)}
                if let stage=RecallSpacing.advance(previous.stage) {
                    goals.insert(Goal(position:position,recall:date,stage:stage),at:0)
                }
                return RecallSpacing.message(after:previous.stage)
            }
            // Same-day repetitions do not postpone tomorrow's test.
            if previous?.recall != nil {return nil}
            goals.removeAll{$0.position.matches(position)}
            goals.insert(Goal(position:position,recall:date),at:0)
            return "这句已背奏，24 小时后再试一次。"
        } else if previous?.issue != nil {
            goals.removeAll{$0.position.matches(position)}
        }
        return nil
    }
}

struct PracticeBook {
    static let key="practice.songs.v1"
    private(set) var songs:[SongProgress]
    init(_ data:Data?=nil) {
        let saved=data.flatMap{try? JSONDecoder().decode([SongProgress].self,from:$0)} ?? []
        var seen=Set<UInt64>()
        songs=saved.prefix(64).compactMap {entry in
            guard entry.last.valid,seen.insert(entry.key).inserted else {return nil}
            var clean=entry
            if let bass=entry.bass,!bass.valid || bass.hand == .right || entry.last.hand != .right ||
                bass.phrase != entry.last.phrase {clean.bass=nil}
            if var path=entry.journey {
                path.phrases=path.phrases.filter{(0..<1_000_000).contains($0.key) && (0.25...1.5).contains($0.value)}
                path.sections=path.sections.filter{(0..<1_000_000).contains($0.key) && (0.25...1.5).contains($0.value)}
                if !(0.25...1.5).contains(path.speed) {path.pending=nil;path.speed=1}
                if !(0.25...1.5).contains(path.wholeRate ?? 0) {path.wholeRate=nil}
                if (path.wholeRate ?? 0)<1 {path.completed=nil}
                clean.journey=path
            }
            clean.goals=Array(entry.goals.prefix(64).filter {
                $0.position.valid && ($0.recall != nil || ($0.issue != nil && (0..<8).contains($0.group ?? -1)))
            })
            return clean
        }
    }
    mutating func save(_ entry:SongProgress,to store:UserDefaults?) {
        var entry=entry
        entry.goals=Array(entry.goals.prefix(64))
        // Changing the arrangement of a shared file must not erase goals
        // for the other arrangement. The first entry drives its finder row.
        songs.removeAll{$0.key==entry.key}
        songs.insert(entry,at:0)
        if songs.count>64 {songs.removeLast()}
        store?.set(try? JSONEncoder().encode(songs),forKey:Self.key)
    }
    static func id(_ value:String)->UInt64 {
        value.utf8.reduce(UInt64(14695981039346656037)){($0 ^ UInt64($1)) &* 1099511628211}
    }
    // The finder ID is just a hint for a row. Check the actual arranged
    // notes and phrase boundaries before restoring a hand or testing it.
    static func signature(_ scope:String,notes:[Note],phrases:[Phrase])->UInt64 {
        var key=id(scope)
        func mix(_ i:Int) {key=(key ^ UInt64(truncatingIfNeeded:i)) &* 1099511628211}
        for n in notes {
            mix(n.pitch);mix(n.left ? 1:0);mix(n.track)
            mix(Int((n.start*1000).rounded()));mix(Int((n.end*1000).rounded()))
        }
        for phrase in phrases {mix(phrase.span.upperBound)}
        return key
    }
    func entry(for id:String)->SongProgress? {
        let source=Self.id(id)
        return songs.first{$0.source==source}
    }
}
