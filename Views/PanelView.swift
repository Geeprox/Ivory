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
            case .library:library
            case .practice:practice
            case .scene:scene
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
    var library:some View {
        Group {
            heading("曲库")
            action("找歌曲与乐谱…","magnifyingglass"){lesson.findScore()}
            action("导入乐谱、MIDI 或歌曲…","folder.badge.plus"){lesson.browse()}
            Picker("歌曲导入",selection:$lesson.songMode) {
                ForEach(SongMode.allCases,id:\.self){Text($0.rawValue).tag($0)}
            }
            note(lesson.songMode.detail)
            if !Lesson.covers.isEmpty {
                Menu("钢琴改编曲库") {
                    ForEach(Lesson.covers,id:\.self) {file in
                        Button(file.deletingPathExtension().lastPathComponent.replacingOccurrences(of:"-钢琴改编",with:"")){
                            close()
                            lesson.open(file)
                        }
                    }
                }
            }
            if lesson.song.isCover {
                action("导出钢琴改编 MIDI…","square.and.arrow.up"){lesson.exportCover()}
            }
            action("从中央 C 开始 · 课程","book"){lesson.pause();lesson.curriculum=true}
            if FileManager.default.fileExists(atPath:PianoStems.vocalSong.path) {
                action("夜的第七章 · 从有人声原曲提取","waveform"){lesson.open(PianoStems.vocalSong,separate:true)}
            }
            if FileManager.default.fileExists(atPath:MIDIReader.nightURL.path) {
                action("夜的第七章 · GarageBand 分轨","music.note"){lesson.open(MIDIReader.nightURL)}
            }
            if FileManager.default.fileExists(atPath:SongReader.nightURL.path) {
                action("夜的第七章 · 从伴奏生成钢琴版","waveform"){lesson.open(SongReader.nightURL,separate:false)}
            }
            if lesson.recent.contains(where:{$0 != MIDIReader.nightURL.path && $0 != SongReader.nightURL.path && $0 != PianoStems.vocalSong.path}) {
                Divider()
                note("最近打开")
                ForEach(lesson.recent.filter{$0 != MIDIReader.nightURL.path && $0 != SongReader.nightURL.path && $0 != PianoStems.vocalSong.path}.prefix(4),id:\.self){path in
                    action(URL(fileURLWithPath:path).lastPathComponent,"clock"){lesson.open(URL(fileURLWithPath:path))}
                }
            }
            if let url=lesson.song.url {
                Divider()
                note("当前文件  \(lesson.song.fromSongLibrary ? lesson.song.title:url.lastPathComponent)\n\(lesson.song.notes.count) 个音符 · \(lesson.song.tracks.count) 条音轨")
                Button("在访达中显示"){NSWorkspace.shared.activateFileViewerSelecting([url])}
            }
            if let sheet=lesson.song.printed {
                note("MusicXML · \(sheet.bars.count) 小节 · \(sheet.fingers.count) 个谱面指号")
                if !sheet.warnings.isEmpty {note(sheet.warnings.joined(separator:"。"))}
            }
        }
    }
    var pedal:some View {
        Group {
            heading("延音踏板")
            note("看白线。金条到达白线时踩下，金条结束时抬起。两段金条之间的短空隙表示换踏，先抬起再踩下。")
            Picker("",selection:Binding(get:{lesson.pedalMode},set:lesson.changePedal)) {
                ForEach(PedalMode.allCases,id:\.self){p in Text(p.rawValue).tag(p)}
            }.labelsHidden().pickerStyle(.segmented)
            note(lesson.song.study?.usesPedal == true ? "课程指定换踏。先落键，再踩下。新音响起时抬起，手指仍在键上时再踩。":lesson.pedalPlan.coordinated ? "已根据双手换位微调换踏时间。新音响起后抬脚，趁手指仍按住琴键时再踩下。":lesson.pedalPlan.recorded ? "按谱面或 MIDI 里的踏板事件示范，蓝线代表保持踏板的区间。":lesson.pedalPlan.events.isEmpty ? "本课练习不用踏板，让手指自己连接声音。":"蓝线是根据和声、低音和休止安排的建议踏板。原曲中的换踏可能不同。")
            note("选择自己踩，按住 ⇧ 或底部按钮，也可以使用电钢琴的右踏板。在「等我弹」里，踩下或抬起后才会继续。")
            if lesson.pedalMode == .manual {
                ProgressView(value:Double(lesson.pedalLevel),total:127)
                Text("踏板行程  \(lesson.pedalLevel) / 127").monospacedDigit()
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
    var practice:some View {
        Group {
            heading("练习方式")
            ForEach(Mode.allCases,id:\.self){mode in
                let explain=[Mode.show:"先看双手怎么弹",.wait:"弹对再继续，可以逐个按和弦",.tempo:"按节拍跟弹，记录提前和延迟",.memory:"仅听伴奏，隐藏手和音符"]
                Button {close();lesson.changeMode(mode)}label:{
                    HStack(spacing:12) {
                        Image(systemName:lesson.mode==mode ? "checkmark.circle.fill":"circle").foregroundStyle(Color.champagne)
                        Text(mode.rawValue).frame(width:46,alignment:.leading)
                        note(explain[mode] ?? "")
                        Spacer(minLength:0)
                    }.contentShape(Rectangle())
                }.buttonStyle(.plain)
            }
            Divider()
            if lesson.song.study==nil && !lesson.song.isPianoLine {
            Picker("编排",selection:Binding(get:{lesson.version},set:lesson.selectVersion)){
                ForEach(Arrangement.allCases.filter{(!lesson.song.isAudio && !lesson.song.isCover) || $0 != .original},id:\.self){Text($0.rawValue).tag($0)}
            }
            }
            if let study=lesson.song.study {note(study.guide)}
            Toggle("每连续弹对 8 个音，减少一层提示",isOn:$lesson.fade)
            if lesson.song.isAudio {
                Divider()
                action(lesson.song.isCover ? "练第一句":"从五音短句开始","play.circle"){lesson.firstPhrase()}
            }
            if lesson.song.isNight {
                Divider()
                action("第一课 · 前奏的五个音","play.circle"){lesson.beginner()}
                action("钢琴进入  00:43","pianokeys"){lesson.pianoLesson(high:false)}
                action("高音回应  00:45","music.note"){lesson.pianoLesson(high:true)}
            }
            if lesson.song.isCover {note("钢琴主线只保留旋律，入门旋律还会减少密集落键。双手改编加上低音与和声。")}
            else if lesson.song.isPianoLine {note("只练分离出的钢琴主线。分离与指法均有误差，建议先对照试听。")}
            else if lesson.song.study==nil {note("钢琴主线只奏选中音轨的一条旋律。请在音轨里选钢琴。双手改编删减宽和弦，原始分轨保留全部音符。")}
        }
    }
    var scene:some View {
        Group {
            heading("琴台视角")
            Picker("镜头",selection:$lesson.camera){ForEach(CameraMode.allCases,id:\.self){Text($0.rawValue).tag($0)}}.pickerStyle(.segmented).labelsHidden()
            Toggle("跟随声部，提前调整左右视野",isOn:$lesson.follow)
            Toggle("88 键全景",isOn:$lesson.overview)
            HStack{Text("远近");Slider(value:$lesson.zoom,in:0.55...1.35);Button("复位"){lesson.pan=0;lesson.zoom=1;lesson.follow=true;lesson.overview=false}}
            HStack{Text("横移");Slider(value:$lesson.pan,in:-23...28).onChange(of:lesson.pan){lesson.follow=false;lesson.overview=false}}
            Picker("空间",selection:$lesson.room) {ForEach(Room.allCases,id:\.self){Text($0.rawValue).tag($0)}}
                .onChange(of:lesson.room){lesson.soundLevels()}
            Divider()
            Toggle("下落音符",isOn:$lesson.rolls)
            HStack {
                Toggle("显示音名",isOn:$lesson.rollLabels)
                Picker("",selection:$lesson.solfege){Text("D4").tag(false);Text("Re").tag(true)}.pickerStyle(.segmented).frame(width:130)
            }.disabled(!lesson.rolls)
            Toggle("白键标音名",isOn:$lesson.names)
            Toggle("落键与换位提示",isOn:$lesson.hints)
            Toggle("指尖编号",isOn:$lesson.numbers)
            HStack{Text("手部不透明度");Slider(value:$lesson.opacity,in:0...1);Text("\(Int(lesson.opacity*100))%").monospacedDigit()}
            HStack{Text("预览");Slider(value:$lesson.lead,in:1...6);Text(String(format:"%.1f 秒",lesson.lead)).monospacedDigit()}
        }
    }
    var tracks:some View {
        Group{
            heading("音轨")
            if let sheet=lesson.song.printed {
                if lesson.version == .line,let lane=sheet.order.first(where:lesson.focus.contains) {
                    note("主线来自「"+lesson.song.tracks[lane].name+"」。点其他声部的「独奏」可切换。")
                } else {
                    note("按谱表与声部选练。上、下谱表默认分给右手、左手。所有声部用钢琴演奏。")
                }
                if !sheet.warnings.isEmpty {note(sheet.warnings.joined(separator:"。"))}
            } else {
                note(lesson.version == .line ? "只播放教学轨中提取的单声部钢琴，其余伴奏已关闭。":"勾选要学的声部。其余音轨作为伴奏，可用扬声器单独静音。")
            }
            ScrollView {
                VStack(spacing:10) {
                    ForEach(lesson.song.tracks) {track in
                        let selected=lesson.focus.contains(track.id)
                        HStack(spacing:10){
                            Text(String(format:"%02d",track.id+1)).monospacedDigit().foregroundStyle(.secondary)
                            Button{lesson.pianoOnly=false;lesson.toggleFocus(track.id)}label:{
                                Image(systemName:selected ? "checkmark.square.fill":"square").foregroundStyle(selected ? Color.champagne:.secondary)
                            }.buttonStyle(.plain).help("选择教学声部")
                            VStack(alignment:.leading,spacing:3) {
                                Text(track.name).lineLimit(1)
                                Text("\(lesson.voices[track.id] ?? "正在准备") · \(track.count) 个音符").font(.caption).foregroundStyle(.secondary).lineLimit(1)
                            }
                            Spacer()
                            Button("独奏"){lesson.toggleFocus(track.id,solo:true);lesson.pianoOnly=true}.controlSize(.small)
                            Button{
                                lesson.pianoOnly=false
                                if !lesson.muted.insert(track.id).inserted {lesson.muted.remove(track.id)}
                                lesson.rebuild()
                            }label:{Image(systemName:lesson.muted.contains(track.id) ? "speaker.slash":"speaker.wave.2").frame(width:21)}
                                .buttonStyle(.plain).disabled(selected || lesson.version == .line).help("伴奏静音")
                        }
                    }
                }.padding(.trailing,9)
            }.frame(height:min(375,CGFloat(lesson.song.tracks.count)*44))
            HStack {
                Button("恢复默认"){lesson.defaultTracks()}
                Spacer()
                Button("打开所有伴奏"){lesson.muted=[];lesson.pianoOnly=false;lesson.rebuild()}.disabled(lesson.version == .line)
            }
        }
    }
    func techniqueBinding<T>(_ key:WritableKeyPath<Technique,T>)->Binding<T> {
        Binding(get:{lesson.technique[keyPath:key]},set:{var value=lesson.technique;value[keyPath:key]=$0;lesson.apply(value)})
    }
    var hands:some View {
        Group{
            heading("分手练习")
            Picker("",selection:Binding(get:{lesson.part},set:lesson.changePart)) {
                ForEach(Part.allCases,id:\.self){Text($0.rawValue).tag($0)}
            }.pickerStyle(.segmented).labelsHidden()
            note("蓝色是左手，金色是右手。拇指为 1，小指为 5。跟弹时，另一只手由 Ivory 演奏。")
            Divider()
            if let study=lesson.song.study {
                Text("本课固定指法").bold()
                note(study.guide)
            } else {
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
                Toggle("初学指法，减少穿指和换位",isOn:techniqueBinding(\.beginner)).toggleStyle(.switch).controlSize(.small)
            }
            Text("下一组音的建议指法").bold()
            if let cue=lesson.next {
                ForEach(cue.notes.prefix(8)) {n in
                    HStack {
                        Text(n.label).frame(width:36,alignment:.leading)
                        Button(n.left ? "左手":"右手"){lesson.edit(n,left:!n.left,finger:n.finger)}.foregroundStyle(n.left ? Color.frost:.champagne)
                        ForEach(1...5,id:\.self){f in
                            Button("\(f)"){lesson.edit(n,left:n.left,finger:f)}.tint(n.finger==f ? Color.champagne:.gray)
                                .buttonStyle(.borderedProminent).controlSize(.small)
                        }
                        Button{lesson.edit(n,left:n.left,finger:0)}label:{Image(systemName:"arrow.counterclockwise")}.buttonStyle(.plain)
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
                        Button{lesson.tune(n,by:0)}label:{Image(systemName:"arrow.counterclockwise")}
                            .buttonStyle(.plain).disabled(lesson.tuning[n.id]==nil).help("恢复识别结果")
                    }.controlSize(.small)
                }
            }
            if let plan=lesson.motion,!plan.omitted.isEmpty {
                note("有 \(plan.omitted.count) 个内声部音会让手指难以同时落键，双手版已略去。")
            }
            note("指法参考音程、跨度和真人演奏数据。改手、改指和音高校正仅保存在本机。")
            }
        }
    }
    var keyboard:some View {
        Group {
            heading("连接与试弹")
            Toggle("麦克风听琴 · 单音",isOn:Binding(get:{lesson.micEnabled},set:lesson.useMicrophone))
                .toggleStyle(.switch)
            note("仅在练习时本机听音，不保存录音。适合 C2 至 C7 的单音。伴奏与节拍器会静音，重踏板可能干扰判断，和弦请用 MIDI。")
            Divider()
            if lesson.devices.isEmpty {note("未检测到 MIDI 输入。接上电钢琴后会自动连接。")}
            ForEach(lesson.devices,id:\.self){name in Label(name,systemImage:"checkmark.circle.fill")}
            Button("重新检测"){lesson.midi.refresh()}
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
            Button(lesson.loop ? "关闭循环":"启用循环"){lesson.loopButton();close()}
            note("也可在底部时间轴上拖出一段，单击范围外退出循环。")
        }
    }
    var speed:some View {
        Group{
            heading("速度")
            if lesson.song.study != nil || lesson.segment != nil {Toggle("跟节拍时播放节拍器",isOn:$lesson.clicks)}
            HStack {
                ForEach([0.3,0.5,0.75,1,1.25],id:\.self){speed in
                    Button(String(format:"%g×",speed)){lesson.changeRate(speed)}.disabled(lesson.original && speed<0.5)
                }
            }
            Slider(value:Binding(get:{lesson.rate},set:lesson.changeRate),in:(lesson.original ? 0.5:0.25)...1.5,step:0.05)
            Text(String(format:"%.2f×   ·   ♩ %.1f",lesson.rate,lesson.song.tempo(at:lesson.time).bpm*lesson.rate)).monospacedDigit()
        }
    }
    var sound:some View {
        Group {
            heading("声音")
            if lesson.version == .playable && lesson.technique.touch == .natural && lesson.focus==lesson.song.initialTracks && Voicing.supports(lesson.song) {
                Toggle("示范时突出旋律",isOn:Binding(get:{lesson.shapePhrases},set:{value in
                    lesson.shapePhrases=value;lesson.rebuild()
                })).disabled(lesson.mode != .show && lesson.playing)
            }
            HStack{Text("总音量");Slider(value:$lesson.volume,in:0...1).onChange(of:lesson.volume){lesson.soundLevels()}}
            HStack{Text("伴奏");Slider(value:$lesson.backing,in:0...1)}
            Picker("钢琴音源",selection:Binding(get:{lesson.pianoBank},set:lesson.selectBank)) {
                ForEach(PianoBank.allCases.filter{$0.available || $0==lesson.pianoBank},id:\.self){bank in
                    Text(bank.title).tag(bank)
                }
            }.disabled(lesson.loading)
            if let actual=lesson.activeBank {
                Text(actual.title).font(.system(size:13,weight:.semibold))
                note(actual.detail)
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
            if let actual=lesson.activeBank,actual != .system {
                Toggle("琴弦共鸣、音板与回键声",isOn:$lesson.resonance).onChange(of:lesson.resonance){lesson.soundLevels()}
            }
            if lesson.playing {note("切换音源会在当前位置暂停。")}
        }
    }
}
