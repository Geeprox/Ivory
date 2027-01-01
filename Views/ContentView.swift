import SwiftUI

extension Color {
    static let champagne=Color(red:1,green:0.836,blue:0.56)
    static let frost=Color(red:0.59,green:0.818,blue:1)
    static let milk=Color(red:1,green:0.956,blue:0.893)
}
enum Panel: String,Identifiable {
    case piece,tracks,keyboard,speed,sound,hands,pedal,compare
    var id:String{rawValue}
}
struct CloseSheet:View {
    let close:()->Void
    var body:some View {
        Button(action:close) {
            Image(systemName:"xmark.circle.fill").font(.title2)
                .frame(width:28,height:28).contentShape(Rectangle())
        }.buttonStyle(.plain).foregroundStyle(.secondary).keyboardShortcut(.cancelAction)
            .accessibilityLabel("关闭").help("关闭  Esc")
    }
}
struct Tool:View {
    let icon:String, title:String, tip:String
    var lit=false
    let action:()->Void
    @State private var hovering=false
    init(_ icon:String,_ tip:String,action:@escaping ()->Void){self.init(icon,"",tip,action:action)}
    init(_ icon:String,_ title:String,_ tip:String,lit:Bool=false,action:@escaping ()->Void){
        self.icon=icon;self.title=title;self.tip=tip;self.lit=lit;self.action=action
    }
    var body:some View {
        Button(action:action){
            HStack(spacing:7){
                if !icon.isEmpty {Image(systemName:icon).font(.system(size:15,weight:.medium)).frame(minWidth:18)}
                if !title.isEmpty {Text(title).font(.system(size:13,weight:.medium)).monospacedDigit()}
            }.lineLimit(1).padding(.horizontal,9).frame(height:32).contentShape(Rectangle())
                .foregroundStyle(lit ? Color.champagne:Color.milk.opacity(hovering ? 1:0.89))
                .background(.white.opacity(hovering ? 0.14:lit ? 0.075:0),in:Capsule())
        }.buttonStyle(.plain).help(tip).onHover{hovering=$0}.accessibilityLabel(tip)
    }
}
struct ContentView:View {
    @Bindable var lesson:Lesson
    @State private var panel:Panel?
    @State private var dropping=false
    var body:some View {
        ZStack {
            Color.black
            PianoView(input:lesson.stage,onKey:lesson.key,onAdjust:lesson.adjustCamera,onError:{lesson.message=$0})
            if !lesson.immersive {
                LinearGradient(stops:[.init(color:.black.opacity(0.60),location:0),.init(color:.clear,location:0.24),
                                      .init(color:.clear,location:0.755),.init(color:.black.opacity(0.78),location:0.867),
                                      .init(color:.black.opacity(0.97),location:1)],startPoint:.top,endPoint:.bottom)
                    .allowsHitTesting(false)
                VStack(spacing:0){
                    header
                    Spacer()
                    transport
                }.disabled(lesson.loading)
                VStack {
                    if let notice=lesson.notice {Text(notice).font(.system(size:13,weight:.medium)).padding(.horizontal,16).padding(.vertical,9).background(.black.opacity(0.72),in:Capsule())}
                    else if lesson.guessingChord {EmptyView()}
                    else if let item=lesson.testItem,lesson.freshTest || lesson.pendingTest != nil {
                        VStack(spacing:4) {
                            Text(lesson.pendingTest != nil ? "准备新短句":lesson.earPreview ? "先听一遍，右手从中央 C 开始":
                                 lesson.countIn>0 ? "准备  ·  \(lesson.countIn)":item.kind == .read ? "照谱弹，保持拍子":"凭听觉弹出来")
                                .font(.system(size:14,weight:.medium)).monospacedDigit()
                            if item.kind == .read {
                                Notation(group:lesson.cues,selected:-1,offset:0,reveal:false,score:item.score,sightReading:true,choose:{_ in})
                                    .frame(width:400)
                            }
                        }.padding(.horizontal,18).padding(.vertical,10)
                            .background(.black.opacity(0.82),in:RoundedRectangle(cornerRadius:18))
                            .allowsHitTesting(false)
                    }
                    else if let backing=lesson.accompaniment,!lesson.memory,lesson.mode == .show || !lesson.playing {
                        let hint=backing.isPhraseBass ? bassHint :
                            backing.guide.map{$0.summary($0.index(at:lesson.time))} ?? backing.pattern.tip
                        Text(hint).font(.system(size:14,weight:.medium))
                            .padding(.horizontal,18).frame(height:37).background(.black.opacity(0.82),in:Capsule())
                            .allowsHitTesting(false)
                    } else if lesson.testItem != nil,lesson.mode == .show || !lesson.playing {
                        Text(lesson.playing ? "听一遍，再自己试试":"按空格继续练这句")
                            .font(.system(size:14,weight:.medium)).padding(.horizontal,18)
                            .frame(height:37).background(.black.opacity(0.82),in:Capsule()).allowsHitTesting(false)
                    } else if let study=lesson.song.study, lesson.mode == .show || !lesson.playing {
                        StudyCoach(lesson:lesson,study:study).allowsHitTesting(true)
                    } else if lesson.mode != .show {
                        PracticePrompt(lesson:lesson)
                        if !lesson.reducingHints && lesson.falling == .hidden && lesson.showsTurnHints && lesson.hands == .numbered &&
                            (lesson.song.study != nil || lesson.song.canPhrase) {
                            UpcomingNotes(lesson:lesson).allowsHitTesting(false)
                        }
                    }
                    Spacer()
                }.padding(.top,90).disabled(lesson.loading)
            } else {
                VStack{ HStack{Spacer();Tool("arrow.down.right.and.arrow.up.left","退出专注模式  Esc"){lesson.immersive=false}.background(.black.opacity(0.44),in:Circle())};Spacer() }.padding(26)
            }
            if let url=lesson.waitingFile {
                Color.black.opacity(0.35)
                VStack(spacing:14) {
                    Text("还在等待文件打开").font(.headline)
                    Text(url.lastPathComponent).lineLimit(1).truncationMode(.middle)
                    Text("可以继续等待，或从系统文件窗口重新选取。").font(.callout).foregroundStyle(.secondary)
                    HStack {
                        Button("取消"){lesson.cancelImport()}
                        Button("重新选取…"){lesson.browse(suggested:url)}.buttonStyle(.borderedProminent)
                    }
                }.padding(24).frame(width:362).background(.ultraThinMaterial,in:RoundedRectangle(cornerRadius:18))
            } else if let progress=lesson.analysis {
                Color.black.opacity(0.3)
                VStack(spacing:14) {
                    HStack {
                        Text("正在准备钢琴谱").font(.headline)
                        Spacer()
                        Text("\(Int(progress*100))%").monospacedDigit().foregroundStyle(Color.champagne)
                    }
                    ProgressView(value:progress)
                    HStack {
                        Text(analysisStage(progress)).foregroundStyle(.secondary)
                        Spacer()
                        Button("取消"){lesson.cancelImport()}
                    }
                    if lesson.pendingAudio != nil {
                        Button("停止分析，按歌名找谱"){lesson.preferScore()}.buttonStyle(.plain).foregroundStyle(Color.champagne)
                    }
                }.padding(22).frame(width:345).background(.ultraThinMaterial,in:RoundedRectangle(cornerRadius:18))
            }
            if dropping {
                RoundedRectangle(cornerRadius:20).strokeBorder(Color.champagne,lineWidth:3).padding(7)
                Text("松开以打开乐曲或关联谱库文件夹、ZIP").font(.title3).padding().background(.ultraThinMaterial,in:Capsule())
            }
        }
        .ignoresSafeArea()
        .foregroundStyle(Color.milk).tint(.champagne)
        .onAppear{lesson.start()}
        .sheet(isPresented:$lesson.findingScore){ScoreFinder(lesson:lesson).preferredColorScheme(.dark)}
        .dropDestination(for:URL.self){urls,_ in lesson.dropScores(urls)} isTargeted:{dropping=$0}
        .sheet(isPresented:$lesson.desk,onDismiss:{lesson.stopExample()}){ScoreDesk(lesson:lesson).preferredColorScheme(.dark)}
        .sheet(isPresented:$lesson.curriculum){Curriculum(lesson:lesson).preferredColorScheme(.dark)}
        .sheet(isPresented:$lesson.report){Report(lesson:lesson).preferredColorScheme(.dark).onDisappear{lesson.stopReplay()}}
        .alert("Ivory",isPresented:Binding(get:{lesson.message != nil},set:{if !$0 {lesson.message=nil}})){
            if lesson.failedAudio != nil {Button("按歌名找谱"){lesson.preferScore()}}
            Button("好"){lesson.failedAudio=nil;lesson.message=nil}
        } message:{Text(lesson.message ?? "")}
    }
    func panelTool(_ p:Panel,_ icon:String,_ label:String,_ help:String,lit:Bool=false)->some View {
        Tool(icon,label,help,lit:lit){panel=p}
            .popover(isPresented:Binding(get:{panel==p},set:{if !$0 && panel==p {panel=nil}})) {
                PanelView(lesson:lesson,panel:p,close:{panel=nil}).preferredColorScheme(.dark)
            }
    }
    private var divider:some View {
        Rectangle().fill(.white.opacity(0.18)).frame(width:1,height:17).padding(.horizontal,5)
    }
    private var header:some View {
        HStack(alignment:.center,spacing:12) {
            Button{panel = .piece}label:{
                HStack(spacing:19) {
                    Text("IVORY").font(.custom("Baskerville",size:26)).tracking(4.5).foregroundStyle(Color.champagne)
                    Rectangle().fill(.white.opacity(0.26)).frame(width:1,height:31)
                    VStack(alignment:.leading,spacing:5) {
                        HStack(spacing:8) {
                            Text(lesson.song.displayTitle).lineLimit(1).truncationMode(.middle).font(.system(size:19,weight:.semibold,design:.serif))
                            Image(systemName:"chevron.down").font(.system(size:10,weight:.bold))
                        }
                        HStack(spacing:8){
                            Text(lesson.song.isCover ? lesson.song.practiceDetail:lesson.song.printed != nil ? "MusicXML · "+lesson.song.meter:lesson.song.isPianoLine ? "伴奏提取":lesson.song.isAudio ? "混音转音符 · 估速":lesson.song.meter)
                            Text("·")
                            Text("♩ \(lesson.song.tempo(at:lesson.time).bpm*lesson.rate, specifier:"%.1f")")
                            Text("·")
                            Text(fingeringLabel)
                        }.font(.system(size:11,weight:.medium)).lineLimit(1).monospacedDigit().foregroundStyle(.white.opacity(0.72))
                    }
                }.contentShape(Rectangle())
            }.buttonStyle(.plain).help("当前乐曲与最近打开")
                .popover(isPresented:Binding(get:{panel == .piece},set:{if !$0 {panel=nil}})){
                    PanelView(lesson:lesson,panel:.piece,close:{panel=nil}).preferredColorScheme(.dark)
                }
            Spacer(minLength:4)
            HStack(spacing:3) {
                Tool("magnifyingglass","找谱","搜索歌曲与乐谱  ⌘F"){lesson.findScore()}
                Tool("folder.badge.plus","导入","导入乐谱、MIDI 或歌曲  ⌘O"){lesson.browse()}
                divider
                Tool("book","课程","打开钢琴课程",lit:lesson.song.study != nil){lesson.pause();lesson.curriculum=true}
                Tool("music.note.list","读谱","查看当前乐句的五线谱、手位与听辨",lit:lesson.route != nil){lesson.openDesk()}.disabled(lesson.cues.isEmpty)
                if lesson.hasPracticeRecord {Tool("chart.bar.xaxis","练习记录  ⌘R"){lesson.openReport()}}
                divider
                panelTool(.keyboard,lesson.micLive ? "mic.fill":lesson.micEnabled ? "mic":"pianokeys",
                          lesson.micLive ? lesson.heardNotes:lesson.micEnabled || lesson.devices.isEmpty ? "":"MIDI",
                          "琴键与输入",lit:lesson.micEnabled || !lesson.devices.isEmpty)
                if lesson.accompaniment==nil && lesson.song.study==nil && (!lesson.song.isPianoLine || lesson.song.tracks.count>1 || lesson.song.isNight) {
                    panelTool(.tracks,"slider.horizontal.3","","音轨与编排")
                }
                if lesson.framing != nil && lesson.camera != .overview {
                    Tool("arrow.uturn.backward","恢复自动跟随"){lesson.framing=nil}
                }
                Tool(lesson.camera.icon,"\(lesson.camera.rawValue) · 切换到\(lesson.camera.next.rawValue) · 右键选镜头"){lesson.cycleCamera()}
                    .contextMenu {
                        Picker("镜头",selection:Binding(get:{lesson.camera},set:lesson.selectCamera)) {
                            ForEach(CameraMode.allCases,id:\.self) {mode in Text(mode.rawValue).tag(mode)}
                        }.pickerStyle(.inline).labelsHidden()
                    }
                Tool("arrow.up.left.and.arrow.down.right","专注模式  ⌘I"){lesson.immersive=true}
            }.fixedSize()
        }.padding(.horizontal,32).padding(.top,35)
    }
    private var fingeringLabel:String {
        if lesson.accompaniment?.guide != nil {return "自动配伴奏 · 建议指法"}
        if lesson.song.study != nil {return "固定指法"}
        if lesson.song.isCover && lesson.version == .playable {return "建议指法"}
        let printed=lesson.song.printed?.fingers.isEmpty==false && lesson.version != .line
        return lesson.version.label+(printed ? " · 谱面与建议指法":" · 建议指法")
    }
    private func analysisStage(_ fraction:Double)->String {
        if fraction<0.04 {return "读取本地歌曲"}
        if fraction<0.08 {return "核对曲谱与录音"}
        if fraction<0.25 {return "分离人声与乐器"}
        if fraction<0.70 {return "识别旋律与节奏"}
        if fraction<0.84 {return "辨认前奏与间奏"}
        if fraction<0.95 {return "编配低音与和弦"}
        return "安排左右手与踏板"
    }
    private var bassHint:String {
        if lesson.part == .both {return "右手照旧，左手只弹低音"}
        return lesson.mode == .show ? "听低音落在哪一拍":"听着右手，在原来的拍点弹低音"
    }
    private var transport:some View {
        VStack(spacing:9) {
            HStack(spacing:6) {
                if let backing=lesson.accompaniment {
                    if let guide=backing.guide,!lesson.memory {
                        HarmonyStrip(lesson:lesson,guide:guide)
                    } else if !lesson.memory {
                        let label=backing.label(at:lesson.time)
                        if !label.isEmpty {
                            Text(label).foregroundStyle(Color.frost)
                                .font(.system(size:15,weight:.medium,design:.rounded)).monospacedDigit().lineLimit(1)
                        }
                        if !backing.isPhraseBass && lesson.part != .right && lesson.mode != .show && lesson.playing {
                            Text(backing.pattern.action).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                        }
                    }
                } else if lesson.song.study?.usesPedal != false || lesson.pedalMode != .off || !lesson.pedalPlan.playback.isEmpty {
                    PedalStrip(lesson:lesson){panel = .pedal}
                        .popover(isPresented:Binding(get:{panel == .pedal},set:{if !$0 {panel=nil}})) {
                            PanelView(lesson:lesson,panel:.pedal,close:{panel=nil}).preferredColorScheme(.dark)
                        }
                }
                if lesson.mode == .show && lesson.part == .both && !lesson.original &&
                    lesson.segment==nil && !lesson.loop && !lesson.choosingEnd,
                   let chord=lesson.harmony.at(lesson.time) {
                    ViewThatFits(in:.horizontal) {
                        HStack(spacing:7) {
                            Text("伴奏").font(.caption).foregroundStyle(Color.milk.opacity(0.72))
                            Text(chord.symbol).font(.system(size:19,weight:.semibold,design:.rounded))
                        }.fixedSize()
                        Color.clear.frame(width:0,height:1)
                    }
                    .foregroundStyle(Color.frost).shadow(color:.black,radius:3)
                    .help("本次踏板内的伴奏音  "+chord.tones)
                    .accessibilityLabel("伴奏和弦 "+chord.symbol+"  "+chord.tones)
                }
                Spacer(minLength:0)
                if let task=lesson.backingDue,lesson.offersHarmony || lesson.canLearnBacking {
                    Tool("music.quarternote.3","复测伴奏","先听旋律，试着自己配伴奏"){lesson.resumeBacking(task)}
                } else if lesson.offersHarmony {
                    Tool("music.quarternote.3","自动配伴奏","自动配伴奏，听整曲双手示范"){lesson.accompanyMelody()}
                } else if lesson.canLearnBacking {
                    Tool("music.quarternote.3","练伴奏","从这句的左手低音开始练习"){lesson.learnBacking()}
                }
                if lesson.hasTwoHands && lesson.route==nil {
                    HandSwitch(lesson:lesson)
                }
                if !lesson.memory {panelTool(.hands,"hand.raised.fingers.spread","","指法与提示")}
                if let practice=lesson.accompaniment {
                    if practice.isPhraseBass,let id=practice.origin.segment?.phrase {
                        Text("第 \(id+1) 句 · 低音").font(.callout).foregroundStyle(Color.frost)
                    } else {BackingSwitch(lesson:lesson,practice:practice)}
                } else if lesson.song.isPianoLine && lesson.comparisonSources.count>1 {
                    panelTool(.compare,"waveform",lesson.original ? lesson.comparisonSource.rawValue:lesson.segmentNeedsCheck && !lesson.memory ? "核听本句":"对照",
                              "对照录音和钢琴示范",lit:lesson.original)
                } else if lesson.song.isAudio && lesson.comparisonSources.contains(.recording) {
                    Tool("waveform","原曲",lesson.original ? "切回钢琴改编":"对照原曲",lit:lesson.original){
                        lesson.compare(lesson.original ? .piano:.recording)
                    }
                } else if lesson.canSolo {
                    Tool("pianokeys.inverse","独奏","只听教学音轨",lit:lesson.pianoOnly){lesson.togglePiano()}
                }
                if let practice=lesson.accompaniment {
                    Tool("xmark",practice.isPhraseBass ? "退出低音练习，回到这句右手":"退出伴奏练习，回到乐曲"){lesson.finishBacking()}
                } else if lesson.segment != nil {
                    if let route=lesson.route {
                        Tool("arrow.counterclockwise",route.current.rawValue,"重新开始这一步"){lesson.rehearse(route.current)}
                    } else if lesson.segment?.phrase != nil {
                        PhraseMenu(lesson:lesson)
                    } else {Text(lesson.segmentName ?? "").font(.callout).foregroundStyle(Color.champagne)}
                    if lesson.route != nil || lesson.segment?.phrase==nil {
                        Tool("xmark",lesson.touchDrill == nil ? "退出分句练习":"退出专项练习，回到完整示范"){lesson.exitSegment()}
                    }
                } else if lesson.loop || lesson.choosingEnd {
                    LoopRange(lesson:lesson)
                } else if !lesson.playablePhrases.isEmpty {
                    PhraseMenu(lesson:lesson)
                } else if lesson.song.study != nil && !lesson.earPreview && !lesson.freshTest && lesson.pendingTest==nil {
                    if lesson.offersTouchDrills {
                        ForEach(TouchDrill.allCases,id:\.self){drill in
                            Tool("","练"+drill.rawValue,"练"+drill.rawValue+"，"+drill.guide){
                                lesson.practiceTouch(drill)
                            }.disabled(!lesson.ready)
                        }
                    }
                    Tool("ear","听后模仿","先听，再撤掉提示背奏"){lesson.listenThenPlay()}.disabled(!lesson.ready)
                }
            }.frame(height:48)
            TimelineBar(lesson:lesson)
            HStack(spacing:0) {
                ActivitySwitch(lesson:lesson).frame(maxWidth:.infinity,alignment:.leading)
                HStack(spacing:18) {
                    Tool("backward.end.fill","上一个音  ←"){lesson.step(-1)}
                    Button{lesson.toggle()}label:{
                        ZStack {
                            Circle().fill(LinearGradient(colors:[Color(red:1,green:0.94,blue:0.79),Color.champagne],startPoint:.top,endPoint:.bottom))
                            if (lesson.playing || lesson.ready || lesson.visualDemo || (lesson.visualPractice && !lesson.audioFailed)) && !lesson.loading {
                                Image(systemName:lesson.playing ? "pause.fill":"play.fill").font(.system(size:19,weight:.semibold)).offset(x:lesson.playing ? 0:1).foregroundStyle(Color.black)
                            } else if lesson.audioFailed && !lesson.loading {
                                Image(systemName:"arrow.clockwise").font(.system(size:19,weight:.semibold)).foregroundStyle(.black)
                            } else {ProgressView().controlSize(.small)}
                        }.frame(width:48,height:48).shadow(color:.champagne.opacity(0.23),radius:13)
                    }.buttonStyle(.plain).help(lesson.playing ? "暂停  空格":lesson.audioFailed ? "重试音频输出":lesson.visualDemo ? "静音示范  空格":"播放  空格").accessibilityLabel(lesson.playing ? "暂停":lesson.audioFailed ? "重试音频输出":lesson.visualDemo ? "静音示范":"播放")
                    .disabled((!lesson.playing && !lesson.ready && !lesson.visualDemo && !lesson.visualPractice && !lesson.audioFailed) || lesson.loading)
                    Tool("forward.end.fill","下一个音  →"){lesson.step(1)}
                }
                HStack(spacing:6){
                    panelTool(.speed,"gauge.with.dots.needle.50percent",String(format:"%.2f×",lesson.rate),"播放速度")
                    if lesson.canSetLoop {
                        Tool("repeat",lesson.choosingEnd ? "取消":"循环",lesson.loopAction+"  ⌘L",lit:lesson.loop || lesson.choosingEnd) {
                            lesson.loopButton()
                        }
                    }
                    panelTool(.sound,lesson.volume==0 || lesson.visualDemo ? "speaker.slash":"speaker.wave.2",lesson.visualDemo ? "静音示范":"","音量与钢琴音源")
                }.frame(maxWidth:.infinity,alignment:.trailing)
            }
        }.padding(.horizontal,28).padding(.bottom,18)
    }
}

