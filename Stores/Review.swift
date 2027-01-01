import Foundation
import QuartzCore

extension Lesson {
    var playablePhrases:[Phrase] {part == .both ? phrases:phrases.filter{!$0.span.isEmpty}}
    var offersSelection:Bool {playablePhrases.contains{$0.reinforced} && playablePhrases.contains{!$0.reinforced}}
    var practiceList:[Phrase] {
        preferRepeated && offersSelection ? playablePhrases.filter(\.reinforced):playablePhrases
    }
    // The direct action follows the playhead, including phrases outside
    // the optional highlights list. Opening the list alone changes nothing.
    var phraseAtPlayhead:Int? {
        let list=playablePhrases
        return (list.last{$0.time<=time+0.0001} ?? list.first)?.id
    }
    func choosePhrase(_ id:Int) {
        guard !loading,phrases.indices.contains(id),!phrases[id].span.isEmpty else {return}
        let navigating=segment?.phrase != nil
        if preferRepeated && offersSelection && !phrases[id].reinforced {preferRepeated=false}
        if !navigating {phraseReturn=PhraseReturn(mode:mode,rate:rate)}
        practicePhrase(id,mode:navigating ? mode:.wait,rate:navigating ? rate:min(rate,0.5))
    }
    func adjacentPhrase(_ id:Int,forward:Bool)->Int? {
        let list=practiceList
        return forward ? list.first{$0.id>id}?.id:list.last{$0.id<id}?.id
    }
    var segmentNeedsCheck:Bool {
        guard let active=segment?.span,active.upperBound<=cues.count else {return false}
        return cues[active].contains{$0.notes.contains{$0.reading?.check==true}}
    }
    var segmentName:String? {
        if let route {return "分步练习 · "+route.current.rawValue}
        guard let segment else {return nil}
        if let accompaniment {return "左手伴奏 · "+accompaniment.pattern.rawValue}
        if let recital=segment.recital {
            if recital == .whole && !isRecital {return "整曲 · "+part.rawValue}
            return recital.title
        }
        if let next=segment.joining,let previous=segment.phrase {return "第 \(previous+1)–\(next+1) 句衔接"}
        if segment.recovering,let i=segment.phrase {return "第 \(i+1) 句 · 难点"}
        if segment.retest,let i=segment.phrase {return "第 \(i+1) 句 · 复测"}
        if let exercise {return exercise.skill.title+" · \(exercise.span.count) 组"}
        if let touchDrill {return touchDrill.rawValue+"练习"}
        if let retry=expressionRetry {return retry.finding.kind == .line ? "力度练习":"乐句练习"}
        if segment.drill {return "分段慢练"}
        if let i=segment.phrase {
            if preferRepeated && offersSelection,let rank=practiceList.firstIndex(where:{$0.id==i}) {
                return "精选 \(rank+1) / \(practiceList.count)"
            }
            return "第 \(i+1) 句 / \(phrases.count)"
        }
        return "五音练习"
    }

