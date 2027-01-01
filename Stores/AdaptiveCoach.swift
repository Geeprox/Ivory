import Foundation

extension Lesson {
    func nextReview(at now:Date=Date(),for study:Study?=nil)->StudyReview? {
        let due=revisits.filter{$0.due(now) && (study==nil || $0.lesson==study?.id)}
        return due.last(where:{$0.passed != nil}) ?? due.first
    }

    func checkBalance(at id:Int?)->Bool {
        if let id,review.hasBalanceEvidence(at:id) {return true}
        if review.steady {reviewNote="这组的力度数据不足，请用力度感应 MIDI 琴再弹一次。"}
        return false
    }

    private func recordStudyReview(at now:Date) {
        guard testItem==nil,let study=song.study,part == .both,!loop,exercise==nil else {return}
        if let pending=revisits.first(where:{$0.lesson==study.id}),rate<pending.speed {return}
        if let coaching,coaching.step == .drill {
            let item=StudyReview(lesson:study.id,group:coaching.target+1,skill:coaching.skill,speed:rate)
            revisits.removeAll{$0.lesson==study.id}
            revisits.insert(item,at:0)
        } else {
            guard mode == .tempo,review.steady,studied,
                  let index=revisits.firstIndex(where:{$0.lesson==study.id}),
                  rate>=revisits[index].speed else {return}
            let item=revisits[index]
            guard item.due(now) else {return}
            let point=review.points.first(where:{$0.id+1==item.group})
            if item.skill == .balance && (!checkBalance(at:point?.id) || review.expressionTip != nil) {return}
            if let point {
                let key=learningID(point,item.skill)
                var trace=learner.previous(key)
                trace.observe(correct:true,rate:rate,ms:point.measures[item.skill])
                learner.save(trace,store:store)
            }
            revisits.remove(at:index)
            if item.passed==nil {
                var reminder=item
                reminder.passed=now
                revisits.insert(reminder,at:0)
                reviewNote="24 小时后可在「课程」复测。"
            } else {
                if let stage=RecallSpacing.advance(item.stage) {
                    var reminder=item
                    reminder.stage=stage;reminder.passed=now
                    revisits.insert(reminder,at:0)
                }
                reviewNote=RecallSpacing.message(after:item.stage)
            }
        }
        store?.set(try? JSONEncoder().encode(revisits),forKey:StudyReview.key)
    }

    private func learningID(_ point:Review.Point,_ skill:TrainingSkill)->UInt64 {
        let line=point.cue.notes.map{"\($0.pitch)/\($0.left)/\($0.finger)"}.joined(separator:",")
        let location="\(point.id).\(Int((point.cue.time*1000).rounded())).\(line)"
        let source=testItem.map{"test/\($0.id)/"} ?? accompaniment.map{"bass/"+$0.pattern.rawValue+"/"} ?? ""
        let scope=source+"\(editKey)|\(version.rawValue)|\(part.rawValue)|\(focus.sorted())|\(location)|\(skill.rawValue)"
        return scope.utf8.reduce(UInt64(14695981039346656037)){($0 ^ UInt64($1)) &* 1099511628211}
    }

    func contextForPractice(at id:Int,within range:Range<Int>,including passage:Range<Int>?=nil)->Coaching.Context {
        if let exercise {return exercise.context}
        if isRecital,segment?.recital == .whole,
           let first=phrases.first(where:{$0.span.contains(passage?.lowerBound ?? id)}),
           let last=phrases.first(where:{$0.span.contains(passage?.last ?? id)}) {
            let nearby=(max(first.id-1,0)..<min(last.id+2,phrases.count))
            if nearby != phrases.indices,let repair=recitalSegment(.repair(nearby)) {
                return Coaching.Context(section:repair,wholeStudy:false,mode:mode,rate:rate)
            }
        }
        if let segment {return Coaching.Context(section:segment,wholeStudy:false,mode:mode,rate:rate)}
        if let passage {
            if loop {
                let current=Segment(span:range,phrase:nil,preservedRange:lower..<upper)
                return Coaching.Context(section:current,wholeStudy:false,mode:mode,rate:rate)
            }
            if let start=phrases.first(where:{$0.span.contains(passage.lowerBound)}),
               let end=phrases.first(where:{$0.span.contains(passage.upperBound-1)}),
               song.study==nil,start.id != end.id {
                let joined=(start.span.lowerBound..<end.span.upperBound).clamped(to:range)
                return Coaching.Context(section:Segment(span:joined,phrase:nil),wholeStudy:false,mode:mode,rate:rate)
            }
        }
        let phrase=phrases.first{$0.span.contains(id)}
        let wholeStudy=song.study != nil && !loop && part == .both
        let span=wholeStudy ? range:phrase?.span.clamped(to:range) ?? range
        return Coaching.Context(section:Segment(span:span,phrase:wholeStudy ? nil:phrase?.id),
                                wholeStudy:wholeStudy,mode:mode,rate:rate)
    }

