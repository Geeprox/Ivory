import Foundation
import AVFoundation
@main enum SongCheck {
    static func main() throws {
        setbuf(stdout,nil)
        let url=PracticeFiles.backing
        let start=Date()
        let model=URL(fileURLWithPath:CommandLine.arguments[1]).appendingPathComponent("nmp.mlmodelc")
        do {
            let score=try SongReader.read(url,modelURL:model)
            print("Elapsed",Date().timeIntervalSince(start),score.duration,score.tracks.map(\.count),score.tempos)
            print(score.notes.prefix(8).map{String(format:"%.2f",$0.start)+$0.label})
            precondition(score.notes.count>=5 && score.notes.prefix(5).allSatisfy{(21...108).contains($0.pitch)})
            precondition(score.isAudio && score.notes.allSatisfy{$0.end>$0.start && $0.end<=score.duration})
            try wave(model:model)
        } catch {print(error);exit(1)}
    }
    static func wave(model:URL) throws {
        let dir=model.deletingLastPathComponent()
        let file=dir.appendingPathComponent("pitches.wav")
        let format=AVAudioFormat(standardFormatWithSampleRate:48000,channels:1)!
        let buffer=AVAudioPCMBuffer(pcmFormat:format,frameCapacity:48000*3)!
        buffer.frameLength=buffer.frameCapacity
        for i in 0..<Int(buffer.frameLength) {
            let time=Double(i%48000)/48000
            let hz=[329.628,391.995,440.0][i/48000]
            let theta=2*Double.pi*hz*time
            let tone=0.4*sin(theta)+0.14*sin(theta*2)+0.05*sin(theta*3)
            buffer.floatChannelData![0][i]=Float(time>0.06 && time<0.84 ? tone*exp(-time*2):0)
        }
        try autoreleasepool {
            let output=try AVAudioFile(forWriting:file,settings:format.settings)
            try output.write(from:buffer)
        }
        let score=try SongReader.read(file,modelURL:model)
        print("Synthetic 48 kHz WAV",score.notes.map(\.label))
        guard score.notes.map(\.pitch)==[64,67,69] else {throw ImportError.bad("Synthetic check failed")}
        do {
            _=try SongReader.read(file,modelURL:model){_ in false}
            preconditionFailure("cancelled import produced a score")
        } catch is CancellationError {print("Cancelled import passed")}
    }
}
