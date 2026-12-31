import Foundation

/// A short, reversible variation on the current piano part. The melody keeps
/// its original note IDs, onset times and pitches in every comparison.
struct Accompaniment {
    enum Pattern:String,CaseIterable {
        case bass="低音",block="柱式",broken="分解",concert="演奏",written="原谱"
        var action:String {
            switch self {
            case .bass:return "弹最低音"
            case .block:return "一起轻弹"
            case .broken:return "依次弹开"
            case .concert:return "听低音，保持共同音"
            case .written:return "左手轻，听旋律"
            }
        }
        var tip:String {
            switch self {
            case .bass:return "先弹最低音，听它怎样托住旋律"
            case .block:return "几个音一起落下，左手轻一点"
            case .broken:return "把同一组音依次弹开，保持低音的拍点"
            case .concert:return "用转位衔接和弦，听低音怎样走到下一拍"
            case .written:return "回到谱上的节奏，听清右手旋律"
            }
        }
    }
    struct Origin {
        let part:Part,mode:Mode,rate:Double,time:Double,segment:Segment?
        let returnTo:PhraseReturn?
        let pedal:PedalMode,octave:Int
        let start:Double,end:Double,loop:Bool
    }
    struct Shape {
        let start:Double,end:Double
        let pitches:[Int]
        var label:String {
            let names=pitches.map(Keys.name).joined(separator:"  ")
            return HarmonyGuide.symbol(pitches).map{$0+"  ·  "+names} ?? names
        }
    }
    let origin:Origin
    let interval:Range<Double>
    let melody:[Note]
    let shapes:[Shape]
    let patterns:[Pattern:[Note]]
    private(set) var isPhraseBass=false
    var pattern=Pattern.bass
    var concert:ConcertBacking?
    func detail(at time:Double)->ConcertBacking.Position? {
        pattern == .concert ? concert?.position(at:time):nil
    }
    var guide:MelodyHarmony?
    var studyRange:Range<Double>?
    var available:[Pattern] {Pattern.allCases.filter{patterns[$0] != nil}}
    var scoreNotes:[Note] {
        var line=melody
        // A single measure needs its own attack for a note tied from the
        // preceding bar. Keep the continuous performance untouched.
        if let range=studyRange {
            for i in line.indices where line[i].start<range.lowerBound && line[i].end>range.lowerBound+0.01 {
                line[i].start=range.lowerBound
            }
        }
        return (line+(patterns[pattern] ?? [])).sorted{($0.start,$0.id)<($1.start,$1.id)}
    }
    func label(at time:Double)->String {
        guard pattern != .written,let shape=shapes.last(where:{$0.start<=time+0.04}) ?? shapes.first else {return ""}
        return pattern == .bass ? Keys.name(shape.pitches[0]):shape.label
    }

