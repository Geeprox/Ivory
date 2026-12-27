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
    private var point:Review.Point? {review.points.first{$0.id==(selected ?? lesson.coaching?.target)} ?? review.focus}
    private var timed:Bool {lesson.mode == .tempo || lesson.memory}
    private var heading:String {
        if !review.finished {return "这次练习"}
        if let plan=lesson.coaching {return plan.heading}
        if lesson.testResult==true {return (lesson.testItem?.kind == .read ? "视奏":"听后模仿")+"通过"}
        if take.hits+take.wrong==0 {return "还没收到按键"}
        if take.acoustic {return "核对一下听到的音"}
        if !take.mistimed.isEmpty {return "跟着拍子再弹一遍"}
        if take.wrong+take.missed>0 {return "再听一遍这几个音"}
        if lesson.pedalMisses>0 {return "把落键和换踏连起来"}
        if let hint=review.expressionTip {return hint}
        if review.steady {return "这一遍跟稳了"}
        if timed && take.interrupted {return "按键正确，试试一口气弹完"}
        if timed {return "按键正确，再听节奏"}
        return "音高正确，试试跟节拍"
    }
    private var brief:Bool {review.finished && !review.points.isEmpty && lesson.route==nil}
    var body:some View {
        if brief && !expanded {
            summary
        } else {fullReport}
    }
    private var summary:some View {
        let plan=lesson.coaching
        let target=review.points.first{$0.id==plan?.target} ?? review.focus
        return VStack(alignment:.leading,spacing:17) {
            HStack(spacing:9) {
                Text(lesson.song.displayTitle).truncationMode(.middle).lineLimit(1)
                if let target,plan != nil {
                    Text("·   第 \(target.number) 组").fixedSize()
                }
                Spacer()
                Button("详情"){lesson.stopReplay();expanded=true}.buttonStyle(.plain)
                CloseSheet{lesson.report=false}
            }.font(.callout).foregroundStyle(Color.champagne)
            VStack(alignment:.leading,spacing:6) {
                Text(plan?.step == .drill ? plan?.diagnosis ?? target?.problems.first ?? heading:heading)
                    .font(.system(size:20,weight:.semibold)).lineLimit(2)
                if let plan {
                    Text(plan.prompt).foregroundStyle(Color.milk).fixedSize(horizontal:false,vertical:true)
                } else if let note=lesson.reviewNote {
                    Text(note).foregroundStyle(.secondary)
                } else if take.acoustic {
                    Text("麦克风识别仅供回听").foregroundStyle(.secondary)
                }
            }
            if let plan {
                let passage=review.points.filter{plan.span.contains($0.id)}
                let playTime=lesson.listening == .focus ? lesson.replayProgress*lesson.playbackTrack.duration*plan.rate:nil
                FocusLine(points:passage,plan:plan,playTime:playTime)
                HStack {
                    play(.focus)
                    Spacer()
                    let speed=plan.step == .restore ? plan.context.rate:plan.rate
                    Button(plan.action+String(format:"  ·  %g×",speed)){lesson.followCoach()}
                        .buttonStyle(.borderedProminent)
                }.disabled(!lesson.ready).controlSize(.large)
            } else {
                HStack {
                    play(.player).disabled(take.hits+take.wrong==0)
                    Spacer()
                    if lesson.testItem != nil && review.steady {
                        Button("换一句 · "+lesson.firstTake.next.name){lesson.startFirstTake()}.buttonStyle(.borderedProminent)
                    } else if let title=lesson.backingStep {
                        Button(title){lesson.followBackingStep()}.buttonStyle(.borderedProminent).disabled(!lesson.ready)
                    } else if let step=lesson.songStep {
                        Button(step.title){lesson.followSongStep()}.buttonStyle(.borderedProminent).disabled(!lesson.ready)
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
                metrics.help(timed ? "起音偏差 ≤ 90 ms，双手相差 ≤ 70 ms，连奏空隙或重叠 ≤ 120 ms。"+transferNote:"找键时不评节拍和同步。")
                if let point {
                    NoteStrip(review:review,current:point.id,timed:timed){selected=$0}
                    detail(point)
                }
                listening
                if let evidence=lesson.coaching?.evidence,!evidence.isEmpty {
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
            if lesson.pedalHits+lesson.pedalMisses>0 {figure("踏板对 / 错","\(lesson.pedalHits) / \(lesson.pedalMisses)")}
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
                if let tip=lesson.cueTip(point.cue) {Text(tip).font(.callout)}
                else {Text(Keys.position(point.cue.time)).monospacedDigit().foregroundStyle(.secondary)}
            }
            Text(point.detail).lineLimit(2).help(point.detail)
                .foregroundStyle(point.priority>0 ? Color.orange:Color.milk)
        }.frame(maxWidth:.infinity,minHeight:48,alignment:.topLeading)
    }
    private var listening:some View {
        HStack(spacing:12){
            play(.player).disabled(!take.take.contains{$0.pitch != nil && $0.value>0})
            play(.example)
            if lesson.isolatedPlayer != nil {play(.piano)}
            if lesson.listening != nil {
                ProgressView(value:lesson.replayProgress).progressViewStyle(.linear).tint(Color.champagne)
            } else {
                Spacer()
                Text("按键回放仅保留到下次练习").font(.caption).foregroundStyle(.secondary)
            }
        }
    }
    private func play(_ kind:Listen)->some View {
        let active=lesson.listening==kind
        return Button{lesson.listen(kind)} label:{
            Label(active ? "停止试听":kind.rawValue,systemImage:active ? "stop.fill":"play.fill")
                .foregroundStyle(active ? Color.champagne:Color.milk)
        }
    }
    @ViewBuilder private var actions:some View {
        if let route=lesson.route {
            HStack(spacing:14) {
                Button("回到乐曲"){lesson.leaveRoute()}
                Text(route.success ? (route.next==nil ? "已独立背奏":"这一步已通过"):"再练一次 · "+route.current.rawValue).foregroundStyle(Color.champagne)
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
            if lesson.coaching==nil {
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

private struct FocusLine:View {
    let points:[Review.Point],plan:Coaching,playTime:Double?
    @Environment(\.accessibilityReduceMotion) private var reduced
    private var preview:Bool {playTime != nil}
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
                let focus=plan.target==id && !preview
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
                                    if let level=point.dynamics,let key=keys.first {
                                        let value=preview ? plan.example(key).velocity:(left ? level.left:level.right)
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
                .accessibilityValue(point.dynamics.map{"右手力度 \($0.right)，左手力度 \($0.left)"} ?? "")
            }
        }
    }
}

private struct NoteStrip:View {
    let review:Review, current:Int, timed:Bool
    let choose:(Int)->Void
    var body:some View {
        VStack(alignment:.leading,spacing:6) {
            HStack(spacing:10) {
                Text(timed ? "上方偏早，下方偏晚":"每个落点").fontWeight(.medium)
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
        review.points.count<=15 && review.points.allSatisfy{$0.cue.notes.count<=2}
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
        VStack(spacing:4) {
            Text("\(pt.number)").foregroundStyle(pt.priority>0 ? Color.orange:Color.secondary)
            ZStack {
                Rectangle().fill(.white.opacity(0.18)).frame(height:1)
                ForEach(Array(pt.cue.notes.enumerated()),id:\.element.id) {i,n in
                    let x=(CGFloat(i)-CGFloat(pt.cue.notes.count-1)*0.5)*11
                    let dy=CGFloat(pt.signed[n.id] ?? 0)/180*18
                    if pt.hits.contains(n.id) {
                        Circle().fill(n.left ? Color.frost:.champagne).frame(width:8,height:8).offset(x:x,y:dy)
                    } else {
                        Image(systemName:"xmark").foregroundStyle(Color.orange).offset(x:x)
                    }
                }
            }.frame(height:42)
            Text(pt.notes).lineLimit(1).minimumScaleFactor(0.74).foregroundStyle(pt.priority>0 ? Color.orange:Color.milk)
        }.font(.system(size:11,weight:.medium,design:.rounded)).padding(.vertical,5)
            .frame(width:max(570/CGFloat(max(1,review.points.count))-2,compact ? 0:pt.cue.notes.count>1 ? 60:32))
            .background(.white.opacity(pt.id==current ? 0.115:0),in:RoundedRectangle(cornerRadius:7))
            .contentShape(Rectangle())
    }
}
