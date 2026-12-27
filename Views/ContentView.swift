import SwiftUI

extension Color {
    static let champagne=Color(red:1,green:0.836,blue:0.56)
    static let frost=Color(red:0.59,green:0.818,blue:1)
    static let milk=Color(red:1,green:0.956,blue:0.893)
}
enum Panel: String,Identifiable {
    case library,tracks,practice,scene,keyboard,speed,loop,sound,hands,pedal,compare
    var id:String{rawValue}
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
            PianoView(input:lesson.stage,onKey:lesson.key,onError:{lesson.message=$0})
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
                    else if let study=lesson.song.study, lesson.mode == .show || !lesson.playing {
                        StudyCoach(lesson:lesson,study:study).allowsHitTesting(true)
                    } else if lesson.mode != .show {
                        PracticePrompt(lesson:lesson)
                        if !lesson.rolls && lesson.hints && lesson.numbers && !lesson.memory &&
                            lesson.route?.current != .fewer && (lesson.song.study != nil || lesson.song.canPhrase) {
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
                        Text(lesson.separating ? "正在提取钢琴伴奏":"正在为歌曲编配钢琴").font(.headline)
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
    private var header:some View {
        HStack(alignment:.center,spacing:12) {
            Button{panel = .library}label:{
                HStack(spacing:19) {
                    Text("IVORY").font(.custom("Baskerville",size:26)).tracking(4.5).foregroundStyle(Color.champagne)
                    Rectangle().fill(.white.opacity(0.26)).frame(width:1,height:31)
                    VStack(alignment:.leading,spacing:5) {
                        HStack(spacing:8) {
                            Text(lesson.song.title).lineLimit(1).truncationMode(.middle).font(.system(size:19,weight:.semibold,design:.serif))
                            Image(systemName:"chevron.down").font(.system(size:10,weight:.bold))
                        }
                        HStack(spacing:8){
                            Text(lesson.song.isCover ? lesson.song.arrangementSource:lesson.song.printed != nil ? "MusicXML · "+lesson.song.meter:lesson.song.isPianoLine ? "伴奏提取":lesson.song.isAudio ? "混音转音符 · 估速":lesson.song.meter)
                            Text("·")
                            Text("♩ \(lesson.song.tempo(at:lesson.time).bpm, specifier:"%.1f")")
                            Text("·")
                            Text(lesson.song.study != nil ? "固定指法":lesson.version.rawValue+((lesson.song.printed?.fingers.isEmpty==false && lesson.version != .line) ? " · 谱面与建议指法":" · 建议指法"))
                        }.font(.system(size:11,weight:.medium)).monospacedDigit().foregroundStyle(.white.opacity(0.72))
                    }
                }.contentShape(Rectangle())
            }.buttonStyle(.plain).help("曲库与最近打开的歌曲")
                .popover(isPresented:Binding(get:{panel == .library},set:{if !$0 {panel=nil}})){
                    PanelView(lesson:lesson,panel:.library,close:{panel=nil}).preferredColorScheme(.dark)
                }
            Spacer(minLength:4)
            HStack(spacing:6) {
                Tool("music.note.list","读谱","听辨、读谱与分步练习",lit:lesson.route != nil){lesson.openDesk()}.disabled(!lesson.ready)
                Tool("book","课程","打开钢琴课程",lit:lesson.song.study != nil){lesson.pause();lesson.curriculum=true}
                if lesson.micEnabled || !lesson.devices.isEmpty {
                    panelTool(.keyboard,lesson.micEnabled ? "mic.fill":"pianokeys",lesson.micLive ? (lesson.micNote.map(Keys.name) ?? "听琴"):"MIDI","麦克风、电钢琴与电脑键盘",lit:true)
                }
                Tool("magnifyingglass","找谱","搜索歌曲与乐谱  ⌘F",lit:lesson.song.isAudio){lesson.findScore()}
                Tool("folder.badge.plus","导入","导入乐谱、MIDI 或歌曲  ⌘O"){lesson.browse()}
                Menu {
                    Button("琴键与输入",systemImage:"pianokeys"){panel = .keyboard}
                    Button("音轨与伴奏",systemImage:"slider.horizontal.3"){panel = .tracks}
                    Button("视角与提示",systemImage:"camera.viewfinder"){panel = .scene}
                    Divider()
                    Toggle("88 键全景",isOn:$lesson.overview)
                    Button("专注模式",systemImage:"arrow.up.left.and.arrow.down.right"){lesson.immersive=true}
                    Button("练习记录",systemImage:"chart.bar.xaxis"){lesson.openReport()}
                } label:{Image(systemName:"ellipsis.circle").font(.system(size:18)).frame(width:34,height:32)}
                    .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize().accessibilityLabel("更多设置")
                    .popover(isPresented:Binding(get:{panel == .tracks || panel == .scene ||
                        (panel == .keyboard && !lesson.micEnabled && lesson.devices.isEmpty)},set:{if !$0 {panel=nil}})){
                        if let panel {PanelView(lesson:lesson,panel:panel,close:{self.panel=nil}).preferredColorScheme(.dark)}
                    }
            }.fixedSize()
        }.padding(.horizontal,32).padding(.top,35)
    }
    private func analysisStage(_ fraction:Double)->String {
        if lesson.processing == .cover {
            if fraction<0.04 {return "读取本地歌曲"}
            if fraction<0.08 {return "核对本机曲谱与录音节拍"}
            if fraction<0.25 {return "分离人声、低音与乐器"}
            if fraction<0.70 {return "跟随原唱的音高与节奏"}
            if fraction<0.78 {return "辨认前奏与间奏"}
            if fraction<0.84 {return "分析节拍和速度变化"}
            if fraction<0.95 {return "编配低音与和声"}
            return "安排双手与踏板"
        }
        if !lesson.separating {return "本机分析音高和节奏"}
        if fraction<0.14 {return "分离人声、钢琴与其他乐器"}
        if fraction<0.66 {return "从原曲独立提取第二份钢琴声部"}
        if fraction<0.844 {return "比对人声与钢琴起音"}
        return "核对触键、余音和重复乐句"
    }
    private var transport:some View {
        VStack(spacing:9) {
            HStack(spacing:14) {
                if lesson.song.study?.usesPedal != false || lesson.pedalMode != .off || !lesson.pedalPlan.events.isEmpty {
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
            if lesson.segment != nil {
                HStack(spacing:12) {
                    Text(lesson.segmentName ?? "").monospacedDigit().foregroundStyle(Color.champagne)
                    if lesson.segmentNeedsCheck && !lesson.memory {
                        Button{panel = .compare} label:{Image(systemName:"ear").foregroundStyle(Color.champagne)}.help("本句有不确定的音，先听分离钢琴")
                    }
                    if let route=lesson.route {
                        Button("重新开始"){lesson.rehearse(route.current)}
                    } else {
                        Button("听示范"){lesson.retry(.show)}
                        Button("跟节拍"){lesson.retry(.tempo)}
                    }
                    Button("退出"){lesson.exitSegment()}
                }.buttonStyle(.plain).font(.callout)
                    .padding(.horizontal,14).padding(.vertical,6).background(.black.opacity(0.72),in:Capsule())
            } else if lesson.loop || lesson.choosingEnd {
                HStack(spacing:13){
                    Image(systemName:"repeat")
                    Text(lesson.choosingEnd ? "已定起点，移到结尾后设置 B":"\(Keys.position(lesson.a)) – \(Keys.position(lesson.b))").monospacedDigit()
                    Button("取消"){lesson.cancelLoop()}
                }.font(.caption).foregroundStyle(Color.champagne).buttonStyle(.plain)
                    .padding(.horizontal,14).padding(.vertical,6).background(.black.opacity(0.72),in:Capsule())
            }
                if !lesson.phrases.isEmpty {
                    if lesson.segment==nil {
                        let pickup=lesson.phrases.first?.recommended==false
                        Tool("music.note",lesson.song.isPianoLine ? "练五音":pickup ? "练推荐句":"练第一句",lesson.song.isPianoLine ? "从五音短句开始等我弹":pickup ? "从推荐乐句开始等我弹":"从乐谱第一句开始等我弹",lit:true){lesson.firstPhrase()}
                    }
                    PhraseMenu(lesson:lesson)
                    if lesson.segment==nil && (!lesson.song.isAudio || lesson.song.isCover) {
                        let melody=lesson.version == .line || (lesson.song.isCover && lesson.version == .easy)
                        Tool("waveform.path",melody ? "还原双手":lesson.song.isCover ? "只练旋律":"钢琴主线","在单旋律和双手弹奏间切换",lit:melody){
                            lesson.selectVersion(melody ? (lesson.song.printed==nil ? .playable:.original):.line)
                        }
                    }
                }
            }.frame(height:48)
            TimelineBar(lesson:lesson)
            HStack(spacing:0) {
                HStack(spacing:5) {
                    panelTool(.practice,"graduationcap",lesson.mode.rawValue,"学习模式与编排",lit:lesson.mode != .show)
                    panelTool(.hands,"hand.raised.fingers.spread",lesson.handTitle,"左右手与建议指法")
                    if lesson.song.isPianoLine {
                        panelTool(.compare,"waveform",lesson.original ? lesson.playerName:"对照","原曲、分离钢琴与教学钢琴",lit:lesson.original)
                    } else if lesson.song.isAudio {
                        Tool("waveform","原曲",lesson.original ? "切回钢琴改编":"对照原曲",lit:lesson.original){lesson.compare()}
                    } else if lesson.song.study != nil && lesson.playing {
                        Tool("arrow.counterclockwise","重练","重新练这一课"){lesson.studyRun(.wait)}
                    } else if lesson.version != .line {
                        Tool("pianokeys.inverse","独奏","只听教学音轨",lit:lesson.pianoOnly){lesson.togglePiano()}
                    }
                }.frame(maxWidth:.infinity,alignment:.leading)
                HStack(spacing:18) {
                    Tool("backward.end.fill","上一个音  ←"){lesson.step(-1)}
                    Button{lesson.toggle()}label:{
                        ZStack {
                            Circle().fill(LinearGradient(colors:[Color(red:1,green:0.94,blue:0.79),Color.champagne],startPoint:.top,endPoint:.bottom))
                            if (lesson.ready || lesson.visualDemo || (lesson.visualPractice && !lesson.audioFailed)) && !lesson.loading {
                                Image(systemName:lesson.playing ? "pause.fill":"play.fill").font(.system(size:19,weight:.semibold)).offset(x:lesson.playing ? 0:1).foregroundStyle(Color.black)
                            } else if lesson.audioFailed && !lesson.loading {
                                Image(systemName:"arrow.clockwise").font(.system(size:19,weight:.semibold)).foregroundStyle(.black)
                            } else {ProgressView().controlSize(.small)}
                        }.frame(width:48,height:48).shadow(color:.champagne.opacity(0.23),radius:13)
                    }.buttonStyle(.plain).help(lesson.audioFailed ? "重试音频输出":lesson.playing ? "暂停  空格":lesson.visualDemo ? "静音示范  空格":"播放  空格").accessibilityLabel(lesson.audioFailed ? "重试音频输出":lesson.playing ? "暂停":lesson.visualDemo ? "静音示范":"播放")
                    .disabled((!lesson.ready && !lesson.visualDemo && !lesson.visualPractice && !lesson.audioFailed) || lesson.loading)
                    Tool("forward.end.fill","下一个音  →"){lesson.step(1)}
                }
                HStack(spacing:6){
                    panelTool(.speed,"gauge.with.dots.needle.50percent",String(format:"%.2f×",lesson.rate),"播放速度")
                    panelTool(.loop,"repeat","循环","划定练习乐句",lit:lesson.loop)
                    panelTool(.sound,lesson.volume==0 || lesson.visualDemo ? "speaker.slash":"speaker.wave.2",lesson.visualDemo ? "静音示范":"","音量和伴奏")
                }.frame(maxWidth:.infinity,alignment:.trailing)
            }
        }.padding(.horizontal,28).padding(.bottom,18)
    }
}

struct PracticePrompt:View {
    let lesson:Lesson
    var body:some View {
        HStack(spacing:12){
            if lesson.countIn>0 {
                Text("准备  ·  \(lesson.countIn)").monospacedDigit()
            } else if let event=lesson.pedalTarget {
                if lesson.route?.current == .pedal,let note=lesson.targets.last(where:{$0.start<=event.time && $0.end>event.time}) {
                    Text("按住 "+note.label)
                }
                Text(event.down ? "踩下右踏板  ·  按住 ⇧":"抬起右踏板  ·  松开 ⇧")
            } else if let cue=lesson.waiting {
                if let tip=lesson.turnTip(cue) {Text(tip).foregroundStyle(.secondary)}
                ForEach(cue.notes) {n in
                    let finger=lesson.motion?.limitedNotes.contains(n.id)==true ? "":" \(n.finger) 指"
                    Text("\(n.left ? "左":"右")手\(finger)  \(n.label)").foregroundStyle(n.left ? Color.frost:.champagne)
                }
                if !lesson.micLive && (lesson.devices.isEmpty || lesson.usedComputer),
                   let hint=lesson.song.canPhrase ? lesson.keyboardHint(cue):lesson.studyKeys(cue) {
                    Text("键盘 "+hint).font(.system(size:12,weight:.medium,design:.rounded))
                        .padding(.horizontal,7).padding(.vertical,3).background(.white.opacity(0.1),in:RoundedRectangle(cornerRadius:5))
                }
            } else if lesson.playing {
                Text(lesson.memory ? "凭记忆弹奏":lesson.results.last.isEmpty ? "跟随光点落键":lesson.results.last)
            } else {Text("按空格开始")}
            if let p=lesson.mistake,lesson.mode == .wait {Text("刚才是 \(Keys.name(p))").foregroundStyle(.orange)}
        }.font(.system(size:14,weight:.medium)).padding(.horizontal,18).frame(height:37).background(.black.opacity(0.82),in:Capsule())
            .accessibilityElement(children:.combine)
    }
}
