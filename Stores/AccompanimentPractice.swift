import Foundation

extension Lesson {
    var allowsPhraseBass:Bool {
        technique.beginner && song.canPhrase && (!song.isAudio || song.isCover) &&
            hasTwoHands && version == .playable && focus==song.initialTracks
    }

    private var backingOrigin:Accompaniment.Origin {
        .init(part:part,mode:mode,rate:rate,time:time,segment:segment,
              returnTo:phraseReturn,pedal:pedalMode,octave:oct,start:lower,end:upper,loop:loop)
    }

    func phraseBass()->Accompaniment? {
        guard allowsPhraseBass,part == .right,segment?.phrase != nil,route==nil,accompaniment==nil else {return nil}
        let line=Array(notes[notes.lowerBound(lower)..<notes.lowerBound(upper)])
        return Accompaniment(song:song,phrase:line,origin:backingOrigin)
    }

    func installPhraseBass(_ practice:Accompaniment,hand:Part,speed:Double) {
        report=false;notice=nil;segment=nil
        accompaniment=practice
        mode = .wait;pedalMode = .off;part=hand;rate=speed
        prepareAccompaniment(practice)
    }

    var canLearnBacking:Bool {
        song.canPhrase && hasTwoHands && !memory && !original && route==nil && accompaniment==nil &&
            !phrases.isEmpty && !choosingEnd && (!loop || segment?.phrase != nil) &&
            segment?.drill != true && segment?.joining==nil
    }

    /// Start from the complete phrase even if the student selected just
    /// one hand. Borrow a neighbouring bar only for an isolated pickup.
    func learnBacking(retest:HarmonyNotebook.Task?=nil) {
        guard !loading,!report,route==nil,accompaniment==nil,!memory,!original,
              canLearnBacking else {return}
        guard let id=segment?.phrase ?? phraseAtPlayhead,
              phrases.indices.contains(id) else {return}
        let phrase=phrases[id]
        let span=phrase.scoreRange ?? Segment(span:phrase.span,phrase:id).bounds(cues,duration:song.duration)
        var range=segment != nil || loop ? lower..<upper:span
        if case let .play(start,stop,_,_,_,false)=retest {
            guard start>=0,stop<=song.duration+0.001,start<stop else {return}
            range=start..<stop
        }
        var line=Array(notes[notes.lowerBound(range.lowerBound)..<notes.lowerBound(range.upperBound)])
        if (!line.contains(where:\.left) || !line.contains(where:{!$0.left})) {
            let meter=PracticeMeter(song.meter)
            let width=Double(meter.pulses)*meter.quarters
            let bar=floor(song.beat(at:phrase.time)/width)*width
            let start=max(0,min(range.lowerBound,song.time(beat:bar)-0.025))
            let end=min(song.duration,max(range.upperBound,song.time(beat:bar+width*2)-0.025))
            if start<end {
                range=start..<end
                line=Array(notes[notes.lowerBound(start)..<notes.lowerBound(end)])
            }
        }
        guard let practice=Accompaniment(song:song,notes:line,interval:range,origin:backingOrigin,technique:technique)
        else {flash("这段没有可分练的伴奏，试试双手都有音的乐句。");return}
        stopExample()
        pause();save()
        accompaniment=practice
        pedalMode = .off
        if case let .play(_,_,pattern,hand,speed,false)=retest,
           let texture=Accompaniment.Pattern(rawValue:pattern),practice.available.contains(texture) {
            rate=speed
            setBacking(texture,hand:hand,activity:.memory)
        } else {
            rate=min(rate,0.75)
            setBacking(.bass,hand:.left,activity:.wait)
        }
    }

    func setBacking(_ pattern:Accompaniment.Pattern,hand:Part,activity:Mode,fromStart:Bool=false,autoplay:Bool=true) {
        guard var practice=accompaniment,practice.available.contains(pattern) else {return}
        let position=time
        if let range=practice.studyRange,hand == .right,
           !practice.melody.contains(where:{$0.end>range.lowerBound+0.01 && $0.start<range.upperBound}) {
            flash("这里右手休息，先练这段低音。");return
        }
        pause();save()
        practice.pattern=pattern
        accompaniment=practice
        report=false;notice=nil
        segment=nil;part=hand;mode=activity;original=false
        rebuild()
        if let guide=practice.guide,practice.studyRange==nil,!fromStart,position<upper-0.01 {
            let i=guide.index(at:position)
            let bar=guide.decisions[i].window.bar
            if let first=guide.decisions.first(where:{$0.window.bar==bar}) {
                time=max(0,first.window.start-0.001)
                if let pitch=targets.first(where:{$0.start>=time})?.pitch {oct=max(0,min(7,pitch/12-1))}
            }
        }
        if autoplay {play()}
    }
    func switchAccompanimentHand(_ hand:Part) {
        guard let practice=accompaniment else {return}
        if practice.isPhraseBass,hand == .right {finishBacking();return}
        setBacking(practice.pattern,hand:hand,activity:mode)
    }
    func finishBacking(restore:Bool=true,completePhrase:Bool=false) {
        guard let practice=accompaniment else {return}
        let originalPart=practice.origin
        let speed=rate
        pause();save();guessingChord=false
        if practice.isPhraseBass {savePhraseBass(nil)}
        clearHarmonyQuestion()
        report=false;route=nil;loop=false
        mode=originalPart.mode;part=originalPart.part;rate=originalPart.rate
        time=originalPart.time;pedalMode=originalPart.pedal;oct=originalPart.octave
        if restore,originalPart.loop {
            // Reinstall the original time range, never the exercise cue IDs.
            phraseReturn=originalPart.returnTo
            a=originalPart.start;b=originalPart.end;loop=true
            if completePhrase,practice.isPhraseBass,let previous=originalPart.segment {
                part = .both;mode = .wait;rate=speed;time=a
                rebuild()
                remapSegment(previous,in:practice.interval)
                rememberPosition()
                if segment != nil {play()}
                return
            }
            segment=originalPart.segment
        } else if let back=originalPart.returnTo {
            mode=back.mode;rate=back.rate
            if back.guided {part = .both}
        }
        rebuild()
    }

    var backingStep:String? {
        guard let practice=accompaniment,coaching==nil,!results.acoustic,!results.interrupted,
              let span=segment?.span,results.wrong+results.missed==0,review.points.count==span.count,segment?.drill != true,
              review.steady || (mode == .wait && cues[span].allSatisfy({$0.notes.allSatisfy{results.answered.contains($0.id)}}))
        else {return nil}
        if practice.isPhraseBass {
            guard review.finished,route==nil,span==cues.indices,review.points.map(\.id)==Array(span),
                  mode != .show,pedalMisses==0 else {return nil}
            if part == .left {return "双手合起来"}
            return mode == .wait ? "跟节拍弹":"双手弹原谱"
        }
        if part != .both {return "双手合起来"}
        if !review.steady {return "跟节拍弹"}
        if let next=practice.available.firstIndex(of:practice.pattern),next+1<practice.available.count {
            return "练"+practice.available[next+1].rawValue
        }
        return "回到乐曲"
    }
    func followBackingStep() {
        guard let practice=accompaniment,backingStep != nil else {return}
        if part != .both {setBacking(practice.pattern,hand:.both,activity:.wait)}
        else if !review.steady || mode == .wait {retry(.tempo)}
        else if practice.isPhraseBass {finishBacking(completePhrase:true)}
        else if let current=practice.available.firstIndex(of:practice.pattern),current+1<practice.available.count {
            setBacking(practice.available[current+1],hand:.left,activity:.wait)
        } else {finishBacking()}
    }
}
