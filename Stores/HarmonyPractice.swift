import Foundation

extension Lesson {
    var offersHarmony:Bool {
        canHarmonize && !memory && !original && route==nil && accompaniment==nil && !choosingEnd
    }

    func accompanyMelody(quiz:Int?=nil) {
        guard offersHarmony,!loading,!report,!desk else {return}
        let origin=Accompaniment.Origin(part:part,mode:mode,rate:rate,time:time,segment:segment,
            returnTo:phraseReturn,pedal:pedalMode,octave:oct,start:lower,end:upper,loop:loop)
        let running=playing
        pause();save()
        guard let initial=MelodyHarmony(score:song,line:notes) else {if running {play()};return}
        let guide=notebook.apply(to:initial,source:practiceKey)
        guard let practice=Accompaniment(song:song,melody:notes,guide:guide,origin:origin,technique:technique) else {
            if running {play()}
            flash("旋律下方没有合适的空间，试试更高的单旋律声部。")
            return
        }
        accompaniment=practice;pedalMode = .off
        if let quiz,guide.decisions.indices.contains(quiz) {
            guessingChord=true;harmonyQuestion=quiz
            setBacking(practice.pattern,hand:.both,activity:.show,fromStart:true,autoplay:false)
            time=guide.decisions[quiz].window.start
            return
        }
        setBacking(practice.pattern,hand:.both,activity:.show,fromStart:true)
    }

    func harmonyBar(_ i:Int,using choice:MelodyHarmony.Chord?=nil,retest:HarmonyNotebook.Task?=nil) {
        guard var practice=accompaniment,let guide=practice.guide,guide.decisions.indices.contains(i) else {return}
        if let choice,guide.decisions[i].chord != choice {
            let adjusted=guide.replacing(i,with:choice)
            guard let revised=Accompaniment(song:song,melody:practice.melody,guide:adjusted,origin:practice.origin,technique:technique) else {return}
            practice=revised
        }
        let window=guide.decisions[i].window
        let bar=guide.decisions.filter{$0.window.bar==window.bar}
        guard let first=bar.first,let last=bar.last else {return}
        let start=max(0,first.window.start-0.001)
        // Exclude the next downbeat, even when a tied note fills the bar.
        let next=guide.decisions.first{$0.window.bar>window.bar}?.window.start ?? song.duration
        let end=min(next-0.001,last.window.end+0.001)
        guard end>start else {return}
        let range=start..<end
        guard practice.patterns[.bass]?.contains(where:{range.contains($0.start)})==true else {
            flash("这一小节给低音留白，试试下一小节。");return
        }
        practice.studyRange=range
        if let choice,choice != guide.decisions[i].chord,let key=practiceKey {
            notebook.edit(key,index:i,choice:choice==guide.suggested[i] ? nil:choice.symbol)
            notebook.save(store)
        }
        accompaniment=practice
        if case let .play(_,_,pattern,hand,speed,true)=retest,let texture=Accompaniment.Pattern(rawValue:pattern),
           practice.available.contains(texture) {
            rate=speed
            setBacking(texture,hand:hand,activity:.memory)
            return
        }
        rate=min(rate,0.75)
        setBacking(.bass,hand:.left,activity:.wait)
    }
    func playWholeHarmony() {
        guard var practice=accompaniment,practice.guide != nil else {return}
        practice.studyRange=nil
        accompaniment=practice
        setBacking(practice.pattern,hand:.both,activity:.show,fromStart:true)
    }

    func hearHarmony(_ i:Int,chord:MelodyHarmony.Chord?) {
        guard ready,!playing,let practice=accompaniment,let guide=practice.guide,
              guide.decisions.indices.contains(i) else {return}
        stopExample()
        let notes=guide.preview(i,melody:practice.melody,chord:chord)
        guard !notes.isEmpty else {return}
        let w=guide.decisions[i].window
        let speed=min(1,max(0.6,rate)),id=exampleID
        harmonyAudition=true
        let scheduled=audio.sequence(notes,plan:PedalPlan(),start:w.start,rate:speed,automatic:false,
                                     within:w.start..<w.end,timing:PhraseClock())
        if !scheduled {
            let origin=DispatchTime.now()
            for n in notes {
                for (t,v) in [(n.start,n.velocity),(n.end,0)] {
                    DispatchQueue.main.asyncAfter(deadline:origin+(t-w.start)/speed){[weak self] in
                        guard let self,self.harmonyAudition,self.exampleID==id,!self.playing else {return}
                        self.audio.play(n.pitch,velocity:v)
                    }
                }
            }
        }
    }


    func clearHarmonyQuestion() {
        harmonyQuestion=nil;harmonyAnswer=nil;chordPrompt=nil
        exposedChords=[];transferTest=false;transferPicks=[:]
    }

    var transferComplete:Bool {
        transferTest && !transferPicks.isEmpty && transferPicks.count==accompaniment?.guide?.decisions.count
    }
    func playTransfer() {
        guard transferComplete,let exercise=accompaniment,let guide=exercise.guide,
              let adjusted=Accompaniment(song:song,melody:exercise.melody,guide:guide.replacing(transferPicks),
                                         origin:exercise.origin,technique:technique) else {return}
        transferTest=false;guessingChord=false
        accompaniment=adjusted
        setBacking(adjusted.pattern,hand:.both,activity:.show,fromStart:true)
    }

