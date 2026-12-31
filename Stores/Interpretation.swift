import Foundation

extension Lesson {
    // Resolve this once at the end of the take. Never rebuild a performance
    // or look through the entire song during a SwiftUI progress update.
    func prepareComparison() {
        comparison=nil
        guard review.finished,!results.interrupted,!results.acoustic,!original,
              route==nil,mode != .show,rate>0,!results.take.isEmpty,
              let first=review.points.first,let last=review.points.last,
              last.id<cues.count,
              !review.points.contains(where:{$0.cue.notes.contains{$0.reading?.check==true}}) else {return}
        let bounds=first.id..<(last.id+1)
        let damper=pedalMode == .off ? PedalPlan():pedalPlan
        var finding:Expression?
        if mode != .wait,testItem==nil,accompaniment==nil,
           coaching==nil || coaching?.skill == .pedal {
            let reader=ExpressionReader(take:results,pedal:damper,rate:rate,study:song.study,
                melody:song.melodyTrack,single:part != .both || !hasTwoHands,
                manual:pedalMode == .manual,example:voiced)
            if let retry=expressionRetry,retry.context.rate==rate,retry.context.mode==mode {
                finding=reader.read(review,retry:retry.finding)
            } else {finding=reader.read(review)}
        }
        // In a broad pedal lesson the generic plan may have selected a
        // different reset. Don't highlight a note outside the excerpt.
        if let plan=coaching,let f=finding,!plan.span.contains(f.target) {finding=nil}
        let center=finding?.target ?? coaching?.target ?? review.focus?.id ?? first.id
        let room=(coaching?.span ?? bounds).clamped(to:bounds)
        guard room.contains(center) else {return}
        var span=finding?.span ?? center..<(center+1)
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
        let keys=cues[span].flatMap(\.notes).map{voiced[$0.id] ?? $0}
        let model=PerformancePair.example(keys,target:cues[center],finding:finding,plan:coaching,
                                           rate:rate,take:results) {levels in
            !checksVoiceBalance || review.keepsBalance(results,melody:song.melodyTrack,span:span,levels:levels)
        }
        func pair(_ notes:[Note],_ advice:Expression?)->PerformancePair? {
            PerformancePair(take:results,review:review,cues:cues,range:lower..<upper,
                rate:rate,target:center,span:span,free:mode == .wait,reference:notes,
                pedal:damper,timing:advice?.kind == .line ? PhraseClock():demonstrationClock,finding:advice)
        }
        comparison=pair(model,finding)
        if comparison==nil,finding?.kind == .line {comparison=pair(keys,nil)}
    }

    func polishPhrase() {
        guard report,ready,let pair=comparison,let f=pair.finding,coaching==nil,
              let first=review.points.first,let last=review.points.last else {return}
        let context=expressionRetry?.context ?? contextForPractice(at:f.target,within:first.id..<(last.id+1),including:pair.span)
        if f.reached {
            if context.wholeStudy {rate=context.rate;studyRun(context.mode)}
            else {begin(context.section,mode:context.mode,rate:context.rate)}
            return
        }
        let drill=Segment(span:pair.span,phrase:context.section.phrase,drill:true)
        begin(drill,mode:context.mode,rate:context.rate)
        if playing {expressionRetry=ExpressionRetry(finding:f,context:context)}
    }
}
