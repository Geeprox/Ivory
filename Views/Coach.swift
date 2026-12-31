import SwiftUI

struct Curriculum:View {
    @Bindable var lesson:Lesson
    @State private var selected:CourseLevel?
    private var level:CourseLevel {selected ?? lesson.recommendedStudy.level}

    var body:some View {
        let task=lesson.dailyTask()
        let next=task.study
        VStack(alignment:.leading,spacing:19){
            HStack {
                Text("钢琴课程").font(.title2.weight(.medium))
                Spacer()
                Button("今日 · "+task.title){lesson.startDaily(task)}
                    .buttonStyle(.borderless).foregroundStyle(Color.champagne).lineLimit(1)
                    .help("按最近的练习安排，时长为建议用时")
                CloseSheet{lesson.curriculum=false}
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
                        Button{lesson.selectStudy(study)}label:{
                            HStack(spacing:10){
                                Text(String(format:"%02d",study.number)).monospacedDigit().foregroundStyle(Color.champagne)
                                Text(study.title).fontWeight(lesson.song.study==study ? .semibold:.regular)
                                Spacer()
                                if let reminder=lesson.nextReview(for:study) {
                                    Text(reminder.passed==nil ? "接着练":"复测").foregroundStyle(Color.champagne)
                                } else if lesson.independentStudies.contains(study.id) {Text("已独奏").foregroundStyle(Color.champagne)}
                                else if study.isCheckpoint {Text("独奏检验").foregroundStyle(.secondary)}
                                else if let speed=lesson.steady[String(study.id)] {
                                    Label(String(format:"%g×",speed),systemImage:"metronome").foregroundStyle(Color.frost)
                                } else if lesson.song.study==study {
                                    Text("当前").foregroundStyle(.secondary)
                                } else if study==next {
                                    Text("接着练").foregroundStyle(Color.champagne)
                                }
                                Image(systemName:lesson.completed.contains(study.id) ? "checkmark.circle.fill":"chevron.right")
                                    .foregroundStyle(lesson.completed.contains(study.id) ? Color.champagne:Color.secondary)
                            }.frame(height:38).padding(.horizontal,10).contentShape(Rectangle())
                                .background(Color.champagne.opacity(study==next ? 0.08:0),in:RoundedRectangle(cornerRadius:9))
                        }.buttonStyle(.plain)
                    }
                    Spacer(minLength:3)
                    if level == .reading || level == .beginning {
                        Button {lesson.startFirstTake()} label:{
                            HStack {
                                Image(systemName:lesson.firstTake.next == .read ? "music.quarternote.3":"ear")
                                Text("试一段新旋律")
                                Spacer()
                                Text(lesson.firstTake.next.name).font(.caption)
                                Image(systemName:"chevron.right").font(.caption)
                            }.foregroundStyle(Color.champagne).padding(.horizontal,10)
                                .frame(height:28).contentShape(Rectangle())
                        }.buttonStyle(.plain)
                    }
                    if !level.repertoire.isEmpty {
                        Divider()
                        Menu {
                            ForEach(level.repertoire){piece in
                                Button(piece.title+"  ·  "+piece.composer){
                                    do {
                                        guard let bytes=ScoreShelf.shared.bundled(piece) else {throw ImportError.bad("缺少内置谱")}
                                        lesson.load(try piece.decode(bytes),start:.practice,from:"hosted/"+piece.id)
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
            }.frame(height:338)
        }.padding(25).frame(width:650)
    }
}

extension CourseLevel {
    var transfer:String {
        ["","","先分手，再合回第一句","听低音，连好换踏","","突出主声部，听见另一条线","分句练完，撤掉提示整曲演奏"][rawValue]
    }
    var repertoire:[HostedScore] {
        let ids=[[],[],["2062"],["202","468"],[],["203","504","550"],["295","1778","569"]][rawValue]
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
    private var selectedBar:BassStudy? {
        guard var exercise=lesson.bassStudy else {return nil}
        if lesson.barPreview==nil {
            exercise.bar=min(3,max(0,Int((lesson.song.beat(at:lesson.time)+0.0001)/4)))
        }
        return exercise
    }
    var body:some View {
        VStack(spacing:10) {
            if !lesson.playing || lesson.barPreview != nil {
                let reminder=lesson.nextReview(for:study)
                HStack(spacing:8) {
                    Text(lesson.touchDrill?.guide ?? reminder?.topic ?? study.aim).font(.system(size:14,weight:.medium)).lineLimit(1).minimumScaleFactor(0.87)
                    Button {showingGuide.toggle()} label:{Image(systemName:"info.circle")}
                        .buttonStyle(.plain).foregroundStyle(.secondary)
                        .accessibilityLabel("练习要点与按键")
                        .popover(isPresented:$showingGuide){
                            VStack(alignment:.leading,spacing:10) {
                                Text(study.guide).lineSpacing(4)
                                if study.usesPedal {Text("按住 ⇧ 踩踏板，松开抬脚。")}
                                if study.splitKeys {Text("左手  A S D F G H J K"+(study.teachesBass ? " L":"")+"\n右手  Q W E R T Y U I")}
                                else {Text("A S D F G H J K   ·   C\(lesson.oct) – C\(lesson.oct+1)")}
                            }.fixedSize(horizontal:false,vertical:true).padding(16).frame(width:282)
                        }
                }
                if let practice=selectedBar {
                    BassBench(lesson:lesson,practice:practice)
                }
                if let reminder,reminder.passed != nil {
                    Button("开始复测"){lesson.rate=reminder.speed;lesson.studyRun(.tempo)}
                } else if study.isCheckpoint && (lesson.steady[String(study.id)] ?? 0)>=1 && !lesson.independentStudies.contains(study.id) {
                    Button("独奏检验"){lesson.rate=1;lesson.studyRun(.memory)}
                }
            } else if lesson.mode == .show {
                if lesson.earPreview {Text("先听，预备拍后再弹")}
                else if let cue=lesson.next {
                    HStack(spacing:16){
                        ForEach(cue.notes) {n in
                            Text("\(n.left ? "左":"右")  \(n.label)"+(lesson.showsFingerNumbers ? "  ·  \(n.finger) 指":""))
                                .foregroundStyle(n.left ? Color.frost:Color.champagne)
                        }
                        if let tip=lesson.turnTip(cue) {Text(tip)}
                    }.font(.system(size:14,weight:.medium))
                } else {Text("听余音")}
            }
        }.font(.callout).padding(.horizontal,21).padding(.vertical,12)
            .frame(maxWidth:study.teachesBass ? 476:424).background(.black.opacity(0.72),in:RoundedRectangle(cornerRadius:16))
    }
}

struct PedalStrip:View {
    @Bindable var lesson:Lesson
    let open:()->Void
    @Environment(\.accessibilityReduceMotion) private var reduced
    func guide(reduced:Bool)->PedalCue {
        let muted=lesson.original ? "录音试听":lesson.memory ? "背奏":lesson.pedalMode == .off ? "已关闭":lesson.pedalPlan.playback.isEmpty && lesson.pedalMode == .auto ? "本课不用":nil
        return PedalCue(plan:lesson.pedalPlan,time:lesson.time,rate:lesson.rate,limit:lesson.upper,
                        manual:lesson.directPedal || muted != nil ? lesson.pedalLevel:nil,
                        target:lesson.pedalTarget,due:lesson.pedalDue,holdForKey:lesson.waiting != nil,
                        hiddenText:muted,reduced:reduced)
    }
    var body:some View {
        let active=lesson.pedalLevel>=64
        let cue=guide(reduced:reduced)
        let muted=cue.hiddenText
        HStack(spacing:8) {
            Button(action:open) {
                Canvas { context,size in
                    context.withCGContext {cue.draw($0,width:size.width)}
                }.frame(minWidth:150,idealWidth:muted==nil ? 314:150,maxWidth:muted==nil ? 314:150,minHeight:48,maxHeight:48)
                .contentShape(Rectangle())
            }.buttonStyle(.plain)
                .accessibilityLabel("延音踏板设置")
                .accessibilityValue(cue.title+"，"+cue.subtitle)
                .help("白线是现在。高条踩住，低条半踏，空隙处松开。")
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
