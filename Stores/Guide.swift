import Foundation

struct PhrasePreview {
    enum Pass {case phrase,dry,pedal}
    let index:Int,group:ArraySlice<Cue>,pass:Pass
}

struct ThumbTurn {
    let from:Note, to:Note
    var under:Bool {to.finger==1}
    var hand:String {to.left ? "左手":"右手"}
    var name:String {under ? "穿指":"跨指"}
    var action:String {under ? "拇指从"+from.fingerName+"下方穿过":to.fingerName+"跨过拇指"}
    func tip(preparing:Bool)->String {
        hand+to.fingerName+(preparing ? "准备":"")+(under ? "穿到 ":"跨到 ")+to.label
    }
}

struct LessonRoute {
    enum Step:String,CaseIterable {
        case left="左手",right="右手",together="合手",slow="慢练",pedal="换踏",fewer="减提示",memory="背奏"
        var part:Part {self == .left ? .left:self == .right ? .right:.both}
        var mode:Mode {self == .memory ? .memory:self == .fewer ? .tempo:.wait}
    }
    let steps:[Step]
    let start:Double,end:Double
    let title:String
    let fingerIDs:Set<Int>
    var current:Step
    var success=false
    var next:Step? {
        guard let i=steps.firstIndex(of:current),i+1<steps.count else {return nil}
        return steps[i+1]
    }
    init?(_ cues:[Cue],pedal:Bool,title:String) {
        let notes=cues.flatMap(\.notes)
        guard let first=cues.first,let last=cues.last else {return nil}
        start=first.time;end=last.time;self.title=title
        fingerIDs=Set(notes.map(\.id))
        let both=notes.contains(where:{$0.left}) && notes.contains(where:{!$0.left})
        var path:[Step]=both ? [.left,.right,.together]:[.slow]
        if pedal {path.append(.pedal)}
        path += [.fewer,.memory]
        steps=path;current=path[0]
    }
}

