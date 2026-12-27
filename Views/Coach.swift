import SwiftUI

struct Curriculum:View {
    @Bindable var lesson:Lesson
    @State private var selected:CourseLevel?
    private var level:CourseLevel {selected ?? lesson.recommendedStudy.level}

    var body:some View {
        let next=lesson.recommendedStudy
        VStack(alignment:.leading,spacing:19){
            HStack {
                Text("钢琴课程").font(.title2.weight(.medium))
                Spacer()
                Button("继续 · "+next.title){lesson.load(next.score)}
                    .buttonStyle(.borderless).foregroundStyle(Color.champagne)
                Button{lesson.curriculum=false}label:{Image(systemName:"xmark.circle.fill").font(.title2)}
                    .buttonStyle(.plain).foregroundStyle(.secondary).keyboardShortcut(.cancelAction).accessibilityLabel("关闭")
            }
            HStack(alignment:.top,spacing:20){
                VStack(spacing:5){
                    ForEach(CourseLevel.allCases){stage in
                        let done=stage.lessons.filter{lesson.completed.contains($0.id)}.count
                        Button{selected=stage} label:{
                            HStack{
                                Text(stage.title).fontWeight(level==stage ? .semibold:.regular)
                                Spacer()
                                if let last=stage.lessons.last,lesson.independentStudies.contains(last.id),done==stage.lessons.count {
                                    Image(systemName:"checkmark.seal.fill").foregroundStyle(Color.champagne)
                                } else {Text("\(done)/\(stage.lessons.count)").font(.caption.monospacedDigit()).foregroundStyle(.secondary)}
                            }.padding(.horizontal,12).frame(height:43).contentShape(Rectangle())
                                .background(Color.champagne.opacity(level==stage ? 0.13:0),in:RoundedRectangle(cornerRadius:10))
                        }.buttonStyle(.plain)
                    }
                }.frame(width:157)
                Divider()
                VStack(alignment:.leading,spacing:5){
                    Text(level.goal).foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)
                        .frame(height:41,alignment:.topLeading)
                    ForEach(level.lessons){study in
                        Button{lesson.load(study.score)}label:{
                            HStack(spacing:10){
                                Text(String(format:"%02d",study.number)).monospacedDigit().foregroundStyle(Color.champagne)
                                Text(study.title).fontWeight(lesson.song.study==study ? .semibold:.regular)
                                Spacer()
                                if lesson.independentStudies.contains(study.id) {Text("已独奏").foregroundStyle(Color.champagne)}
                                else if study.isCheckpoint {Text("独奏检验").foregroundStyle(.secondary)}
                                else if let speed=lesson.steady[String(study.id)] {
                                    Label(String(format:"%g×",speed),systemImage:"metronome").foregroundStyle(Color.frost)
                                } else if let reminder=lesson.nextReview(for:study) {
                                    Text(reminder.passed==nil ? "接着练":"隔天复测").foregroundStyle(Color.champagne)
                                }
                                Image(systemName:lesson.completed.contains(study.id) ? "checkmark.circle.fill":"chevron.right")
                                    .foregroundStyle(lesson.completed.contains(study.id) ? Color.champagne:Color.secondary)
                            }.frame(height:38).padding(.horizontal,10).contentShape(Rectangle())
                                .background(Color.champagne.opacity(study==next ? 0.08:0),in:RoundedRectangle(cornerRadius:9))
                        }.buttonStyle(.plain)
                    }
                    Spacer(minLength:3)
                    if !level.repertoire.isEmpty {
                        Divider()
                        Menu {
                            ForEach(level.repertoire){piece in
                                Button(piece.title+"  ·  "+piece.composer){
                                    do {
                                        guard let bytes=ScoreShelf.shared.bundled(piece) else {throw ImportError.bad("缺少内置谱")}
                                        lesson.load(try piece.decode(bytes),start:.practice)
                                    }catch{lesson.message=error.localizedDescription}
                                }
                            }
                        } label:{
                            HStack {
                                Image(systemName:"music.note.list")
                                Text("曲目练习")
                                Spacer()
                                Text(level.transfer).font(.caption)
                            }.foregroundStyle(Color.champagne).frame(height:26)
                        }.menuStyle(.borderlessButton)
                    }
                }.frame(maxWidth:.infinity,alignment:.leading)
            }.frame(height:310)
        }.padding(25).frame(width:650)
    }
}

extension CourseLevel {
    var transfer:String {
        ["","","先分手，再合回第一句","听低音，连好换踏","突出主声部，听见另一条线","分句练完，撤掉提示整曲演奏"][rawValue]
    }
    var repertoire:[HostedScore] {
        let ids=[[],[],["2062"],["202","468"],["203","504","550"],["295","1778","569"]][rawValue]
        return ids.compactMap{id in HostedScore.mutopia.first{$0.id=="mutopia/"+id}}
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
        default:return String(guide.prefix(while:{$0 != "。"}))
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
                                if study.splitKeys {Text("左手  A S D F G H J K\n右手  Q W E R T Y U I")}
                                else {Text("A S D F G H J K   ·   C\(lesson.oct) – C\(lesson.oct+1)")}
                            }.fixedSize(horizontal:false,vertical:true).padding(16).frame(width:282)
                        }
                }
                HStack(spacing:16) {
                    Button("看示范"){lesson.studyRun(.show)}
                    let passed=lesson.completed.contains(study.id)
                    let independent=study.isCheckpoint && (lesson.steady[String(study.id)] ?? 0)>=1 && !lesson.independentStudies.contains(study.id)
                    let revisit=reminder?.passed != nil
                    Button(revisit ? "隔天复测":independent ? "独奏检验":passed ? "跟节拍":study == .echo ? "听后模仿":"等我弹"){
                        if let reminder,revisit {lesson.rate=reminder.speed;lesson.studyRun(.tempo)}
                        else if independent {lesson.rate=1;lesson.studyRun(.memory)}
                        else if study == .echo && !passed {lesson.listenThenPlay()}
                        else {lesson.studyRun(passed ? .tempo:.wait)}
                    }.buttonStyle(.borderedProminent)
                    Menu {
                        Button("等我弹"){lesson.studyRun(.wait)}
                        Button("跟节拍"){lesson.studyRun(.tempo)}
                        Button("听后模仿"){lesson.listenThenPlay()}
                        Button("撤掉提示独奏"){lesson.studyRun(.memory)}
                    }label:{Image(systemName:"ellipsis.circle")}
                        .menuStyle(.borderlessButton).fixedSize().accessibilityLabel("练习方式")
                }.disabled(!lesson.ready)
            } else if lesson.mode == .show {
                if lesson.earPreview {Text("先听，预备拍后再弹")}
                else if let cue=lesson.next {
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
