import AVFoundation
@main enum ListenTest {
    static func main() throws {
        setbuf(stdout,nil)
        #if TRAIN_ONSETS
        try OnsetExamples.export(URL(fileURLWithPath:CommandLine.arguments[1]))
        #else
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
            try checkOverlap()
            try checkTransitions(reserve:!bundled && ProcessInfo.processInfo.environment["IVORY_LISTENER_HOLDOUT"]=="1")
            if bundled {try checkTransitions(reserve:true)}
            try checkNoise()
            if !bundled {try checkRecordings()}
            try Polyphony.verify(grand,bundled:bundled)
        }
        catch {print("FAIL",error);exit(1)}
        try single(grand,bundled:bundled)
        if grand.bank != .modelB,PianoBank.modelB.available {
            guard let model=Grand.select(.modelB),model.bank == .modelB else {fatalError("Missing Model B")}
            try single(model,bundled:true)
        }
        #endif
    }
    private static func recording(_ file:URL)throws->([Float],[Float]) {
        let source=try AVAudioFile(forReading:file)
        guard let excerpt=AVAudioPCMBuffer(pcmFormat:source.processingFormat,frameCapacity:24576),
              excerpt.format.channelCount==2,excerpt.format.sampleRate==44100 else {
            throw ImportError.bad("Expected a stereo Model B recording at 44100 Hz")
        }
        try source.read(into:excerpt)
        func channel(_ index:Int)->[Float] {
            let data=UnsafeBufferPointer(start:excerpt.floatChannelData![index],count:Int(excerpt.frameLength))
            return [Float](repeating:0,count:8192)+data+[Float](repeating:0,count:16384)
        }
        return (channel(0),channel(1))
    }

    private static func hear(_ inputs:[[Float]],_ poly:Bool,rate:Double=44100,block:Int=512,arrival:((Double)->Void)?=nil)throws->[PitchFollower.Event] {
        let pickup=AcousticInput.Pickup(channels:inputs.count)
        let stream=try AcousticInput.Stream(rate,polyphonic:poly)
        guard let first=inputs.first,inputs.allSatisfy({$0.count==first.count}),
              let layout=AVAudioChannelLayout(layoutTag:kAudioChannelLayoutTag_DiscreteInOrder | UInt32(inputs.count)) else {
            throw ImportError.bad("Invalid microphone channel layout")
        }
        let format=AVAudioFormat(standardFormatWithSampleRate:rate,channelLayout:layout)
        guard let buffer=AVAudioPCMBuffer(pcmFormat:format,frameCapacity:AVAudioFrameCount(block)),
              let channels=buffer.floatChannelData else {throw ImportError.bad("Missing microphone test buffer")}
        var events=[PitchFollower.Event]()
        for offset in stride(from:0,to:first.count,by:block) {
            let count=min(block,first.count-offset)
            buffer.frameLength=AVAudioFrameCount(count)
            for (index,signal) in inputs.enumerated() {
                signal.withUnsafeBufferPointer { samples in
                    channels[index].update(from:samples.baseAddress!+offset,count:count)
                }
            }
            let audio=pickup.copy(buffer)
            guard audio.count==count else {throw ImportError.bad("Dropped microphone frames")}
            let batch=stream.feed(audio,start:Double(offset)/rate)
            for event in batch where event.velocity>0 {arrival?(Double(offset+count)/rate)}
            events+=batch
        }
        return events
    }

    private static func same(_ a:[PitchFollower.Event],_ b:[PitchFollower.Event])->Bool {
        a.elementsEqual(b){$0.key==$1.key && $0.velocity==$1.velocity && $0.stamp==$1.stamp}
    }

    private static func checkInput()throws {
        let (left,right)=try recording(PianoBank.b.appendingPathComponent("60-2-0.flac"))
        let quiet=[Float](repeating:0,count:left.count)
        var failed=false
        for poly in [false,true] {
            func attacks(_ channels:[[Float]])throws->[PitchFollower.Event] {
                try hear(channels,poly).filter{$0.velocity>0}
            }
            let mono=try attacks([right])
            let first=try attacks([left,quiet])
            let second=try attacks([quiet,right])
            let opposite=try attacks([right,right.map{-$0}])
            let lateCopy=right.indices.map{$0<16384 ? Float(0):-right[$0]}
            guard try same(hear([right],poly),hear([right,lateCopy],poly)) else {
                throw ImportError.bad("Reversed polarity changed an active piano voice")
            }
            let invalid=[Float](repeating:.nan,count:quiet.count)
            let backup=try attacks([invalid,quiet,quiet,right])
            let silence=try attacks([quiet,quiet])
            let dropped=try attacks([invalid,invalid])
            print("Pickup",poly ? "chord":"single","mono",mono.map(\.key),"first",first.map(\.key),
                  "second",second.map(\.key),"opposite",opposite.map(\.key),"silence",silence.map(\.key))
            if mono.map(\.key) != [60] || first.map(\.key) != [60] || !silence.isEmpty || !dropped.isEmpty ||
                [second,opposite,backup].contains(where:{$0.map(\.key) != [60] || $0.first?.stamp != mono.first?.stamp}) {
                failed=true
            }
        }
        guard !failed else {throw ImportError.bad("Lost or shifted piano input across microphone channels")}
        let (l,r)=try recording(PianoBank.b.appendingPathComponent("96-2-0.flac"))
        let tail=try hear([l],true)
        guard try same(tail,hear([l,r],true)),tail.contains(where:{$0.velocity==0}) else {
            throw ImportError.bad("Stereo piano tail changed the detected release")
        }
    }

    private static func checkOverlap()throws {
        let (_,c)=try recording(PianoBank.b.appendingPathComponent("60-2-0.flac"))
        let (_,e)=try recording(PianoBank.b.appendingPathComponent("64-2-0.flac"))
        let offset=[Float](repeating:0,count:c.count/3)
        for gain:Float in [0.16,0.5,1] {
            let right=c.map{$0*gain}+offset,left=offset+e
            let both=zip(left,right).map(+)
            for poly in [false,true] {
                for size in [128,512,960,4410] {
                    let expected=try hear([both],poly,block:size)
                    guard expected.filter({$0.velocity>0}).map(\.key)==[60,64],
                          expected.filter({$0.velocity==0}).map(\.key)==[60,64] else {
                        throw ImportError.bad("Missing overlapping piano attacks or releases")
                    }
                    for inputs in [[left,right],[right,left]] {
                        let hits=try hear(inputs,poly,block:size)
                        guard same(expected,hits) else {
                            print("Pickup overlap",gain,poly,size,expected,hits)
                            throw ImportError.bad("Changed piano events over another channel's decay")
                        }
                    }
                }
            }
        }
    }

    private struct MelodyCheck {
        var trials=0,exact=0,missed=0,extra=0,late=0
        var delays=[Int](),blocks=[Int]()
        var p95:Int {delays.sorted().dropFirst(delays.count*95/100).first ?? -1}

        mutating func listen(_ inputs:[[Float]],_ keys:[Int],delay:Int,rate:Double,block:Int)throws {
            var arrivals=[Double]()
            let events=try hear(inputs,false,rate:rate,block:block){arrivals.append($0)}
            let attacks=events.filter{$0.velocity>0}
            var targets=keys.enumerated().map{($0.element,Double(8192+$0.offset*delay)/44100,$0.offset)}
            let prior=extra+missed+late
            var delivered=[Int](repeating:-1,count:keys.count)
            trials+=1
            var held:Int?,last = -1.0
            for e in events {
                guard e.stamp>=last,(e.velocity>0 ? held==nil : held==e.key) else {
                    throw ImportError.bad("Overlapping or out-of-order melody events")
                }
                held=e.velocity>0 ? e.key:nil
                last=e.stamp
            }
            guard held==nil,attacks.count==arrivals.count else {throw ImportError.bad("Unfinished melody")}
            for (event,end) in zip(attacks,arrivals) {
                guard let i=targets.firstIndex(where:{$0.0==event.key && abs($0.1-event.stamp)<=0.09}) else {
                    extra+=1;continue
                }
                let (_,origin,index)=targets.remove(at:i)
                let wait=end-origin
                delivered[index]=Int((end*rate).rounded())
                delays.append(Int((wait*1000).rounded()))
                if wait<0 || wait>0.15 {late+=1}
            }
            blocks+=delivered
            missed+=targets.count
            let clean=prior==extra+missed+late && attacks.map(\.key)==keys
            if clean {exact+=1}
            else if ProcessInfo.processInfo.environment["IVORY_TRACE_MELODY"]=="1" {
                print("Mismatch",keys,"heard",attacks.map{[$0.key,Int(1000*$0.stamp)]})
            }
        }
        func report(_ name:String) {
            if name=="pairs",ProcessInfo.processInfo.environment["IVORY_TRACE_MELODY"]=="1" {
                print("Arrivals",blocks.map(String.init).joined(separator:","))
            }
            print("Melody",name,"trials",trials,"exact",exact,"missed",missed,"extra",extra,"late",late,"p95",p95)
        }
    }

    private static func checkTransitions(reserve:Bool)throws {
        let rate:Double=reserve ? 48000:44100,block=reserve ? 960:512
        var pairs=MelodyCheck(),singles=MelodyCheck()
        func input(_ samples:[Float])->[Float] {
            reserve ? Polyphony.resample(Polyphony.reflected(samples)):samples
        }
        for (row,a) in stride(from:reserve ? 46:44,through:82,by:4).enumerated() {
            let (first,_)=try recording(PianoBank.b.appendingPathComponent("\(a)-2-1.flac"))
            for (index,step) in [-12,-8,-6,-4,-2,0,2,4,6,8,12].enumerated() {
                let b=a+step
                guard (36...96).contains(b) else {continue}
                let delay=[10240,12900,16000][(row+index)%3]
                let layer=1+(row+2*index)%3
                let pad=[Float](repeating:0,count:delay)
                let (second,_)=try recording(PianoBank.b.appendingPathComponent("\(b)-\(layer)-0.flac"))
                let signal=zip(first+pad,pad+second).map(+)
                try pairs.listen([input(signal)],[a,b],delay:delay,rate:rate,block:block)
            }
        }
        for a in stride(from:36,through:96,by:2) {
            for velocity in 1...3 {
                for pedal in 0...1 {
                    let (first,_)=try recording(PianoBank.b.appendingPathComponent("\(a)-\(velocity)-\(pedal).flac"))
                    try singles.listen([input(first)],[a],delay:0,rate:rate,block:block)
                }
            }
        }
        pairs.report("pairs");singles.report("isolated")
        guard pairs.trials==109,pairs.exact >= (reserve ? 75:73),
              pairs.missed <= (reserve ? 34:33),pairs.extra <= (reserve ? 25:24),
              pairs.late==0,pairs.p95 <= (reserve ? 82:91),
              singles.trials==186,singles.exact >= (reserve ? 173:166),
              singles.missed <= (reserve ? 2:7),singles.extra <= (reserve ? 18:20),
              singles.late==0,singles.p95 <= (reserve ? 74:58) else {
            throw ImportError.bad("Melody regression at \(Int(rate)) Hz")
        }
    }

    private static func checkNoise()throws {
        // A small noise floor keeps both physical inputs non-zero even
        // between phrases. A previous overlap must not cancel a later note.
        let (_,c)=try recording(PianoBank.b.appendingPathComponent("60-2-0.flac"))
        let (_,e)=try recording(PianoBank.b.appendingPathComponent("64-2-0.flac"))
        let space=[Float](repeating:0,count:16384)
        let a=c+space+c,b=space+e+c.map{-$0}
        let l=Polyphony.reflected(a),r=Polyphony.reflected(b,seed:15)
        let hits=try hear([l,r],true).filter{$0.velocity>0}.map(\.key)
        print("Pickup after noise",hits)
        guard hits==[60,64,60] else {throw ImportError.bad("Residual input canceled the next piano phrase")}
        var melody=MelodyCheck(),omitted=MelodyCheck()
        for (a,b) in [(48,56),(52,60),(56,62),(60,66),(64,70),(68,76),(72,80)] {
            let (_,first)=try recording(PianoBank.b.appendingPathComponent("\(a)-2-1.flac"))
            let (_,second)=try recording(PianoBank.b.appendingPathComponent("\(b)-2-0.flac"))
            let delay=[Float](repeating:0,count:13700)
            let left=Polyphony.resample(Polyphony.reflected(first+delay))
            let right=Polyphony.resample(Polyphony.reflected(delay+second,seed:15))
            let both=zip(left,right).map(+)
            try omitted.listen([left],[a],delay:0,rate:48000,block:960)
            for inputs in [[both],[left,right],[right,left]] {
                try melody.listen(inputs,[a,b],delay:delay.count,rate:48000,block:960)
            }
            let reference=try hear([both],true,rate:48000,block:960)
            guard reference.filter({$0.velocity>0}).map(\.key)==[a,b],
                  reference.filter({$0.velocity==0}).map(\.key)==[a,b] else {
                throw ImportError.bad("Reflected pair was not recognized on the direct input")
            }
            for inputs in [[left,right],[right,left]] {
                let routed=try hear(inputs,true,rate:48000,block:960)
                guard reference.elementsEqual(routed,by:{
                    $0.key==$1.key && ($0.velocity>0)==($1.velocity>0) && abs($0.stamp-$1.stamp)<0.020
                }) else {throw ImportError.bad("Reflected piano pair changed across channels")}
            }
        }
        melody.report("overlap");omitted.report("omitted")
        guard melody.trials==21,melody.exact==21,omitted.trials==7,omitted.exact==7 else {
            throw ImportError.bad("Melody changed under pedal or on a missing second note")
        }
    }

    private static func checkRecordings()throws {
        let files=try FileManager.default.contentsOfDirectory(at:PianoBank.b,includingPropertiesForKeys:nil)
            .filter{$0.pathExtension=="flac"}.sorted{$0.path<$1.path}
        guard files.count==252 else {throw ImportError.bad("Missing Model B microphone test recordings")}
        for rate:Double in [44100,48000] {
            var exact=0,matched=0,stereo=0,swapped=0,missed=0,extra=0
            let block=rate==44100 ? 512:960
            for file in files {
                guard let pitch=Int(file.lastPathComponent.split(separator:"-")[0]) else {
                    throw ImportError.bad("Missing pitch for "+file.lastPathComponent)
                }
                let (l,r)=try recording(file)
                let left=rate==44100 ? l:Polyphony.resample(l)
                let right=rate==44100 ? r:Polyphony.resample(r)
                let quiet=[Float](repeating:0,count:right.count)
                let reference=try hear([right],true,rate:rate,block:block)
                let secondary=try hear([quiet,right],true,rate:rate,block:block)
                let primary=try hear([left],true,rate:rate,block:block)
                let pair=try hear([left,right],true,rate:rate,block:block)
                let reverse=try hear([right,left],true,rate:rate,block:block)
                let keys=secondary.filter{$0.velocity>0}.map(\.key)
                let hasPitch=keys.contains(pitch)
                if keys==[pitch] {exact+=1}
                if !hasPitch {missed+=1}
                extra+=keys.count-(hasPitch ? 1:0)
                if same(reference,reverse) {swapped+=1} else {print("Pickup swapped mismatch",file.lastPathComponent)}
                if same(reference,secondary) {matched+=1}
                if same(primary,pair) {stereo+=1} else {print("Pickup mismatch",file.lastPathComponent)}
            }
            print("Pickup recordings",rate,"total",files.count,"right matches",matched,"stereo matches",stereo,"swapped",swapped,
                  "right exact",exact,"missed",missed,"extra",extra)
            guard matched==files.count,stereo==files.count,swapped==files.count else {
                throw ImportError.bad("Recorded piano events changed with the input channel")
            }
            // Matching two empty event streams proves nothing about piano recognition.
            // Bound missed keys and extra attacks independently at each sample rate.
            let baseline=rate==44100 ? (exact:176,extra:88):(exact:176,extra:86)
            guard exact>=baseline.exact,missed<=16,extra<=baseline.extra else {
                throw ImportError.bad("More errors on isolated Model B key recordings")
            }
        }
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
