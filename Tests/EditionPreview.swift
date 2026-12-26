import AVFoundation

/// Playback proof for an already downloaded, pinned public-domain score.
/// Use the app's default touch, hand plan and C5. Never start a HAL device.
@main enum EditionPreview {
    @MainActor static func main()throws {
        let root=URL(fileURLWithPath:CommandLine.arguments[1])
        let id=CommandLine.arguments[2]
        guard let item=HostedScore.mutopia.first(where:{$0.id=="mutopia/"+id}),
              let data=ScoreShelf.shared.stored(item),item.matchesEdition(data) else {
            throw ImportError.bad("请先在 Ivory 下载指定的公版谱。")
        }
        let score=try item.decode(data)
        let lesson=Lesson(store:nil)
        lesson.song=score
        lesson.mode = .show
        lesson.version = .playable
        lesson.focus=score.initialTracks
        lesson.rebuild()
        let notes=lesson.notes.sorted{$0.start<$1.start}
        let timing=lesson.demonstrationClock
        guard let first=notes.first,let piano=Grand.select(.automatic),piano.bank == .salamander else {
            throw ImportError.bad("缺少琴键或 C5 音色。")
        }
        let start=max(0,first.start-0.55)
        let events=Grand.sequence(notes,plan:lesson.pedalPlan,from:start,within:0..<score.duration,timing:timing)
        guard events.filter({$0.id>=0 && $0.velocity>0}).count==notes.count,
              piano.schedule(events,rate:1,automatic:true) else {throw ImportError.bad("乐谱排程不完整。")}
        let target=root.appendingPathComponent("mutopia-"+id+".wav")
        let disk=AVAudioFormat(commonFormat:.pcmFormatFloat32,sampleRate:44100,channels:2,interleaved:true)!
        let output=try AVAudioFile(forWriting:target,settings:disk.settings)
        let block=AVAudioPCMBuffer(pcmFormat:Grand.format,frameCapacity:4096)!
        var frames=Int(((timing.play(score.duration)-timing.play(start)+2)*44100).rounded(.up))
        while frames>0 {
            let count=min(4096,frames)
            block.frameLength=AVAudioFrameCount(count)
            ivoryRender(piano.piano,block.floatChannelData![0],block.floatChannelData![1],Int32(count))
            try output.write(from:block)
            frames-=count
        }
        print("PASS edition preview",item.id,item.title,piano.bank.title,notes.count,"attacks",output.length,"frames")
    }
}