struct PracticePrompt:View {
    let lesson:Lesson
    var body:some View {
        let acoustic=lesson.results.acoustic || lesson.micLive
        HStack(spacing:12){
            if lesson.countIn>0 {
                Text("准备  ·  \(lesson.countIn)").monospacedDigit()
            } else if lesson.playing && lesson.memory {
                Text("凭记忆弹奏")
            } else if let event=lesson.pedalTarget {
                if lesson.route?.current == .pedal,let note=lesson.targets.last(where:{$0.start<=event.time && $0.end>event.time}) {
                    Text("按住 "+note.label)
                }
                Text(event.down ? "踩下右踏板  ·  按住 ⇧":"抬起右踏板  ·  松开 ⇧")
            } else if let cue=lesson.waiting {
                if lesson.listeningHelp != nil {
                    Button(action:lesson.hearWaitingGroup) {
                        Label("听这一组",systemImage:"play.fill")
                            .foregroundStyle(Color.champagne).padding(.vertical,6)
                    }.buttonStyle(.plain)
                } else if lesson.micLive && cue.pitches.count>1 {
                    Text("和弦可以逐音弹").foregroundStyle(.secondary)
                } else if let tip=(acoustic ? nil:lesson.atDifficultSpot) ?? lesson.turnTip(cue) {
                    Text(tip).foregroundStyle(.secondary)
                }
                ForEach(cue.notes) {n in
                    let finger = !lesson.showsFingerNumbers || lesson.motion?.limitedNotes.contains(n.id)==true ? "":" \(n.finger) 指"
                    Text("\(n.left ? "左":"右")手\(finger)  \(n.label)").foregroundStyle(n.left ? Color.frost:.champagne)
                }
                if !lesson.micLive && (lesson.devices.isEmpty || lesson.usedComputer),
                   let hint=lesson.song.canPhrase ? lesson.keyboardHint(cue):lesson.studyKeys(cue) {
                    Text("键盘 "+hint).font(.system(size:12,weight:.medium,design:.rounded))
                        .padding(.horizontal,7).padding(.vertical,3).background(.white.opacity(0.1),in:RoundedRectangle(cornerRadius:5))
                }
            } else if lesson.playing,!acoustic,let exercise=lesson.exercise,exercise.step == .drill {
                Text(exercise.prompt)
            } else if lesson.playing {
                Text(lesson.reducingHints ? "跟着色条弹":acoustic || lesson.results.last.isEmpty ? "跟随光点落键":lesson.results.last)
            } else {Text(lesson.segment?.retest==true && lesson.memory ? "复测 · 按空格，听两拍再弹":"按空格开始")}
            if !acoustic,let p=lesson.mistake,lesson.mode == .wait {Text("刚才是 \(Keys.name(p))").foregroundStyle(.orange)}
        }.font(.system(size:14,weight:.medium)).padding(.horizontal,18).frame(height:37).background(.black.opacity(0.82),in:Capsule())
            .accessibilityElement(children:.combine)
    }
}
