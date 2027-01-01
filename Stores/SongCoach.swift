import Foundation

struct SongResume {
    let position:SongProgress.Position
    let goal:SongProgress.Goal?
    let retest:Bool
    var bass:SongProgress.Position?
    var guided=false
    var recital:RecitalScope?
    func section(_ phrase:Phrase)->Segment {
        if !retest,let offset=goal?.group,(0..<phrase.span.count).contains(offset) {
            let center=phrase.span.lowerBound+offset
            let radius=goal?.issue == .balance ? 3:1
            return Segment(span:(center-radius..<center+radius+1).clamped(to:phrase.span),phrase:phrase.id,drill:true,recovering:true)
        }
        return Segment(span:phrase.span,phrase:phrase.id,preservedRange:phrase.scoreRange,retest:retest)
    }
}

extension SongResume {
    init(_ scope:RecitalScope,rate:Double) {
        self.init(position:.init(phrase:0,hand:.both,rate:rate),goal:nil,retest:false,recital:scope)
    }
}

enum SongStep:Equatable {
    case whole,fade,recall,join(Int),next(Int),bass,duet,together
    case recital(RecitalScope,Double)
    var title:String {
        switch self {
        case .whole:return "放回整句"
        case .fade:return "少看提示"
        case .recall:return "试试背奏"
        case .join(let i):return "接到第 \(i+1) 句"
        case .next(let i):return "练第 \(i+1) 句"
        case .bass:return "试左手低音"
        case .duet:return "继续合手"
        case .together:return "双手合起来"
        case .recital(let kind,_):return kind.title
        }
    }
}

extension Lesson {
    // Compare the unarranged score before applying saved track IDs. A new
    // file at the same location may have entirely different parts.
    func prepareSongSelection(restore:Bool) {
        guard song.canPhrase else {return}
        practiceSource=PracticeBook.signature(editKey,notes:song.notes,phrases:[])
        guard restore,let saved=book.songs.first(where:{$0.selection?.score==practiceSource})?.selection,
              !saved.tracks.isEmpty,saved.tracks.isSubset(of:song.tracks.map(\.id)),
              !song.isPianoLine || saved.version == .line,
              !(song.isAudio || song.isCover) || saved.version != .original else {return}
        version=saved.version
        focus=saved.tracks
        muted.subtract(focus)
    }

    func guidedPhrase(_ phrase:Phrase,rate:Double)->SongResume {
        let line=cues[phrase.span]
        let split=line.contains(where:{$0.notes.contains(where:\.left)}) &&
            line.filter({$0.notes.contains{!$0.left}}).count>=2 && Accompaniment.clearAttacks(line)
        let position=SongProgress.Position(phrase:phrase.id,hand:split ? .right:.both,rate:rate)
        return SongResume(position:position,goal:nil,retest:false,guided:true)
    }

    // Restore before projecting to one hand. Phrase numbers are always
    // those of the complete arrangement, including rests in either hand.
    func restorePosition(at date:Date?,starting:Bool,fullSpeed:[Note]?)->SongResume? {
        guard song.canPhrase,!phrases.isEmpty else {practiceKey=nil;return nil}
        let key=PracticeBook.signature(editKey+"|"+version.rawValue,notes:fullSpeed ?? notes,phrases:phrases)
        practiceKey=key
        guard let date else {return nil}
        guard let entry=book.songs.first(where:{$0.key==key}) else {
            guard starting,allowsPhraseBass,part == .both,bookmark==nil,notebook.due(key,at:date)==nil,
                  let phrase=practiceList.first(where:{$0.recommended}) ?? practiceList.first else {return nil}
            return guidedPhrase(phrase,rate:0.5)
        }
        let (position,goal)=entry.next(at:date)
        let guided=allowsPhraseBass && entry.guided==true
        let free=goal==nil && notebook.due(key,at:date)==nil
        if free,entry.bass==nil,canRecite,let path=entry.journey,let kind=path.pending {
            let ids:Range<Int>
            switch kind {
            case .section(let range),.repair(let range):ids=range
            case .whole:ids=phrases.indices
            }
            if !ids.isEmpty,ids.clamped(to:phrases.indices)==ids {
                bookmark=ids.lowerBound
                let start=SongProgress.Position(phrase:ids.lowerBound,hand:.both,rate:path.speed)
                return SongResume(position:start,goal:nil,retest:false,guided:guided,recital:kind)
            }
        }
        guard phrases.indices.contains(position.phrase),
              cues[phrases[position.phrase].span].contains(where:{$0.notes.contains(where:position.hand.accepts)}) else {return nil}
        bookmark=position.phrase
        let bass=allowsPhraseBass && free ? entry.bass:nil
        return SongResume(position:position,goal:goal,retest:goal?.due(date)==true,bass:bass,guided:guided)
    }

