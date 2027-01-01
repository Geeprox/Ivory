import Foundation

extension Lesson {
    var learningSource:UInt64 {
        if let item=testItem {return PracticeBook.id("first.\(item.id)")}
        if let study=song.study {return PracticeBook.id("study.\(study.id)")}
        return practiceSource ?? PracticeBook.id(editKey)
    }

    func recordQuiz(_ skill:PracticeProfile.Skill,pass:Bool,at date:Date=Date(),independent:Bool=false) {
        profile.observe(skill,pass:pass,source:learningSource,at:date,independent:independent)
        profile.save(store)
    }

    func recordEvidence(at date:Date) {
        guard review.finished,!results.acoustic,!results.interrupted,!original,mode != .show,
              !isRecital || eligibleTake,
              !review.points.isEmpty,results.hits+results.wrong>0,
              !review.points.contains(where:{$0.cue.notes.contains{$0.reading?.check==true}}) else {return}
        let independent=mode == .memory && rate>=1 && segment?.drill != true &&
            accompaniment?.isPhraseBass != true && (testItem==nil || freshTest)
        let source=learningSource
        func record(_ skill:PracticeProfile.Skill,_ pass:Bool,_ error:Int?=nil) {
            profile.observe(skill,pass:pass,source:source,at:date,error:error,independent:independent)
        }
        let accurate=results.missed+results.wrong==0 && review.points.allSatisfy{$0.cue.notes.count==$0.hits.count}
        record(.keys,accurate)
        if mode != .wait {
            func measure(_ skill:TrainingSkill,_ goal:Int) {
                let values=review.points.compactMap{$0.measures[skill]}
                guard let worst=values.max(by:{abs($0)<abs($1)}),
                      accurate || abs(worst)>goal else {return}
                record(PracticeProfile.Skill(skill),abs(worst)<=goal,worst)
            }
            measure(.timing,Review.timingGoal)
            measure(.sync,Review.syncGoal)
            if let worst=review.points.filter({$0.issue == .legato}).max(by:{$0.priority<$1.priority}) {
                record(.touch,false,worst.measures[.legato])
            } else if review.steady && review.maxGap != nil {record(.touch,true)}
            if review.steady,let study=song.study,review.points.count==cues.count {
                if study == .staccato || study == .heldBass {
                    if results.touches.values.allSatisfy({$0.release != nil}) {record(.touch,review.expressionTip==nil)}
                }
            }
            if review.comparedDynamics && !review.missingBalance {
                record(.balance,review.steady && review.expressionTip==nil)
            }
            if (accompaniment != nil || song.study?.teachesBass==true) && part != .right &&
                review.points.contains(where:{$0.cue.notes.contains(where:\.left)}) {
                // Voice comparison only runs after the notes and timing have passed.
                record(.harmony,review.steady || review.comparedDynamics)
            }
        }
        if pedalMode == .manual && pedalMisses+pedalHits>0 {
            record(.pedal,pedalMisses==0 && review.pedalCorrection==nil)
        }
        profile.save(store)
    }

    struct DailyTask {
        let study:Study
        let title:String
        var read=false
        var transfer=false
        var firstTry=false
    }
    func dailyTask(at date:Date=Date())->DailyTask {
        if let review=nextReview(at:date),let study=Study(rawValue:review.lesson) {
            return DailyTask(study:study,title:(review.passed==nil ? "巩固 · ":"复测 · ")+study.title+" · 3 分钟")
        }
        let next=Study.path.first{!completed.contains($0.id) || ($0.isCheckpoint && !independentStudies.contains($0.id))} ?? .recital
        if (harmonyRecall.count>=3 || completed.contains(Study.harmonize.id)),
           notebook.pages.lastStudy.map({!Calendar.current.isDate($0,inSameDayAs:date)}) ?? true {
            return DailyTask(study:.harmonize,title:"给新旋律配伴奏 · 5 分钟",transfer:true)
        }
        if let focus=profile.focus(at:date) {
            if focus == .reading && !cues.isEmpty && song.study != nil {
                return DailyTask(study:song.study ?? next,title:"读谱 · 认出三个音 · 3 分钟",read:true)
            }
            if let target=focus.lessons.last(where:{completed.contains($0.id) || $0==next}) {
                return DailyTask(study:target,title:focus.title+" · "+target.title+" · 5 分钟")
            }
        }
        if completed.contains(Study.echo.id),completed.contains(Study.rightFive.id),
           firstTake.last.map({!Calendar.current.isDate($0,inSameDayAs:date)}) ?? true {
            return DailyTask(study:firstTake.next.study,title:"新短句 · "+firstTake.next.name+" · 2 分钟",firstTry:true)
        }
        let goal=next.isCheckpoint && (steady[String(next.id)] ?? 0)>=1 ? "独奏 · ":""
        return DailyTask(study:next,title:goal+next.title+(next.level == .beginning ? " · 5 分钟":" · 10 分钟"))
    }

    func startDaily(_ task:DailyTask) {
        curriculum=false
        if task.firstTry {startFirstTake();return}
        if task.read {openDesk();return}
        if task.transfer {
            let id=notebook.beginStudy(at:Date())
            notebook.save(store)
            load(HarmonyTransfer.study(id))
            transferTest=true
            accompanyMelody(quiz:0)
            return
        }
        selectStudy(task.study)
        let target:Mode
        let review=nextReview(for:task.study)
        let blockReview=task.study == .bassPattern && review?.skill == .balance
        if let review,review.passed != nil || blockReview {
            rate=review.speed
            if blockReview {
                var bass=BassStudy(task.study)
                bass.pattern = .block
                bassStudy=bass
                song=bass.score
                if !ready {rebuild()}
            }
            target = .tempo
        } else if task.study.isCheckpoint && (steady[String(task.study.id)] ?? 0)>=1 &&
                    !independentStudies.contains(task.study.id) {
            rate=1;target = .memory
        } else {return}
        if ready {studyRun(target)}
        else {pendingDaily=(auditionID,target)}
    }
}
