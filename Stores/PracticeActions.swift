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

/// Major-scale triads, spelled by diatonic letter, including E# and Cb.
struct MajorHarmony {
    static let keys=["C","D♭","D","E♭","E","F","F♯","G","A♭","A","B♭","B"]
    let name:String,degree:String,tones:String
    let pitches:[Int]
    static func choices(tonic:Int,pitch:Int)->[Self] {
        guard keys.indices.contains(tonic) else {return []}
        let scale=[0,2,4,5,7,9,11],letters=["C","D","E","F","G","A","B"]
        let first=[0,1,1,2,2,3,3,4,5,5,6,6][tonic]
        func label(_ step:Int)->String {
            let letter=(first+step)%7
            let offset=(tonic+scale[step%7]-scale[letter]+12)%12
            return letters[letter]+(offset==11 ? "♭":offset==1 ? "♯":"")
        }
        return [0,3,4,5,1,2].compactMap {i in
            let degrees=[i,i+2,i+4]
            guard degrees.contains(where:{(tonic+scale[$0%7])%12==pitch%12}) else {return nil}
            let minor=[1,2,5].contains(i)
            var root=48+(tonic+scale[i])%12
            while root>54 || root+7>=pitch {root-=12}
            guard root>=21 else {return nil}
            return Self(name:label(i)+(minor ? "m":""),degree:["I","ii","iii","IV","V","vi"][i],
                        tones:degrees.map(label).joined(separator:"  "),pitches:[root,root+(minor ? 3:4),root+7])
        }
    }
}

extension Lesson {
    func hearChord(_ option:MajorHarmony,pitch:Int) {
        guard !playing,ready,!loading else {return}
        stopExample()
        let token=exampleID
        examples=Set(option.pitches+[pitch])
        for n in examples {audio.play(n,velocity:n==pitch ? 76:49)}
        DispatchQueue.main.asyncAfter(deadline:.now()+1.45){[weak self] in
            guard self?.exampleID==token else {return}
            self?.stopExample()
        }
    }
    // Preserve the musical time range. Indexes from the two-hand cue list
    // cannot be reused after one of the hands has been filtered out.
    func changePart(_ new:Part) {
        guard part != new else {return}
        if accompaniment != nil {switchAccompanimentHand(new);return}
        let start=lower,end=upper
        guard notes.contains(where:{new.accepts($0) && $0.start>=start && $0.start<end}) else {
            flash("这一段没有"+new.rawValue+"的音符");return
        }
        let was=playing && barPreview==nil
        let previous=segment
        pause();save();route=nil;original=false
        part=new
        if previous != nil {segment=nil;time=start}
        rebuild()
        if let previous,let first=cues.firstIndex(where:{(start..<end).contains($0.time)}),
           let last=cues.lastIndex(where:{(start..<end).contains($0.time)}) {
            let phrase=previous.phrase.flatMap{_ in phrases.first{$0.span.contains(first)}?.id}
            segment=Segment(span:first..<(last+1),phrase:phrase,drill:previous.drill,preservedRange:start..<end)
            pedalPlan=phrasePedal(notes.filter{(start..<end).contains($0.start)},until:end)
            if mode == .wait {time=cues[first].time}
        } else if previous != nil {loop=false}
        rememberPosition()
        if was {play()}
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