    var checksVoiceBalance:Bool {
        guard route==nil,part == .both,!original else {return false}
        if song.melodyTrack != nil {return true}
        if let accompaniment {
            return !accompaniment.melody.isEmpty && Cue.group(accompaniment.melody).allSatisfy {
                $0.notes.count==1 && $0.notes[0].reading?.check != true
            }
        }
        switch song.study {
        case .voicing,.waltz,.chordColor,.passingTone:return true
        case .bassPattern:return bassStudy?.pattern == .block
        default:return false
        }
    }
    private func balanceTarget(at date:Date)->Int? {
        if let plan=exercise ?? transferAttempt {return plan.skill == .balance ? plan.target:nil}
        if let study=song.study,segment==nil,!loop,
           let item=nextReview(at:date,for:study),item.skill == .balance,rate>=item.speed {
            return item.group-1
        }
        return phraseBalanceTarget
    }
    func assess(finished:Bool,at date:Date=Date(),pending:Int?=nil) {
        guard !review.finished else {return}
        let compare=checksVoiceBalance
        review=Review(results,cues:cues,section:lower..<upper,study:song.study,finished:finished,
                      balanceTip:!compare,pending:pending)
        if song.study?.usesPedal == true && route==nil {
            let expected=max(0,pedalPlan.nextIndex(upper.nextDown)-firstPedalAction(lower))
            if pedalMode != .manual || pedalMisses>0 || pedalHits != expected {review.steady=false}
            // The hit counter checks each edge separately. Two on-time
            // edges can still leave the damper open across the new attack.
            if finished,directPedal,mode == .tempo || mode == .memory,
               song.study == .change || song.study == .recital,
               let finding=expressionReader.pedalFinding(review) {
                review.pedalCorrection=finding
                review.steady=false
            }
        }
        if finished {
            if compare {
                let target=balanceTarget(at:date)
                review.compareVoices(results,melody:song.melodyTrack,retry:target)
            }
            recordEvidence(at:date)
            recordBacking(at:date)
            planPractice(at:date)
            finishFirstTake(at:date)
            reviewSong(at:date)
            finishComparison()
        }
        markRoute(finished)
    }
    var hasPracticeRecord:Bool {
        listeningHelp != nil || !sessions.isEmpty || results.total>0 || !review.points.isEmpty || pedalHits+pedalMisses>0
    }
    func openReport() {
        guard !report else {return}
        let pending=listeningHelp ?? review.pending
        pause();save()
        if !review.finished && (pending != nil || results.total>0 || pedalHits+pedalMisses>0) {
            assess(finished:false,pending:pending)
        }
        report=true
    }
    func hearWaitingGroup() {
        guard listeningHelp != nil else {return}
        openReport()
        listen(.check)
    }
    func resumeWaitingGroup() {
        guard report,review.pending != nil,mode == .wait,review.focus?.cue.time==time else {return}
        stopReplay()
        report=false
        play()
    }
    func stopReplay() {
        guard let listening else {return}
        if listening == .piano {isolatedPlayer?.pause()}
        self.listening=nil
        hearingExample=false
        audio.silence()
        replayProgress=0;replayCursor=0
        playbackTrack=ReviewTrack([])
    }
    func listen(_ kind:Listen,point:Review.Point?=nil) {
        let old=listening
        stopReplay()
        guard ready,old != kind,report,!playing,!review.points.isEmpty else {return}
        if kind == .check {
            guard results.acoustic,let selected=point ?? review.focus,selected.heard != nil,
                  let current=review.points.first(where:{$0.id==selected.id}),
                  current.heard==selected.heard,current.cue.time==selected.cue.time,current.cue.pitches==selected.cue.pitches,
                  let track=ReviewTrack(check:current.cue) else {return}
            playbackTrack=track
        } else if kind.paired {
            guard let comparison else {return}
            hearingExample=kind == .modelClip
            startClip(hearingExample ? comparison.model:comparison.player)
        } else if kind == .piano {
            guard let isolatedPlayer else {return}
            isolatedPlayer.currentTime=max(0,review.firstTime-0.12)
            isolatedPlayer.rate=Float(max(0.5,rate))
            guard isolatedPlayer.play() else {return}
        } else if kind == .focus {
            guard let plan=coaching else {return}
            let line=cues[plan.span].flatMap(\.notes).map{plan.example($0)}
            let start=cues[plan.span.lowerBound].time
            let end=Segment(span:plan.span,phrase:nil).bounds(cues,duration:song.duration).upperBound
            let damper=pedalMode == .off ? PedalPlan():phrasePedal(line,until:end)
            let steps=Grand.sequence(line,plan:damper,from:start,within:start..<end)
            guard let last=steps.last else {return}
            if audio.schedule(steps,rate:plan.rate,automatic:true) {
                playbackTrack=ReviewTrack(scheduled:Double(last.frame)/44100/plan.rate)
            } else {
                playbackTrack=ReviewTrack(steps.map{
                    PerformanceEvent(time:Double($0.frame)/44100/plan.rate,pitch:$0.id<0 ? nil:Int($0.pitch),value:Int($0.velocity))
                })
            }
        } else {
            playbackTrack=kind == .player ? ReviewTrack(results.take):
                ReviewTrack(review,pedal:pedalMode == .off ? nil:pedalPlan,rate:rate,
                            voiced:voiced,timing:demonstrationClock)
            guard !playbackTrack.events.isEmpty else {return}
        }
        listening=kind;replayStart=CACurrentMediaTime()
        advanceReview(replayStart)
    }
    func advanceReview(_ now:Double) {
        guard report else {stopReplay();return}
        if listening == .piano,let player=isolatedPlayer {
            let end=min(upper,review.lastTime+0.25)
            if !player.isPlaying || player.currentTime>=end {stopReplay();return}
            replayProgress=max(0,(player.currentTime-review.firstTime+0.12)/max(0.12,end-review.firstTime+0.12))
            return
        }
        let elapsed=now-replayStart
        while replayCursor<playbackTrack.events.count {
            let event=playbackTrack.events[replayCursor]
            guard event.time<=elapsed else {break}
            if let p=event.pitch {audio.play(p,velocity:event.value)}
            else {audio.pedal(event.value)}
            replayCursor+=1
        }
        if elapsed>=playbackTrack.duration {
            if listening == .compare,!hearingExample,let comparison {
                hearingExample=true
                startClip(comparison.model)
                replayStart=now
                advanceReview(now)
            } else {stopReplay()}
        }
        else {replayProgress=elapsed/playbackTrack.duration}
    }

