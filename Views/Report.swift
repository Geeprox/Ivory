import SwiftUI

extension Lesson {
    func beginner() {
        pause();save()
        version = .playable;part = .both;focus=[0];muted=Set(song.tracks.map(\.id)).subtracting(focus)
        rate=0.5;oct=4;framing=nil
        range(0,2.68);changeMode(.wait)
    }
    func pianoLesson(high:Bool) {
        pause();save()
        version = .playable;part = .both;focus=high ? [7]:[6];muted=[]
        rate=0.5;framing=nil
        let offset=high ? 62.24:60.0
        range(song.time(beat:offset)-0.083,song.time(beat:offset+8)-0.083)
        changeMode(.show); play()
    }
}

struct Report:View {
    @Bindable var lesson:Lesson
    @State private var showingHistory=false
    private var history:Bool {showingHistory || (review.points.isEmpty && !lesson.sessions.isEmpty)}
    @State private var expanded=false
    @State private var selected:Int?
    private var review:Review {lesson.review}
    private var take:Practice {lesson.results}
    private var point:Review.Point? {review.points.first{$0.id==(selected ?? lesson.comparison?.target ?? lesson.coaching?.target)} ?? review.focus}
    private var timed:Bool {lesson.mode == .tempo || lesson.memory}
    private var heading:String {
        if take.acoustic {return "听琴回顾"}
        if !review.finished {return "这次练习"}
        if let plan=lesson.coaching {return plan.heading}
        if review.missingBalance {return "这一组的力度信息不足"}
        if lesson.testResult==true {return (lesson.testItem?.kind == .read ? "视奏":"听后模仿")+"通过"}
        if take.hits+take.wrong==0 {return "还没收到按键"}
        if !take.mistimed.isEmpty {return "跟着拍子再弹一遍"}
        if take.wrong+take.missed>0 {return "再听一遍这几个音"}
        if let correction=review.pedalCorrection {return correction.feedback}
        if lesson.pedalMisses>0 {return "把落键和换踏连起来"}
        if lesson.isRecital {
            if !lesson.eligibleTake {return "从头再来，试着一口气弹完"}
            if review.steady,lesson.songStep != nil {
                if lesson.segment?.recital == .whole {
                    return lesson.rate>=1 ? "整曲背奏完成":"整首连起来了"
                }
                return "这几句接稳了"
            }
        }
        if let hint=review.expressionTip {return hint}
        if lesson.songStep == .bass {return "右手这一句能背下来了"}
        if lesson.accompaniment?.isPhraseBass==true,lesson.backingStep != nil {
            if lesson.part == .left {return "低音找对了，试着加回右手"}
            if review.steady {return "双手跟稳了，把其余的音加回来"}
        }
        if review.steady {return "这一遍跟稳了"}
        if timed && take.interrupted {return "按键正确，试试一口气弹完"}
        if timed {return "按键正确，再听节奏"}
        return "音高正确，试试跟节拍"
    }
    private var brief:Bool {review.pending != nil || (review.finished && !review.points.isEmpty && lesson.route==nil)}
    private var referenceKeys:Set<Int> {
        guard lesson.listening == .check else {return []}
        let track=lesson.playbackTrack
        let elapsed=lesson.replayProgress*track.duration
        var keys=Set<Int>()
        for event in track.events {
            if event.time>elapsed {break}
            guard let key=event.pitch else {continue}
            if event.value>0 {keys.insert(key)} else {keys.remove(key)}
        }
        return keys
    }
    @ViewBuilder private func hearing(_ target:Review.Point)->some View {
        if target.needsCheck {
            let keys=referenceKeys
            let notes=target.cue.notes.sorted{$0.pitch<$1.pitch}
            HStack(spacing:10) {
                Text("谱面").foregroundStyle(.secondary)
                HStack(spacing:7) {
                    ForEach(notes) {note in
                        let tint=note.left ? Color.frost:Color.champagne
                        let active=keys.contains(note.pitch)
                        Text(note.label)
                            .font(.system(size:20,weight:.semibold,design:.rounded))
                            .foregroundStyle(active ? Color.black:tint)
                            .background(RoundedRectangle(cornerRadius:5).fill(active ? tint:.clear).padding(-3))
                    }
                }.lineLimit(1).minimumScaleFactor(0.65)
                if review.pending==nil || target.heard?.isEmpty==true {
                    Divider().frame(height:17).padding(.horizontal,3)
                    Text(target.detail).font(.callout).foregroundStyle(Color.milk).lineLimit(2)
                }
            }.accessibilityElement(children:.combine)
            Text(listeningTip(target)).foregroundStyle(Color.milk)
        } else {
            Text("听到的音与谱面相符").font(.system(size:20,weight:.semibold))
            Text("再听一遍示范，留意音与音之间的衔接。").foregroundStyle(Color.milk)
        }
    }
    private func listeningTip(_ target:Review.Point)->String {
        guard target.id==review.pending else {return target.listeningTip}
        let remaining=target.cue.notes.filter{!take.answered.contains($0.id)}
        if remaining.count==1,let note=remaining.first {
            let lead=target.cue.notes.count>1 ? "等余音散去，单独用":"听一遍，再用"
            return lead+(note.left ? "左手":"右手")+"弹 \(note.label)。"
        }
        return "跟着示范，逐个弹出还没听清的音。"
    }
    private var resumeGroup:some View {
        Button("接着弹",action:lesson.resumeWaitingGroup).buttonStyle(.borderedProminent)
    }
    var body:some View {
        if brief && !expanded {
            summary
        } else {fullReport}
    }
    private var summary:some View {
        let plan=lesson.coaching
        let pair=lesson.comparison
        let movingOn=lesson.isRecital && lesson.songStep != nil
        let finding=movingOn ? nil:pair?.finding
        let target=review.points.first{$0.id==(finding?.target ?? plan?.target)} ?? review.focus
        let advice=plan?.step == .drill ? plan?.diagnosis ?? target?.problems.first ?? heading:heading
        let title=finding?.feedback ?? advice
        return VStack(alignment:.leading,spacing:17) {
            HStack(spacing:9) {
                Text(lesson.song.displayTitle).truncationMode(.middle).lineLimit(1)
                if let target,target.needsCheck || plan != nil || finding != nil {
                    Text("·   第 \(target.number) 组").fixedSize()
                }
                Spacer()
                Button("详情"){lesson.stopReplay();expanded=true}.buttonStyle(.plain)
                CloseSheet{lesson.report=false}
            }.font(.callout).foregroundStyle(Color.champagne)
            VStack(alignment:.leading,spacing:6) {
                if take.acoustic,let target {
                    hearing(target)
                } else {
                    Text(title).font(.system(size:20,weight:.semibold)).lineLimit(2)
                }
                if let finding {
                    if let change=finding.change {
                        Text(change).foregroundStyle(Color.champagne).monospacedDigit().font(.callout)
                    }
                    Text(finding.action(returnToPassage:pair?.next?.returning==true))
                        .foregroundStyle(Color.milk).fixedSize(horizontal:false,vertical:true)
                } else if let plan {
                    Text(plan.prompt).foregroundStyle(Color.milk).fixedSize(horizontal:false,vertical:true)
                } else if let note=lesson.reviewNote {
                    Text(note).foregroundStyle(.secondary)
                }
            }
            if let pair,plan==nil || finding != nil {
                ListeningStrip(lesson:lesson,pair:pair)
            }
            if take.acoustic,let target {
                HStack {
                    if target.needsCheck {play(.check,point:target)}
                    else {play(.example,label:"听示范")}
                    Spacer()
                    if review.pending != nil {resumeGroup}
                    else {Button("再弹一遍"){lesson.retry(lesson.mode)}.buttonStyle(.borderedProminent)}
                }.disabled(!lesson.ready).controlSize(.large)
            } else if let plan {
                if finding==nil {
                    let passage=review.points.filter{(pair?.span ?? plan.span).contains($0.id)}
                    FocusLine(points:passage,plan:plan,playTime:playTime(plan),
                              preview:lesson.hearingExample || lesson.listening == .focus,
                              touches:take.touches,lighterLeft:lesson.hearingExample ? pair?.lighterLeft ?? [:]:[:])
                }
                HStack {
                    if pair != nil {compare}
                    else if plan.skill == .balance {play(.player)}
                    else {play(.focus)}
                    Spacer()
                    let speed=plan.step == .restore ? plan.context.rate:plan.rate
                    Button(plan.action+String(format:"  ·  %g×",speed)){lesson.followCoach()}
                        .buttonStyle(.borderedProminent)
                }.disabled(!lesson.ready).controlSize(.large)
            } else {
                HStack {
                    if pair != nil {compare}
                    else {play(.player).disabled(take.hits+take.wrong==0)}
                    Spacer()
                    if review.missingBalance {
                        Button("再弹一遍"){lesson.retry(lesson.mode)}.buttonStyle(.borderedProminent)
                    } else if let next=pair?.next,!movingOn {
                        Button(next.label){
                            lesson.polishPhrase()
                        }.disabled(!lesson.ready).buttonStyle(.borderedProminent)
                    } else if lesson.testItem != nil && review.steady {
                        Button("换一句 · "+lesson.firstTake.next.name){lesson.startFirstTake()}.buttonStyle(.borderedProminent)
                    } else if let title=lesson.backingStep {
                        Button(title){lesson.followBackingStep()}.buttonStyle(.borderedProminent).disabled(!lesson.ready)
                    } else if lesson.songStep != nil || lesson.isRecital {
                        continueSong
                    } else if review.expressionTip != nil,lesson.song.study != nil {
                        Button("再试一遍"){lesson.studyRun(lesson.mode)}.buttonStyle(.borderedProminent)
                    } else if let study=lesson.song.study,lesson.segment==nil,review.steady,lesson.rate>=1,
                              study.isCheckpoint,!lesson.independentStudies.contains(study.id) {
                        Button("撤掉提示独奏"){lesson.studyRun(.memory)}.buttonStyle(.borderedProminent)
                    } else if let study=lesson.song.study,lesson.segment==nil,review.steady,lesson.rate>=1,
                              let next=study.following {
                        Button("下一课"){lesson.load(next.score)}.buttonStyle(.borderedProminent)
                    } else {
                        Button(review.steady && lesson.rate<1 ? String(format:"提速到 %g×",nextRate):timed ? "再弹一遍":"跟节拍弹"){
                            lesson.retry(.tempo,speed:nextRate)
                        }.buttonStyle(.borderedProminent)
                    }
                }.controlSize(.large)
            }
        }.padding(24).frame(width:488,alignment:.leading).tint(Color.champagne)
    }
    private func stepLabel(_ step:SongStep)->String {
        if case .recital(.whole,let speed)=step,lesson.segment?.recital == .whole {
            return speed>lesson.rate ? String(format:"提速到 %g×",speed):"再弹一遍"
        }
        return step.title
    }
    private var continueSong:some View {
        Button(lesson.songStep.map(stepLabel) ?? "重新背奏") {
            if lesson.songStep != nil {lesson.followSongStep()}
            else {lesson.retry(.memory)}
        }.buttonStyle(.borderedProminent).disabled(!lesson.ready)
    }
    private func playTime(_ plan:Coaching)->Double? {
        let elapsed=lesson.playbackTrack.contentTime(lesson.replayProgress)
        if lesson.listening == .focus {return elapsed*plan.rate}
        if lesson.listening?.paired==true,let pair=lesson.comparison,
           lesson.hearingExample || timed {return (elapsed-pair.lead)*pair.speed}
        return nil
    }
    private var compare:some View {
        let active=lesson.listening == .compare
        let title=active ? (lesson.hearingExample ? lesson.comparison?.modelTitle ?? "示范":"我弹的"):"对比听"
        return Button{lesson.listen(.compare)} label:{
            Label(title,systemImage:active ? "stop.fill":"play.fill")
                .foregroundStyle(active ? Color.champagne:Color.milk)
        }.help(lesson.comparison?.guidance ?? "先听自己的按键，再听示范。")
            .disabled(!lesson.ready)
    }
    private var nextRate:Double {
        guard review.steady,lesson.rate<1,lesson.coaching==nil else {return lesson.rate}
        return lesson.rate<0.5 ? 0.5:lesson.rate<0.75 ? 0.75:1
    }
    private var fullReport:some View {
        VStack(alignment:.leading,spacing:15) {
            HStack {
                VStack(alignment:.leading,spacing:5) {
                    Text(history ? "练习记录":review.points.isEmpty ? "练习回顾":heading).font(.title2.weight(.medium))
                    if !history {
                        HStack(spacing:10) {
                            Text(lesson.song.displayTitle).lineLimit(1).truncationMode(.middle)
                            if let name=lesson.segmentName {Text(name)}
                            if !review.points.isEmpty {Text(lesson.mode.rawValue+String(format:"  %g×",lesson.rate))}
                        }.foregroundStyle(Color.champagne).font(.callout)
                    }
                }
                Spacer()
                if brief && !history {Button("返回"){lesson.stopReplay();expanded=false}}
                if !lesson.sessions.isEmpty && !review.points.isEmpty {
                    Button(history ? "本次练习":"历史记录"){lesson.stopReplay();showingHistory.toggle()}
                }
                CloseSheet{lesson.report=false}
            }
            Divider()
            if history {records}
            else if review.points.isEmpty {
                Text("开始练习后，在这里回听演奏。").foregroundStyle(.secondary)
                if lesson.ready {actions}
            } else {
                if !take.acoustic {
                    metrics.help(timed ? "起音偏差 ≤ 90 ms，双手相差 ≤ 70 ms，连奏空隙或重叠 ≤ 120 ms。"+transferNote:"找键时不评节拍和同步。")
                }
                if let point {
                    NoteStrip(review:review,current:point.id,timed:timed,acoustic:take.acoustic){id in
                        if id != point.id && lesson.listening == .check {lesson.stopReplay()}
                        selected=id
                    }
                    detail(point)
                }
                listening
                if !take.acoustic,let evidence=lesson.coaching?.evidence,!evidence.isEmpty {
                    Text(evidence).foregroundStyle(Color.champagne)
                }
                Divider()
                actions
            }
        }.padding(24).frame(width:634,alignment:.leading).tint(Color.champagne)
    }
    private var transferNote:String {
        guard review.longestTransfer>Review.connectionGoal else {return ""}
        return "换指需要提前松键时，按该处同速示范评估，最长 \(review.longestTransfer) ms。"
    }
    private var metrics:some View {
        HStack(spacing:24) {
            figure(timed ? "跟弹命中":"音高命中","\(take.percent)%")
            figure(lesson.song.isPianoLine ? "相符 / 不同 / 漏":timed ? "命中 / 额外 / 漏":"正确 / 错 / 漏","\(take.hits) / \(take.wrong) / \(take.missed)")
            if let ms=take.meanError {figure("命中音平均偏差","\(ms) ms")}
            if let ms=review.maxSync {figure("双手最大时差","\(ms) ms")}
            if let ms=review.maxGap {figure("最大断开或重叠","\(ms) ms")}
            if let correction=review.pedalCorrection {
                figure("换踏再练","第 \(correction.target+1) 组")
            } else if lesson.pedalHits+lesson.pedalMisses>0 {
                figure("踏板对 / 错","\(lesson.pedalHits) / \(lesson.pedalMisses)")
            }
        }
    }
    private func figure(_ label:String,_ number:String)->some View {
        VStack(alignment:.leading,spacing:4) {
            Text(label).foregroundStyle(.secondary).font(.caption)
            Text(number).font(.system(size:19,weight:.medium,design:.rounded)).monospacedDigit()
        }.fixedSize()
    }
    private func detail(_ point:Review.Point)->some View {
        VStack(alignment:.leading,spacing:6) {
            HStack(spacing:14) {
                Text("第 \(point.number) 组").foregroundStyle(.secondary)
                Text(point.placement).foregroundStyle(Color.champagne).lineLimit(1)
                Spacer(minLength:0)
                if let tip=lesson.cueTip(point.cue),!point.needsCheck {Text(tip).font(.callout)}
                else {Text(Keys.position(point.cue.time)).monospacedDigit().foregroundStyle(.secondary)}
            }
            if point.needsCheck {
                Text(point.detail+"  ·  "+listeningTip(point)).lineLimit(2).foregroundStyle(Color.milk)
            } else {
                Text(point.detail).lineLimit(2).help(point.detail)
                    .foregroundStyle(!take.acoustic && point.priority>0 ? Color.orange:Color.milk)
            }
        }.frame(maxWidth:.infinity,minHeight:48,alignment:.topLeading)
    }
    private var listening:some View {
        HStack(spacing:12){
            let canReplay=take.take.contains{$0.pitch != nil && $0.value>0}
            if take.acoustic {
                play(.check,point:point)
                if canReplay {play(.player,label:"识别回放")}
                play(.example,label:"整遍示范")
            } else {
                if lesson.comparison != nil {compare}
                play(.player,label:lesson.comparison == nil ? nil:"整遍回放").disabled(!canReplay)
                play(.example,label:lesson.comparison == nil ? nil:"整遍示范")
                if let plan=lesson.coaching {play(.focus,label:String(format:"短练 %g×",plan.rate))}
            }
            if lesson.isolatedPlayer != nil {play(.piano)}
            if lesson.listening != nil {
                ProgressView(value:lesson.replayProgress).progressViewStyle(.linear).tint(Color.champagne)
            } else if lesson.comparison==nil {
                Spacer()
                if !take.acoustic {Text("按键回放仅保留到下次练习").font(.caption).foregroundStyle(.secondary)}
            }
        }
    }
    private func play(_ kind:Listen,label:String?=nil,point:Review.Point?=nil)->some View {
        let active=lesson.listening==kind
        return Button{lesson.listen(kind,point:point)} label:{
            Label(active ? "停止试听":label ?? kind.rawValue,systemImage:active ? "stop.fill":"play.fill")
                .foregroundStyle(active ? Color.champagne:Color.milk)
        }.disabled(!lesson.ready)
    }
    @ViewBuilder private var actions:some View {
        if review.pending != nil {
            HStack {
                if let route=lesson.route {
                    Button("重练这一步"){lesson.rehearse(route.current)}
                } else {
                    Button("从头再弹"){lesson.retry(.wait)}
                }
                Spacer()
                resumeGroup
            }
        } else if let route=lesson.route {
            HStack(spacing:14) {
                Button("回到乐曲"){lesson.leaveRoute()}
                if !take.acoustic {
                    Text(route.success ? (route.next==nil ? "已独立背奏":"这一步已通过"):"再练一次 · "+route.current.rawValue).foregroundStyle(Color.champagne)
                }
                Spacer()
                Button("重练"){lesson.rehearse(route.current)}
                if let next=route.next {
                    Button("下一步 · "+next.rawValue){lesson.rehearse(next)}.buttonStyle(.borderedProminent)
                }
            }
        } else {
        HStack(spacing:10) {
            if let point,review.points.count>1,lesson.song.study?.usesPedal != true {
                Button("单练这几拍"){lesson.practiceAround(point)}
            }
            Button("等我弹"){lesson.retry(.wait)}
            if let segment=lesson.segment,segment.drill,lesson.coaching?.step != .restore {
                if let i=segment.phrase {Button("回到整句"){lesson.practicePhrase(i,rate:lesson.rate)}}
                else if lesson.song.study != nil {Button("回到整课"){lesson.studyRun(.wait)}}
                else {Button("退出分段"){lesson.exitSegment()}}
            }
            Spacer()
            let faster=review.steady && lesson.rate<1 && lesson.coaching==nil
            let speed=nextRate
            if lesson.isRecital && lesson.coaching==nil {
                continueSong
            } else if lesson.coaching==nil {
                Button(faster ? String(format:"提速到 %g×",speed):"跟节拍弹"){lesson.retry(.tempo,speed:speed)}
                    .buttonStyle(.borderedProminent)
            } else {Button("跟节拍弹"){lesson.retry(.tempo)}}
            if let i=lesson.segment?.phrase,let next=lesson.adjacentPhrase(i,forward:true) {
                Button("下一句"){lesson.practicePhrase(next,rate:lesson.rate)}
            } else if let study=lesson.song.study,lesson.segment==nil,lesson.coaching==nil {
                if let next=study.following {Button("下一课 · "+next.title){lesson.load(next.score)}}
                else {Button("选一首曲子"){lesson.report=false;lesson.findScore()}}
            }
        }
    }
    }
    @ViewBuilder private var records:some View {
        if lesson.sessions.isEmpty {Text("还没有保存的练习。").foregroundStyle(.secondary)}
        else {
            ScrollView {
                LazyVStack(spacing:14) {
                    ForEach(lesson.sessions) {s in
                        HStack(spacing:14) {
                            VStack(alignment:.leading,spacing:4) {
                                Text(s.title).lineLimit(1)
                                Text((s.focus ?? Keys.position(s.mark))+"   "+s.date.formatted(date:.abbreviated,time:.shortened))
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                            Spacer()
                            Text(s.mode)
                            Text(s.rate.map{String(format:"%g×",$0)} ?? "—").frame(width:45)
                            Text(s.timingMS.map{"\($0) ms"} ?? "—").frame(width:55)
                            Text("\(s.count) 音")
                            Text("\(s.score)%").foregroundStyle(Color.champagne).frame(width:42,alignment:.trailing)
                        }.monospacedDigit()
                    }
                }.padding(.trailing,10)
            }.frame(height:300)
            Text("时差按提前和延后的绝对值平均。命中率按正确音数占正确、错音和遗漏总数计算。")
                .font(.caption).foregroundStyle(.secondary)
        }
    }
}

private extension PerformancePair {
    var focusPedal:Bool {
        if case .pedal=adjustment?.move {return true}
        return false
    }
    var modelTitle:String {
        if focusPedal {return "换踏示范"}
        if case .releaseBeforeLift=adjustment?.move {return "松键示范"}
        if adjustment != nil {return finding?.kind == .breath ? "留出休止":"连奏示范"}
        if !lighterLeft.isEmpty {return "左手收轻"}
        return contour.isEmpty ? "示范":"力度示范"
    }
    var guidance:String {
        if focusPedal {return "第二遍只调整这次换踏，保留你弹的每一次触键和松键。"}
        if adjustment != nil {return "第二遍只改前一个音的松键时间，落键、力度和踏板都不变。"}
        if !lighterLeft.isEmpty {return "第二遍只收轻左手，右手、节奏和踏板都照你刚才弹的。"}
        if !contour.isEmpty {return "先听原来的一遍，再听相同节奏、伴奏和踏板下的旋律强弱变化。"}
        return "先听自己的按键，再听 Ivory 用同一音色演奏的示范。示范参考钢琴家的演奏统计。"
    }
}

private struct ListeningStrip:View {
    let lesson:Lesson,pair:PerformancePair
    var body:some View {
        VStack(spacing:5) {
            strip(false)
            strip(true)
        }.padding(10).background(.black.opacity(0.22),in:RoundedRectangle(cornerRadius:12))
    }
    private func strip(_ model:Bool)->some View {
        let kind:Listen=model ? .modelClip:.takeClip
        let active=lesson.listening?.paired==true && lesson.hearingExample==model
        let label=model ? pair.modelTitle:"我弹的"
        let tint:Color=model ? .champagne:.milk
        let clip=model ? pair.model:pair.player
        let duration=max(0.1,pair.player.length,pair.model.length)
        let time=active ? lesson.playbackTrack.contentTime(lesson.replayProgress):nil
        return Button{lesson.listen(active ? lesson.listening ?? kind:kind)} label:{
            HStack(spacing:12) {
                HStack(spacing:6) {
                    Image(systemName:active ? "stop.fill":"play.fill").font(.system(size:9))
                    Text(label).font(.callout.weight(.medium))
                }.frame(width:pair.modelTitle.count>3 ? 76:62,alignment:.leading).foregroundStyle(tint)
                Canvas {context,size in
                    if !pair.contour.isEmpty {
                        drawContour(&context,size:size,model:model,time:time,tint:tint)
                        return
                    }
                    let scale=size.width/duration
                    for bar in clip.strokes {
                        let x=bar.start*scale
                        let lit=time.map{bar.start<=$0 && $0<bar.end} ?? false
                        let foot=bar.pitch==nil
                        let height:CGFloat=foot ? (bar.level<64 ? 1:pair.focusPedal ? 4:2):max(2,min(24,(CGFloat(bar.level)-30)/2.6))
                        let width=max(foot ? 0.5:1.5,(bar.end-bar.start)*scale-(foot ? 0:1.4))
                        let box=CGRect(x:x,y:foot ? 32-height:25-height,width:width,height:height)
                        let opacity=pair.focusPedal ? (foot ? 0.92:0.36):(foot ? 0.5:0.66)
                        context.fill(Path(roundedRect:box,cornerRadius:2),with:.color(tint.opacity(lit ? 1:opacity)))
                    }
                    if let at=pair.landmark {
                        let x=at*scale
                        context.fill(Path(CGRect(x:x-0.5,y:3,width:1,height:29)),with:.color(tint.opacity(0.8)))
                        context.fill(Path(ellipseIn:CGRect(x:x-2.5,y:0,width:5,height:5)),with:.color(tint))
                    }
                    if let time,time<clip.length {
                        context.fill(Path(CGRect(x:time*scale,y:0,width:1.5,height:32)),with:.color(.white))
                    }
                }.frame(height:32)
            }.contentShape(Rectangle())
        }.buttonStyle(.plain).disabled(!lesson.ready)
            .accessibilityLabel((active ? "停止":"播放")+label)
            .help(pair.landmark != nil ? "竖线是新音落键，底线是右踏板。"+pair.guidance:
                pair.contour.isEmpty ? "横条越长，按键越久。横条越高，触键越重。下方细线表示右踏板。":"只看旋律。圆点越高，触键越重。")
    }
    private func drawContour(_ context:inout GraphicsContext,size:CGSize,model:Bool,time:Double?,tint:Color) {
        let marks=pair.contour
        let levels=marks.flatMap{[$0.level,$0.reference]}
        let low=levels.min() ?? 0,high=levels.max() ?? 127
        let range=CGFloat(max(20,high-low))
        let middle=CGFloat(high+low)/2
        let end=max(marks.last?.time ?? 0,0.1)
        let width=size.width-22
        var line=Path(),points=[CGPoint]()
        for mark in marks {
            let value=CGFloat(model ? mark.reference:mark.level)
            let x=10+width*mark.time/end
            let point=CGPoint(x:x,y:size.height/2-(value-middle)*(size.height-11)/range)
            if let prior=points.last {
                let half=(prior.x+x)/2
                line.addCurve(to:point,control1:CGPoint(x:half,y:prior.y),control2:CGPoint(x:half,y:point.y))
            } else {line.move(to:point)}
            points.append(point)
        }
        context.stroke(line,with:.color(tint.opacity(0.68)),style:StrokeStyle(lineWidth:1.6,lineCap:.round))
        let played=time.flatMap{now in marks.lastIndex{$0.time<=now}}
        for (i,p) in points.enumerated() {
            let focus=marks[i].focus
            if focus || i==played {
                let radius:CGFloat=i==played ? 8:6
                let ring=Path(ellipseIn:CGRect(x:p.x-radius,y:p.y-radius,width:2*radius,height:2*radius))
                context.fill(ring,with:.color(tint.opacity(i==played ? 0.36:0.18)))
                context.stroke(ring,with:.color(tint.opacity(0.7)),lineWidth:1)
            }
            let radius:CGFloat=focus ? 3.2:2.6
            context.fill(Path(ellipseIn:CGRect(x:p.x-radius,y:p.y-radius,width:radius*2,height:radius*2)),with:.color(tint))
        }
    }
}

private struct FocusLine:View {
    let points:[Review.Point],plan:Coaching,playTime:Double?
    @Environment(\.accessibilityReduceMotion) private var reduced
    let preview:Bool
    let touches:[Int:Touch],lighterLeft:[Int:Int]
    private func level(_ point:Review.Point,left:Bool)->Int? {
        if let balance=point.dynamics {
            return left ? (lighterLeft[point.id] ?? balance.left):balance.right
        }
        guard point.cue.notes.count==1,let note=point.cue.notes.first,note.left==left else {return nil}
        return touches[note.id]?.velocity
    }
    private func spokenLevels(_ point:Review.Point)->String {
        guard plan.skill == .balance else {return ""}
        return [false,true].compactMap { left in
            level(point,left:left).map{(left ? "左手":"右手")+"力度 \($0)"}
        }.joined(separator:"，")
    }
    private var sounding:Int? {
        guard let elapsed=playTime,let start=points.first?.cue.time else {return nil}
        return points.last{$0.cue.time<=start+elapsed}?.id
    }
    var body:some View {
        let active=sounding
        let hands=[false,true].filter{side in
            points.contains{$0.cue.notes.contains{$0.left==side}}
        }
        HStack(spacing:6) {
            VStack(spacing:8) {
                ForEach(hands,id:\.self){left in
                    Text(left ? "左":"右").foregroundStyle(left ? Color.frost:Color.champagne).frame(height:28)
                }
            }.font(.caption.weight(.medium)).padding(.trailing,3)
            ForEach(points){point in
                let id=point.id
                let lit=active==id
                let focus=plan.target==id && playTime==nil
                VStack(spacing:8) {
                    ForEach(hands,id:\.self){left in
                        let keys=point.cue.notes.filter{$0.left==left}
                        let tint=left ? Color.frost:Color.champagne
                        let delta=point.offset(left:left,for:plan.skill)
                        let measured=delta != nil || (plan.skill != .sync && plan.skill != .timing)
                        let offset=preview ? 0:CGFloat(max(-180,min(180,delta ?? 0)))*0.1
                        VStack(spacing:4) {
                            Text(keys.map(\.label).joined(separator:" ")).font(.system(size:12,weight:.medium,design:.rounded))
                                .lineLimit(1).minimumScaleFactor(0.75).foregroundStyle(tint)
                            ZStack {
                                if !keys.isEmpty && (plan.skill == .timing || plan.skill == .sync) {
                                    Capsule().fill(.white.opacity(0.25)).frame(width:1,height:9)
                                }
                                if plan.skill == .balance {
                                    if let value=level(point,left:left) {
                                        GeometryReader {bounds in
                                            Capsule().fill(tint)
                                                .frame(width:max(2,(bounds.size.width-8)*CGFloat(value)/127),height:4)
                                                .offset(x:4,y:2)
                                        }
                                    }
                                } else {
                                    Circle().fill(!keys.isEmpty && (measured || preview) ? tint:Color.clear)
                                        .frame(width:6,height:6).offset(x:offset).shadow(color:lit ? tint:.clear,radius:4)
                                }
                            }.frame(height:8)
                        }.frame(maxWidth:.infinity,minHeight:28)
                            .opacity(lit || focus ? 1:0.68)
                    }
                }
                .padding(.vertical,9)
                .background(Color.champagne.opacity(lit ? 0.18:focus ? 0.095:0.025),in:RoundedRectangle(cornerRadius:9))
                .overlay(RoundedRectangle(cornerRadius:9).stroke(Color.champagne.opacity(focus ? 0.35:0)))
                .animation(reduced ? nil:.easeOut(duration:0.12),value:lit)
                .animation(reduced ? nil:.easeInOut(duration:0.22),value:preview)
                .accessibilityElement(children:.ignore)
                .accessibilityLabel("第 \(point.number) 组，"+point.placement)
                .accessibilityValue(spokenLevels(point))
            }
        }
    }
}

private struct NoteStrip:View {
    let review:Review, current:Int, timed:Bool, acoustic:Bool
    let choose:(Int)->Void
    var body:some View {
        VStack(alignment:.leading,spacing:6) {
            HStack(spacing:10) {
                Text(acoustic ? "○ 可再听":timed ? "上方偏早，下方偏晚":"每个落点").fontWeight(.medium)
                Text("● 左手").foregroundStyle(Color.frost)
                Text("● 右手").foregroundStyle(Color.champagne)
                Spacer()
                Text("点选查看音名和指法").foregroundStyle(.secondary)
            }.font(.caption)
            Group {
                if compact {
                    HStack(spacing:2) {cells}.padding(.horizontal,6)
                } else {
                    ScrollViewReader {proxy in
                        ScrollView(.horizontal) {
                            LazyHStack(spacing:2) {cells}.padding(.horizontal,6)
                        }.onAppear {proxy.scrollTo(current,anchor:.center)}
                    }
                }
            }.frame(maxWidth:.infinity,minHeight:92,maxHeight:92)
                .background(.black.opacity(0.25),in:RoundedRectangle(cornerRadius:10))
        }
    }
    private var compact:Bool {
        review.points.count<=15 && review.points.allSatisfy{minimumWidth($0)<=columnWidth}
    }
    private var columnWidth:CGFloat {570/CGFloat(max(1,review.points.count))-2}
    private func minimumWidth(_ pt:Review.Point)->CGFloat {
        let notes=pt.cue.notes.count
        return notes==1 ? 32:max(60,CGFloat(notes)*11+8)
    }
    private var cells:some View {
        ForEach(review.points) {pt in
            Button{choose(pt.id)} label:{cell(pt)}
                .buttonStyle(.plain).id(pt.id)
                .accessibilityLabel("第 \(pt.number) 组，\(pt.placement)，\(pt.detail)")
                .help(pt.detail)
        }
    }
    private func cell(_ pt:Review.Point)->some View {
        let flagged = !acoustic && pt.priority>0
        let check=pt.keysToCheck
        return VStack(spacing:4) {
            Text("\(pt.number)").foregroundStyle(flagged ? Color.orange:Color.secondary)
            ZStack {
                if !acoustic {Rectangle().fill(.white.opacity(0.18)).frame(height:1)}
                ForEach(Array(pt.cue.notes.enumerated()),id:\.element.id) {i,n in
                    let x=(CGFloat(i)-CGFloat(pt.cue.notes.count-1)*0.5)*11
                    let tint=n.left ? Color.frost:Color.champagne
                    if acoustic && check.contains(n.pitch) {
                        Circle().strokeBorder(tint,lineWidth:1.5).frame(width:8,height:8).offset(x:x)
                    } else if acoustic || pt.hits.contains(n.id) {
                        let dy=acoustic ? 0:CGFloat(pt.signed[n.id] ?? 0)/180*18
                        Circle().fill(tint).frame(width:8,height:8).offset(x:x,y:dy)
                    } else {
                        Image(systemName:"xmark").foregroundStyle(Color.orange).offset(x:x)
                    }
                }
            }.frame(height:42)
            Text(pt.notes).lineLimit(1).minimumScaleFactor(0.74).foregroundStyle(flagged ? Color.orange:Color.milk)
        }.font(.system(size:11,weight:.medium,design:.rounded)).padding(.vertical,5)
            .frame(width:max(columnWidth,minimumWidth(pt)))
            .background(.white.opacity(pt.id==current ? 0.115:0),in:RoundedRectangle(cornerRadius:7))
            .contentShape(Rectangle())
    }
}
