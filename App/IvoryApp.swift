import SwiftUI
import AppKit

final class Delegate:NSObject,NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification:Notification) {
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps:true)
    }
    func applicationShouldTerminateAfterLastWindowClosed(_ sender:NSApplication)->Bool {true}
}
@main struct IvoryApp:App {
    @NSApplicationDelegateAdaptor(Delegate.self) var delegate
    @State private var lesson=Lesson()
    var body:some Scene {
        Window("Ivory",id:"ivory") {
            ContentView(lesson:lesson)
                .frame(minWidth:920,minHeight:610)
                .preferredColorScheme(.dark)
                .environment(\.locale,Locale(identifier:"zh_CN"))
                .onOpenURL{lesson.open($0)}
                .onReceive(NotificationCenter.default.publisher(for:NSApplication.willResignActiveNotification)){_ in lesson.releaseComputer();if lesson.micEnabled {lesson.useMicrophone(false)}}
                .onReceive(NotificationCenter.default.publisher(for:NSApplication.willTerminateNotification)){_ in lesson.save();lesson.pause()}
        }
        .windowStyle(.hiddenTitleBar)
        .defaultSize(width:1280,height:800)
        .commands {
            CommandGroup(replacing:.newItem) {
                Button("导入乐谱、MIDI 或歌曲…"){lesson.browse()}.keyboardShortcut("o")
                Button("导出钢琴改编 MIDI…"){lesson.exportCover()}.keyboardShortcut("s").disabled(!lesson.song.isCover || lesson.loading)
                Button("找歌曲与乐谱…"){lesson.findScore()}.keyboardShortcut("f").disabled(lesson.loading)
                Button("搜索 POP909…"){lesson.findScore(in:.pop)}
                    .keyboardShortcut("f",modifiers:[.command,.shift]).disabled(lesson.loading)
                if !Lesson.covers.isEmpty {
                    Menu("钢琴改编曲库") {
                        ForEach(Lesson.covers,id:\.self) {file in
                            Button(file.deletingPathExtension().lastPathComponent.replacingOccurrences(of:"-钢琴改编",with:"")){lesson.open(file)}
                        }
                    }
                }
                Button("钢琴课程"){lesson.pause();lesson.curriculum=true}
                if FileManager.default.isReadableFile(atPath:PianoStems.vocalSong.path) {
                    Button("夜的第七章 · 从有人声原曲提取"){lesson.open(PianoStems.vocalSong,separate:true)}
                }
                if FileManager.default.isReadableFile(atPath:MIDIReader.nightURL.path) {
                    Button("夜的第七章 · GarageBand 分轨"){lesson.open(MIDIReader.nightURL)}
                }
                if FileManager.default.fileExists(atPath:SongReader.nightURL.path) {
                    Button("夜的第七章 · 从伴奏生成钢琴版"){lesson.open(SongReader.nightURL,separate:false)}
                }
                Button("C 大调音阶"){lesson.load(.demo)}
            }
            CommandMenu("练习") {
                Button(lesson.playing ? "暂停":"播放"){lesson.toggle()}.keyboardShortcut(.space,modifiers:[])
                Button("上一个音"){lesson.step(-1)}.keyboardShortcut(.leftArrow,modifiers:[])
                Button("下一个音"){lesson.step(1)}.keyboardShortcut(.rightArrow,modifiers:[])
                Button("循环当前乐句"){lesson.section()}.keyboardShortcut("l")
                Button("练习记录"){lesson.openReport()}.keyboardShortcut("r")
                Divider()
                ForEach(Mode.allCases,id:\.self){mode in Button(mode.rawValue){lesson.startActivity(mode)}}
                Button("左手伴奏入门"){lesson.load(Study.bassMap.score)}.disabled(lesson.loading)
                Toggle("88 键全景",isOn:Binding(get:{lesson.overview},set:{lesson.overview=$0}))
                Divider()
                Button(lesson.immersive ? "显示控制栏":"专注模式"){lesson.immersive.toggle()}.keyboardShortcut("i")
            }
        }
    }
}
