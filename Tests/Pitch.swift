import AVFoundation
@main enum ListenTest {
    static func main() throws {
        setbuf(stdout,nil)
        if CommandLine.arguments.last=="--export-notes" {
            try Polyphony.exportNotes(URL(fileURLWithPath:CommandLine.arguments[1]))
            return
        }
        let bundled=CommandLine.arguments.last=="--bundled"
        guard let grand=Grand.select(bundled ? .modelB:.automatic),!bundled || grand.bank == .modelB else {
            fatalError("Missing sample bank")
        }
        do {
            try checkInput()
            try Polyphony.verify(grand,bundled:bundled)
        }
        catch {print("FAIL",error);exit(1)}
        try single(grand,bundled:bundled)
        if grand.bank != .modelB,PianoBank.modelB.available {
            guard let model=Grand.select(.modelB),model.bank == .modelB else {fatalError("Missing Model B")}
            try single(model,bundled:true)
        }
    }
    private static func checkInput()throws {
        let recording=try AVAudioFile(forReading:PianoBank.b.appendingPathComponent("60-2-0.flac"))
        let rate=recording.processingFormat.sampleRate
        guard let excerpt=AVAudioPCMBuffer(pcmFormat:recording.processingFormat,frameCapacity:24576),
              excerpt.format.channelCount==2 else {throw ImportError.bad("Expected a stereo Model B recording")}
        try recording.read(into:excerpt)
        func channel(_ index:Int)->[Float] {
            let data=UnsafeBufferPointer(start:excerpt.floatChannelData![index],count:Int(excerpt.frameLength))
            return [Float](repeating:0,count:8192)+data+[Float](repeating:0,count:16384)
        }
        let left=channel(0),right=channel(1),quiet=[Float](repeating:0,count:left.count)
        func hear(_ inputs:[[Float]],_ poly:Bool)throws->[PitchFollower.Event] {
            let pickup=AcousticInput.Pickup()
            let stream=try AcousticInput.Stream(rate,polyphonic:poly)
            let format=AVAudioFormat(standardFormatWithSampleRate:rate,channels:AVAudioChannelCount(inputs.count))!
            let buffer=AVAudioPCMBuffer(pcmFormat:format,frameCapacity:512)!
            var events=[PitchFollower.Event]()
            for offset in stride(from:0,to:inputs[0].count,by:512) {
                let count=min(512,inputs[0].count-offset)
                buffer.frameLength=AVAudioFrameCount(count)
                for (index,signal) in inputs.enumerated() {
                    signal.withUnsafeBufferPointer { samples in
                        buffer.floatChannelData![index].update(from:samples.baseAddress!+offset,count:count)
                    }
                }
                let audio=pickup.copy(buffer)
                events+=stream.feed(audio,start:Double(offset)/rate)
            }
            return events.filter{$0.velocity>0}
        }
        var failed=false
        for poly in [false,true] {
            let mono=try hear([right],poly)
            let first=try hear([left,quiet],poly)
            let second=try hear([quiet,right],poly)
            let opposite=try hear([right,right.map{-$0}],poly)
            let silence=try hear([quiet,quiet],poly)
            print("Pickup",poly ? "chord":"single","mono",mono.map(\.key),"first",first.map(\.key),
                  "second",second.map(\.key),"opposite",opposite.map(\.key),"silence",silence.map(\.key))
            if mono.map(\.key) != [60] || first.map(\.key) != [60] || !silence.isEmpty ||
                [second,opposite].contains(where:{$0.map(\.key) != [60] || $0.first?.stamp != mono.first?.stamp}) {
                failed=true
            }
        }
        guard !failed else {throw ImportError.bad("Lost or shifted piano input across microphone channels")}
    }
    private static func single(_ grand:Grand,bundled:Bool)throws {
        print("Single",grand.bank)
        let dir=URL(fileURLWithPath:CommandLine.arguments[1])
        let file=dir.appendingPathComponent("line.json")
        let phrase:[Int]
        if !bundled && FileManager.default.fileExists(atPath:file.path) {
            let rows=try JSONDecoder().decode([[Double]].self,from:Data(contentsOf:file))
            let excerpt=rows.firstIndex{abs($0[0]-43.35)<0.05}!
            phrase=rows[excerpt..<(excerpt+5)].map{Int($0[2])}
        } else {
            print("Standalone sample-bank check using the five-note lesson")
            phrase=Study.song.score.notes.map(\.pitch)
        }
        precondition(phrase.count==5 && Set(phrase).count>=3 && phrase.allSatisfy{(21...108).contains($0)})
        func check(_ targets:[Int],duration:Double,pedal:Bool,rate:Double=44100)->[Int] {
            grand.reset()
            var audio=[Float]()
            func render(_ seconds:Double) {
                let count=Int(44100*seconds)
                var l=Array(repeating:Float.zero,count:count),r=l
                ivoryRender(grand.piano,&l,&r,Int32(count))
                audio+=zip(l,r).map{($0+$1)*0.23}
            }
            render(0.18)
            if pedal {grand.pedal(127)}
            for (i,key) in targets.enumerated() {
                grand.play(i,key,77);render(duration*0.76)
                grand.play(i,key,0);render(duration*0.24)
            }
            grand.pedal(0);render(0.52)
            if rate != 44100 {
                let pcm=audio
                audio=(0..<Int(Double(pcm.count-1)*rate/44100)).map{index in
                    let p=Double(index)*44100/rate,k=Int(p)
                    return pcm[k]+Float(p-Double(k))*(pcm[k+1]-pcm[k])
                }
            }
            var detector=PitchFollower(rate:rate),attacks=[PitchFollower.Event]()
            for i in stride(from:0,to:audio.count,by:512) {
                let chunk=Array(audio[i..<min(i+512,audio.count)])
                attacks+=detector.feed(chunk,start:Double(i)/rate).filter{$0.velocity>0}
            }
            let heard=attacks.map(\.key)
            print("grand",rate,duration,pedal,"expected",targets,"heard",heard,"at",attacks.prefix(10).map{Int(1000*$0.stamp)})
            return heard
        }
        var quiet=PitchFollower(rate:48000)
        precondition(quiet.feed(Array(repeating:0,count:96000),start:0).isEmpty)
        let a=check(phrase,duration:0.354,pedal:false),b=check(phrase,duration:0.354,pedal:false,rate:48000)
        let fast=check(phrase,duration:0.176,pedal:false)
        let wet=check(phrase,duration:0.354,pedal:true)
        let wet48=check(phrase,duration:0.354,pedal:true,rate:48000)
        let repeatLine=[48,50,52,53,55,55,55,67,79,81]
        let repeated=check(repeatLine,duration:0.39,pedal:false)
        let error=check([62,65,66,62,69],duration:0.40,pedal:false)
        let scale=Array(62...69)
        let chromatic=check(scale,duration:0.35,pedal:false)
        guard a==phrase && b==phrase && fast==phrase && wet==phrase && wet48==phrase && error==[62,65,66,62,69] &&
            repeated==repeatLine && chromatic==scale else {
            print("FAIL pitch recognition across rates, tempo, pedal and changed note")
            exit(1)
        }
    }
}
