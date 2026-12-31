import Foundation

extension Lesson {
    // Guided phrases also use the playback bounds, but have their own
    // completion and exit rules. Never start a second loop over one.
    var canSetLoop:Bool {segment==nil && !loading && !earPreview && barPreview==nil && song.duration>0.15}
    var loopAction:String {
        if choosingEnd {return "取消选段"}
        if loop {return "关闭循环"}
        return song.time(beat:8*PracticeMeter(song.meter).quarters)>=song.duration ? "循环全部":"从当前小节循环 8 拍"
    }
    func loopBounds(_ start:Double,_ end:Double)->Range<Double> {
        let first=max(0,min(start,song.duration-0.15))
        return first..<min(song.duration,max(first+0.15,end))
    }
    func beatRange(_ beats:Int)->Range<Double> {
        let meter=PracticeMeter(song.meter)
        let bar=Double(meter.pulses)*meter.quarters
        let length=Double(beats)*meter.quarters
        if song.time(beat:8*meter.quarters)>=song.duration {return 0..<song.duration}
        // Keep the same bar when changing length during playback. Allow
        // for the short pickup before each first attack.
        let anchor=loop ? a:time
        let beat=song.beat(at:min(max(0,song.duration-0.15),anchor+0.042))
        let base=max(0,floor((beat+0.00001)/bar)*bar)
        return loopBounds(song.time(beat:base)-0.042,song.time(beat:base+length)-0.042)
    }
    func section(_ beats:Int=8) {
        guard canSetLoop else {return}
        let span=beatRange(beats)
        range(span.lowerBound,span.upperBound)
    }
    func loopButton() {
        guard canSetLoop else {return}
        if loop || choosingEnd {cancelLoop()} else {section()}
    }
    func markLoopStart() {
        guard canSetLoop else {return}
        let start=time
        cancelLoop()
        a=loopBounds(start,song.duration).lowerBound
        choosingEnd=true
    }
    var canMarkLoopEnd:Bool {canSetLoop && (choosingEnd || loop) && time>=a+0.15}
    func markLoopEnd() {
        guard canMarkLoopEnd else {return}
        range(a,time)
    }
}

extension Lesson {
    // Preserve the musical time range. Indexes from the two-hand cue list
    // cannot be reused after one of the hands has been filtered out.
    func changePart(_ new:Part,keepGuidance:Bool=false) {
        guard part != new else {return}
        if accompaniment != nil {switchAccompanimentHand(new);return}
        let start=lower,end=upper
        guard notes.contains(where:{new.accepts($0) && $0.start>=start && $0.start<end}) else {
            flash("这一段没有"+new.rawValue+"的音符");return
        }
        let was=playing && barPreview==nil
        let previous=segment
        pause();save();route=nil;original=false
        if !keepGuidance {phraseReturn?.guided=false}
        part=new
        if previous != nil {segment=nil;time=start}
        if new == .both,let scope=previous?.recital,mode == .memory {
            rebuild(advancing:SongResume(scope,rate:rate))
        } else {
            rebuild()
            if let previous {remapSegment(previous,in:start..<end)}
        }
        rememberPosition()
        if was {play()}
    }

    func remapSegment(_ previous:Segment,in range:Range<Double>) {
        guard let first=cues.firstIndex(where:{range.contains($0.time)}),
              let last=cues.lastIndex(where:{range.contains($0.time)}) else {loop=false;return}
        let phrase=previous.phrase.flatMap{_ in phrases.first{$0.span.contains(first)}?.id}
        segment=Segment(span:first..<(last+1),phrase:phrase,drill:previous.drill,preservedRange:range,recital:previous.recital)
        if previous.recital != .whole {
            pedalPlan=phrasePedal(notes.filter{range.contains($0.start)},until:range.upperBound)
        }
        if mode == .wait {time=cues[first].time}
    }

    // One click starts the selected activity. Stay in the selected
    // hand, phrase and tempo, including after listening to its demo.
    func startActivity(_ value:Mode) {
        guard !loading,!report,!curriculum,!desk,!findingScore else {return}
        // The mode strip selects a way to practice. Re-selecting the current
        // one must not erase an attempt or rewind a paused phrase.
        if mode==value && !original && barPreview==nil && !earPreview {
            if playing {return}
            if !review.finished && time<upper-0.001 && (time>lower || results.total>0) {
                if value != .show && needsHarmony() {return}
                play();return
            }
        }
        if value != .show && needsHarmony() {return}
        if let segment {begin(segment,mode:value,rate:rate);return}
        if value == .memory && !loop && canRecite {
            beginRecital(.whole,rate:rate)
            return
        }
        if song.study != nil && part == .both && !loop {studyRun(value);return}
        pause();save();route=nil;original=false;mode=value
        if song.study != nil || loop || time>=upper-0.033 {time=lower}
        if let study=song.study,study.usesPedal {pedalMode=value == .show ? .auto:.manual}
        rebuild()
        play()
    }

    func needsHarmony()->Bool {
        guard let i=bassStudy?.needsChoice else {return false}
        pause();report=false;route=nil;loop=false
        bassStudy?.bar=i
        time=song.time(beat:Double(4*i))
        flash("第 \(i+1) 小节 · "+(bassStudy?.hearing ?? "听一听低音"))
        return true
    }

    // Only replace the four original exercise bars. Keep the same piano
    // instance, track, tempo and input device while comparing a choice.
    func hearBar(_ index:Int,chord:BassStudy.Chord?=nil,pattern:BassStudy.Pattern?=nil,
                 melodyOnly:Bool=false) {
        guard var lesson=bassStudy,lesson.chords.indices.contains(index),
              lesson.study==song.study,!loading,!report,!curriculum,!desk else {return}
        pause();save();loop=false;route=nil;notice=nil
        lesson.bar=index
        if let chord {lesson.chords[index]=chord}
        if let pattern {lesson.pattern=pattern}
        bassStudy=lesson
        song=lesson.score
        part = .both
        original=false;mode = .show
        time=song.time(beat:Double(4*index))
        rebuild()
        if ready || visualDemo {
            barPreview=time..<min(song.duration,song.time(beat:Double(4*index+4)))
            melodyPreview=melodyOnly
            play()
        }
    }
}