    func planPractice(at now:Date) {
        guard route==nil,review.finished,!results.interrupted,!results.acoustic,
              !original,mode != .show,results.hits+results.wrong>0,
              let first=review.points.first,let last=review.points.last,
              !review.points.contains(where:{$0.cue.notes.contains{$0.reading?.check==true}}) else {return}
        let bounds=first.id..<(last.id+1)
        guard review.points.count==bounds.count,
              first.id==0 || cues[first.id-1].time<lower,
              last.id+1==cues.count || cues[last.id+1].time>=upper else {return}

        defer {recordStudyReview(at:now)}
        gradeTransfer(bounds)
        let issues=review.points.filter{$0.issue != nil}
        let point:Review.Point,skill:TrainingSkill
        if let worst=issues.max(by:{priority($0)<priority($1)}),let issue=worst.issue {
            point=worst;skill=issue
        } else {
            guard let exercise,exercise.rate==rate,exercise.skill.retryMode==mode,
                  let target=review.points.first(where:{$0.id==exercise.target}),
                  results.missed+results.wrong+pedalMisses==0,
                  review.points.allSatisfy({$0.hits.count==$0.cue.notes.count}),
                  mode == .wait || review.steady,
                  exercise.skill != .pedal || (pedalMode == .manual && pedalHits>0) else {return}
            point=target;skill=exercise.skill
        }
        let success=issues.isEmpty
        let ms=point.measures[skill]
        if success && skill == .balance {
            guard checkBalance(at:point.id) else {
                if let exercise,let reviewNote {
                    coaching=Coaching(context:exercise.context,skill:skill,target:point.id,span:exercise.span,
                                      rate:rate,step:.drill,prompt:reviewNote,evidence:"",trial:exercise.trial)
                }
                return
            }
            guard review.expressionTip==nil else {return}
        } else if success && skill.retryMode == .tempo && ms==nil {
            guard skill == .legato,point.cue.notes.allSatisfy({results.touches[$0.id]?.release != nil}) else {return}
        }
        let window=skill == .balance ? (point.id-3..<point.id+4).clamped(to:bounds):nil
        let context=contextForPractice(at:point.id,within:bounds,including:window)
        var trace=learner.previous(learningID(point,skill))
        let comparison:String
        if let previous=trace.lastMS,let ms,trace.lastRate==rate {
            comparison="同速偏差 \(abs(previous)) → \(abs(ms)) ms"
        } else {comparison=""}
        trace.observe(correct:success,rate:rate,ms:ms)
        learner.save(trace,store:store)

        if success,let exercise {
            let back=exercise.step == .confirm && trace.mastery>=0.8
            let prompt=skill == .balance ? "保持左手轻，听右手能否连成一句。":back ? "听听这一处能否接稳。":"眼睛先看下一组。"
            coaching=Coaching(context:context,skill:skill,target:point.id,span:exercise.span,rate:rate,
                              step:back ? .restore:.confirm,prompt:prompt,evidence:comparison,trial:exercise.trial)
        } else {
            let repeatIssue=trace.mastery<0.24
            let finding=PlayingPattern.diagnose(review.points.filter{context.section.span.contains($0.id)},
                                                target:point,skill:skill)
            let situation=TeachingPolicy.Situation(skill:skill,pattern:finding.kind,severity:finding.severity,
                speed:context.rate,blind:context.mode == .memory,combined:part == .both && hasTwoHands)
            let trial=teacher.choose(situation,repeated:repeatIssue,
                canPulse:skill == .timing && clicks && activeBank != .system && song.study?.usesPedal != true)
            let radius=skill == .balance ? (trial.method == .focus ? 3:4):repeatIssue ? 1:trial.method == .focus ? 2:4
            let span=(point.id-radius..<point.id+radius+1).clamped(to:bounds).clamped(to:context.section.span)
            let diagnosis=skill == .balance ? review.balanceSummary(in:span,target:point):finding.observation
            let timed=trial.method == .connect ? 0.85:trial.method == .pulse ? 0.65:0.75
            let slow=repeatIssue ? max(0.25,min(0.5,rate*0.8)):skill.retryMode == .tempo ? timed:0.5
            var tip=finding.cue ?? skill.prompt(ms,change:song.study == .change,opening:point.id==span.lowerBound)
            if trial.method == .pulse && finding.kind != .drift {tip="跟着轻响数半拍，保持音与音的间隔。"}
            let pattern=profile.recurring(PracticeProfile.Skill(skill),at:now)
            coaching=Coaching(context:context,skill:skill,target:point.id,
                              span:song.study?.usesPedal==true ? bounds:span,rate:min(slow,rate),step:.drill,
                              prompt:tip,evidence:pattern ?? (comparison.isEmpty && repeatIssue ? "同一处又遇到了":comparison),
                              diagnosis:diagnosis,trial:trial)
        }
    }

    // Exactly one reward, and only after a complete return at the original
    // speed and assistance level. Reset/seek and interruption cancel credit.
    private func gradeTransfer(_ bounds:Range<Int>) {
        guard let plan=transferAttempt,let trial=plan.trial else {return}
        transferAttempt=nil
        guard plan.context.section.span==bounds,plan.context.rate==rate,plan.context.mode==mode,
              mode == .tempo || mode == .memory,exercise==nil,segment?.drill != true,
              review.points.contains(where:{$0.id==plan.target}),
              plan.skill != .pedal || (pedalMode == .manual && pedalHits+pedalMisses>0) else {return}
        if plan.skill == .balance && !checkBalance(at:plan.target) {return}
        let stable=review.steady && review.expressionTip==nil
        teacher.observe(trial,passed:stable,store:store)
        if stable {reviewNote="回到原速后，这一段也弹稳了。"}
    }

    private func priority(_ point:Review.Point)->Int {
        guard let issue=point.issue else {return 0}
        let known=learner.previous(learningID(point,issue)).mastery
        return point.priority+Int((0.5-known)*260)
    }

    func followCoach() {
        guard let plan=coaching,report,ready else {return}
        if plan.step == .restore {
            let original=plan.context
            if original.wholeStudy {rate=original.rate;studyRun(original.mode)}
            else {begin(original.section,mode:original.mode,rate:original.rate)}
            if playing {transferAttempt=plan}
        } else {
            let drill=Segment(span:plan.span,phrase:plan.context.section.phrase,drill:true)
            begin(drill,mode:plan.skill.retryMode,rate:plan.rate)
            exercise=plan
        }
    }
}
