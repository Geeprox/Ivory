import SwiftUI

struct Curriculum:View {
    @Bindable var lesson:Lesson
    var body:some View {
        let next=lesson.nextReview()
        VStack(alignment:.leading,spacing:6) {
            HStack {
                Text("入门课").font(.title2.weight(.medium))
                Spacer()
                Button("关闭"){lesson.curriculum=false}.keyboardShortcut(.cancelAction)
            }.padding(.horizontal,12).padding(.bottom,10)
            ForEach(Study.allCases){study in
                let suggested=next?.lesson==study.id
                let active=lesson.song.study==study
                Button{lesson.load(study.score)}label:{
                    HStack(spacing:15){
                        Text(String(format:"%02d",study.id+1))
                            .font(.system(.callout,design:.monospaced)).foregroundStyle(Color.champagne)
                        Text(study.title).fontWeight(active ? .semibold:.regular)
                        Spacer()
                        if suggested {
                            Text(next?.passed==nil ? "接着练":"隔天复测").foregroundStyle(Color.champagne)
                        } else if let speed=lesson.steady[String(study.id)] {
                            Label(String(format:"%g×",speed),systemImage:"metronome")
                                .monospacedDigit().font(.caption).foregroundStyle(Color.frost)
                                .help("整课跟稳的最快速度")
                        } else if active {Text("当前").font(.caption).foregroundStyle(.secondary)}
                        let done=lesson.completed.contains(study.id)
                        Image(systemName:done ? "checkmark.circle.fill":"chevron.right")
                            .foregroundStyle(done ? Color.champagne:Color.secondary)
                            .help(done ? "整课键位与踏板已通过":study.title)
                    }.frame(height:35).padding(.horizontal,12).contentShape(Rectangle())
                        .background(Color.champagne.opacity(suggested ? 0.10:active ? 0.05:0),in:RoundedRectangle(cornerRadius:9))
                }.buttonStyle(.plain)
            }
        }.padding(20).frame(width:408)
    }
}

private extension Study {
    var aim:String {
        switch self {
        case .middle:return "找到两枚黑键，弹它们左下方的 C4。"
        case .rightFive,.leftFive:return "五指贴近键面，一指对一键。"
        case .rightScale:return "中指弹 E 时，拇指准备从下方穿过。"
        case .leftScale:return "拇指弹 G 时，中指准备跨过去。"
        case .together:return "两手相隔八度，听两音能否同时响起。"
        case .pedal:return "先弹再踩，松手听余音。"
        case .change:return "新音落下，抬脚再踩。"
        case .song:return "从 D4 起，保持手位，均匀折返。"
        }
    }
}

struct StudyCoach:View {
    @Bindable var lesson:Lesson
    var study:Study
    @State private var showingGuide=false
    var body:some View {
        VStack(spacing:10) {
            if !lesson.playing {
                let reminder=lesson.nextReview(for:study)
                HStack(spacing:8) {
                    Text(reminder?.topic ?? study.aim).font(.system(size:14,weight:.medium))
                    Button {showingGuide.toggle()} label:{Image(systemName:"info.circle")}
                        .buttonStyle(.plain).foregroundStyle(.secondary)
                        .accessibilityLabel("练习要点与按键")
                        .popover(isPresented:$showingGuide){
                            VStack(alignment:.leading,spacing:10) {
                                Text(study.guide).lineSpacing(4)
                                if study.usesPedal {Text("按住 ⇧ 踩踏板，松开抬脚。")}
                                else if study == .together {Text("左手  A S D F G H J K\n右手  Q W E R T Y U I")}
                                else {Text("A S D F G H J K   ·   C\(lesson.oct) – C\(lesson.oct+1)")}
                            }.fixedSize(horizontal:false,vertical:true).padding(16).frame(width:282)
                        }
                }
                HStack(spacing:16) {
                    Button("看示范"){lesson.studyRun(.show)}
                    if let reminder,reminder.passed != nil {
                        Button("等我弹"){lesson.studyRun(.wait)}
                        Button(String(format:"复测  %g×",reminder.speed)){
                            lesson.rate=reminder.speed;lesson.studyRun(.tempo)
                        }.buttonStyle(.borderedProminent)
                    } else {
                        Button("等我弹"){lesson.studyRun(.wait)}.buttonStyle(.borderedProminent)
                        Button("跟节拍"){lesson.studyRun(.tempo)}
                    }
                }.disabled(!lesson.ready)
            } else if lesson.mode == .show {
                if let cue=lesson.next {
                    HStack(spacing:16){
                        ForEach(cue.notes) {n in
                            Text("\(n.left ? "左":"右")  \(n.label)  ·  \(n.finger) 指")
                                .foregroundStyle(n.left ? Color.frost:Color.champagne)
                        }
                        if let tip=lesson.turnTip(cue) {Text(tip)}
                    }.font(.system(size:14,weight:.medium))
                } else {Text("听余音")}
            }
        }.font(.callout).padding(.horizontal,21).padding(.vertical,12)
            .frame(maxWidth:456).background(.black.opacity(0.68),in:RoundedRectangle(cornerRadius:16))
    }
}

