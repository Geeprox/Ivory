import AVFoundation

@main enum AudioTest {
    static func main() throws {
        for item: Instrument in [.piano,.preset("VII 01 Mallet",10),.preset("VII 00D Legato",40),.preset("VII 00E Chamber",48),.preset("VII 06 Felt",0),.gm(0,false),.gm(0,true)] {
            let engine=AVAudioEngine(), sampler=AVAudioUnitSampler()
            engine.attach(sampler)
            engine.connect(sampler,to:engine.mainMixerNode,format:nil)
            let format=AVAudioFormat(standardFormatWithSampleRate:44100,channels:2)!
            try engine.enableManualRenderingMode(.offline,format:format,maximumFrameCount:1024)
            let title=try item.load(sampler)
            try engine.start()
            let buffer=AVAudioPCMBuffer(pcmFormat:format,frameCapacity:1024)!
            sampler.startNote(item == .gm(0,true) ? 36:62,withVelocity:80,onChannel:0)
            var peak:Float=0
            for _ in 0..<30 {
                _=try engine.renderOffline(1024,to:buffer)
                for i in 0..<Int(buffer.frameLength) {peak=max(peak,abs(buffer.floatChannelData![0][i]))}
            }
            precondition(peak>0.0001); print("\(item) -> \(title), peak \(peak)")
            engine.stop()
        }
    }
}
