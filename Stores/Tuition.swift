import Foundation
import QuartzCore

struct PracticeMeter {
    let pulses:Int
    let quarters:Double
    init(_ text:String) {
        let fields=text.split(separator:"/")
        if fields.count==2,let n=Int(fields[0]),let d=Int(fields[1]),(1...128).contains(n),(1...128).contains(d) {
            let group=d==8 && n>=6 && n%3==0 ? 3:1
            pulses=n/group;quarters=Double(4*group)/Double(d)
        } else {pulses=4;quarters=1}
    }
    func first(_ score:Score,at time:Double)->Int {
        Int(ceil(score.beat(at:time)/quarters-1e-7))
    }
    func time(_ score:Score,_ index:Int)->Double {
        score.time(beat:Double(index)*quarters)
    }
}

extension Lesson {
    func preparePulse() {
        halfBeat=nil
        meter=PracticeMeter(song.meter)
        let lead=time<=lower+0.001
        countTarget=lead ? cues.first(where:{$0.time>=time-0.005 && $0.time<upper})?.time ?? time:time
        countIn=lead ? 2:0
        beatNumber=meter.first(song,at:countTarget)-countIn
        nextClick=meter.time(song,beatNumber)
        if lead {mark=nextClick}
    }
    func advancePulse(_ t:Double) {
        if countIn>0 && t>=countTarget {countIn=0}
        if isRecital && countIn==0 {return}
        if let half=halfBeat,t>=half {
            halfBeat=nil
            if subdividing && t<nextClick && t-half<0.07*rate {audio.click(accent:false)}
        }
        guard t>=nextClick,nextClick<upper else {return}
        let pulse=max(beatNumber,Int(floor(song.beat(at:t)/meter.quarters+1e-7)))
        if countIn>0 {countIn=max(0,meter.first(song,at:countTarget)-pulse)}
        let at=meter.time(song,pulse)
        if clicks && !micLive && at<upper && t-at<0.09*rate {audio.click(accent:pulse%meter.pulses==0)}
        beatNumber=pulse+1
        nextClick=meter.time(song,beatNumber)
        if subdividing && pulse>=meter.first(song,at:countTarget) {
            let half=meter.time(song,pulse)+(nextClick-at)*0.5
            if half<upper && half>t {halfBeat=half}
        }
    }
    var subdividing:Bool {
        exercise?.step == .drill && exercise?.trial?.method == .pulse && clicks && !micLive && mode == .tempo
    }
    func firstPedalAction(_ time:Double)->Int {
        let first=segment.flatMap{cues.indices.contains($0.span.lowerBound) ? cues[$0.span.lowerBound].time:nil}
        var i=pedalPlan.nextIndex(max(time,first ?? time).nextDown)
        while i<pedalPlan.events.count && !pedalPlan.events[i].down {i+=1}
        return i
    }
    var pedalDue:PedalEvent? {
        guard pedalMode != .off && !original && !memory else {return nil}
        if let pedalTarget {return pedalTarget}
        let manual=directPedal && mode != .show
        let points=manual ? pedalPlan.events:pedalPlan.cues
        let i=manual ? (playing ? pedalCursor:firstPedalAction(time)):pedalPlan.cueIndex(time)
        guard i<points.count,points[i].time<upper else {return nil}
        return points[i]
    }
    func changePedal(_ mode:PedalMode) {
        guard mode != pedalMode else {return}
        if pedalTarget != nil {mark=time;beatClock=CACurrentMediaTime()}
        pedalTarget=nil
        pedalMode=mode;pedalCursor=firstPedalAction(time)
        if sequenced {
            audio.automatic(mode == .auto)
            audio.pedal(mode == .auto ? pedalPlan.level(time):0)
        }
        shiftPedal=false;mousePedal=false;midiPedal=0
        updateDamper(time)
    }
    func updateDamper(_ t:Double,stamp:Double=CACurrentMediaTime()) {
        let level:Int
        if original || pedalMode == .off {level=0}
        else if pedalMode == .auto {level=playing ? pedalPlan.level(t):midiPedal}
        else {level=shiftPedal || mousePedal ? 127:midiPedal}
        if level != pedalLevel {
            pedalLevel=level
            if ready && !micLive && (!sequenced || pedalMode != .auto) {audio.pedal(level)}
            if playing && mode != .show {results.record(nil,level,at:stamp,source:directPedal ? .player:.automatic)}
        }
    }
    func missPedal(_ event:PedalEvent) {
        pedalMisses+=1
        results.pedalErrors.append(.init(time:event.time,detail:event.down ? "错过了踩踏板":"错过了抬踏板",missed:event))
    }
    private func matchPedal(_ down:Bool,at t:Double,tolerance:Double,packet:Bool)->PedalEvent? {
        guard waiting==nil else {return nil}
        let events=pedalPlan.events
        let next=events.indices.contains(pedalCursor) ? events[pedalCursor]:nil
        if let due=next,due.time<upper,due.down==down,abs(due.time-t)<tolerance {
            pedalCursor+=1
            return due
        }
        // A late MIDI callback may describe a gesture that was on time.
        // Only reverse a timeout, never a previously assessed gesture.
        guard packet,mode != .wait,
              let index=results.pedalErrors.lastIndex(where:{
                  $0.missed?.down==down && $0.time>=mark && abs($0.time-t)<tolerance
              }) else {return nil}
        pedalMisses-=1
        return results.pedalErrors.remove(at:index).missed
    }
    func pedalInput(midi:Int?=nil,shift:Bool?=nil,mouse:Bool?=nil,stamp:Double=CACurrentMediaTime()) {
        if micLive || original || report || curriculum || desk {return}
        let packet=midi != nil && playing && mode != .show
        if packet && mode == .wait && directPedal {advanceWait(to:stamp)}
        var t=mark+(stamp-beatClock)*rate
        if mode == .wait {
            if !packet {t=time}
            else if waiting != nil || pedalTarget != nil {t=min(time,t)}
        }
        let tolerance=(mode == .wait ? 0.09:0.18)*rate
        let firstPress=pedalMode == .auto && ((playing && (midi ?? 0)>0) || shift==true || mouse==true)
        if firstPress {
            if playing && mode != .show {
                pedalMode = .manual
                if !isRecital {pedalCursor=max(pedalCursor,firstPedalAction(t-tolerance))}
            } else {changePedal(.manual)}
        }
        if let midi {midiPedal=midi}
        if let shift {shiftPedal=shift}
        if let mouse {mousePedal=mouse}
        let oldLevel=pedalLevel
        let old = !firstPress && oldLevel>=64
        updateDamper(t,stamp:stamp)
        let down=pedalLevel>=64
        guard playing,directPedal,old != down,mode != .show else {return}
        if firstPress,oldLevel==pedalLevel {results.record(nil,pedalLevel,at:stamp)}
        if let due=matchPedal(down,at:t,tolerance:tolerance,packet:packet) {
            let teaching=song.study?.usesPedal==true || route?.current == .pedal
            if teaching,let note=targets.last(where:{$0.start<=due.time}),
               down || ((song.study == .change || route?.current == .pedal) && note.end>due.time),
               !targets.contains(where:{$0.start<=due.time && $0.end>due.time && pressed.contains($0.pitch) && results.answered.contains($0.id)}) {
                pedalMisses+=1
                results.pedalErrors.append(.init(time:note.start,detail:"先弹 "+note.label+"，按住琴键再"+(down ? "踩下":"抬起")+"踏板"))
            } else {pedalHits+=1}
            if pedalTarget != nil {mark=time;beatClock=packet ? max(beatClock,stamp):CACurrentMediaTime();pedalTarget=nil}
        } else {
            pedalMisses+=1
            if mode == .wait,waiting==nil,let next=nextWaitPedal,next.down==down,t<next.time {
                // The foot has already moved. Do not wait for the same edge again.
                pedalCursor+=1
                pedalTarget=nil
                let ms=Int(((next.time-t)/rate*1000).rounded())
                results.pedalErrors.append(.init(time:next.time,detail:(down ? "踩":"抬")+"踏板早了 \(ms) 毫秒"))
            } else {
                results.pedalErrors.append(.init(time:t,detail:down ? "踩踏板的时机不对":"抬踏板的时机不对"))
            }
        }
    }
    var studied:Bool {
        guard let study=song.study,!results.acoustic,bassStudy?.needsChoice==nil,
              study != .harmonize || (bassStudy?.study == study && hasTwoHands),
              mode != .show,!loop,part == .both,results.wrong==0,results.missed==0,
              results.hits==song.notes.count else {return false}
        return !study.usesPedal || (pedalMode == .manual && pedalMisses==0 &&
            pedalHits==pedalPlan.events.count && review.pedalCorrection==nil)
    }
    func finishStudy() {
        guard testItem==nil else {return}
        if let study=song.study,studied,segment==nil,review.finished,!results.interrupted {
            if review.steady && review.expressionTip==nil && mode == .memory && rate>=1 {
                independentStudies.insert(study.id)
                store?.set(independentStudies.sorted(),forKey:"independentStudies")
            }
            completed.insert(study.id)
            store?.set(completed.sorted(),forKey:"completedStudies")
            let key=String(study.id)
            if review.steady && mode == .tempo && rate>(steady[key] ?? 0) {
                steady[key]=rate
                store?.set(steady,forKey:"steadyStudies")
            }
        }
    }
    func listenThenPlay() {
        guard song.study != nil,ready else {return}
        studyRun(.show)
        earPreview=playing
    }
    func selectStudy(_ study:Study) {
        if song.study==study && testItem==nil {curriculum=false}
        else {load(study.score)}
    }
    var offersTouchDrills:Bool {
        song.study == .staccato && testItem==nil && !freshTest && pendingTest==nil && !earPreview &&
        !loop && !choosingEnd && segment==nil && cues.count==8
    }
    var touchDrill:TouchDrill? {
        guard song.study == .staccato,let segment,segment.drill,exercise==nil else {return nil}
        return TouchDrill.allCases.first{$0.span==segment.span}
    }
    func practiceTouch(_ drill:TouchDrill) {
        guard offersTouchDrills,ready,!loading else {return}
        phraseReturn=PhraseReturn(mode:.show,rate:rate)
        begin(Segment(span:drill.span,phrase:nil,drill:true),mode:.tempo,rate:rate)
    }
    func studyRun(_ mode:Mode) {
        guard let study=song.study else {return}
        if mode != .show && needsHarmony() {return}
        route=nil;notice=nil;pause();save();report=false
        part = .both;loop=false;time=0;original=false
        self.mode=mode
        pedalMode=study.usesPedal ? (mode == .show ? .auto:.manual):.off
        rebuild();play()
    }
}