    private var currentPosition:SongProgress.Position? {
        guard practiceKey != nil,song.canPhrase,route==nil,accompaniment==nil,
              let segment,let id=segment.phrase,phrases.indices.contains(id),
              !segment.drill,segment.joining==nil,segment.span==phrases[id].span,
              !segment.span.isEmpty,!original,mode != .show,(0.25...1.5).contains(rate) else {return nil}
        return SongProgress.Position(phrase:id,hand:part,rate:rate)
    }
    var phraseBalanceTarget:Int? {
        guard let key=practiceKey,let position=currentPosition,let segment,
              let entry=book.songs.first(where:{$0.key==key}),
              let goal=entry.goals.first(where:{$0.position.matches(position)}),
              goal.issue == .balance,let group=goal.group,(0..<segment.span.count).contains(group) else {return nil}
        return segment.span.lowerBound+group
    }
    func rememberPosition() {
        if let kind=segment?.recital,canRecite,mode == .memory,let key=practiceKey,(0.25...1.5).contains(rate) {
            var entry=book.songs.first{$0.key==key} ?? SongProgress(key:key,last:.init(phrase:0,hand:.both,rate:rate))
            var path=entry.journey ?? SongProgress.Journey()
            if path.pending==kind && path.speed==rate {return}
            path.pending=kind;path.speed=rate
            entry.journey=path
            if let finderSource {entry.source=finderSource}
            if let practiceSource {entry.selection = .init(score:practiceSource,version:version,tracks:focus)}
            book.save(entry,to:store)
            return
        }
        if let practice=accompaniment,practice.isPhraseBass,let id=practice.origin.segment?.phrase {
            if segment?.drill != true && route==nil {
                savePhraseBass(.init(phrase:id,hand:part,rate:rate))
            }
            return
        }
        guard let key=practiceKey,let position=currentPosition else {return}
        var entry=book.songs.first{$0.key==key} ?? SongProgress(key:key,last:position)
        if segment?.retest==true && (entry.bass != nil || entry.journey?.pending != nil) {return}
        if position != entry.last {entry.journey?.pending=nil}
        entry.last=position
        entry.guided=phraseReturn?.guided==true ? true:nil
        entry.bass=nil
        if let finderSource {entry.source=finderSource}
        if let practiceSource {
            entry.selection=SongProgress.Selection(score:practiceSource,version:version,tracks:focus)
        }
        if entry.key==book.songs.first?.key,entry.last==book.songs.first?.last,book.songs.first?.bass==nil,
           entry.guided==book.songs.first?.guided,
           entry.source==book.songs.first?.source,entry.selection==book.songs.first?.selection {return}
        book.save(entry,to:store)
    }
    func savePhraseBass(_ position:SongProgress.Position?) {
        guard let key=practiceKey,var entry=book.songs.first(where:{$0.key==key}),entry.bass != position else {return}
        if let position,let origin=accompaniment?.origin,
           position.phrase != entry.last.phrase || entry.last.hand != .right {
            entry.last = .init(phrase:position.phrase,hand:.right,rate:origin.rate)
            entry.guided=origin.returnTo?.guided==true ? true:nil
        }
        entry.bass=position
        book.save(entry,to:store)
    }
    var atDifficultSpot:String? {
        guard segment?.recovering==true,let key=practiceKey,
              let entry=book.songs.first(where:{$0.key==key}),
              let goal=entry.goals.first(where:{$0.position.phrase==segment?.phrase && $0.position.hand==part}),
              let issue=goal.issue else {return nil}
        return issue.title
    }
    // Only mark the current hand. A right-hand slip is not a left-hand
    // weakness, even when both are in the same bar.
    func reviewChoices(at date:Date)->[Int:SongResume] {
        guard let key=practiceKey,let entry=book.songs.first(where:{$0.key==key}) else {return [:]}
        var choices=[Int:SongResume]()
        for goal in entry.goals where goal.position.hand==part {
            let due=goal.due(date)
            if due || goal.issue != nil {
                choices[goal.position.phrase]=SongResume(position:goal.position,goal:goal,retest:due)
            }
        }
        return choices
    }
    func reviewPhrase(_ resume:SongResume) {
        let id=resume.position.phrase
        guard !loading,part==resume.position.hand,phrases.indices.contains(id),!phrases[id].span.isEmpty else {return}
        if segment==nil {phraseReturn=PhraseReturn(mode:mode,rate:rate)}
        begin(resume.section(phrases[id]),mode:resume.retest ? .memory:.wait,rate:resume.position.rate)
    }