    init?(song:Score,melody line:[Note],guide:MelodyHarmony,origin:Origin,technique:Technique) {
        guard let first=line.first else {return nil}
        self.origin=origin
        interval=0..<song.duration
        self.guide=guide
        var lead=line
        if lead.contains(where:\.left) {
            for i in lead.indices {lead[i].left=false}
            Fingering.assign(&lead,edits:[:],solo:true,technique:technique)
        }
        melody=lead
        var groups=[Shape]()
        for step in guide.decisions where !step.pitches.isEmpty {
            if !step.newAttack,let prior=groups.last {
                groups[groups.count-1]=Shape(start:prior.start,end:step.window.end,pitches:prior.pitches)
            } else {
                groups.append(Shape(start:step.window.start,end:step.window.end,pitches:step.pitches))
            }
        }
        shapes=groups
        let id=(line.map(\.id).max() ?? 0)+1
        var parts=[Pattern:[Note]]()
        for pattern in [Pattern.bass,.block,.broken] {
            var part=[Note]()
            for shape in groups {
                func add(_ pitch:Int,_ t:Double,_ end:Double,_ accent:Bool) {
                    guard end-t>0.042 else {return}
                    let stop=end-min(0.045,(end-t)*0.10)
                    let level=pattern == .block ? (accent ? 46:38):(accent ? 51:42)
                    part.append(Note(id:id+part.count,track:first.track,pitch:pitch,velocity:level,
                                     start:t,end:stop,release:stop,left:true))
                }
                let keys=shape.pitches
                switch pattern {
                case .bass:add(keys[0],shape.start,shape.end,true)
                case .block:
                    for (i,pitch) in keys.enumerated() {add(pitch,shape.start,shape.end,i==0)}
                case .broken:
                    // Use notated pulse boundaries, including tempo changes.
                    let start=song.beat(at:shape.start),end=song.beat(at:shape.end)
                    let unit=guide.pulse==1.5 ? 0.5:guide.pulse
                    let count=max(1,min(12,Int(ceil((end-start)/unit-0.12))))
                    let sequence=keys.count==3 && count.isMultiple(of:4) ? [0,2,1,2]:Array(keys.indices)
                    for j in 0..<count {
                        let t=song.time(beat:start+Double(j)*unit)
                        let stop=j+1==count ? shape.end:song.time(beat:start+Double(j+1)*unit)
                        add(keys[sequence[j%sequence.count]],t,stop,j==0)
                    }
                case .written,.concert:break
                }
            }
            guard !part.isEmpty else {continue}
            if pattern != .bass,part.count<=(parts[.bass]?.count ?? 0) {continue}
            Fingering.assign(&part,edits:[:],solo:false,technique:technique)
            parts[pattern]=part
        }
        guard parts[.bass] != nil else {return nil}
        concert=ConcertBacking(shapes:groups,guide:guide,song:song,track:first.track,technique:technique,firstID:id)
        parts[.concert]=concert?.left
        patterns=parts
        pattern=concert != nil ? .concert:parts[.block] != nil ? .block:.bass
    }

    private static func groups(_ left:[Note],song:Score)->[[Note]] {
        let meter=PracticeMeter(song.meter)
        let width=Double(meter.pulses)*meter.quarters
        let bars=song.printed?.bars ?? []
        func bar(_ t:Double)->Int {
            if !bars.isEmpty {return bars.lastIndex{$0<=t+0.015} ?? 0}
            return Int(floor(song.beat(at:t+0.015)/width))
        }
        var groups=[[Note]]()
        for cue in Cue.group(left) {
            let prior=groups.last
            let separate:Bool
            if let prior,let first=prior.first {
                let tones=Set(prior.map{$0.pitch%12})
                let newBass=cue.notes.map(\.pitch).min() ?? first.pitch
                let floor=prior.map(\.pitch).min() ?? first.pitch
                let moved=newBass != floor && newBass<=floor+2
                let elapsed=song.beat(at:cue.time)-song.beat(at:first.start)
                let nextChord=cue.notes.count>1 || (moved && !tones.contains(newBass%12))
                // A broken chord often returns to its middle note on the
                // last beat. It has not established another bass.
                separate=bar(first.start) != bar(cue.time) || nextChord ||
                    (elapsed>=width*0.5-0.04 && newBass<=floor && tones.count>=2)
            } else {separate=true}
            if separate {groups.append([])}
            groups[groups.count-1]+=cue.notes
        }
        return groups
    }

    static func clearAttacks(_ cues:ArraySlice<Cue>)->Bool {
        cues.allSatisfy {cue in
            cue.pitches.count==cue.notes.count && cue.notes.allSatisfy {
                $0.reading?.check != true && (21...108).contains($0.pitch) && $0.start<$0.end
            }
        }
    }

    init?(song:Score,phrase:[Note],origin:Origin) {
        let right=phrase.filter{!$0.left}
        let left=phrase.filter(\.left)
        guard !right.isEmpty,!left.isEmpty,Self.clearAttacks(Cue.group(phrase)[...]),
              Set(phrase.map(\.id)).count==phrase.count,
              phrase.allSatisfy({$0.start>=origin.start && $0.start<origin.end}) else {return nil}
        var bass=[Note]()
        for group in Self.groups(left,song:song) {
            let pitches=group.map(\.pitch)
            guard let low=pitches.min() else {continue}
            let octave=group.count==2 && abs(pitches[1]-pitches[0])==12 &&
                song.beat(at:group[1].start)-song.beat(at:group[0].start)<0.5
            if octave || HarmonyGuide.symbol(pitches) != nil {
                bass+=group.filter{$0.pitch==low}
            } else {
                // A rising or repeated single bass can be its own line.
                // Without a clear arpeggio, only omit simultaneous notes.
                for cue in Cue.group(group) {
                    if let note=cue.notes.min(by:{$0.pitch<$1.pitch}) {bass.append(note)}
                }
            }
        }
        guard !bass.isEmpty,bass.count<left.count else {return nil}
        self.origin=origin
        interval=origin.start..<origin.end
        isPhraseBass=true
        melody=right
        shapes=bass.map{Shape(start:$0.start,end:$0.end,pitches:[$0.pitch])}
        patterns=[.bass:bass]
    }

