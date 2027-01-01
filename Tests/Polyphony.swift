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
            try interference(piano)
            try innerVoice(piano)
            if bank == .modelB {try separation(piano)}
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
        mutating func listen(_ input:[Float],rate:Double,keys:[Strike],
                             arrival:((PitchFollower.Event,Double)->Void)?=nil)throws->[PitchFollower.Event] {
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
                    arrival?(e,Double(end)/rate)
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

    static func resample(_ pcm:[Float])->[Float] {
        (0..<Int(Double(pcm.count-1)*48000/44100)).map {j in
            let x=Double(j)*44100/48000,k=Int(x)
            return pcm[k]+Float(x-Double(k))*(pcm[k+1]-pcm[k])
        }
    }

    static func reflected(_ dry:[Float],seed:UInt32=891)->[Float] {
        var result=dry
        var rng=seed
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

    // Count extra notes separately. Finding more real attacks cannot offset
    // inventing a keystroke where only the sustained chord is audible.
    private static func pedalLimits(_ bank:PianoBank,reserve:Bool)
        ->(extra:Int,missing:Int,exact:Int,replayExtra:Int,replayMissing:Int,clean:Int,phantom:Int)? {
        switch (bank,reserve) {
        case (.salamander,false):return (2,24,4,4,19,12,0)
        case (.modelB,false):return (8,26,2,3,18,12,1)
        case (.studio,false):return (8,2,8,0,4,16,0)
        case (.steinway,false):return (13,35,0,4,18,12,0)
        case (.salamander,true):return (4,28,6,0,10,17,0)
        case (.modelB,true):return (2,25,4,14,12,11,3)
        case (.studio,true):return (4,0,8,0,6,15,0)
        case (.steinway,true):return (13,40,0,0,27,10,0)
        default:return nil
        }
    }

    private static func restrikes(_ piano:Grand,reserve:Bool)throws {
        let roots=reserve ? [40,43,49,54,59,65]:[37,44,47,52,57,62]
        var tally=Tally(),clean=0,phantom=0,missed=0,stray=0
        for (index,root) in roots.enumerated() {
            let keys=[root,root+(index%2==0 ? 3:4),root+7]
            let second=0.51+Double(index%3)*0.087
            let initial=keys.map{Strike(key:$0,time:0.17,level:82,length:0.215)}
            let next=keys.enumerated().map {i,k in
                Strike(key:k,time:second+Double(i)*0.007,level:60+(i+index)%3*14,length:0.245)
            }
            func listen(_ strikes:[Strike])throws->[PitchFollower.Event] {
                let dry=play(piano,keys:strikes,pedal:true)
                let hits=try tally.listen(reserve ? resample(reflected(dry)):dry,
                                          rate:reserve ? 48000:44100,keys:strikes)
                for (first,note) in zip(initial,next) {
                    let outside=hits.filter{$0.key==note.key && abs($0.stamp-note.time)>0.09}
                    let matchedFirst=outside.contains{abs($0.stamp-first.time)<=0.09}
                    stray+=outside.count-(matchedFirst ? 1:0)
                }
                return hits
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
              "FP",tally.extra,"FN",tally.missing,"clean",clean,"phantom",phantom,"missed",missed,"p95",tally.p95,"stray",stray)
        guard stray==0 else {throw ImportError.bad("Stray key between strikes on "+piano.bank.rawValue)}
        guard tally.notes==126,tally.trials==24,(0...175).contains(tally.p95) else {
            throw ImportError.bad("Incomplete or delayed pedal retriggers on "+piano.bank.rawValue)
        }
        if let limit=pedalLimits(piano.bank,reserve:reserve) {
            guard tally.extra<=limit.replayExtra,tally.missing<=limit.replayMissing,
                  clean>=limit.clean,phantom<=limit.phantom else {
                throw ImportError.bad("Missed or spurious pedal retrigger on "+piano.bank.rawValue)
            }
        }
    }

    // Minimal cases from the randomised pedal test. A neighbouring
    // note can trigger the omitted key or a second attack 200 ms late.
    private static func interference(_ piano:Grand)throws {
        func check(_ target:Int,_ rate:Double,_ echo:Int,_ gain:Float,
                   _ events:[(Int,Int,Int,Int)])throws {
            // Key, time in ms, velocity, held ms. A negative delay inverts the reflection.
            let notes=events.map{Strike(key:$0.0,time:Double($0.1)/1000,level:$0.2,length:Double($0.3)/1000)}
            let dry=play(piano,keys:notes,pedal:true)
            let delay=abs(echo),mix:Float=echo<0 ? -0.19:0.19
            var input=dry
            for i in dry.indices {
                input[i]=(dry[i]+(i>=delay ? dry[i-delay]*mix:0))*gain
            }
            var tally=Tally()
            let hits=try tally.listen(rate==48000 ? resample(input):input,rate:rate,keys:notes)
            guard let second=notes.dropFirst(3).map(\.time).min() else {
                throw ImportError.bad("Missing second chord for the interference test")
            }
            let repeated=notes.dropFirst(3).filter{$0.key==target}
            let heard=hits.filter{$0.key==target && $0.stamp>=second-0.09}
            guard heard.count==repeated.count,heard.allSatisfy({event in
                repeated.contains{abs($0.time-event.stamp)<=0.09}
            }) else {throw ImportError.bad("Incorrect retrigger on \(piano.bank) key \(target)")}
        }
        switch piano.bank {
        case .modelB:
            try check(45,44100,-803,1.18,[(45,184,76,226),(47,184,80,150),(55,184,96,167),
                                           (45,615,100,202),(47,616,68,225)])
            try check(39,48000,-546,0.71,[(36,175,82,220),(39,175,88,237),(46,175,78,151),
                                           (36,578,60,205),(46,582,69,219)])
            try check(35,48000,842,0.76,[(35,192,92,234),(39,192,86,222),(41,192,87,144),
                                          (39,675,75,216),(41,673,86,246)])
            try check(60,44100,534,0.59,[(60,177,74,195),(64,177,70,220),(70,177,70,247),
                                          (64,806,57,190),(70,816,95,200)])
        case .salamander:
            try check(42,48000,-268,1.32,[(35,154,59,199),(40,154,62,232),(42,154,66,230),
                                           (35,642,64,266),(40,654,81,255)])
        case .steinway:
            try check(42,44100,1342,0.56,[(38,198,68,191),(42,198,79,161),(46,198,94,220),
                                           (38,736,52,239),(46,754,83,227)])
        case .studio:
            try check(58,44100,-1917,0.83,[(58,192,72,221),(60,192,90,212),(67,192,89,251),
                                            (60,766,82,258),(67,765,90,235)])
        default:break
        }
    }

    private static func innerVoice(_ piano:Grand)throws {
        let start=0.19,change=0.61
        let first=[55,60,64].map{Strike(key:$0,time:start,level:82,length:0.215)}
        let outer=[48,67].map{Strike(key:$0,time:change,level:94,length:0.485)}
        let cases:[(String,Strike?)]=[
            ("omitted",nil),
            ("soft",Strike(key:60,time:change,level:58,length:0.245)),
            ("wrong",Strike(key:59,time:change,level:58,length:0.245)),
            ("delayed",Strike(key:60,time:change+0.24,level:58,length:0.245))
        ]
        for (name,inner) in cases {
            let notes=first+outer+(inner.map{[$0]} ?? [])
            let dry=play(piano,keys:notes,pedal:true)
            let due=inner.flatMap{$0.key==60 ? $0.time:nil} ?? Double.infinity
            for echo in [false,true] {
                var tally=Tally(),earlyKeys=Set<Int>()
                let input=echo ? resample(reflected(dry)):dry
                let hits=try tally.listen(input,rate:echo ? 48000:44100,keys:notes) {event,end in
                    if event.stamp>start+0.09 && end<=due {earlyKeys.insert(event.key)}
                }
                let middle=hits.filter{$0.key==60}.map{Int(($0.stamp*1000).rounded())}
                let earlyChord=[48,60,67].allSatisfy{earlyKeys.contains($0)}
                print("InnerVoice",piano.bank,echo ? "reflected":"direct",name,
                      "TP",tally.notes-tally.missing,"FP",tally.extra,"FN",tally.missing,
                      "early60",earlyKeys.contains(60) ? 1:0,"earlyChord",earlyChord ? 1:0,"60ms",middle)
                // A missed quiet correction is a miss. Reporting it before
                // the student's attack is more damaging and never acceptable.
                guard piano.bank != .garage else {continue}
                let matching=hits.filter{$0.key==60 && abs($0.stamp-start)>0.09}
                let requireSoft=name=="soft" && (piano.bank == .modelB || piano.bank == .studio)
                guard middle.first.map({abs($0-190)<=90})==true, !earlyKeys.contains(60),
                      matching.count<=1,matching.allSatisfy({abs($0.stamp-due)<=0.09}),
                      !requireSoft || matching.count==1 else {
                    throw ImportError.bad("Inner voice regression on \(piano.bank), \(name), echo \(echo)")
                }
            }
        }
    }

    private static func separation(_ piano:Grand)throws {
        // Use a running host clock as the input tap does. A distinct weak
        // note must stay separate from the preceding attack. A key that
        // has gone silent must work when it returns above a new bass.
        let notes=[
            Strike(key:60,time:0.20,level:84,length:0.32),
            Strike(key:64,time:0.39,level:72,length:0.23),
            Strike(key:48,time:2.52,level:72,length:0.26),
            Strike(key:60,time:2.52,level:88,length:0.26)
        ]
        let raw=play(piano,keys:notes,pedal:false)
        for rate in [44100.0,48000.0] {
            let signal=rate==44100 ? raw:resample(raw)
            let stream=try AcousticInput.Stream(rate,polyphonic:true)
            var pending=notes,times=[Double]()
            let clock=91234.125
            for first in stride(from:0,to:signal.count,by:512) {
                let block=Array(signal[first..<min(first+512,signal.count)])
                let now=DispatchTime.now().uptimeNanoseconds
                let events=stream.feed(block,start:clock+Double(first)/rate)
                times.append(Double(DispatchTime.now().uptimeNanoseconds-now)/1e6)
                for e in events where e.velocity>0 {
                    guard let i=pending.firstIndex(where:{$0.key==e.key && abs(e.stamp-clock-$0.time)<=0.09}) else {
                        throw ImportError.bad("Unexpected key \(e.key) at \(e.stamp-clock), \(rate) Hz")
                    }
                    pending.remove(at:i)
                }
            }
            guard pending.isEmpty else {throw ImportError.bad("Lost separated keys \(pending.map(\.key)), \(rate) Hz")}
            print("Separated",rate,"host clock, short gap, long rest, block p95 ms",times.sorted()[95*times.count/100])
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
            if test=="pedal",let limit=pedalLimits(piano.bank,reserve:reserve) {
                guard tally.notes==144,tally.trials==12,tally.exact>=limit.exact,
                      tally.extra<=limit.extra,tally.missing<=limit.missing else {
                    throw ImportError.bad("Pedalled chord change regression on "+piano.bank.rawValue)
                }
            }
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
