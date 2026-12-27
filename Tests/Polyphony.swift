import Foundation

/// Independent attacks on acoustic sample libraries. No guide pitches or
/// quantized times are supplied to the recognizer.
enum Polyphony {
    static func exportNotes(_ dir:URL)throws {
        for bank in [PianoBank.studio,.salamander,.modelB] {
            guard bank.available,let piano=Grand.select(bank),piano.bank==bank else {
                throw ImportError.bad("Install the two optional open sample packs before training.")
            }
            var data=Data()
            let length=8820
            for velocity in [48,85,108] {
                for pitch in 21...108 {
                    piano.reset();piano.play(0,pitch,velocity)
                    var l=[Float](repeating:0,count:length),r=l
                    ivoryRender(piano.piano,&l,&r,Int32(length))
                    for i in l.indices {l[i]=(l[i]+r[i])*0.5}
                    l.withUnsafeBytes{data.append(contentsOf:$0)}
                }
            }
            try data.write(to:dir.appendingPathComponent(bank.rawValue+".f32"))
        }
    }
    static func verify(_ grand:Grand)throws {
        let banks:[PianoBank]=[.salamander,.modelB,.studio,.steinway,.garage]
        let shapes=[[48,52,55],[50,53,57],[53,57,60],[55,59,62],[60,64,67],
                    [57,60,64],[60,63,67],[59,62,65,69],[60,65,69],[64,67,72],
                    [48,55],[60,72],[52,59,64],[45,52,60,64],[48,55,64,72],
                    [60],[65],[38,45,53,62],[55,62,67],[53,60,69]]
        for bank in banks where bank.available {
            guard let piano=Grand.select(bank,reusing:grand),piano.bank==bank else {fatalError("Missing test bank")}
            var tp=0,fp=0,fn=0,exact=0,delays=[Int]()
            var errors=[String]()
            for (j,keys) in shapes.enumerated() {
                piano.reset()
                var pcm=[Float]()
                func render(_ count:Int) {
                    var left=[Float](repeating:0,count:count),right=left
                    ivoryRender(piano.piano,&left,&right,Int32(count))
                    for i in left.indices {pcm.append((left[i]+right[i])*0.19)}
                }
                render(8820)
                for (id,key) in keys.enumerated() {
                    piano.play(id,key,70+id*4);render(j%2==0 ? 1:188)
                }
                render(17000)
                for id in keys.indices {piano.play(id,keys[id],0)}
                render(27000)
                let rate:Double=j%2==0 ? 44100:48000
                let input=(0..<Int(Double(pcm.count-1)*rate/44100)).map {i in
                    let x=Double(i)*44100/rate,k=Int(x)
                    return pcm[k]+Float(x-Double(k))*(pcm[k+1]-pcm[k])
                }
                let detector=ChordFollower(rate:rate)!
                var heard=[Int]()
                for i in stride(from:0,to:input.count,by:512) {
                    let block=Array(input[i..<min(input.count,i+512)])
                    for event in detector.feed(block,start:Double(i)/rate) where event.velocity>0 {
                        heard.append(event.key)
                        if keys.contains(event.key) {delays.append(Int(1000*(Double(i+block.count)/rate-0.20)))}
                    }
                }
                let correct=Set(heard).intersection(keys).count
                tp+=correct;fp+=heard.count-correct;fn+=keys.count-correct
                if heard.sorted()==keys {exact+=1}
                else {errors.append("\(keys) -> \(heard)")}
            }
            let delay=delays.sorted().dropFirst(95*delays.count/100).first ?? -1
            print("Polyphony",bank,"exact",exact,"/",shapes.count,"TP",tp,"FP",fp,"FN",fn,"p95",delay,"ms")
            print(errors.joined(separator:"\n"))
            let heldOut=bank == .steinway || bank == .garage
            guard tp >= (heldOut ? 45:54),fp <= (heldOut ? 10:4),
                  exact >= (heldOut ? 10:16),(1...175).contains(delay) else {
                throw ImportError.bad("Polyphony attack regression on "+bank.rawValue)
            }
            let changes=[[48,52,55],[53,57,60],[53,57,60],[50,54,57],[55,59,62]]
            for hold in [false,true] {
                let ear=ChordFollower(rate:44100)!
                var frame=0,hits=[[Int]](repeating:[],count:changes.count),extra=[Int]()
                piano.reset()
                func listen(_ n:Int) {
                    var left=[Float](repeating:0,count:n),right=left
                    ivoryRender(piano.piano,&left,&right,Int32(n))
                    for i in left.indices {left[i]=(left[i]+right[i])*0.22}
                    for e in ear.feed(left,start:Double(frame)/44100) where e.velocity>0 {
                        let i=Int(((e.stamp-0.20)/0.55).rounded())
                        if hits.indices.contains(i) && abs(e.stamp-0.2-Double(i)*0.55)<0.16 {
                            hits[i].append(e.key)
                        } else {extra.append(e.key)}
                    }
                    frame+=n
                }
                listen(8820)
                for (i,keys) in changes.enumerated() {
                    for (j,k) in keys.enumerated(){piano.play(3*i+j,k,82)}
                    if hold {listen(1323);piano.pedal(0);listen(882);piano.pedal(127)}
                    listen(hold ? 16758:18963)
                    for (j,k) in keys.enumerated(){piano.play(3*i+j,k,0)}
                    listen(5292)
                }
                piano.pedal(0);listen(22050)
                let correct=zip(changes,hits).map{Set($0).intersection($1).count}.reduce(0,+)
                let wrong=hits.flatMap{$0}.count+extra.count-correct
                print("Change",bank,"pedal",hold,"TP",correct,"FP",wrong,"FN",15-correct)
                guard correct >= (heldOut ? 8:hold ? 11:13),wrong<=4 else {
                    throw ImportError.bad("Successive chords regression on "+bank.rawValue)
                }
            }
        }
        let quiet=ChordFollower(rate:48000)!
        precondition(quiet.feed([Float](repeating:0,count:96000),start:0).isEmpty)
        var rng:UInt32=42
        let noise=(0..<96000).map {_ -> Float in
            rng=1664525 &* rng &+ 1013904223
            return (Float(rng)/Float(UInt32.max)-0.5)*0.008
        }
        guard quiet.feed(noise,start:2).isEmpty else {throw ImportError.bad("Detected notes in noise")}
    }
}
