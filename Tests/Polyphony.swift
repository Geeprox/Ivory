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
    static func verify(_ grand:Grand,bundled:Bool)throws {
        let banks:[PianoBank]=bundled ? [.modelB,.studio]:[.salamander,.modelB,.studio,.steinway,.garage]
        let reserve = !bundled && ProcessInfo.processInfo.environment["IVORY_LISTENER_HOLDOUT"]=="1"
        let shapes=[[48,52,55],[50,53,57],[53,57,60],[55,59,62],[60,64,67],
                    [57,60,64],[60,63,67],[59,62,65,69],[60,65,69],[64,67,72],
                    [48,55],[60,72],[52,59,64],[45,52,60,64],[48,55,64,72],
                    [60],[65],[38,45,53,62],[55,62,67],[53,60,69]]
        for bank in banks where bank.available {
            guard let piano=Grand.select(bank,reusing:grand),piano.bank==bank else {fatalError("Missing test bank")}
            try exercises(piano,reserve:reserve)
            if bundled {try exercises(piano,reserve:true)}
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
                  exact >= (bank == .steinway ? 13:heldOut ? 10:16),(1...175).contains(delay) else {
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
            try sustained(piano)
            try octavePairs(piano,reserve:reserve)
            if bundled {try octavePairs(piano,reserve:true)}
            try restrikes(piano,reserve:reserve)
            if bundled {try restrikes(piano,reserve:true)}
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

    private static func sustained(_ piano:Grand)throws {
        var late=0
        for root in stride(from:36,through:76,by:5) {
            piano.reset()
            guard let detector=ChordFollower(rate:44100) else {throw ImportError.bad("No chord detector")}
            var frame=0
            func listen(_ count:Int) {
                var left=[Float](repeating:0,count:count),right=left
                ivoryRender(piano.piano,&left,&right,Int32(count))
                for j in left.indices {left[j]=(left[j]+right[j])*0.21}
                for e in detector.feed(left,start:Double(frame)/44100) where e.velocity>0 && e.stamp>0.42 {
                    print("Late",piano.bank,root,e.key,e.stamp)
                    late+=1
                }
                frame+=count
            }
            listen(8820)
            piano.play(0,root,82)
            if root.isMultiple(of:2) {piano.pedal(127)}
            listen(88200)
            piano.play(0,root,0)
            listen(44100)
            piano.pedal(0)
            listen(22050)
        }
        print("Sustained",piano.bank,"late attacks",late)
        if piano.bank != .garage && late>0 {
            throw ImportError.bad("Phantom attack on sustained notes, "+piano.bank.rawValue)
        }
    }

    private struct Strike {
        let key:Int
        let time:Double
        let level:Int
        let length:Double
    }
    private struct Tally {
        var notes=0,missing=0,extra=0,exact=0,trials=0
        var delays=[Int]()
        var errors:Int {missing+extra}
        var p95:Int {delays.sorted().dropFirst(delays.count*95/100).first ?? -1}

        @discardableResult
        mutating func listen(_ input:[Float],rate:Double,keys:[Strike])throws->[PitchFollower.Event] {
            var hits=[PitchFollower.Event]()
            guard let detector=ChordFollower(rate:rate) else {throw ImportError.bad("No chord detector")}
            var pending=keys
            var previous=[Int:Double]()
            let before=errors
            notes+=keys.count
            trials+=1
            for i in stride(from:0,to:input.count,by:512) {
                let end=min(i+512,input.count)
                let block=Array(input[i..<end])
                for e in detector.feed(block,start:Double(i)/rate) {
                    if let prior=previous[e.key],e.stamp<prior {
                        throw ImportError.bad("Out-of-order press or release on key \(e.key) at \(e.stamp)")
                    }
                    previous[e.key]=e.stamp
                    guard e.velocity>0 else {continue}
                    hits.append(e)
                    guard let j=pending.firstIndex(where:{$0.key==e.key && abs(e.stamp-$0.time)<=0.09}) else {
                        extra+=1
                        continue
                    }
                    let expected=pending.remove(at:j)
                    delays.append(Int(((Double(end)/rate-expected.time)*1000).rounded()))
                }
            }
            missing+=pending.count
            if errors==before {exact+=1}
            return hits
        }
    }
    private static func play(_ piano:Grand,keys:[Strike],pedal:Bool)->[Float] {
        piano.reset()
        var pcm=[Float]()
        func render(to t:Double) {
            let count=Int((t*44100).rounded())-pcm.count
            guard count>0 else {return}
            var l=[Float](repeating:0,count:count),r=l
            ivoryRender(piano.piano,&l,&r,Int32(count))
            for j in l.indices {pcm.append((l[j]+r[j])*0.21)}
        }
        let events=keys.enumerated().flatMap{id,n in [(n.time,id,n.level),(n.time+n.length,id,0)]}
        let end=events.map(\.0).max()!
        for (t,id,v) in events.sorted(by:{($0.0,$0.1)<($1.0,$1.1)}) {
            render(to:t)
            piano.play(id,keys[id].key,v)
            if pedal && id==0 && v>0 {piano.pedal(127)}
        }
        render(to:end+0.13)
        piano.pedal(0)
        render(to:end+0.47)
        return pcm
    }

    private static func resample(_ pcm:[Float])->[Float] {
        (0..<Int(Double(pcm.count-1)*48000/44100)).map {j in
            let x=Double(j)*44100/48000,k=Int(x)
            return pcm[k]+Float(x-Double(k))*(pcm[k+1]-pcm[k])
        }
    }

    private static func reflected(_ dry:[Float])->[Float] {
        var result=dry
        var rng:UInt32=891
        for i in dry.indices {
            rng=1664525 &* rng &+ 1013904223
            var sample=dry[i]
            if i>=331 {sample+=0.30*dry[i-331]}
            if i>=892 {sample-=0.18*dry[i-892]}
            if i>=1773 {sample+=0.10*dry[i-1773]}
            result[i]=0.46*sample+0.0008*(Float(rng)/Float(UInt32.max)-0.5)
        }
        return result
    }

    private static func octavePairs(_ piano:Grand,reserve:Bool)throws {
        let roots=reserve ? [37,42,48,53,57,63]:[36,40,45,50,55,60]
        var tally=Tally()
        var missed=0,phantom=0,correct=0,clean=0
        for (index,root) in roots.enumerated() {
            for upper in [false,true] {
                for pedal in [false,true] {
                    let t=0.54+Double(index%3)*0.073
                    let quiet=Strike(key:upper ? root+12:root,time:t+0.009,level:54+index*3,length:0.32)
                    let chord=[
                        Strike(key:upper ? root:root+12,time:0.19,level:94,length:pedal ? 0.24:t+0.05),
                        Strike(key:root+(reserve ? 3:4),time:t,level:77,length:0.36),
                        Strike(key:root+7,time:t+0.004,level:72,length:0.35)
                    ]
                    var heard=[Bool]()
                    var unique=true
                    for added in [false,true] {
                        let keys=added ? chord+[quiet]:chord
                        let pcm=play(piano,keys:keys,pedal:pedal)
                        let input=reserve ? resample(reflected(pcm)):pcm
                        let hits=try tally.listen(input,rate:reserve ? 48000:44100,keys:keys)
                        let target=hits.filter{$0.key==quiet.key}
                        if target.count != (added ? 1:0) {unique=false}
                        heard.append(target.contains{abs($0.stamp-quiet.time)<=0.09})
                    }
                    if heard[0] {phantom+=1}
                    if !heard[1] {missed+=1}
                    if !heard[0] && heard[1] {
                        correct+=1
                        if unique {clean+=1}
                    }
                }
            }
        }
        print("Pairs",piano.bank,reserve ? "reflected":"direct","keys",tally.notes,"errors",tally.errors,
              "FP",tally.extra,"FN",tally.missing,"correct",correct,"phantom",phantom,"missed",missed,
              "p95",tally.p95,"clean",clean)
        guard tally.notes==168,tally.trials==48,(0...175).contains(tally.p95) else {
            throw ImportError.bad("Incomplete or delayed octave detection on "+piano.bank.rawValue)
        }
        let limits:(errors:Int,correct:Int,clean:Int,phantom:Int)
        switch (piano.bank,reserve) {
        case (.salamander,false):limits=(24,18,16,0)
        case (.modelB,false):limits=(42,14,12,1)
        case (.studio,false):limits=(16,24,24,0)
        case (.steinway,false):limits=(55,11,11,0)
        case (.salamander,true):limits=(36,16,16,0)
        case (.modelB,true):limits=(44,16,16,0)
        case (.studio,true):limits=(16,24,24,0)
        case (.steinway,true):limits=(40,9,9,0)
        default:return
        }
        guard tally.errors<=limits.errors,
              correct>=limits.correct,clean>=limits.clean,phantom<=limits.phantom else {
            throw ImportError.bad("Weak octave or false attack on "+piano.bank.rawValue)
        }
    }

    private static func restrikes(_ piano:Grand,reserve:Bool)throws {
        let roots=reserve ? [40,43,49,54,59,65]:[37,44,47,52,57,62]
        var tally=Tally(),clean=0,phantom=0,missed=0
        for (index,root) in roots.enumerated() {
            let keys=[root,root+(index%2==0 ? 3:4),root+7]
            let second=0.51+Double(index%3)*0.087
            let initial=keys.map{Strike(key:$0,time:0.17,level:82,length:0.215)}
            let next=keys.enumerated().map {i,k in
                Strike(key:k,time:second+Double(i)*0.007,level:60+(i+index)%3*14,length:0.245)
            }
            func listen(_ strikes:[Strike])throws->[PitchFollower.Event] {
                let dry=play(piano,keys:strikes,pedal:true)
                return try tally.listen(reserve ? resample(reflected(dry)):dry,
                                        rate:reserve ? 48000:44100,keys:strikes)
            }
            let all=try listen(initial+next)
            for target in next {
                let absent=try listen(initial+next.filter{$0.key != target.key})
                let a=absent.filter{$0.key==target.key},b=all.filter{$0.key==target.key}
                if a.contains(where:{abs($0.stamp-target.time)<=0.09}) {phantom+=1}
                if !b.contains(where:{abs($0.stamp-target.time)<=0.09}) {missed+=1}
                if a.count==1,b.count==2,abs(a[0].stamp-0.17)<=0.09,
                   abs(b[0].stamp-0.17)<=0.09,abs(b[1].stamp-target.time)<=0.09 {clean+=1}
            }
        }
        print("Restrikes",piano.bank,reserve ? "reflected":"direct","keys",tally.notes,"errors",tally.errors,
              "FP",tally.extra,"FN",tally.missing,"clean",clean,"phantom",phantom,"missed",missed,"p95",tally.p95)
        guard tally.notes==126,tally.trials==24,(0...175).contains(tally.p95) else {
            throw ImportError.bad("Incomplete or delayed pedal retriggers on "+piano.bank.rawValue)
        }
    }

    private static func exercises(_ piano:Grand,reserve:Bool)throws {
        let roots=reserve ? [38,43,49,52,58,64]:[36,41,46,51,56,61]
        var total=Tally()
        var errorsByTask=[String:Int]()
        for test in ["octaves","repeated","dry","pedal"] {
            var tally=Tally()
            for (i,root) in roots.enumerated() {
                let loud=reserve ? 92:86,soft=reserve ? 63:56
                let low=i%2==0 ? loud:soft,high=i%2==0 ? soft:loud
                let step=reserve ? 0.37:0.42
                var keys=[Strike]()
                func add(_ interval:Int,_ time:Double,_ velocity:Int,_ duration:Double) {
                    keys.append(Strike(key:root+interval,time:0.21+time,level:velocity,length:duration))
                }
                switch test {
                case "octaves":
                    add(0,0,low,step*1.7)
                    add(12,step,high,step*0.65)
                    add(0,2*step,low,step*0.7)
                    add(12,2*step,high,step*0.7)
                    add(12,3*step,high,step*1.8)
                    add(0,4*step,low,step*0.65)
                case "repeated":
                    let spacing=reserve ? 0.27:0.295
                    for j in 0..<4 {add(0,Double(j)*spacing,j%2==0 ? high:low,spacing*0.67)}
                default:
                    let shape=reserve ? [0,3,7]:[0,4,7]
                    for (j,chord) in [shape,[0,5,9],[0,5,9],shape].enumerated() {
                        for (n,k) in chord.enumerated() {
                            let roll=Double(i%3)*Double(n)*0.006
                            add(k,Double(j)*step+roll,n==0 ? low:n==1 ? 74:high,step*0.73)
                        }
                    }
                }
                let pcm=play(piano,keys:keys,pedal:test=="pedal")
                let other=resample(pcm)
                try tally.listen(pcm,rate:44100,keys:keys)
                try tally.listen(other,rate:48000,keys:keys)
            }
            total.notes+=tally.notes;total.extra+=tally.extra;total.missing+=tally.missing
            total.exact+=tally.exact;total.trials+=tally.trials;total.delays+=tally.delays
            errorsByTask[test]=tally.errors
            print("Attacks",piano.bank,test,"keys",tally.notes,"FP",tally.extra,"FN",tally.missing,
                  "exact",tally.exact,"/",tally.trials,"p95",tally.p95)
        }
        print("Listening",piano.bank,"keys",total.notes,"errors",total.errors,"FP",total.extra,
              "FN",total.missing,"complete",total.exact,"/",total.trials,"p95",total.p95)
        guard total.notes==408,total.trials==48,(0...175).contains(total.p95) else {
            throw ImportError.bad("Incomplete or delayed attack detection on "+piano.bank.rawValue)
        }
        let limits:(errors:Int,extra:Int,octaves:Int,repeated:Int,dry:Int,pedal:Int)
        switch (piano.bank,reserve) {
        case (.salamander,false):limits=(100,26,31,30,12,56)
        case (.modelB,false):limits=(103,36,27,14,26,55)
        case (.studio,false):limits=(39,27,10,14,4,18)
        case (.steinway,false):limits=(150,56,38,35,60,64)
        case (.salamander,true):limits=(113,31,30,20,25,58)
        case (.modelB,true):limits=(130,43,40,23,39,52)
        case (.studio,true):limits=(32,19,7,16,6,9)
        case (.steinway,true):limits=(199,70,40,26,77,92)
        default:return
        }
        guard total.errors<=limits.errors,total.extra<=limits.extra,
              errorsByTask["pedal",default: Int.max]<=limits.pedal,
              errorsByTask["dry",default: Int.max]<=limits.dry,
              errorsByTask["octaves",default: Int.max]<=limits.octaves,
              errorsByTask["repeated",default: Int.max]<=limits.repeated else {
            throw ImportError.bad("Missed or extra attacks on "+piano.bank.rawValue)
        }
    }
}