extension Lesson {
    /// Suggest one position for a run when possible. The learner still
    /// changes octave explicitly, so physical keys never move under a finger.
    func keyboardHint(_ cue:Cue)->String? {
        let pending=cue.pitches.sorted()
        guard let first=pending.first else {return nil}
        let pitches=cues.lazy.drop{$0.time<=cue.time}.prefix(while:{$0.time<self.upper}).prefix(4).flatMap(\.notes).map(\.pitch)
        func fits(_ pitch:Int,_ octave:Int)->Bool {Self.keyNames.indices.contains(pitch-12*(octave+1))}
        // Cover the current chord before optimizing for the next few attacks.
        // After a partial answer keep the same keys for all remaining notes.
        let valid=(0...7).filter{fits(first,$0)}
        let partial=waiting?.time==cue.time && cues.first(where:{$0.time==cue.time})?.pitches != cue.pitches
        func priority(_ o:Int)->(Int,Int,Int) {
            let count=pending.filter{fits($0,o)}.count
            let run = !partial && pitches.allSatisfy{fits($0,o)}
            return (count,run ? 1:0,-abs(o-oct))
        }
        guard let octave=valid.max(by:{priority($0)<priority($1)}) else {return nil}
        let keys=pending.filter{fits($0,octave)}.map{Self.keyNames[$0-12*(octave+1)].uppercased()}
        let name=keys.joined(separator:" + ")+(keys.count<pending.count ? " …":"")
        let steps=abs(octave-oct)
        if steps==0 {return name}
        let key=octave>oct ? "X":"Z"
        return key+(steps>1 ? " × \(steps)":"")+" → "+name
    }
}