    private func startClip(_ clip:PerformancePair.Clip) {
        // Finish the first release before resetting the voices. A stale CC64
        // or a very long sample tail must not colour the second interpretation.
        replayCursor=0;replayProgress=0
        let scheduled=audio.scheduleComparison(clip.steps)
        playbackTrack=ReviewTrack(clip:clip.steps,scheduled:scheduled)
    }

    func exitSegment() {
        if accompaniment != nil {finishBacking();return}
        if route != nil {leaveRoute();return}
        let restore=phraseReturn
        let restartStudy=touchDrill != nil
        pause();save();loop=false;report=false
        if restartStudy {time=0}
        if let restore {
            mode=restore.mode;rate=restore.rate
            if restore.guided {part = .both}
        }
        rebuild()
    }
    func firstPhrase() {
        if !song.isAudio || song.isCover,let first=practiceList.first(where:{$0.recommended}) ?? practiceList.first {practicePhrase(first.id);return}
        route=nil
        pause();save()
        notice=nil;original=false;mode = .wait;version=song.isPianoLine ? .line:.playable;part = .both
        focus=song.initialTracks;muted=[]
        framing=nil
        rebuild()
        if let p=practiceList.first(where:{$0.recommended}) ?? practiceList.first(where:{$0.span.count==5}) ?? practiceList.first {practicePhrase(p.id)}
        else if !cues.isEmpty {begin(Segment(span:0..<min(5,cues.count),phrase:nil),mode:.wait,rate:0.5)}
    }
    func practicePhrase(_ index:Int,mode:Mode = .wait,rate:Double=0.5) {
        guard phrases.indices.contains(index),!phrases[index].span.isEmpty else {return}
        route=nil
        let phrase=phrases[index]
        if part == .both {
            bookmark=index
            store?.set(index,forKey:"phrase."+editKey)
        }
        begin(Segment(span:phrase.span,phrase:index,preservedRange:phrase.scoreRange),mode:mode,rate:rate)
        rememberPosition()
    }
    func practiceAround(_ point:Review.Point) {
        guard cues.indices.contains(point.id) else {return}
        let boundaries=segment?.span ?? 0..<cues.count
        let start=max(boundaries.lowerBound,point.id-2)
        let end=min(boundaries.upperBound,point.id+3)
        guard start<end else {return}
        let span=song.study?.usesPedal==true ? boundaries:start..<end
        let retry=point.issue?.retryMode ?? .wait
        begin(Segment(span:span,phrase:segment?.phrase,drill:true),mode:retry,rate:min(0.5,rate))
    }
    func begin(_ segment:Segment,mode:Mode,rate:Double,keepTail:Bool=false) {
        guard !segment.span.isEmpty,segment.span.upperBound<=cues.count else {return}
        route=nil
        pause(finishing:keepTail);save();report=false;notice=nil;original=false
        position(segment,mode:mode,rate:rate)
        rebuild(keepTail:keepTail);play(keepTail:keepTail)
    }

