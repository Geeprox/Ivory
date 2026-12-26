import AVFoundation
import Foundation
import Darwin

struct PianoStems {
    var piano:[Float]
    var voice:[Float]
    var other:[Float]
    var bass=[Float]()
    var second=[Float]()

    static let sampleRate=22050
    static let runtime=FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support/Ivory/Audio-v1")
    static var vocalSong:URL {
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Music/网易云音乐/周杰伦 (Feat. 潘儿) - 夜的第七章.flac")
    }
    static var installed:Bool {
        FileManager.default.isExecutableFile(atPath:runtime.appendingPathComponent("python/bin/python").path) &&
        ["htdemucs_6s.safetensors","htdemucs_6s_config.json","bs-roformer-sw.safetensors",
         "bs-roformer-sw.json","piano_crnn.onnx"].allSatisfy {
            FileManager.default.isReadableFile(atPath:runtime.appendingPathComponent("models/"+$0).path)
        }
    }
    /// Run only the bundled worker. Its input is stereo PCM, never a path or shell command.
    static func read(_ url:URL,worker:URL?=Bundle.main.url(forResource:"Separate",withExtension:"py"),
                     progress:(Double)->Bool) throws -> PianoStems {
        let result=try separate(url,worker:worker,window:343980,step:220500,channels:4,progress:progress)
        return PianoStems(piano:result[0],voice:result[1],other:result[2],bass:result[3])
    }
    static func secondPiano(_ url:URL,worker:URL?=Bundle.main.url(forResource:"VerifyPiano",withExtension:"py"),
                            progress:(Double)->Bool) throws ->[Float] {
        try separate(url,worker:worker,window:588800,step:441000,channels:1,progress:progress)[0]
    }
    private static func separate(_ url:URL,worker:URL?,window:Int,step:Int,channels:Int,
                                 progress:(Double)->Bool) throws ->[[Float]] {
        guard installed,let worker else {throw ImportError.bad("本机钢琴分离或转录模型不完整。请先使用 MIDI，或重新配置本机模型。")}
        let file=try AVAudioFile(forReading:url)
        guard progress(0.002) else {throw CancellationError()}
        let length=file.length
        guard length>0,file.processingFormat.sampleRate>0,
              let target=AVAudioFormat(standardFormatWithSampleRate:44100,channels:2),
              let converter=AVAudioConverter(from:file.processingFormat,to:target),
              let input=AVAudioPCMBuffer(pcmFormat:file.processingFormat,frameCapacity:32768),
              let chunk=AVAudioPCMBuffer(pcmFormat:target,frameCapacity:32768) else {
            throw ImportError.bad("没能解码原曲，请使用本地音频。")
        }
        let process=Process(), send=Pipe(), receive=Pipe()
        process.executableURL=runtime.appendingPathComponent("python/bin/python")
        process.arguments=["-I","-u","-B",worker.path]
        process.standardInput=send;process.standardOutput=receive
        process.currentDirectoryURL=runtime
        try process.run()
        let writer=send.fileHandleForWriting, reader=receive.fileHandleForReading
        _=fcntl(writer.fileDescriptor,F_SETNOSIGPIPE,1)
        defer {
            try? writer.close()
            if process.isRunning {process.terminate()}
            process.waitUntilExit()
            try? reader.close()
        }
        let half=window/2,overlap=(window-step)/2
        let expected=Double(length)*44100/file.processingFormat.sampleRate
        var result=Array(repeating:[Float](),count:channels), buffer=[[Float](),[Float]()]
        var remaining=length,eof=false,start=0
        let count=half*result.count*MemoryLayout<Float>.size
        while true {
            guard progress(0.005+0.99*min(1,Double(start)/expected)) else {throw CancellationError()}
            while buffer[0].count<window && !eof {
                var failure:NSError?,readError:Error?
                let status=converter.convert(to:chunk,error:&failure){n,flag in
                    guard remaining>0 else {flag.pointee = .endOfStream;return nil}
                    do {
                        try file.read(into:input,frameCount:UInt32(min(remaining,Int64(min(n,input.frameCapacity)))))
                        remaining-=Int64(input.frameLength)
                        if input.frameLength>0 {flag.pointee = .haveData;return input}
                    } catch {readError=error}
                    flag.pointee = .endOfStream;return nil
                }
                if let error=readError ?? failure {throw error}
                for c in 0...1 {
                    buffer[c].append(contentsOf:UnsafeBufferPointer(start:chunk.floatChannelData![c],count:Int(chunk.frameLength)))
                }
                eof=status == .endOfStream || chunk.frameLength==0
                if status == .error {throw ImportError.bad("无法读取音频采样。")}
            }
            let frames=min(window,buffer[0].count)
            if frames==0 {break}
            var packet=Data(capacity:window*8)
            for c in 0...1 {
                buffer[c].withUnsafeBytes{packet.append($0.bindMemory(to:UInt8.self).baseAddress!,count:frames*4)}
                if frames<window {packet.append(Data(count:(window-frames)*4))}
            }
            var data=Data(capacity:count)
            do {
                try writer.write(contentsOf:packet)
                while data.count<count {
                    guard let d=try reader.read(upToCount:count-data.count),!d.isEmpty else {break}
                    data.append(d)
                }
            } catch {throw ImportError.bad("本机钢琴分离引擎已停止，请重新打开歌曲。")}
            guard data.count==count else {throw ImportError.bad("无法取得钢琴声部。请检查本机分轨引擎。")}
            let size=(frames+1)/2,offset=start/2
            data.withUnsafeBytes { bytes in
                let values=bytes.bindMemory(to:Float.self)
                for i in result.indices {
                    let previous=result[i].count-offset
                    for j in 0..<previous {
                        let phase=Float(j)/Float(overlap)
                        let mix=phase*phase*(3-2*phase)
                        result[i][offset+j]+=(values[i*half+j]-result[i][offset+j])*mix
                    }
                    if size>previous {result[i].append(contentsOf:values[(i*half+previous)..<(i*half+size)])}
                }
            }
            if frames<window || (eof && buffer[0].count==window) {break}
            for c in 0...1 {buffer[c].removeFirst(step)}
            start+=step
        }
        guard !result[0].isEmpty else {throw ImportError.bad("歌曲没有有效的音频数据。")}
        return result
    }

    /// A small in-memory mono player for A/B listening, tied to this score only.
    func audition() -> Data {
        let peak=piano.reduce(Float(0.001)){max($0,abs($1))}
        let gain=min(12,0.89/peak)
        var wav=Data()
        func tag(_ s:String){wav.append(contentsOf:s.utf8)}
        func u32(_ i:Int){var n=UInt32(clamping:i).littleEndian;withUnsafeBytes(of:&n){wav.append(contentsOf:$0)}}
        func u16(_ i:Int){var n=UInt16(i).littleEndian;withUnsafeBytes(of:&n){wav.append(contentsOf:$0)}}
        tag("RIFF");u32(36+piano.count*2);tag("WAVEfmt ");u32(16);u16(1);u16(1)
        u32(Self.sampleRate);u32(Self.sampleRate*2);u16(2);u16(16);tag("data");u32(piano.count*2)
        let pcm=piano.map{Int16(max(-32767,min(32767,$0*gain*32767))).littleEndian}
        pcm.withUnsafeBytes{wav.append(contentsOf:$0)}
        return wav
    }
}