    // Practice the actual last two beats and first two beats across the
    // seam. Count a chord once and never jump across a silent phrase.
    func joinSpan(_ from:Int,_ to:Int)->Range<Int>? {
        guard to==from+1,phrases.indices.contains(from),phrases.indices.contains(to) else {return nil}
        let left=phrases[from].span,right=phrases[to].span
        guard let i=left.last,let j=right.first,i+1==j else {return nil}
        let pulse=PracticeMeter(song.meter).quarters
        let boundary=song.beat(at:cues[j].time)
        let start=song.time(beat:boundary-2*pulse)
        let end=song.time(beat:boundary+2*pulse)
        guard let first=left.first(where:{cues[$0].time>=start-0.001}),
              let last=right.last(where:{cues[$0].time<end-0.001}) else {return nil}
        return first..<(last+1)
    }

    private func advanceJourney(_ entry:inout SongProgress,after id:Int,section:Bool) {
        var path=entry.journey ?? SongProgress.Journey()
        let block=SongProgress.Journey.block(id,count:phrases.count)
        path.pending=nil
        defer {entry.journey=path}
        if section {
            path.sections[block.lowerBound]=max(rate,path.sections[block.lowerBound] ?? 0)
        } else {
            path.phrases[id]=max(rate,path.phrases[id] ?? 0)
            if block.contains(id+1),path.phrases[id+1]==nil {
                songStep=joinSpan(id,id+1) == nil ? .next(id+1):.join(id+1)
                return
            }
        }
        if let remaining=path.nextBlock(after:block,count:phrases.count) {
            if let missing=remaining.first(where:{path.phrases[$0]==nil}) {
                entry.last=entry.guided==true ? guidedPhrase(phrases[missing],rate:rate).position:
                    .init(phrase:missing,hand:.both,rate:rate)
                songStep = .next(missing)
                return
            }
            path.pending = .section(remaining)
            path.speed=remaining.compactMap{path.phrases[$0]}.min() ?? rate
            songStep = .recital(.section(remaining),path.speed)
            reviewNote="两拍后开始，句与句之间别停。"
            return
        }
        path.pending = .whole
        path.speed=min(1,path.sections.values.min() ?? rate)
        songStep = .recital(.whole,path.speed)
        reviewNote="两拍后开始，试试一口气弹完整首。"
    }

    private func reviewRecital(_ kind:RecitalScope,at now:Date) {
        guard eligibleTake,let key=practiceKey,let segment,review.points.map(\.id)==Array(segment.span),
              review.steady,pedalMisses==0,
              coaching==nil,(0.25...1.5).contains(rate) else {return}
        rememberPosition()
        guard var entry=book.songs.first(where:{$0.key==key}),var path=entry.journey else {return}
        switch kind {
        case .section(let ids):
            guard let first=ids.first,phrases.indices.contains(first),
                  ids==SongProgress.Journey.block(first,count:phrases.count) else {return}
            advanceJourney(&entry,after:first,section:true)
        case .repair:
            path.pending = .whole;path.speed=rate
            entry.journey=path
            songStep = .recital(.whole,rate)
            reviewNote="从曲首再试一次，经过这里时保持同样的速度。"
        case .whole:
            path.wholeRate=max(rate,path.wholeRate ?? 0)
            path.speed=rate>=1 ? rate:min(1,rate+0.25)
            if rate>=1 {
                path.completed=now
                reviewNote=pedalMode == .manual && pedalHits>0 ? "音高、节奏和换踏都稳住了。":"双手从头到尾都跟上了原速。"
            } else {
                reviewNote=String(format:"这遍是 %g×。下一遍提速，换句时别停。",rate)
            }
            entry.journey=path
            songStep = .recital(.whole,path.speed)
        }
        book.save(entry,to:store)
    }