    var canRecite:Bool {
        song.canPhrase && route==nil && testItem==nil && accompaniment==nil && part == .both &&
        hasTwoHands && (version == .original || version == .playable) && !phrases.isEmpty &&
        !notes.contains{$0.reading?.check==true}
    }

    func recitalSegment(_ kind:RecitalScope)->Segment? {
        guard canRecite else {return nil}
        switch kind {
        case .whole:
            return Segment(span:cues.indices,phrase:nil,preservedRange:0..<song.duration,recital:kind)
        case .section(let ids),.repair(let ids):
            guard let first=ids.first,let last=ids.last,phrases.indices.contains(first),phrases.indices.contains(last) else {return nil}
            let span=phrases[first].span.lowerBound..<phrases[last].span.upperBound
            return Segment(span:span,phrase:nil,recital:kind)
        }
    }

    func beginRecital(_ kind:RecitalScope,rate:Double) {
        guard let section=recitalSegment(kind) else {return}
        if segment==nil {phraseReturn=PhraseReturn(mode:mode,rate:self.rate)}
        begin(section,mode:.memory,rate:rate)
    }

    // The finder already has a fresh set of cues. Pick the phrase in that
    // same pass so the hands, backing and pedals are prepared only once.
    func positionForPractice(_ resume:SongResume?=nil) {
        if let resume {
            let phrase=phrases[resume.position.phrase]
            if !phrase.reinforced {preferRepeated=false}
            phraseReturn=PhraseReturn(mode:.show,rate:rate,guided:resume.guided)
            if let recital=resume.recital,let section=recitalSegment(recital) {
                position(section,mode:.memory,rate:resume.position.rate)
                return
            }
            let selection=resume.section(phrase)
            position(selection,mode:resume.retest ? .memory:.wait,rate:resume.position.rate)
            if !resume.retest {time=cues[selection.span.lowerBound].time}
            return
        }
        guard let phrase=practiceList.first(where:{$0.id==bookmark}) ??
                practiceList.first(where:{$0.recommended}) ?? practiceList.first else {return}
        phraseReturn=PhraseReturn(mode:.show,rate:rate)
        position(Segment(span:phrase.span,phrase:phrase.id),mode:.wait,rate:0.5)
        // Start at the attack. A key played immediately after the sheet
        // closes must count, even if there is a long rest before the phrase.
        time=phrase.time
    }
    private func position(_ segment:Segment,mode:Mode,rate:Double) {
        self.mode=mode;self.rate=rate;self.segment=segment
        let fullPedalLesson=song.study?.usesPedal==true && segment.span==cues.indices
        let range=fullPedalLesson ? 0..<song.duration:segment.bounds(cues,duration:song.duration)
        a=range.lowerBound;b=range.upperBound;time=a;loop=true
        if let study=song.study,study.usesPedal {pedalMode=mode == .show ? .auto:.manual}
        if song.study==nil,let pitch=cues[segment.span.lowerBound].notes.first?.pitch {
            oct=max(0,min(7,pitch/12-1))
        }
    }
    func retry(_ mode:Mode,speed:Double?=nil) {
        let speed=speed ?? rate
        if let segment {begin(segment,mode:mode,rate:speed)}
        else if song.study != nil && !loop && part == .both {
            rate=speed;studyRun(mode)
        } else {
            let span=cues.indices.filter{(lower..<upper).contains(cues[$0].time)}
            if let first=span.first,let last=span.last {
                begin(Segment(span:first..<(last+1),phrase:nil,drill:true),mode:mode,rate:speed)
            }
        }
    }
}