    // Use only the actual left-hand pitches. A sparse or ambiguous figure
    // keeps its bass; do not guess missing chord members from a passing tone.
    static func figures(_ left:[Note],song:Score,until end:Double,reach:Float)->[Shape] {
        let groups=Self.groups(left,song:song)
        return groups.indices.compactMap {i in
            let group=groups[i]
            let start=group[0].start
            let stop=min(end,i+1<groups.count ? groups[i+1][0].start:end)
            guard stop-start>0.09,let bass=group.map(\.pitch).min() else {return nil}
            var seen=Set<Int>()
            var keys=group.map(\.pitch).sorted().filter {seen.insert($0%12).inserted}
            if keys.count>3 || (keys.count==3 && HarmonyGuide.symbol(keys)==nil) ||
                Keys.x(keys.last!)-Keys.x(bass)>reach-0.25 {keys=[bass]}
            // Respect written rests, including a rest before the next bar.
            let release=min(stop,(group.map(\.end).max() ?? start)+0.15)
            guard release-start>=0.09 else {return nil}
            return Shape(start:start,end:release,pitches:keys)
        }
    }

    init?(song:Score,notes:[Note],interval:Range<Double>,origin:Origin,technique:Technique) {
        guard let first=notes.first,interval.upperBound-first.start>0.09 else {return nil}
        self.origin=origin
        self.interval=interval
        let lead=notes.filter{!$0.left}
        let left=notes.filter(\.left)
        guard !lead.isEmpty,!left.isEmpty else {return nil}
        let shapes=Self.figures(left,song:song,until:interval.upperBound,reach:technique.reach.width)
        guard !shapes.isEmpty else {return nil}
        self.shapes=shapes
        melody=lead
        var parts=[Pattern:[Note]]()
        parts[.written]=left
        let track=left.first?.track ?? first.track
        let firstID=(notes.map(\.id).max() ?? 0)+1
        for pattern in [Pattern.bass,.block,.broken] {
            var line=[Note]()
            for shape in shapes {
                let keys=shape.pitches
                let broken=pattern == .broken && keys.count>1 && shape.end-shape.start>=0.16*Double(keys.count)
                let count=broken || pattern == .block ? keys.count:1
                let start=song.beat(at:shape.start),length=song.beat(at:shape.end)-start
                for j in 0..<count {
                    let onset=broken ? song.time(beat:start+length*Double(j)/Double(count)):shape.start
                    let stop=broken ? song.time(beat:start+length*Double(j+1)/Double(count)):shape.end
                    let release=stop-min(0.044,(stop-onset)*0.12)
                    let pitch=keys[j]
                    guard onset>=interval.lowerBound-0.0001,release>onset,
                          !lead.contains(where:{$0.pitch<=pitch && $0.start<release && $0.end>onset}) else {continue}
                    line.append(Note(id:firstID+line.count,track:track,pitch:pitch,velocity:j==0 ? 52:44,
                                     start:onset,end:release,release:release,left:true))
                }
            }
            guard !line.isEmpty else {continue}
            if pattern != .bass && line.count<=shapes.count {continue}
            if pattern == .block && !line.contains(where:{note in
                line.contains{$0.id != note.id && $0.start==note.start}
            }) {continue}
            Fingering.assign(&line,edits:[:],solo:false,technique:technique)
            parts[pattern]=line
        }
        guard parts[.bass]?.count==shapes.count,parts.count>1 else {return nil}
        patterns=parts
    }
}
