import SwiftUI

struct PanelView:View {
    @Bindable var lesson:Lesson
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
            case .loop:selection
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
        let recent=lesson.recentSongs.prefix(4)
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
                ForEach(recent,id:\.self){url in
                    action(PianoEdition.recentTitle(url),"clock"){lesson.open(url)}
                        .help(url.lastPathComponent)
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
                note(lesson.pedalPlan.events.isEmpty ? "这一段不用踏板。":"金条到白线时踩下，空隙处松开。")
            }
            action("学会换踏板","graduationcap"){lesson.load(Study.change.score)}
        }
    }
    var comparison:some View {
        Group {
            heading("同一句，三种听法")
            note(lesson.segment==nil ? "从五音短句附近开始，循环 6 秒，注意听钢琴与歌声走向的区别。":"只听你选的这一句。播完自动切回「等我弹」。")
            action("原曲 · 保留人声","waveform"){lesson.compare(fromPhrase:true)}
            action("分离钢琴 · 听伴奏细节","ear"){lesson.compare(stem:true,fromPhrase:true)}
            action("教学钢琴 · 只听单线条","pianokeys"){lesson.compare(piano:true,fromPhrase:true)}
            Divider()
            Picker("当前位置切换",selection:Binding(get:{lesson.original ? (lesson.listeningStem ? 1:0):2},set:{v in
                close();lesson.compare(stem:v==1,piano:v==2)
            })){
                Text("原曲").tag(0)
                Text("分离钢琴").tag(1)
                Text("教学钢琴").tag(2)
            }.pickerStyle(.segmented)
            if lesson.song.skippedAttacks != nil {
                Divider()
                Label("已筛选 \(lesson.song.notes.count) 个练习音",systemImage:"pianokeys").font(.headline)
                if lesson.compactCount>0 {
                    Picker("教学音区",selection:Binding(get:{lesson.recordedRegister},set:{lesson.setRecordedRegister($0)})) {
                        Text("入门音区").tag(false)
                        Text("识别音区").tag(true)
                    }.pickerStyle(.segmented)
                    note(lesson.recordedRegister ? "按提取的音高演奏，保留高低声部之间的跳跃。" :
                         "为减少大跳，部分高音乐句移低一个八度，共 \(lesson.compactCount) 个音。")
                }
                note("分离钢琴保留伴奏细节。练习只跟主线，证据不足的候选音不参与跟弹和计分。")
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
            Divider()
            if let study=lesson.song.study {
                note(study.guide)
            } else {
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
                Picker("触键",selection:techniqueBinding(\.touch)) {
                    ForEach(Articulation.allCases,id:\.self){Text($0.rawValue).tag($0)}
                }.pickerStyle(.segmented).labelsHidden()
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
            Toggle("麦克风听琴 · 单音",isOn:Binding(get:{lesson.micEnabled},set:lesson.useMicrophone))
                .toggleStyle(.switch)
            note(lesson.micEnabled ? "练习时在本机听单音，不保存录音。听琴时伴奏与节拍器静音。":"仅在练习时听单音，录音不保存。和弦请用 MIDI。")
            Divider()
            if lesson.devices.isEmpty {
                note("接上 MIDI 键盘后自动连接。").onAppear{lesson.midi.refresh()}
            }
            ForEach(lesson.devices,id:\.self){name in Label(name,systemImage:"checkmark.circle.fill")}
            Divider()
            if lesson.song.study == .together {
                Text("双手同向 · 两排白键")
                Text("右手  Q  W  E  R  T  Y  U  I").foregroundStyle(Color.champagne)
                Text("左手  A  S  D  F  G  H  J  K").foregroundStyle(Color.frost)
                note("从 C3 和 C4 开始。等我弹时也可以分别按下两个音。")
            } else {
            Text("也可以点击琴键，或使用电脑键盘")
            VStack(spacing:5) {
                Text("W   E       T   Y   U       O   P  ").foregroundStyle(Color.frost)
                Text("A   S   D   F   G   H   J   K   L   ;   '")
            }.font(.system(size:12,weight:.medium,design:.monospaced))
            Stepper("A 键对应 C\(lesson.oct)",value:$lesson.oct,in:(lesson.song.isPianoLine ? 0:1)...7)
            note("Z / X 降低或升高一个八度。空格播放与暂停，左右方向键逐音查看。电脑按键的力度固定。")
            }
        }
    }
    var selection:some View {
        Group {
            heading("乐句循环")
            Text("A   \(Keys.position(lesson.a))       B   \(Keys.position(lesson.b))").monospacedDigit()
            HStack {
                Button("此处设为 A"){lesson.cancelLoop();lesson.a=min(lesson.time,lesson.song.duration-0.15);lesson.choosingEnd=true;close()}
                Button("此处设为 B"){lesson.range(lesson.a,lesson.time);close()}.disabled(lesson.time<=lesson.a+0.15)
            }
            action("循环当前 8 拍","repeat"){lesson.section()}
            action("循环当前 16 拍","repeat"){lesson.section(16)}
            if lesson.results.total>0 {
                action("查看错音和节拍","chart.bar.xaxis"){lesson.openReport()}
            }
            if lesson.segment != nil {
                Button("退出分句练习"){lesson.exitSegment();close()}
            } else {Button(lesson.loop ? "关闭循环":"启用循环"){lesson.loopButton();close()}}
            note("也可在底部时间轴上拖出一段，单击范围外退出循环。")
        }
    }
    var speed:some View {
        Group{
            heading("速度")
            if lesson.song.study != nil || lesson.segment != nil {Toggle("跟节拍时播放节拍器",isOn:$lesson.clicks)}
            HStack {
                ForEach([0.3,0.5,0.75,1,1.25].filter{!lesson.original || $0>=0.5},id:\.self){speed in
                    Button(String(format:"%g×",speed)){lesson.changeRate(speed)}
                }
            }
            Slider(value:Binding(get:{lesson.rate},set:lesson.changeRate),in:(lesson.original ? 0.5:0.25)...1.5,step:0.05)
            Text(String(format:"%.2f×   ·   ♩ %.1f",lesson.rate,lesson.song.tempo(at:lesson.time).bpm*lesson.rate)).monospacedDigit()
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