extension Lesson {
    var showsTurnHints:Bool {hints && showsVisualAids}
    func turns(from:Cue,to:Cue)->[ThumbTurn] {
        guard to.time>from.time else {return []}
        return [false,true].compactMap { left in
            let before=from.notes.filter{$0.left==left},after=to.notes.filter{$0.left==left}
            guard before.count==1,after.count==1,let a=before.first,let b=after.first,
                  a.reading?.check != true,b.reading?.check != true,
                  motion?.limitedNotes.contains(a.id) != true,motion?.limitedNotes.contains(b.id) != true,
                  min(a.finger,b.finger)==1,(2...4).contains(max(a.finger,b.finger)),
                  b.start>a.start,b.start<=a.end+0.20,b.start>=a.end-0.04,
                  abs(b.pitch-a.pitch)<=3,
                  (b.pitch-a.pitch)*(b.finger-a.finger)*(left ? -1:1)<0 else {return nil}
            return ThumbTurn(from:a,to:b)
        }
    }
    func nextTurn(in group:[Cue],after index:Int)->(index:Int,turn:ThumbTurn)? {
        guard showsTurnHints,group.indices.contains(index) else {return nil}
        for offset in 1..<group.count {
            let i=(index+offset)%group.count
            if i>0,let turn=turns(from:group[i-1],to:group[i]).first {return (i,turn)}
        }
        return nil
    }
    var previewTurnTip:String? {
        guard let preview=phrasePreview else {return nil}
        return turnTip(preview.group[preview.index],in:preview.group)
    }
    var comparisonTip:String? {
        guard desk,let preview=phrasePreview else {return nil}
        switch preview.pass {
        case .phrase:return nil
        case .dry:return "①  不踩踏板"
        case .pedal:return "②  踩下踏板"
        }
    }
    func turnTip(_ cue:Cue)->String? {turnTip(cue,in:cues[...])}
    private func turnTip(_ cue:Cue,in group:ArraySlice<Cue>)->String? {
        guard showsTurnHints,(lower..<upper).contains(cue.time),
              let i=group.firstIndex(where:{$0.time==cue.time}) else {return nil}
        let remaining=Set(cue.notes.map(\.id))
        let here=group[i]
        if i>group.startIndex,group[i-1].time>=lower {
            let landing=turns(from:group[i-1],to:here).filter{remaining.contains($0.to.id)}
            if !landing.isEmpty {return landing.map{$0.tip(preparing:false)}.joined(separator:"，")}
        }
        if i+1<group.endIndex,group[i+1].time<upper {
            let upcoming=turns(from:here,to:group[i+1]).filter{remaining.contains($0.from.id)}
            if !upcoming.isEmpty {return upcoming.map{$0.tip(preparing:true)}.joined(separator:"，")}
        }
        return nil
    }
    func cueTip(_ cue:Cue)->String? {
        guard showsTurnHints else {return nil}
        return turnTip(cue) ?? song.study?.tip(cue)
    }
    var voicesEnabled:Bool {
        accompaniment==nil && version == .playable && technique.touch == .natural && focus==song.initialTracks && Voicing.supports(song)
    }
    var demonstrationClock:PhraseClock {
        voicesEnabled
            ? PhraseClock(notes,score:song):PhraseClock()
    }
    var deskCues:[Cue] {
        if let route {return Cue.group(notes.filter{route.fingerIDs.contains($0.id)})}
        if let segment,segment.span.upperBound<=cues.count {return Array(cues[segment.span])}
        if song.study != nil {return cues.filter{(lower..<upper).contains($0.time)}}
        guard let index=cues.firstIndex(where:{$0.time>=max(lower,time-0.075) && $0.time<upper}) ??
                cues.lastIndex(where:{$0.time>=lower && $0.time<upper}) else {return []}
        if let p=phrases.first(where:{$0.span.contains(index)}) {return cues[p.span].filter{(lower..<upper).contains($0.time)}}
        return Array(cues[index...].prefix(while:{$0.time<upper}).prefix(8))
    }
    func readingPosition(in group:[Cue])->Int {
        // Match the cue waiting on the piano, including the second staff line.
        let at=waiting?.time ?? time
        return group.firstIndex{$0.time>=at-0.075} ?? max(0,group.count-1)
    }
    func deskLine(count:Int,index:Int)->Range<Int> {
        let width=song.study != nil && count>8 ? min(8,(count+1)/2):8
        let start=max(0,min(index,count-1))/width*width
        return start..<min(count,start+width)
    }
    var proposed:LessonRoute? {practicePlan(deskCues,at:0)}
    func practicePlan(_ phrase:[Cue],at index:Int)->LessonRoute? {
        if let route {return route}
        let lineRange=deskLine(count:phrase.count,index:index)
        let group=song.study != nil && segment==nil ? Array(phrase[lineRange]):phrase
        guard let first=group.first,let last=group.last else {return nil}
        let line=group.flatMap(\.notes)
        let stop=phraseEnd(after:last.time,notes:line)
        let foot=phrasePedal(line,until:stop).events.contains{$0.down && $0.time>=first.time && $0.time<stop}
        return LessonRoute(group,pedal:foot,title:Keys.position(first.time)+" – "+Keys.position(last.time))
    }
    func openDesk() {
        guard !loading,!cues.isEmpty else {flash("请先选择要练的音轨");return}
        guard !deskCues.isEmpty else {flash("这段没有音符，换一段再读谱");return}
        pause();save();report=false;desk=true
    }
    func hearDesk(_ group:[Cue]) {
        guard let start=group.first?.time,let end=group.last?.time else {return}
        stopExample()
        if let i=cues.firstIndex(where:{$0.time==start}),let j=cues.lastIndex(where:{$0.time==end}),i<=j {
            let segment=Segment(span:i..<(j+1),phrase:self.segment?.phrase,drill:true)
            let span=segment.bounds(cues,duration:song.duration)
            self.segment=segment;a=span.lowerBound;b=span.upperBound;loop=true
        }
        compare(.stem,fromPhrase:true)
    }
    func stopExample() {
        exampleID+=1
        if harmonyAudition {audio.silence();harmonyAudition=false}
        if phrasePreview != nil {audio.silence();phrasePreview=nil}
        for key in examples {audio.play(key,velocity:0)}
        examples=[]
    }
    private func phraseEnd(after last:Double,notes:[Note])->Double {
        let next=cues.first{$0.time>last}?.time
        return min(upper,next.map{$0-0.006} ?? song.duration,(notes.map(\.end).max() ?? last)+0.47)
    }
    func phrasePedal(_ line:[Note],until stop:Double)->PedalPlan {
        if accompaniment != nil {return PedalPlan()}
        if song.study != nil || fullPedalPlan.recorded {return fullPedalPlan}
        return PedalPlan.make(line,events:[],focus:focus,duration:stop,bpm:song.tempo(at:line.first?.start ?? 0).bpm)
    }
    func phraseSteps(_ group:[Cue],withPedal:Bool?=nil)->[IvoryStep] {
        guard let start=group.first?.time,let last=group.last else {return []}
        let line=group.flatMap(\.notes)
        let stop=phraseEnd(after:last.time,notes:line)
        guard stop>start else {return []}
        let plan=(withPedal ?? (pedalMode != .off)) ? phrasePedal(line,until:stop):PedalPlan()
        let excerpt=voicesEnabled ? line.map{voiced[$0.id] ?? $0}:line
        return Grand.sequence(excerpt,plan:plan,from:start,within:start..<stop,timing:demonstrationClock)
    }
    func canComparePedal(_ pair:ArraySlice<Cue>)->Bool {
        guard pair.count==2,let first=pair.first,let next=pair.last,
              first.time>=lower,next.time<upper,!next.notes.isEmpty else {return false}
        let line=pair.flatMap(\.notes)
        let stop=phraseEnd(after:next.time,notes:line)
        guard stop>next.time,!line.contains(where:{$0.reading?.check==true}) else {return false}
        let plan=phrasePedal(line,until:stop)
        return first.notes.contains { n in
            guard n.pitch<90,plan.down(n.end) else {return false}
            let i=plan.nextIndex(n.end)
            let lift=i<plan.events.count ? plan.events[i].time:stop
            return n.end+0.09*rate<=min(lift,next.time)
        }
    }
    func pedalComparison(_ pair:ArraySlice<Cue>)->(steps:[IvoryStep],second:Int32)? {
        guard canComparePedal(pair) else {return nil}
        let pedalled=phraseSteps(Array(pair),withPedal:true)
        let dry=pedalled.filter{$0.id>=0}
        guard let release=dry.last?.frame,let end=pedalled.last?.frame,
              let second=Int32(exactly:Double(release)+(0.7*44100*rate).rounded()),
              second<=Int32.max-end else {return nil}
        let shifted=pedalled.map { step in
            var copy=step
            copy.frame+=second
            return copy
        }
        return (dry+shifted,second)
    }
    func transition(_ phrase:[Cue],at index:Int)->ArraySlice<Cue> {
        guard phrase.indices.contains(index),phrase.count>1 else {return []}
        let first=max(0,index-1)
        return phrase[first...first+1]
    }
    func rehearseTransition(_ pair:ArraySlice<Cue>) {
        guard pair.count==2,route==nil,let start=pair.first?.time,
              let i=cues.firstIndex(where:{$0.time==start}),i+1<cues.count,
              cues[i+1].time==pair.last?.time else {return}
        stopExample()
        desk=false
        begin(Segment(span:i..<(i+2),phrase:segment?.phrase,drill:true),mode:.wait,rate:0.5)
    }
    func hearPhrase(_ group:ArraySlice<Cue>) {
        stopExample()
        guard desk,ready,!group.isEmpty else {return}
        playPreview(group,steps:phraseSteps(Array(group)))
    }
    func hearPedalComparison(_ pair:ArraySlice<Cue>) {
        stopExample()
        guard desk,ready,let comparison=pedalComparison(pair) else {return}
        playPreview(pair,steps:comparison.steps,second:comparison.second)
    }
    private func playPreview(_ group:ArraySlice<Cue>,steps:[IvoryStep],second:Int32?=nil) {
        guard let end=steps.last?.frame else {return}
        let id=exampleID,speed=rate
        let line=group.flatMap(\.notes)
        let keys=Dictionary(uniqueKeysWithValues:line.map{($0.id,$0)})
        let indices=Dictionary(uniqueKeysWithValues:group.indices.map{(group[$0].notes[0].id,$0)})
        let scheduled=audio.schedule(steps,rate:speed,automatic:true)
        let origin=DispatchTime.now()
        phrasePreview=PhrasePreview(index:group.startIndex,group:group,pass:second==nil ? .phrase:.dry)
        for step in steps {
            let key=Int(step.id)
            let index=step.velocity>0 ? indices[key]:nil
            if scheduled && index==nil {continue}
            DispatchQueue.main.asyncAfter(deadline:origin+Double(step.frame)/44100/speed){[weak self] in
                guard let self,self.desk,self.exampleID==id else {return}
                if let index {
                    let pass:PhrasePreview.Pass=second.map{step.frame < $0 ? .dry:.pedal} ?? .phrase
                    self.phrasePreview=PhrasePreview(index:index,group:group,pass:pass)
                }
                guard !scheduled else {return}
                if key<0 {self.audio.pedal(Int(step.velocity))}
                else if let n=keys[key] {
                    self.audio.advance(step.velocity>0 ? [n]:[],stop:step.velocity==0 ? [key]:[],
                                       focus:[n.track],backing:0,pianoFocus:true)
                }
            }
        }
        DispatchQueue.main.asyncAfter(deadline:origin+Double(end)/44100/speed+0.08){[weak self] in
            guard let self,self.exampleID==id else {return}
            self.phrasePreview=nil
        }
    }
    // Isolated tones for the interval quiz and individual score taps.
    func example(_ cues:[Cue]) {
        stopExample()
        guard ready else {return}
        let id=exampleID
        var delay=0.0
        for (i,cue) in cues.enumerated() {
            let next=i+1<cues.count ? cues[i+1].time-cue.time:0.47
            let gap=min(1.2,max(0.30,next*1.5))
            DispatchQueue.main.asyncAfter(deadline:.now()+delay){[weak self] in
                guard let self,self.desk,self.exampleID==id else {return}
                for note in cue.notes {self.examples.insert(note.pitch);self.audio.play(note.pitch,velocity:note.velocity)}
            }
            DispatchQueue.main.asyncAfter(deadline:.now()+delay+gap*0.84){[weak self] in
                guard let self,self.desk,self.exampleID==id else {return}
                for note in cue.notes {self.examples.remove(note.pitch);self.audio.play(note.pitch,velocity:0)}
            }
            delay+=gap
        }
    }
    func rehearse(_ step:LessonRoute.Step,using selected:LessonRoute?=nil) {
        guard var plan=selected ?? proposed,plan.steps.contains(step) else {return}
        stopExample();desk=false;report=false
        pause();save();loop=false
        part=step.part;mode=step.mode;original=false
        pedalMode=step == .pedal ? .manual:.off
        if step == .fewer || step == .memory {pedalMode=plan.steps.contains(.pedal) ? .manual:.off}
        rebuild()
        let ids=cues.indices.filter{cues[$0].notes.contains(where:{plan.fingerIDs.contains($0.id)})}
        guard let i=ids.first,let j=ids.last else {route=nil;flash("这一段手位有变动，请重新选句");return}
        let subset=Segment(span:i..<(j+1),phrase:nil,drill:true)
        begin(subset,mode:step.mode,rate:0.5)
        if song.study?.usesPedal == true && ![.pedal,.fewer,.memory].contains(step) {changePedal(.off)}
        plan.current=step;plan.success=false;route=plan
    }
    func markRoute(_ finished:Bool) {
        guard let plan=route else {return}
        let keys=targets.filter{plan.fingerIDs.contains($0.id)}
        let touched = !keys.isEmpty && keys.allSatisfy{results.answered.contains($0.id)}
        let timed=plan.current.mode != .wait
        let foot=plan.current == .pedal || (timed && plan.steps.contains(.pedal))
        let pass=finished && touched && mode==plan.current.mode && part==plan.current.part &&
            results.wrong+results.missed==0 && (!timed || review.steady) &&
            (!foot || (pedalMode == .manual && pedalHits>0 && pedalMisses==0))
        route?.success=pass
        if pass && plan.current == .memory && !results.acoustic && !results.interrupted {
            mastered.insert(lessonKey(plan))
            store?.set(Array(mastered),forKey:"masteredPhrases")
        }
    }
    func lessonKey(_ route:LessonRoute)->String {
        let keys=notes.filter{route.fingerIDs.contains($0.id)}.map{String($0.pitch)}.joined(separator:"-")
        return editKey+route.title+"."+keys
    }
    func leaveRoute() {
        guard let plan=route else {return}
        route=nil;report=false;pause();save();loop=false
        part = .both;mode = .show;pedalMode=song.study?.usesPedal==false ? .off:.auto
        time=max(0,plan.start-0.07)
        rebuild()
    }
}
