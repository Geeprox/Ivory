import Foundation

extension Grand {
    static func sequence(_ notes:[Note],plan:PedalPlan,from start:Double,within interval:Range<Double> = 0 ..< .infinity,timing:PhraseClock=PhraseClock())->[IvoryStep] {
        guard interval.contains(start) else {return []}
        var events=[IvoryStep]()
        let end=interval.upperBound
        // Quantize once relative to the song or loop's fixed origin.
        // Rounding intervals relative to each new seek shifts some strikes
        // by a sample and can separate a pedal catch from its release.
        let phraseOrigin=timing.play(interval.lowerBound)
        func sample(_ time:Double)->Double {
            ((timing.play(time)-phraseOrigin)*44100).rounded()
        }
        let origin=sample(start)
        func frame(_ time:Double)->Int32 {
            Int32(max(0,min(Double(Int32.max),sample(time)-origin)))
        }
        func step(_ time:Double,_ id:Int,_ pitch:Int,_ velocity:Int,_ connection:Float=0) {
            events.append(IvoryStep(frame:frame(time),id:Int32(id),pitch:Int32(pitch),velocity:Int32(velocity)))
            events[events.count-1].connection=connection
        }
        func release(_ note:Note) {
            step(min(note.end,end),note.id,note.pitch,0)
            guard note.earlyLift>0,note.end<end else {return}
            // A smooth transfer lets the damper ease back through the
            // key's existing return motion. Never delay the note-off.
            let contact=Keys.returnTime*(0.50+0.45*Double(min(1,max(0,note.connection))))
            let plannedDamperContact=min(end,note.end+min(note.earlyLift,contact))
            events[events.count-1].returnFrames=frame(plannedDamperContact)-frame(note.end)
        }
        let down=plan.down(start)
        if down {step(start,-1,0,127)}
        for event in plan.events where event.time>start && event.time<end {step(event.time,-1,0,event.down ? 127:0)}
        if end.isFinite && plan.down(end.nextDown) {step(end,-1,0,0)}
        // Predict a change of bass under one continuous pedal. Use the full
        // interval, even when seeking into the tail of the previous chord.
        var overlaps=[Int:Int32]()
        if !plan.events.isEmpty,notes.contains(where:\.singing) {
            let bass=notes.filter{$0.left && !$0.singing && $0.pitch<=65 && interval.contains($0.start)}
            var next=0
            for n in bass where n.pitch<56 {
                while next<bass.count,bass[next].start<=n.start+0.045 {next+=1}
                guard next<bass.count else {break}
                let change=max(n.end,bass[next].start)
                let lift=plan.nextIndex(n.end)
                guard lift>0,plan.events[lift-1].down,change<end,
                      lift==plan.events.count || plan.events[lift].time>change else {continue}
                overlaps[n.id]=Int32(clamping:Int(sample(change)-sample(n.start)))
            }
        }
        let pedalDownFrame=down ? sample(plan.events[plan.nextIndex(start)-1].time):nil
        func sustainedAtSeek(_ n:Note)->Bool {
            guard let pedalDownFrame else {return false}
            return sample(n.end)>=pedalDownFrame
        }
        var ringing=[Int:Note]()
        for n in notes where interval.contains(n.start) {
            if n.start<start-0.002 {
                if n.end>start || sustainedAtSeek(n) {ringing[n.pitch]=n}
                else {ringing.removeValue(forKey:n.pitch)}
                continue
            }
            if n.start<=start+0.002 {ringing.removeValue(forKey:n.pitch)}
            let lift=min(n.end,end)
            if lift>start && frame(lift)>frame(n.start) {
                step(n.start,n.id,n.pitch,n.velocity,n.connection)
                events[events.count-1].bassOverlapFrame=overlaps[n.id] ?? 0
                if n.singing {
                    // Hand travel can shorten contact without shortening the
                    // intended line. The separate release still uses n.end.
                    events[events.count-1].singingFrames=frame(min(n.end+n.earlyLift,end))-frame(n.start)
                }
                release(n)
            }
        }
        for n in ringing.values {
            let elapsed=origin-sample(n.start)
            guard elapsed<60*44100*5 else {continue}
            events.append(IvoryStep(frame:0,id:Int32(n.id),pitch:Int32(n.pitch),velocity:Int32(n.velocity),
                                    elapsed:Int32(elapsed),keyReleased:n.end<=start ? 1:0,
                                    attackPedal:plan.down(n.start) ? 1:0,connection:n.connection,returnFrames:0,
                                    singingFrames:n.singing ? Int32(clamping:Int(sample(min(n.end+n.earlyLift,end))-sample(n.start))):0,
                                    bassOverlapFrame:overlaps[n.id] ?? 0,
                                    attackTrim:0,partialPole:0,bassDepth:0))
            if n.end>start {release(n)}
        }
        events.sort {
            if $0.frame != $1.frame {return $0.frame<$1.frame}
            if $0.id<0 || $1.id<0 {return $0.id<0 && $1.id>=0}
            return ($0.velocity,$0.id)<($1.velocity,$1.id)
        }
        return events
    }
    func schedule(_ events:[IvoryStep],rate:Double,automatic:Bool)->Bool {
        guard !events.isEmpty,events.count<=16384 else {return false}
        return ivorySchedule(piano,events,Int32(events.count),rate,automatic ? 1:0)==1
    }
}
