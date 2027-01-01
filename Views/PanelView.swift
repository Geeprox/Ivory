import SwiftUI

struct MIDICheck:View {
    let monitor:MIDIInput.Monitor
    private var pedal:String {
        guard let value=monitor.pedal?.value else {return "试踩踏板"}
        return value==0 ? "已抬起":value<64 ? "浅踩":"已踩下"
    }
    var body:some View {
        HStack(spacing:12) {
            if let hit=monitor.strike {
                Text(Keys.name(hit.pitch)).font(.system(size:18,weight:.semibold,design:.rounded))
                    .foregroundStyle(Color.champagne).frame(minWidth:38,alignment:.leading)
                Text("力度 \(hit.velocity)").monospacedDigit().fixedSize()
                GeometryReader {area in
                    Capsule().fill(.white.opacity(0.12))
                        .overlay(alignment:.leading) {
                            Capsule().fill(Color.champagne).frame(width:area.size.width*CGFloat(hit.velocity)/127)
                        }
                }.frame(height:4).accessibilityHidden(true)
            } else {
                Text("弹一个音试试").foregroundStyle(.secondary)
                Spacer()
            }
            Divider().frame(height:15)
            Label {
                Text(pedal)
            } icon: {
                let depth=Double(monitor.pedal?.value ?? 0)/127
                VStack(spacing:2) {
                    Capsule().frame(width:19,height:5)
                        .rotationEffect(.degrees(-22*(1-depth)),anchor:.leading)
                    Capsule().frame(width:21,height:1.5).opacity(0.6)
                }.offset(y:3)
            }.foregroundStyle((monitor.pedal?.value ?? 0)>0 ? Color.champagne:Color.secondary)
            .frame(width:85,alignment:.leading)
            .accessibilityLabel(monitor.pedal==nil ? pedal:"延音踏板"+pedal)
        }.frame(height:24).accessibilityElement(children:.combine)
    }
}

