import SwiftUI

struct ScoreDesk:View {
    @Bindable var lesson:Lesson
    private enum Page {case notation,placement,ear}
    @State private var page=Page.notation
    @State private var chosen=0
    @State private var answer:Int?
    @State private var played=false
    @State private var reveal=false
    @State private var position=0
    var body:some View {
        let group=lesson.deskCues
        let index=min(lesson.exampleIndex ?? chosen,max(0,group.count-1))
        let line=lesson.deskLine(count:group.count,index:index)
        let proposal=lesson.practicePlan(group,at:index)
        VStack(alignment:.leading,spacing:14) {
            HStack {
                VStack(alignment:.leading,spacing:4) {
                    Text(lesson.song.displayTitle).font(.title2.weight(.medium)).lineLimit(1).truncationMode(.middle)
                    Text(proposal?.title ?? "").font(.callout.monospacedDigit()).foregroundStyle(Color.champagne)
                }
                Spacer()
                Picker("",selection:$page) {
                    Text("读谱").tag(Page.notation)
                    Text("手位与练习").tag(Page.placement)
                    Text("听辨").tag(Page.ear)
                }.pickerStyle(.segmented).labelsHidden().frame(width:244)
                CloseSheet{lesson.stopExample();lesson.desk=false}
            }
            Divider()
            if !group.isEmpty,let plan=proposal {
                if page == .ear {
                    ear(group)
                } else {
                    let cue=group[index]
                    let pair=lesson.transition(group,at:min(chosen,group.count-1))
                    let start=line.lowerBound
                    let visible=Array(group[line])
                    HStack {
                        Label("\(index+1) / \(group.count)",systemImage:"music.note").monospacedDigit()
                        if group.count>line.count {
                            Button {chosen=lesson.deskLine(count:group.count,index:start-1).lowerBound} label:{Image(systemName:"chevron.left")}
                                .disabled(start==0 || lesson.exampleIndex != nil).accessibilityLabel("上一行")
                            Button {chosen=line.upperBound} label:{Image(systemName:"chevron.right")}
                                .disabled(line.upperBound>=group.count || lesson.exampleIndex != nil).accessibilityLabel("下一行")
                        }
                        if page == .notation {Text("时值估算").font(.callout).foregroundStyle(.secondary)}
                        Spacer()
                        Toggle("音名和指法",isOn:$reveal).toggleStyle(.switch)
                        if !pair.isEmpty {
                            Button("听衔接") {lesson.hearPhrase(pair)}
                                .disabled(!lesson.ready || lesson.exampleIndex != nil)
                                .help(chosen==0 ? "听前两组音":"从上一组听到当前这一组")
                        }
                        Button {
                            if lesson.exampleIndex != nil {lesson.stopExample()}
                            else {lesson.hearPhrase(group[...])}
                        } label:{
                            let playing=lesson.exampleIndex != nil
                            Label(playing ? "停止试听":String(format:"听整句 %.2g×",lesson.rate),
                                  systemImage:playing ? "stop.fill":"play.fill")
                        }.disabled(!lesson.ready)
                    }
                    Notation(group:visible,selected:index-start,offset:start,reveal:reveal,score:lesson.song) {i in
                        chosen=start+i;lesson.example([visible[i]])
                    }.disabled(lesson.exampleIndex != nil)
                    if page == .notation {
                        quiz(cue)
                    } else {
                        HStack(spacing:14) {
                            VStack(alignment:.leading,spacing:5) {
                                placement(cue,left:false)
                                placement(cue,left:true)
                            }.lineLimit(1).minimumScaleFactor(0.8)
                            Spacer(minLength:0)
                            if lesson.canComparePedal(pair) {
                                Button("踏板对比") {lesson.hearPedalComparison(pair)}
                                    .disabled(!lesson.ready || lesson.exampleIndex != nil)
                                    .help("同样两组音，先不踩踏板，再加踏板，听松键后的余音")
                            }
                            if !pair.isEmpty,lesson.route==nil {
                                Button("练衔接") {lesson.rehearseTransition(pair)}
                                    .disabled(!lesson.ready || lesson.exampleIndex != nil)
                                    .help("只练刚才试听的两组音，按对后再继续")
                            }
                            if lesson.mastered.contains(lesson.lessonKey(plan)) {Label("已背奏",systemImage:"checkmark")}
                        }
                        turnGuidance(group,at:index,pair:pair)
                        if lesson.accompaniment==nil {
                            HStack(spacing:10) {
                                ForEach(plan.steps,id:\.self){step in
                                    Button(step.rawValue){lesson.rehearse(step,using:plan)}
                                        .buttonStyle(.borderedProminent).tint(step==plan.current ? Color.champagne:.gray.opacity(0.38))
                                }
                            }.disabled(!lesson.ready)
                        }
                    }
                    if group.flatMap(\.notes).contains(where:{$0.reading?.check==true}) {
                        HStack {
                            Label("本句有待确认的音。练习成绩按当前谱面计算。",systemImage:"ear").foregroundStyle(.secondary)
                            Spacer()
                            if lesson.comparisonSources.contains(.stem) {
                                Button("听分离钢琴"){lesson.desk=false;lesson.hearDesk(group)}.disabled(!lesson.ready)
                            }
                        }.font(.callout)
                    }
                }
            }
            Spacer(minLength:0)
        }.padding(24).frame(width:682,height:610,alignment:.topLeading)
            .onAppear {chosen=lesson.readingPosition(in:group)}
            .onChange(of:page){lesson.stopExample();answer=nil;reveal=page == .placement}
            .onChange(of:lesson.exampleIndex){answer=nil}
            .onChange(of:chosen){answer=nil}
            .tint(Color.champagne)
    }
    private func turnGuidance(_ group:[Cue],at index:Int,pair:ArraySlice<Cue>)->some View {
        let previewing=lesson.exampleIndex != nil
        let turns = !previewing && lesson.showsTurnHints && pair.count==2
            ? lesson.turns(from:pair[pair.startIndex],to:pair[pair.startIndex+1]):[]
        return HStack(spacing:12) {
            if previewing {
                let tip=lesson.comparisonTip ?? lesson.previewTurnTip
                Text(tip ?? "听余音")
                    .foregroundStyle(tip == nil ? Color.secondary:Color.primary)
            } else if turns.isEmpty {
                if group[index].notes.count>2 {Text("同一列一起按").foregroundStyle(.secondary)}
            } else {
                VStack(alignment:.leading,spacing:4) {
                    ForEach(turns,id:\.to.left) {turn in
                        Text("\(turn.hand)\(turn.name)    \(turn.from.label) · \(turn.from.finger) → \(turn.to.label) · \(turn.to.finger)    \(turn.action)")
                            .foregroundStyle(turn.to.left ? Color.frost:Color.champagne)
                    }
                }
            }
            Spacer(minLength:0)
            if !previewing,let next=lesson.nextTurn(in:group,after:index) {
                Button((turns.isEmpty ? "找":"下一处")+next.turn.name) {chosen=next.index}
                    .help("选中第 \(next.index+1) 组，\(next.turn.hand)\(next.turn.name)落在 \(next.turn.to.label)")
            }
        }.frame(minHeight:24)
    }
    @ViewBuilder func placement(_ cue:Cue,left:Bool)->some View {
        let keys=cue.notes.filter{$0.left==left}.sorted{$0.pitch<$1.pitch}
        if !keys.isEmpty {
            HStack(spacing:keys.count>3 ? 8:16) {
                Text(left ? "左手":"右手").fontWeight(.medium)
                ForEach(keys) {n in
                    Text(n.label+" · "+n.fingerName)
                }
            }.foregroundStyle(left ? Color.frost:Color.champagne)
        }
    }
    @ViewBuilder func ear(_ group:[Cue])->some View {
        let notes=group.compactMap{$0.notes.max(by:{$0.pitch<$1.pitch})}
        let i=min(position,max(notes.count-2,0))
        let pair=notes.count>1 ? [notes[i],notes[i+1]]:[notes[0],notes[0]]
        let delta=pair[1].pitch-pair[0].pitch
        let direction=delta==0 ? 1:delta>0 ? 2:0
        let titles=["更低","相同","更高"]
        VStack(spacing:23) {
            Text("第二个音比第一个音……").font(.title3)
            Button {
                lesson.example(pair.enumerated().map{Cue(time:Double($0.offset)*0.47,notes:[$0.element])});played=true
            } label: {
                Image(systemName:"waveform").font(.system(size:38,weight:.light))
                    .frame(width:96,height:96).foregroundStyle(Color.champagne)
                    .background(Color.champagne.opacity(0.10),in:Circle())
                    .overlay(Circle().stroke(Color.champagne.opacity(0.42)))
            }.buttonStyle(.plain).accessibilityLabel("听两个音").disabled(!lesson.ready)
            HStack(spacing:20) {
                ForEach(0...2,id:\.self){n in
                    Button(titles[n]){answer=n}.controlSize(.large)
                }
            }.disabled(!played)
            if answer==direction {
                Text("听对了   "+pair[0].label+"  →  "+pair[1].label).foregroundStyle(Color.champagne)
            } else {Text(answer==nil ? "点波形听这一句里的两个音，先用耳朵判断方向。":"再听一次，留意后一个音的高度。").foregroundStyle(.secondary)}
            HStack(spacing:12) {
                if notes.count>2 {
                    Button("换一对"){lesson.stopExample();position=(i+1)%(notes.count-1);played=false;answer=nil}
                }
                Button("看五线谱"){page = .notation}.buttonStyle(.borderedProminent)
            }
        }.frame(maxWidth:.infinity,maxHeight:.infinity)
    }
    @ViewBuilder func quiz(_ cue:Cue)->some View {
        let pitch=cue.notes.map(\.pitch).max()!
        let choices=Array(Set([pitch,max(21,pitch-2),min(108,pitch+2),pitch>103 ? pitch-4:pitch+4])).sorted()
        VStack(alignment:.leading,spacing:12) {
            HStack {
                Text(cue.notes.count==1 ? "选中的是哪个音？":"这组音里最高的是哪个音？")
                ForEach(choices,id:\.self){p in
                    Button(Keys.name(p)){
                        if answer==nil && !reveal && !cue.notes.contains(where:{$0.reading?.check==true}) {
                            lesson.recordQuiz(.reading,pass:p==pitch)
                        }
                        answer=p
                    }.disabled(lesson.exampleIndex != nil)
                }
            }
            HStack {
                Text(answer==nil ? "高音谱号第二线为 G4，低音谱号第四线为 F3。":answer==pitch ? "答对了  ·  "+Keys.name(pitch):"沿谱线和间隔数一遍，注意降号。").foregroundStyle(.secondary)
                Spacer()
                Button("找手位"){page = .placement}.buttonStyle(.borderedProminent)
            }
        }
    }
}
