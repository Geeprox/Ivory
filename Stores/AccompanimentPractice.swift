import Foundation

extension Lesson {
    var canLearnBacking:Bool {
        song.canPhrase && hasTwoHands && !memory && !original && route==nil && accompaniment==nil &&
            !phrases.isEmpty && !choosingEnd && (!loop || segment?.phrase != nil) &&
            segment?.drill != true && segment?.joining==nil
    }

    /// Start from the complete phrase even if the student selected just
    /// one hand. Borrow a neighbouring bar only for an isolated pickup.
    func learnBacking(chord:MajorHarmony?=nil) {
        guard !loading,!report,route==nil,accompaniment==nil,!memory,!original,
              chord != nil || canLearnBacking,let id=segment?.phrase ?? phraseAtPlayhead,
              phrases.indices.contains(id) else {return}
        let phrase=phrases[id]
        let span=phrase.scoreRange ?? Segment(span:phrase.span,phrase:id).bounds(cues,duration:song.duration)
        var range=segment != nil || loop ? lower..<upper:span
        var line=Array(notes[notes.lowerBound(range.lowerBound)..<notes.lowerBound(range.upperBound)])
        if chord==nil && (!line.contains(where:\.left) || !line.contains(where:{!$0.left})) {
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
        let origin=Accompaniment.Origin(part:part,mode:mode,rate:rate,time:time,segment:segment,
                                        returnTo:phraseReturn,pedal:pedalMode,octave:oct,start:lower,end:upper,loop:loop)
        guard let practice=Accompaniment(song:song,notes:line,interval:range,chord:chord,origin:origin,technique:technique)
        else {flash(chord==nil ? "这段没有可分练的伴奏，试试双手都有音的乐句。":"这个和弦与旋律重叠，换一个低音试试。");return}
        stopExample()
        pause();save()
        accompaniment=practice
        pedalMode = .off
        rate=min(rate,0.75)
        setBacking(.bass,hand:.left,activity:.wait)
    }

    func setBacking(_ pattern:Accompaniment.Pattern,hand:Part,activity:Mode) {
        guard var practice=accompaniment,practice.available.contains(pattern) else {return}
        pause();save()
        practice.pattern=pattern
        accompaniment=practice
        report=false;notice=nil
        segment=nil;part=hand;mode=activity;original=false
        rebuild()
        play()
    }
    func switchAccompanimentHand(_ hand:Part) {
        guard let practice=accompaniment else {return}
        setBacking(practice.pattern,hand:hand,activity:mode)
    }
    func finishBacking(restore:Bool=true) {
        guard let originalPart=accompaniment?.origin else {return}
        pause();save()
        report=false;route=nil;loop=false
        mode=originalPart.mode;part=originalPart.part;rate=originalPart.rate
        time=originalPart.time;pedalMode=originalPart.pedal;oct=originalPart.octave
        if restore,originalPart.loop {
            // Reinstall the original time range, never the exercise cue IDs.
            segment=originalPart.segment;phraseReturn=originalPart.returnTo
            a=originalPart.start;b=originalPart.end;loop=true
        } else if let back=originalPart.returnTo {
            mode=back.mode;rate=back.rate
        }
        rebuild()
    }

    var backingStep:String? {
        guard let practice=accompaniment,coaching==nil,!results.acoustic,!results.interrupted,
              results.wrong+results.missed==0,review.points.count==cues.count,segment?.drill != true,
              review.steady || (mode == .wait && cues.allSatisfy({$0.notes.allSatisfy{results.answered.contains($0.id)}}))
        else {return nil}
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
        else if !review.steady {retry(.tempo)}
        else if let current=practice.available.firstIndex(of:practice.pattern),current+1<practice.available.count {
            setBacking(practice.available[current+1],hand:.left,activity:.wait)
        } else {finishBacking()}
    }
}
