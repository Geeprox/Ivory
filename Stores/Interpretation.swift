import Foundation

extension Lesson {
    private var playingConditions:ExpressionRetry.Conditions {
        .init(score:editKey,version:version,tracks:focus,part:part,pedal:pedalMode,
              hands:hands,falling:falling,hints:hints,names:names,clicks:clicks)
    }

    // Reopening a recording must not award a second result.
    func finishComparison() {
        let pending=pendingExpression
        pendingExpression=nil
        guard let first=review.points.first,let last=review.points.last else {comparison=nil;return}
        let bounds=first.id..<(last.id+1)
        var attempt=pending.flatMap {retry -> ExpressionRetry? in
            let expected=retry.returning ? retry.context.section.span:retry.span
            guard retry.comparable,expected==bounds,review.points.count==bounds.count,
                  retry.conditions==playingConditions,retry.context.rate==rate,retry.context.mode==mode,
                  retry.context.section.fewerHints==(segment?.fewerHints ?? false),
                  (segment?.drill ?? false)==(retry.returning ? retry.context.section.drill:true) else {return nil}
            return retry
        }
        prepareComparison(attempt)
        // If the original change is clean but a different one failed,
        // the next exercise needs its own target and excerpt.
        if let finding=comparison?.finding,let retry=attempt,finding.span != retry.finding.span {
            attempt=nil
        }
        // Keep the original passage when the player changes speed or assistance.
        if let old=pending,!old.returning,attempt==nil,coaching==nil,
           old.span==bounds,segment?.drill==true,old.conditions.score==editKey,old.conditions.part==part {
            let origin=Coaching.Context(section:old.context.section,wholeStudy:old.context.wholeStudy,mode:mode,rate:rate)
            if let pair=comparison,let f=pair.finding {
                comparison?.next=ExpressionRetry(finding:f,context:origin,span:pair.span,conditions:playingConditions,trial:nil)
            } else if review.steady {
                comparison?.next=ExpressionRetry(finding:old.finding,context:origin,span:old.span,
                                                  conditions:playingConditions,trial:nil,returning:true,comparable:false)
            }
            return
        }
        guard let pair=comparison,let f=pair.finding,coaching==nil else {return}
        if let attempt,attempt.returning {
            if let trial=attempt.trial,f.returned {
                phraseTeacher.observe(trial,passed:f.reached,store:store)
            }
            if f.reached {return}
        }
        let context=attempt?.context ?? contextForPractice(at:f.target,within:bounds,including:pair.span)
        if let attempt,!attempt.returning {
            if f.reached,context.section.drill,context.section.span==attempt.span {return}
            comparison?.next=ExpressionRetry(finding:f,context:context,span:attempt.span,
                conditions:attempt.conditions,trial:attempt.trial,returning:f.reached)
            return
        }
        let extended=connectedSpan(pair,within:context.section)
        var trial:TeachingPolicy.Trial?
        if extended != pair.span {
            let situation=TeachingPolicy.Situation(skill:nil,pattern:.contour,
                severity:min(1,Double(f.melodyIDs.count)/16),speed:rate,
                blind:mode == .memory,combined:part == .both && hasTwoHands)
            trial=phraseTeacher.choose(situation,repeated:false,canPulse:false)
        }
        comparison?.next=ExpressionRetry(finding:f,context:context,
            span:trial?.method == .connect ? extended:pair.span,conditions:playingConditions,trial:trial)
    }

    private func connectedSpan(_ pair:PerformancePair,within section:Segment)->Range<Int> {
        let span=pair.span
        guard !section.drill,let f=pair.finding,f.kind == .line,
              section.span.clamped(to:cues.indices)==section.span,
              span.clamped(to:section.span)==span else {return span}
        func connected(_ i:Int)->Bool {
            let end=cues[i].notes.map(\.end).max() ?? cues[i].time
            return cues[i+1].time-end<=0.24 && cues[i+1].time-cues[i].time<=2.2*rate
        }
        let lo=span.lowerBound,hi=span.upperBound
        let start=lo>section.span.lowerBound && connected(lo-1) ? lo-1:lo
        let end=hi<section.span.upperBound && connected(hi-1) ? hi+1:hi
        let extended=start..<end
        guard extended != span,extended != section.span else {return span}
        if checksVoiceBalance {
            let levels=Dictionary(uniqueKeysWithValues:zip(f.melodyIDs,pair.contour.map(\.reference)))
            if !review.keepsBalance(results,melody:song.melodyTrack,span:extended,levels:levels) {return span}
        }
        return extended
    }

