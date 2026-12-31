import Foundation

struct Phrase:Identifiable {
    let id:Int
    let span:Range<Int>
    let time:Double
    let preview:String
    let recommended:Bool
    var reinforced=false
    var scoreRange:Range<Double>?

    /// Filter after grouping so a slightly rolled chord cannot become the
    /// first note of a different phrase when switching hands. Empty phrases
    /// keep their score numbers but are skipped by the navigation controls.
    static func select(_ hand:Part,from all:[Cue],phrases:[Phrase],duration:Double)->([Cue],[Phrase]) {
        var selected=[Cue](),offsets=[0]
        for cue in all {
            let group=cue.notes.filter(hand.accepts)
            if let first=group.first {selected.append(Cue(time:first.start,notes:group))}
            offsets.append(selected.count)
        }
        let filtered=phrases.map {phrase -> Phrase in
            let span=offsets[phrase.span.lowerBound]..<offsets[phrase.span.upperBound]
            let preview=selected[span].prefix(5).compactMap{$0.notes.last?.label}.joined(separator:"  ")
            let bounds=Segment(span:phrase.span,phrase:phrase.id).bounds(all,duration:duration)
            return Phrase(id:phrase.id,span:span,time:phrase.time,preview:preview+(span.count>5 ? " …":""),
                          recommended:phrase.recommended,reinforced:phrase.reinforced,scoreRange:bounds)
        }
        return (selected,filtered)
    }

    // Require independent occurrences, not overlapping windows in one trill.
    // Use the detected register before teaching adaptations. Every note in
    // the phrase needs support, except an independently detected pickup.
    static func reinforce(_ phrases:inout [Phrase],cues:[Cue]) {
        guard cues.count>=5,cues.allSatisfy({$0.notes.count==1 && $0.notes[0].reading != nil}) else {return}
        var windows=[[Int]:[(Int,[Double])]]()
        var matched=Set<Int>()
        for i in 0...(cues.count-5) {
            let events=cues[i..<(i+5)]
            let keys=events.map{$0.notes[0].reading!.heard}
            guard Set(keys).count>=3 else {continue}
            let times=events.map{$0.time-cues[i].time}
            guard zip(times,times.dropFirst()).allSatisfy({$1-$0<=1.2}) else {continue}
            for (j,other) in windows[keys] ?? [] where j+5<=i {
                if zip(times,other).allSatisfy({abs($0-$1)<=0.06}) {
                    matched.formUnion(j..<(j+5))
                    matched.formUnion(i..<(i+5))
                }
            }
            windows[keys,default:[]].append((i,times))
        }
        for i in phrases.indices where phrases[i].span.count>=3 {
            let span=phrases[i].span
            let pickup=span.count>=5 && cues[span.lowerBound].notes[0].reading?.source == .agreement
            phrases[i].reinforced=span.allSatisfy{matched.contains($0) || ($0==span.lowerBound && pickup)}
        }
    }

    /// Keep written measure boundaries and split long measures into small
    /// practice groups. Never split a chord, even on a bar line.
    static func notated(_ cues:[Cue],bars:[Double])->[Phrase] {
        var result=[Phrase](),first=0
        for end in bars.dropFirst()+[Double.infinity] {
            while first<cues.count && cues[first].time<end-0.0001 {
                var last=first+1
                while last<cues.count && last-first<8 && cues[last].time<end-0.0001 {last+=1}
                let names=cues[first..<last].prefix(5).map{$0.notes.last!.label}.joined(separator:"  ")
                result.append(Phrase(id:result.count,span:first..<last,time:cues[first].time,
                    preview:names+(last-first>5 ? " …":""),recommended:result.isEmpty))
                first=last
            }
        }
        return result
    }
    /// Split at a rest, a large shift, or after a manageable number of attacks.
    /// The starting five notes are also an ordinary range in the same sequence.
    static func make(_ cues:[Cue],start:Double)->[Phrase] {
        guard !cues.isEmpty else {return []}
        let anchor=cues.firstIndex{$0.time>=start-0.01} ?? 0
        var list=[Phrase]()
        func append(_ span:Range<Int>) {
            guard !span.isEmpty else {return}
            let names=cues[span].prefix(5).map{$0.notes.last!.label}.joined(separator:"  ")
            list.append(Phrase(id:list.count,span:span,time:cues[span.lowerBound].time,
                               preview:names+(span.count>5 ? " …":""),recommended:span.lowerBound==anchor))
        }
        // Keep recurrences of the opening position together, even if a
        // pickup makes the old local length heuristic prefer an earlier cut.
        var interior=Set<Int>()
        if anchor+5<=cues.count {
            let model=cues[anchor..<(anchor+5)]
            for i in 0...(cues.count-5) {
                let span=cues[i..<(i+5)]
                if zip(model,span).allSatisfy({x,y in
                    x.pitches==y.pitches && abs((x.time-cues[anchor].time)-(y.time-cues[i].time))<0.11
                }) {interior.formUnion((i+1)..<(i+5))}
            }
        }
        func split(_ range:Range<Int>) {
            var begin=range.lowerBound
            while begin<range.upperBound {
                let limit=min(range.upperBound,begin+8)
                var boundary=limit, best=0.0
                for i in (begin+1)..<limit {
                    let gap=cues[i].time-cues[i-1].time
                    if gap>1.3 {boundary=i;break}
                    if interior.contains(i) {continue}
                    if i-begin<3 || range.upperBound-i<2 {continue}
                    let jump=abs(cues[i].notes.last!.pitch-cues[i-1].notes.last!.pitch)
                    let weight=gap+min(0.32,Double(jump)*0.021)-Double(abs(i-begin-5))*0.055
                    if weight>best && (weight>0.58 || range.upperBound-begin>8) {boundary=i;best=weight}
                }
                while boundary>begin+1 && interior.contains(boundary) {boundary-=1}
                append(begin..<boundary)
                begin=boundary
            }
        }
        split(0..<anchor)
        let edge=min(anchor+5,cues.count)
        append(anchor..<edge)
        split(edge..<cues.count)
        return list
    }
}

struct PhraseReturn {
    let mode:Mode,rate:Double
    var guided=false
}

enum RecitalScope:Equatable,Codable {
    case section(Range<Int>),whole,repair(Range<Int>)

    var title:String {
        switch self {
        case .section(let ids):return "连弹第 \(ids.lowerBound+1)–\(ids.upperBound) 句"
        case .whole:return "整曲背奏"
        case .repair(let ids):return "复弹第 \(ids.lowerBound+1)–\(ids.upperBound) 句"
        }
    }
}

struct Segment {
    let span:Range<Int>
    let phrase:Int?
    var drill=false
    var preservedRange:Range<Double>?
    var fewerHints=false
    var joining:Int?
    var recovering=false
    var retest=false
    var recital:RecitalScope?
    /// Start after the preceding chord and end strictly before the next attack.
    /// Leave enough real time for the last release when the phrase ends in a rest.
    func bounds(_ cues:[Cue],duration:Double)->Range<Double> {
        if let preservedRange {return preservedRange}
        let i=span.lowerBound,j=span.upperBound
        let prev=i>0 ? (cues[i-1].notes.map(\.start).max()!+0.012):0
        let next=j<cues.count ? cues[j].time-0.006:duration
        let start=max(prev,cues[i].time-0.55)
        let end=min(next,cues[j-1].notes.map(\.end).max()!+0.47)
        return start..<max(start,end)
    }
}