    func reviewSong(at now:Date) {
        if let kind=segment?.recital {
            reviewRecital(kind,at:now)
            return
        }
        guard song.canPhrase,accompaniment==nil,route==nil,!original,mode != .show,
              let segment,let id=segment.phrase,phrases.indices.contains(id),
              !results.acoustic,!results.interrupted,results.hits+results.wrong>0,
              review.points.map(\.id)==Array(segment.span),!segmentNeedsCheck else {return}
        let clean=review.steady && pedalMisses==0
        if let next=segment.joining {
            if clean {songStep = .next(next)}
            return
        }
        if segment.recovering {
            if coaching==nil && results.wrong+results.missed==0 {songStep = .whole}
            return
        }
        guard let key=practiceKey,let position=currentPosition else {return}
        rememberPosition()
        guard var entry=book.songs.first(where:{$0.key==key}) else {return}
        let previous=entry.goals.first{$0.position.matches(position)}
        if let plan=coaching,plan.step == .drill {
            _=entry.record(position,issue:plan.skill,group:plan.target-segment.span.lowerBound,recalled:false,at:now)
            book.save(entry,to:store)
            return
        }
        guard clean,coaching==nil else {return}
        if previous?.issue == .balance && !checkBalance(at:phraseBalanceTarget) {return}
        if let previous,rate+0.0001<previous.position.rate {
            reviewNote=String(format:"这次慢练已稳，复测目标仍为 %g×。",previous.position.rate)
            return
        }
        let recalled=mode == .memory
        reviewNote=entry.record(position,issue:nil,group:nil,recalled:recalled,at:now)
        if recalled,segment.retest,let path=entry.journey,let pending=path.pending {
            songStep = .recital(pending,path.speed)
            book.save(entry,to:store)
            return
        }
        if recalled,canRecite {
            advanceJourney(&entry,after:id,section:false)
            book.save(entry,to:store)
            return
        }
        book.save(entry,to:store)
        if !recalled {
            songStep=segment.fewerHints || previous?.due(now)==true ? .recall:.fade
            reviewNote=segment.fewerHints ? "这次撤掉琴键和手型，听两拍再开始。":"保留手型和色条，试着不看指号和音名。"
            return
        }
        if let practice=phraseBass(),let bass=practice.patterns[.bass]?.first,let first=practice.melody.first {
            if entry.bass?.phrase==id && entry.bass?.hand == .both {
                songStep = .duet
            } else {
                songStep = .bass
                if bass.start<first.start {reviewNote="左手先弹 \(bass.label)，听右手什么时候进来。"}
                else if bass.start>first.start {reviewNote="听右手先起，左手再接上 \(bass.label)。"}
                else {reviewNote="左手的 \(bass.label) 和右手一起落下，左手轻一点。"}
            }
        } else if part != .both,notes[notes.lowerBound(lower)..<notes.lowerBound(upper)].contains(where:{!part.accepts($0)}) {
            songStep = .together
        } else if let next=adjacentPhrase(id,forward:true) {
            songStep=joinSpan(id,next) == nil ? .next(next):.join(next)
        }
    }

    func followSongStep() {
        guard report,ready,let step=songStep,var section=segment else {return}
        switch step {
        case .recital(let kind,let speed):
            if part == .both {beginRecital(kind,rate:speed);return}
            pause();save();report=false;segment=nil
            rebuild(advancing:SongResume(kind,rate:speed))
            play()
        case .whole:if let id=section.phrase {practicePhrase(id,mode:.tempo,rate:rate)}
        case .fade,.recall:
            section.fewerHints=step == .fade
            begin(section,mode:step == .fade ? .tempo:.memory,rate:rate)
        case .join(let next):
            guard let id=section.phrase,let span=joinSpan(id,next) else {return}
            begin(Segment(span:span,phrase:id,joining:next),mode:.tempo,rate:rate)
        case .next(let next):
            guard part == .both,phraseReturn?.guided==true,allowsPhraseBass,phrases.indices.contains(next) else {
                practicePhrase(next,rate:rate);return
            }
            let resume=guidedPhrase(phrases[next],rate:rate)
            pause();save();report=false;segment=nil;bookmark=next
            rebuild(advancing:resume)
            rememberPosition();play()
        case .bass,.duet:
            guard let id=section.phrase,let practice=phraseBass() else {return}
            let saved=book.songs.first(where:{$0.key==practiceKey && $0.bass?.phrase==id})?.bass
            pause();save()
            installPhraseBass(practice,hand:step == .duet ? .both:.left,speed:saved?.rate ?? rate)
            play()
        case .together:
            guard let id=section.phrase else {return}
            changePart(.both,keepGuidance:true)
            practicePhrase(id,rate:rate)
        }
    }
}

extension PerformanceLibrary.Results {
    // Only reorder whole works on the idle shelf. The recommended
    // edition, explicit search order and Return key stay in agreement.
    mutating func prioritize(_ book:PracticeBook,at date:Date=Date(),backing:HarmonyNotebook?=nil) {
        guard !book.songs.isEmpty else {return}
        var ranks=[UInt64:Int]()
        for (i,item) in book.songs.enumerated() {
            guard let id=item.source,ranks[id]==nil else {continue}
            let due=item.next(at:date).goal?.recall != nil || backing?.due(item.key,at:date) != nil
            ranks[id]=i+(due ? 0:book.songs.count)
        }
        let sorted=groups.map {group -> (PerformanceLibrary.Group,Int) in
            let first=group.first
            let rank=first.needsDownload || first.needsAnalysis ? nil:ranks[PracticeBook.id(first.id)]
            return (group,rank ?? Int.max)
        }
        groups=sorted.sorted{$0.1<$1.1}.map(\.0)
    }
}