struct PedalStrip:View {
    @Bindable var lesson:Lesson
    let open:()->Void
    @Environment(\.accessibilityReduceMotion) private var reduced
    var body:some View {
        let active=lesson.pedalLevel>=64
        let muted=lesson.original ? "录音试听":lesson.memory ? "背奏":lesson.pedalMode == .off ? "已关闭":lesson.pedalPlan.events.isEmpty && lesson.pedalMode == .auto ? "本课不用":nil
        let cue=PedalCue(plan:lesson.pedalPlan,time:lesson.time,rate:lesson.rate,limit:lesson.upper,
                         manual:lesson.pedalMode == .manual || muted != nil ? lesson.pedalLevel:nil,
                         target:lesson.pedalTarget,due:lesson.pedalDue,holdForKey:lesson.waiting != nil,
                         hiddenText:muted,reduced:reduced)
        HStack(spacing:8) {
            Button(action:open) {
                Canvas { context,size in
                    context.withCGContext {cue.draw($0,width:size.width)}
                }.frame(minWidth:150,idealWidth:muted==nil ? 314:150,maxWidth:muted==nil ? 314:150,minHeight:48,maxHeight:48)
                .contentShape(Rectangle())
            }.buttonStyle(.plain)
                .accessibilityLabel("延音踏板设置")
                .accessibilityValue(cue.title+"，"+cue.subtitle)
                .help("白线是现在，金条表示踩住。空隙处抬脚，再踩下。点按设置踏板。")
            if lesson.pedalMode == .manual && !lesson.original {
                Text(active ? "松开 ⇧":"按住 ⇧")
                    .font(.system(size:12,weight:.medium))
                    .frame(width:68,height:35).background(Color.champagne.opacity(active ? 0.26:0.10),in:Capsule())
                    .contentShape(Capsule())
                    .gesture(DragGesture(minimumDistance:0).onChanged{_ in lesson.pedalInput(mouse:true)}
                        .onEnded{_ in lesson.pedalInput(mouse:false)})
                    .onDisappear{lesson.pedalInput(mouse:false)}.help("按住这里也能踩下踏板")
            }
        }
    }
}

struct UpcomingNotes:View {
    let lesson:Lesson
    var body:some View {
        let current=lesson.waiting?.time ?? lesson.time-0.015
        let upcoming=lesson.cues.lazy.drop{$0.time<current}.prefix(while:{$0.time<lesson.upper}).prefix(5)
        if !upcoming.isEmpty && lesson.pedalTarget==nil {
            HStack(spacing:8) {
                ForEach(Array(upcoming.enumerated()),id:\.offset){index,item in
                    let cue=index==0 ? lesson.waiting ?? item:item
                    HStack(spacing:6) {
                        ForEach(cue.notes.reversed()){note in
                            HStack(spacing:4) {
                                Text(note.label)
                                Text(String(note.finger)).bold()
                            }.foregroundStyle(note.left ? Color.frost:.champagne)
                        }
                    }.font(.system(size:12,weight:.medium,design:.rounded))
                        .padding(.horizontal,9).padding(.vertical,5)
                        .background(.white.opacity(index==0 ? 0.15:0),in:Capsule())
                        .opacity(index==0 ? 1:0.8)
                }
            }.padding(4).background(.black.opacity(0.62),in:Capsule())
        }
    }
}