struct PanelView:View {
    @Bindable var lesson:Lesson
    @State var monitor=MIDIInput.Monitor()
    var panel:Panel
    var close:()->Void
    var body:some View {
        VStack(alignment:.leading,spacing:14){
            switch panel {
            case .pedal:pedal
            case .compare:comparison
            case .piece:piece
            case .tracks:tracks
            case .hands:hands
            case .keyboard:keyboard
            case .speed:speed
            case .sound:sound
            }
        }.font(.system(size:13)).tint(.champagne).padding(20)
            .frame(width:panel == .tracks ? 420:365,alignment:.leading)
    }
    func heading(_ s:String) -> some View {
        Text(s).font(.system(size:17,weight:.semibold))
    }
    func note(_ s:String) -> some View {
        Text(s).font(.system(size:12)).lineSpacing(3).foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)
    }
    func action(_ text:String,_ icon:String, handler:@escaping ()->Void) -> some View {
        Button {close();handler()}label:{
            HStack {
                Image(systemName:icon).frame(width:19).foregroundStyle(Color.champagne)
                Text(text).lineLimit(1).truncationMode(.middle)
                Spacer()
                Image(systemName:"chevron.right").foregroundStyle(.tertiary).imageScale(.small)
            }.contentShape(Rectangle())
        }.buttonStyle(.plain)
    }
    var piece:some View {
        let score=lesson.song
        let recent=lesson.recentSongs.prefix(lesson.currentEntry==nil ? 4:5)
        return Group {
            heading(score.displayTitle).lineLimit(2)
            if let sheet=score.printed {
                note("MusicXML · \(sheet.bars.count) 小节 · \(sheet.fingers.count) 个谱面指号")
                if !sheet.warnings.isEmpty {note(sheet.warnings.joined(separator:"。"))}
            } else if let study=score.study {
                note("\(study.level.title) · 第 \(study.number) 课")
            } else {
                note("\(score.notes.count) 个音符 · \(score.tracks.count) 条音轨")
            }
            if score.isCover {
                action("导出 MIDI…","square.and.arrow.up"){lesson.exportCover()}
            }
            if let url=score.url {
                action("在访达中显示","folder"){NSWorkspace.shared.activateFileViewerSelecting([url])}
                    .help(url.lastPathComponent)
            }
            if !recent.isEmpty {
                Divider()
                note("最近打开")
                ForEach(recent){entry in
                    if entry.id==lesson.currentEntry?.id {
                        HStack {
                            Image(systemName:"waveform").frame(width:19)
                            Text(entry.title).lineLimit(1).truncationMode(.middle)
                        }.foregroundStyle(Color.champagne).accessibilityElement(children:.combine)
                            .accessibilityValue("当前乐曲")
                    } else {
                        action(entry.title,"clock"){lesson.reopen(entry)}
                            .help(entry.file?.lastPathComponent ?? entry.title)
                    }
                }
            }
        }
    }
    var pedal:some View {
        Group {
            heading("延音踏板")
            Picker("踏板",selection:Binding(get:{lesson.pedalMode},set:lesson.changePedal)) {
                ForEach(PedalMode.allCases,id:\.self){p in Text(p.rawValue).tag(p)}
            }.labelsHidden().pickerStyle(.segmented)
            if lesson.pedalMode == .manual {
                note("按住 ⇧ 或踩右踏板。金条到白线时踩下，空隙处松开。")
                ProgressView("踏板行程",value:Double(lesson.pedalLevel),total:127)
                    .accessibilityValue("\(lesson.pedalLevel) / 127")
            } else if lesson.pedalMode == .auto {
                note(lesson.pedalPlan.playback.isEmpty ? "这一段不用踏板。":lesson.pedalPlan.depths.isEmpty ? "金条到白线时踩下，空隙处松开。":"跟随踏板图标调整深浅。")
            }
            action("学会换踏板","graduationcap"){lesson.load(Study.change.score)}
        }
    }
    var comparison:some View {
        Group {
            heading("对照试听")
            Picker("试听音源",selection:Binding(get:{lesson.comparisonSource},set:{selection in
                lesson.compare(selection,fromPhrase:!lesson.playing && lesson.segment != nil)
            })) {
                ForEach(lesson.comparisonSources,id:\.self){item in Text(item.rawValue).tag(item)}
            }.pickerStyle(.segmented).labelsHidden()
            action(lesson.segment != nil ? "从句首重听":lesson.loop ? "从选段开头重听":"循环试听练习片段 · 6 秒","arrow.counterclockwise"){
                lesson.compare(lesson.comparisonSource,fromPhrase:true)
            }
            if lesson.song.skippedAttacks != nil {
                Divider()
                if lesson.compactCount>0 {
                    Picker("教学音区",selection:Binding(get:{lesson.recordedRegister},set:{lesson.setRecordedRegister($0)})) {
                        Text("入门音区").tag(false)
                        Text("识别音区").tag(true)
                    }.pickerStyle(.segmented)
                    note(lesson.recordedRegister ? "按提取的音高演奏，保留高低声部之间的跳跃。" :
                         "为减少大跳，部分高音乐句移低一个八度，共 \(lesson.compactCount) 个音。")
                }
                note("只跟练主线，待确认的候选音不计分。")
            } else {
                note("教学钢琴按识别出的音符重新演奏，可能有漏音或残留。")
            }
        }
    }
    var visualAids:some View {
        Group {
            if lesson.showsVisualAids {
                Picker("音符",selection:$lesson.falling) {
                    ForEach(FallingNotes.allCases,id:\.self){Text($0.rawValue).tag($0)}
                }.pickerStyle(.segmented)
                Picker("手部",selection:$lesson.hands) {
                    ForEach(HandDisplay.allCases,id:\.self){Text($0.rawValue).tag($0)}
                }.pickerStyle(.segmented).help("左手蓝，右手金。从拇指到小指依次是 1 至 5。")
                HStack(spacing:22) {
                    Toggle("白键音名",isOn:$lesson.names)
                    Toggle("落键与换位",isOn:$lesson.hints)
                }
            } else if !lesson.memory {
                Toggle("落键提示",isOn:$lesson.hints)
            }
        }
    }
    var tracks:some View {
        Group{
            heading("音轨与编排")
            if !lesson.song.isPianoLine {
                Picker("编排",selection:Binding(get:{lesson.version},set:lesson.selectVersion)){
                    ForEach(Arrangement.allCases.filter{(!lesson.song.isAudio && !lesson.song.isCover) || $0 != .original},id:\.self){Text($0.label).tag($0)}
                }.pickerStyle(.segmented).labelsHidden()
            }
            if lesson.song.isNight {
                action("第一课 · 前奏的五个音","play.circle"){lesson.beginner()}
                action("钢琴进入  00:43","pianokeys"){lesson.pianoLesson(high:false)}
                action("高音回应  00:45","music.note"){lesson.pianoLesson(high:true)}
            }
            if let sheet=lesson.song.printed,!sheet.warnings.isEmpty {
                note(sheet.warnings.joined(separator:"。"))
            }
            if lesson.song.tracks.count>1 {
                if lesson.version == .line,let sheet=lesson.song.printed,let lane=sheet.order.first(where:lesson.focus.contains) {
                    note("旋律来自「"+lesson.song.tracks[lane].name+"」。点「独奏」可切换。")
                } else {
                    note(lesson.version == .line ? "从勾选的音轨中提取旋律。":"勾选要练的声部，其余音轨可作伴奏。")
                }
                ScrollView {
                    VStack(spacing:10) {
                        ForEach(lesson.song.tracks){track in trackRow(track)}
                    }.padding(.trailing,9)
                }.frame(height:min(lesson.song.isNight ? 190:292,CGFloat(lesson.song.tracks.count)*44))
                if lesson.canRestoreTracks || lesson.canUnmuteAll {
                    HStack {
                        if lesson.canRestoreTracks {Button("恢复默认"){lesson.defaultTracks()}}
                        Spacer()
                        if lesson.canUnmuteAll {Button("打开所有伴奏"){lesson.unmuteAll()}}
                    }
                }
            }
        }
    }
    private func trackRow(_ track:Track)->some View {
        let selected=lesson.focus.contains(track.id)
        let only=selected && lesson.focus.count==1
        let muted=lesson.muted.contains(track.id)
        return HStack(spacing:10) {
            Button{lesson.toggleFocus(track.id)}label:{
                HStack(spacing:10) {
                    Image(systemName:selected ? "checkmark.square.fill":"square")
                        .foregroundStyle(selected ? Color.champagne:.secondary)
                    VStack(alignment:.leading,spacing:3) {
                        Text(track.name).lineLimit(1)
                        Text("\(lesson.voices[track.id] ?? "正在准备") · \(track.count) 个音符")
                            .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    }
                }.contentShape(Rectangle())
            }.buttonStyle(.plain).disabled(only)
                .accessibilityValue(selected ? "已选":"未选").help(only ? "至少保留一个声部":"选择教学声部")
            Spacer()
            if !only || (!lesson.pianoOnly && lesson.version != .line) {
                Button("独奏"){lesson.toggleFocus(track.id,solo:true)}.controlSize(.small)
            }
            if !selected && lesson.version != .line {
                Button{lesson.toggleBacking(track.id)}label:{
                    Image(systemName:muted ? "speaker.slash":"speaker.wave.2").frame(width:21)
                }.buttonStyle(.plain).help(muted ? "取消静音":"静音")
                    .accessibilityLabel((muted ? "取消静音 ":"静音 ")+track.name)
            }
        }
    }
    func techniqueBinding<T>(_ key:WritableKeyPath<Technique,T>)->Binding<T> {
        Binding(get:{lesson.technique[keyPath:key]},set:{var value=lesson.technique;value[keyPath:key]=$0;lesson.apply(value)})
    }
    var hands:some View {
        Group{
            heading("指法与提示")
            visualAids
            if let study=lesson.song.study {
                Divider()
                note(study.guide)
            } else if lesson.accompaniment==nil {
                Divider()
                technique
                ViewThatFits(in:.vertical) {
                    currentNotes.fixedSize(horizontal:false,vertical:true)
                    ScrollView {currentNotes}
                }.frame(maxHeight:245)
            }
        }
    }
    private var technique:some View {
        Group {
            if lesson.version != .original {
                HStack {
                    Text("舒适跨度")
                    Picker("舒适跨度",selection:techniqueBinding(\.reach)) {
                        ForEach(Reach.allCases,id:\.self){Text($0.rawValue).tag($0)}
                    }.labelsHidden().pickerStyle(.segmented)
                }
                Toggle("初学指法",isOn:techniqueBinding(\.beginner)).help("尽量减少穿指和换位")
            }
        }
    }
    private var currentNotes:some View {
        VStack(alignment:.leading,spacing:10) {
            if let cue=lesson.next {
                Text("下一组音").bold()
                ForEach(cue.notes.prefix(8)) {n in
                    HStack {
                        Text(n.label).frame(width:36,alignment:.leading)
                        Button(n.left ? "左手":"右手"){lesson.edit(n,left:!n.left,finger:n.finger)}.foregroundStyle(n.left ? Color.frost:.champagne)
                        ForEach(1...5,id:\.self){f in
                            Button("\(f)"){lesson.edit(n,left:n.left,finger:f)}.tint(n.finger==f ? Color.champagne:.gray)
                                .buttonStyle(.borderedProminent).controlSize(.small)
                        }
                        if lesson.hasFingeringEdit(n) {
                            Button{lesson.edit(n,left:n.left,finger:0)}label:{Image(systemName:"arrow.counterclockwise")}
                                .buttonStyle(.plain).help("恢复建议指法")
                        }
                    }
                }
            }
            if lesson.song.isAudio,let cue=lesson.next {
                Divider()
                Text(lesson.song.skippedAttacks == nil ? "校正识别音高":"音符详情").bold()
                ForEach(cue.notes.prefix(2)) {n in
                    if let reading=n.reading {
                        HStack {
                            Text(reading.source == .compact && lesson.recordedRegister ? "识别音区":reading.source.rawValue)
                            Button {lesson.hearAttack(n)} label:{Label("听原音",systemImage:"ear")}
                            if reading.check || lesson.checked[n.id]==n.pitch {
                                Button(lesson.checked[n.id]==n.pitch ? "撤销确认":"确认音高"){lesson.checkReading(n)}
                            }
                            if reading.heard != n.pitch && reading.source != .compact {
                                Button("改为 \(Keys.name(reading.heard))"){lesson.tune(n,by:reading.heard-n.pitch)}
                            }
                        }.font(.caption).controlSize(.small)
                    }
                    HStack(spacing:7) {
                        Text(n.label).frame(width:36,alignment:.leading)
                        Button("−8度"){lesson.tune(n,by:-12)}
                        Button("−半音"){lesson.tune(n,by:-1)}
                        Button("+半音"){lesson.tune(n,by:1)}
                        Button("+8度"){lesson.tune(n,by:12)}
                        if lesson.tuning[n.id] != nil {
                            Button{lesson.tune(n,by:0)}label:{Image(systemName:"arrow.counterclockwise")}
                                .buttonStyle(.plain).help("恢复识别结果")
                        }
                    }.controlSize(.small)
                }
            }
            if let plan=lesson.motion,!plan.omitted.isEmpty {
                note("有 \(plan.omitted.count) 个内声部音会让手指难以同时落键，双手版已略去。")
            }
        }
    }
    var keyboard:some View {
        Group {
            heading("连接与试弹")
            if lesson.devices.isEmpty {
                note("接上支持 MIDI 的电钢琴后，Ivory 会自动连接。").onAppear{lesson.midi.refresh()}
            } else {
                ForEach(Array(lesson.devices.enumerated()),id:\.offset) {_,name in
                    Label(name,systemImage:"pianokeys")
                        .lineLimit(1).truncationMode(.middle).foregroundStyle(Color.champagne)
                }
                if !lesson.micEnabled && !lesson.playing && !lesson.original {
                    MIDICheck(monitor:monitor)
                        .onAppear {lesson.midi.monitor=monitor}
                        .onDisappear {
                            if lesson.midi.monitor===monitor {lesson.midi.monitor=nil}
                            monitor.clear()
                        }
                }
            }
            Divider()
            Toggle("麦克风听琴",isOn:Binding(get:{lesson.micEnabled},set:lesson.useMicrophone))
                .toggleStyle(.switch)
            if lesson.micEnabled {
                note("练习时只听琴声，伴奏和节拍器静音。关闭听琴后可用 MIDI 或电脑键盘。")
            } else {
                Divider()
                computerKeys
            }
        }
    }
    private var computerKeys:some View {
        Group {
            if lesson.song.study == .together {
                Text("双手同向 · 两排白键")
                Text("右手  Q  W  E  R  T  Y  U  I").foregroundStyle(Color.champagne)
                Text("左手  A  S  D  F  G  H  J  K").foregroundStyle(Color.frost)
                note("从 C3 和 C4 开始。等我弹时也可以分别按下两个音。")
            } else {
                Text("电脑键盘")
                VStack(spacing:5) {
                    Text("W   E       T   Y   U       O   P  ").foregroundStyle(Color.frost)
                    Text("A   S   D   F   G   H   J   K   L   ;   '")
                }.font(.system(size:12,weight:.medium,design:.monospaced))
                Stepper("A 键对应 C\(lesson.oct)",value:$lesson.oct,in:(lesson.song.isPianoLine ? 0:1)...7)
                note("Z / X 切换八度。电脑按键的力度固定。")
            }
        }
    }
    var speed:some View {
        Group{
            HStack {
                heading("速度")
                Spacer()
                Text(String(format:"%.2f×   ·   ♩ %.1f",lesson.rate,lesson.song.tempo(at:lesson.time).bpm*lesson.rate))
                    .monospacedDigit().foregroundStyle(Color.champagne)
            }
            let speed=Binding(get:{lesson.rate},set:lesson.changeRate)
            Slider(value:speed,in:(lesson.original ? 0.5:0.25)...1.5,step:0.05).accessibilityLabel("播放速度")
            HStack(spacing:4) {
                ForEach([0.3,0.5,0.75,1,1.25].filter{!lesson.original || $0>=0.5},id:\.self){value in
                    let selected=abs(lesson.rate-value)<0.0001
                    StripChoice(title:String(format:"%g×",value),active:selected,expands:true) {
                        if !selected {lesson.changeRate(value)}
                    }
                }
            }.padding(3).background(.black.opacity(0.18),in:Capsule())
            if lesson.song.study != nil || lesson.segment != nil {
                Toggle(lesson.isRecital ? "预备拍声音":"跟弹和背奏时打拍",isOn:$lesson.clicks)
            }
        }
    }
    var sound:some View {
        Group {
            heading("声音")
            HStack{Text("总音量");Slider(value:$lesson.volume,in:0...1).accessibilityLabel("总音量").onChange(of:lesson.volume){lesson.soundLevels()}}
            if lesson.canMixBacking {
                HStack{Text("伴奏").frame(width:39,alignment:.leading);Slider(value:$lesson.backing,in:0...1).accessibilityLabel("伴奏音量")}
            }
            Picker("钢琴音源",selection:Binding(get:{lesson.pianoBank},set:lesson.selectBank)) {
                ForEach(PianoBank.allCases.filter{$0.available || $0==lesson.pianoBank},id:\.self){bank in
                    Text(bank.title).tag(bank)
                }
            }.disabled(lesson.loading).help(lesson.activeBank?.detail ?? lesson.pianoBank.detail)
            if let actual=lesson.activeBank {
                if actual != lesson.pianoBank {
                    note((lesson.pianoBank == .automatic ? "当前使用 ":"已切换到 ")+actual.title)
                }
                if actual == .salamander {
                    Link("Alexander Holm · CC BY 3.0",destination:URL(string:"https://creativecommons.org/licenses/by/3.0/")!)
                        .font(.system(size:12))
                } else if actual == .modelB {
                    Link("Versilian Studios · CC0",destination:URL(string:"https://versilian-studios.com/vcsl-keys/")!)
                        .font(.system(size:12))
                }
            } else {
                note(lesson.audioFailed ? "音频未就绪，可选择其他音源后重试。":lesson.audioWaiting ? "正在等待系统音频输出。":"正在准备钢琴音源…")
            }
            Picker("空间",selection:$lesson.room) {
                ForEach(Room.allCases,id:\.self){Text($0.rawValue).tag($0)}
            }.pickerStyle(.segmented).help("同时调整琴台光线与混响")
                .onChange(of:lesson.room){lesson.soundLevels()}
        }
    }
}
