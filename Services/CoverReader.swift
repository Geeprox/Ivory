import AVFoundation
import Foundation
import Darwin

enum CoverReader {
    static let home=FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support/Ivory/Pop2Piano-v1")
    static func read(_ url:URL,worker:URL?=Bundle.main.url(forResource:"Cover",withExtension:"py"),
                 titleHint:String?=nil,job:Progress,progress:(Double)->Bool) throws ->Score {
        let exe=home.appendingPathComponent("python/bin/python")
        struct Receipt:Decodable {var status:String}
        guard let worker,FileManager.default.isExecutableFile(atPath:exe.path),
              let data=try? Data(contentsOf:home.appendingPathComponent("ivory-engine.json")),
              (try? JSONDecoder().decode(Receipt.self,from:data))?.status=="ready" else {
            throw ImportError.bad("请先运行 Ivory 的 ./script/build_and_run.sh --prepare-pop 安装本机钢琴改编模型。")
        }
        let file=try AVAudioFile(forReading:url)
        let seconds=Double(file.length)/file.processingFormat.sampleRate
        guard seconds>=4,seconds<=720 else {throw ImportError.bad("请选择 4 秒到 12 分钟的本地歌曲。")}
        guard let target=AVAudioFormat(commonFormat:.pcmFormatFloat32,sampleRate:44100,channels:2,interleaved:true),
              let converter=AVAudioConverter(from:file.processingFormat,to:target),
              let input=AVAudioPCMBuffer(pcmFormat:file.processingFormat,frameCapacity:32768),
              let buffer=AVAudioPCMBuffer(pcmFormat:target,frameCapacity:32768) else {
            throw ImportError.bad("无法解码歌曲，请尝试 WAV 或 FLAC。")
        }
        if file.processingFormat.channelCount==1 {converter.channelMap=[0,0]}
        let proc=Process(),send=Pipe(),receive=Pipe()
        proc.executableURL=exe
        proc.arguments=["-I","-u","-B",worker.path]
        // A title only narrows the candidate set. The local worker still
        // verifies pitch and timing against the PCM before using a score.
        var environment=ProcessInfo.processInfo.environment
        environment["IVORY_TITLE_HINT"]=String((titleHint ?? url.deletingPathExtension().lastPathComponent).prefix(240))
        proc.environment=environment
        proc.standardInput=send;proc.standardOutput=receive
        proc.currentDirectoryURL=home
        guard progress(0.01) else {throw CancellationError()}
        try proc.run()
        let writer=send.fileHandleForWriting,reader=receive.fileHandleForReading
        _=fcntl(writer.fileDescriptor,F_SETNOSIGPIPE,1)
        job.cancellationHandler={ [weak proc] in if let proc,proc.isRunning {proc.terminate()} }
        defer {
            job.cancellationHandler=nil
            try? writer.close()
            if proc.isRunning {proc.terminate()}
            proc.waitUntilExit()
            try? reader.close()
        }
        var frames=0,remaining=file.length
        while true {
            if job.isCancelled {throw CancellationError()}
            var failure:NSError?,readError:Error?
            let status=converter.convert(to:buffer,error:&failure) {count,flag in
                do {
                    guard remaining>0 else {flag.pointee = .endOfStream;return nil}
                    try file.read(into:input,frameCount:UInt32(min(Int64(min(count,input.frameCapacity)),remaining)))
                    remaining-=Int64(input.frameLength)
                    if input.frameLength>0 {flag.pointee = .haveData;return input}
                } catch {readError=error}
                flag.pointee = .endOfStream;return nil
            }
            if let error=readError ?? failure {throw error}
            guard status != .error else {throw ImportError.bad("原曲音频解码失败。")}
            let count=Int(buffer.frameLength)
            if count==0 {break}
            frames+=count
            guard frames<=721*44100 else {throw ImportError.bad("这首歌太长，请截取一段再试。")}
            try writer.write(contentsOf:Data(bytes:buffer.floatChannelData![0],count:count*8))
            if status == .endOfStream {break}
        }
        try writer.close()
        guard progress(0.03) else {throw CancellationError()}
        var midi:Data?
        while let mark=try reader.read(upToCount:1)?.first {
            if mark==0 {midi=try reader.readToEnd();break}
            guard mark<=100 else {throw ImportError.bad("钢琴改编数据损坏。")}
            guard progress(Double(mark)/100) else {throw CancellationError()}
        }
        proc.waitUntilExit()
        if job.isCancelled {throw CancellationError()}
        if proc.terminationStatus==3 {
            throw ImportError.bad("没有匹配的分轨谱。音频估谱需要先在 Ivory 目录运行 ./script/build_and_run.sh --prepare 和 --prepare-singing。")
        }
        guard proc.terminationStatus==0,let midi else {
            throw ImportError.bad(proc.terminationStatus==2 ? "没能从这段音频里辨认出稳定的节拍和音符。":"钢琴改编未完成。请检查本机分轨、旋律和钢琴模型。")
        }
        let name=url.deletingPathExtension().lastPathComponent
        var score=try MIDIReader.decode(midi,title:name)
        guard score.isCover else {throw ImportError.bad("未生成可练习的钢琴轨。")}
        score.title=name+" · "+score.arrangementName
        score.url=url;score.isAudio=true;score.duration=max(score.duration,seconds)
        return score
    }
}