    // Resolve this once at the end of the take. Never rebuild a performance
    // or look through the entire song during a SwiftUI progress update.
    var expressionReader:ExpressionReader {
        ExpressionReader(take:results,pedal:pedalMode == .off ? PedalPlan():pedalPlan,rate:rate,study:song.study,
            melody:song.melodyTrack,single:part != .both || !hasTwoHands,
            manual:directPedal,example:voiced)
    }

    func prepareComparison(_ retry:ExpressionRetry?=nil) {
        comparison=nil
        guard review.finished,!review.missingBalance,!results.interrupted,!results.acoustic,!original,
              route==nil,mode != .show,rate>0,!results.take.isEmpty,
              let first=review.points.first,let last=review.points.last,
              last.id<cues.count,
              !review.points.contains(where:{$0.cue.notes.contains{$0.reading?.check==true}}) else {return}
        let bounds=first.id..<(last.id+1)
        let damper=pedalMode == .off ? PedalPlan():pedalPlan
        var finding:Expression?
        if mode != .wait,testItem==nil,accompaniment==nil,
           coaching==nil || coaching?.skill == .pedal {
            if let retry {
                finding=expressionReader.read(review,retry:retry.finding)
                if finding?.span==retry.finding.span {finding?.returned=retry.returning}
            } else {finding=expressionReader.read(review)}
        }
        // In a broad pedal lesson the generic plan may have selected a
        // different reset. Don't highlight a note outside the excerpt.
        if let plan=coaching,let f=finding,!plan.span.contains(f.target) {finding=nil}
        let center=finding?.target ?? coaching?.target ?? review.focus?.id ?? first.id
        let room=(coaching?.span ?? bounds).clamped(to:bounds)
        guard room.contains(center) else {return}
        var span=finding?.span ?? center..<(center+1)
        if finding?.kind == .pedal {
            // A manual retry must begin under the previous note's pedal.
            // Without its downstroke the cursor skips the very lift we teach.
            let start=cues[span.lowerBound].time
            if let down=damper.events.last(where:{$0.down && $0.time<=start}),
               damper.down(start),let lead=room.last(where:{cues[$0].time<=down.time}),
               cues[center].time-cues[lead].time<13.4*rate {
                span=lead..<span.upperBound
            }
        }
        if finding?.kind != .line {
            // Give each comparison a small lead-in and a resolution. A
            // diagnosis can require more context than a single note.
            let limit=mode == .wait ? 5:finding == nil ? 9:7
            for _ in 0..<limit {
                let lo=span.lowerBound,hi=span.upperBound
                guard span.count<limit else {break}
                let before=lo>room.lowerBound && cues[hi-1].time-cues[lo-1].time<=6.8*rate
                let after=hi<room.upperBound && cues[hi].time-cues[lo].time<=6.8*rate
                if before && (!after || center-lo<=hi-1-center) {span=(lo-1)..<hi}
                else if after {span=lo..<(hi+1)}
                else {break}
            }
        }
        func pair(_ notes:[Note],_ advice:Expression?,balanceLimit:Int?=nil)->PerformancePair? {
            PerformancePair(take:results,review:review,cues:cues,range:lower..<upper,
                rate:rate,target:center,span:span,free:mode == .wait,reference:notes,
                pedal:damper,timing:advice?.kind == .line || balanceLimit != nil ? PhraseClock():demonstrationClock,
                finding:advice,balanceLimit:balanceLimit)
        }
        if (coaching ?? exercise)?.skill == .balance {
            guard coaching?.step == .drill else {return}
            comparison=pair([],nil,balanceLimit:Review.Balance.limit(melody:song.melodyTrack))
            return
        }
        let keys=cues[span].flatMap(\.notes).map{voiced[$0.id] ?? $0}
        let model=PerformancePair.example(keys,target:cues[center],finding:finding,plan:coaching,
                                           rate:rate,take:results) {levels in
            !checksVoiceBalance || review.keepsBalance(results,melody:song.melodyTrack,span:span,levels:levels)
        }
        comparison=pair(model,finding)
        if comparison==nil,finding?.kind == .line {comparison=pair(keys,nil)}
    }

    func polishPhrase() {
        guard report,ready,let next=comparison?.next,coaching==nil else {return}
        let context=next.context
        if next.returning {
            if context.wholeStudy {studyRun(context.mode)}
            else {begin(context.section,mode:context.mode,rate:rate)}
        } else {
            let drill=Segment(span:next.span,phrase:context.section.phrase,drill:true,
                              fewerHints:context.section.fewerHints)
            begin(drill,mode:context.mode,rate:rate)
        }
        if playing,!next.returning || next.comparable {
            pendingExpression=next
        }
    }
}