    func releaseChord() {
        for p in pressed {if ready {audio.play(p,velocity:0)}}
        pressed=[];harmonyAnswer=nil;chordPrompt=nil
        releaseComputer()
    }
    func answerOnPiano(_ pitch:Int,velocity:Int) {
        guard let guide=accompaniment?.guide,!playing,guessingChord else {return}
        if velocity==0 {
            if pressed.remove(pitch) != nil && ready {audio.play(pitch,velocity:0)}
            if pressed.isEmpty && harmonyAnswer==nil {chordPrompt=nil}
            return
        }
        if harmonyAudition {stopExample()}
        if ready {audio.play(pitch,velocity:velocity)}
        pressed.insert(pitch)
        // An open position, inversion, or doubled bass still supplies
        // the same three pitch classes. Never infer the missing third.
        let keys=Set(pressed.map{$0%12})
        chordPrompt=pressed.sorted().map(Keys.name).joined(separator:"  ")
        if keys.count>=3 {
            harmonyAnswer=guide.choices.first{Set($0.tones)==keys}
            if harmonyAnswer==nil {chordPrompt="先试试这个调里的三个和弦音"}
        }
    }

    func rememberHarmony(_ i:Int,changed:Bool?,pick:MelodyHarmony.Chord,free:Bool=false,at date:Date=Date()) {
        guard let guide=accompaniment?.guide,guide.decisions.indices.contains(i),guide.choices.contains(pick),
              let key=practiceKey,!exposedChords.contains(i) else {return}
        if let previous=guide.preceding(i),changed != (previous != pick) {return}
        exposedChords.insert(i)
        let ok=guide.plausible(pick,at:i)
        recordQuiz(.harmony,pass:ok,at:date,independent:free)
        if transferTest {
            if free && ok {
                transferPicks[i]=pick
                if transferComplete {notebook.markTransfer();notebook.save(store)}
            }
            return
        }
        guard ok else {return}
        // Answers seen on a menu may start a review but only a free
        // response can advance a due test.
        let token=String(key,radix:16)+"."+String(i)
        if free || (!harmonyRecall.contains(token) && !notebook.pages.cards.contains(where:{$0.source==key && $0.task == .decide(i)})) {
            notebook.pass(.decide(i),source:key,at:date)
            saveBackingProgress(key)
        }
        guard !harmonyRecall.contains(token) else {return}
        harmonyRecall=Array(([token]+harmonyRecall).prefix(32))
        store?.set(harmonyRecall,forKey:"practice.harmony.v1")
    }

    private func saveBackingProgress(_ key:UInt64) {
        notebook.save(store)
        guard let origin=accompaniment?.origin,let finderSource,let practiceSource else {return}
        let position=SongProgress.Position(phrase:origin.segment?.phrase ?? 0,hand:origin.part,rate:origin.rate)
        var entry=book.songs.first{$0.key==key} ?? SongProgress(key:key,last:position)
        entry.source=finderSource
        entry.selection=SongProgress.Selection(score:practiceSource,version:version,tracks:focus)
        book.save(entry,to:store)
    }
    func recordBacking(at date:Date) {
        guard let practice=accompaniment,!practice.isPhraseBass,let key=practiceKey,let section=segment,
              review.steady,!results.interrupted,!results.acoustic,part != .right,
              mode == .tempo || mode == .memory,!section.drill,exercise==nil,
              review.points.map(\.id)==Array(section.span),!section.span.isEmpty,
              review.points.contains(where:{$0.cue.notes.contains(where:\.left)}),
              !review.points.contains(where:{$0.cue.notes.contains{$0.reading?.check==true}}) else {return}
        let generated=practice.guide != nil
        guard let range=generated ? practice.studyRange:practice.interval else {return}
        let task=HarmonyNotebook.Task.play(start:range.lowerBound,end:range.upperBound,pattern:practice.pattern.rawValue,hand:part,rate:rate,generated:generated)
        if mode != .memory && notebook.pages.cards.contains(where:{$0.source==key && $0.task.matches(task)}) {return}
        reviewNote=notebook.pass(task,source:key,at:date)
        saveBackingProgress(key)
    }

    var backingDue:HarmonyNotebook.Task? {
        guard accompaniment==nil,!loop || segment?.phrase != nil else {return nil}
        return notebook.due(practiceKey,at:Date())?.task
    }
    func resumeBacking(_ pending:HarmonyNotebook.Task?) {
        guard let pending else {if offersHarmony {accompanyMelody()} else {learnBacking()};return}
        switch pending {
        case let .decide(i):
            accompanyMelody(quiz:i)
        case let .play(start,_,_,_,_,generated):
            if generated {
                guard let guide=MelodyHarmony(score:song,line:notes),let index=guide.decisions.firstIndex(where:{
                    abs(max(0,$0.window.start-0.001)-start)<0.002
                }) else {accompanyMelody();return}
                accompanyMelody(quiz:index)
                guessingChord=false;harmonyQuestion=nil
                harmonyBar(index,retest:pending)
            } else {
                learnBacking(retest:pending)
            }
        }
    }
}
