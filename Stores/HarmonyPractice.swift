import Foundation

extension Lesson {
    var offersHarmony:Bool {
        canHarmonize && !memory && !original && route==nil && accompaniment==nil && !choosingEnd
    }

    func accompanyMelody() {
        guard offersHarmony,!loading,!report,!desk else {return}
        let origin=Accompaniment.Origin(part:part,mode:mode,rate:rate,time:time,segment:segment,
            returnTo:phraseReturn,pedal:pedalMode,octave:oct,start:lower,end:upper,loop:loop)
        let running=playing
        pause();save()
        guard let guide=MelodyHarmony(score:song,line:notes),
              let practice=Accompaniment(song:song,melody:notes,guide:guide,origin:origin,technique:technique) else {
            if running {play()}
            flash("旋律下方没有合适的空间，试试更高的单旋律声部。")
            return
        }
        accompaniment=practice;pedalMode = .off
        setBacking(practice.pattern,hand:.both,activity:.show,fromStart:true)
    }

    func harmonyBar(_ i:Int,using choice:MelodyHarmony.Chord?=nil) {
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
        accompaniment=practice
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

    func rememberHarmony(_ i:Int,changed:Bool?,pick:MelodyHarmony.Chord) {
        guard let guide=accompaniment?.guide,guide.decisions.indices.contains(i),
              guide.plausible(pick,at:i),let key=practiceKey else {return}
        if let previous=guide.preceding(i),changed != (previous != pick) {return}
        let token=String(key,radix:16)+"."+String(i)
        guard !harmonyRecall.contains(token) else {return}
        harmonyRecall=Array(([token]+harmonyRecall).prefix(32))
        store?.set(harmonyRecall,forKey:"practice.harmony.v1")
    }
}
