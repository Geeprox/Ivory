import Foundation

/// Independent keyboard drills. No scores, songs or recorded performances.
struct OnsetExamples {
    private var state:UInt64
    init(seed:UInt64) {state=seed}

    private mutating func draw(_ range:ClosedRange<Int>)->Int {
        state=6364136223846793005 &* state &+ 1442695040888963407
        return range.lowerBound+Int(state>>32)%range.count
    }

    mutating func render(_ piano:Grand)->(pcm:[Float],rate:Double,attacks:[(key:Int,time:Double)]) {
        let third=draw(3...4),neighbor=draw(1...2)
        let shapes=[[0],[0,neighbor],[0,12],[0,neighbor,12],[0,7,12],[0,third,7],[0,third,7,12],
                    [0,third,5,7,9],[0,third,7,10],[0,5,9,12],[0,2,4,7,11]]
        let shape=shapes[draw(0...(shapes.count-1))]
        let root=draw(36...(82-shape.last!))
        let keys=shape.map{root+$0}
        var steps=[IvoryStep]()
        func add(_ ms:Int,_ id:Int,_ key:Int,_ velocity:Int) {
            let frame=Int32((ms*441+5)/10)
            steps.append(IvoryStep(frame:frame,id:Int32(id),pitch:Int32(key),velocity:Int32(velocity)))
        }

        var ms=draw(125...240)
        let pedal=draw(0...2)>0
        if pedal {add(ms+draw(-75...90),-1,0,127)}
        var down=[Int:Int]()
        for group in 0..<draw(2...4) {
            if group>0 {ms+=draw(230...620)}
            let lead=keys[draw(0...(keys.count-1))]
            let full=draw(0...3)==0
            let spread=draw(0...3)==0 ? 0:25
            for key in keys {
                let hit=key==lead || full || draw(0...1)==1
                if let id=down[key],hit || draw(0...3)==0 {
                    add(ms-draw(18...120),id,key,0)
                    down[key]=nil
                }
                guard hit else {continue}
                let onset=key==lead ? ms:ms+draw(0...spread)
                let velocity=draw(32...112)
                down[key]=steps.count
                add(onset,steps.count,key,velocity)
            }
        }
        for key in keys {
            if let id=down[key] {add(ms+draw(140...260),id,key,0)}
        }
        if pedal {add(ms+320,-1,0,0)}
        steps.sort {($0.frame,$0.id)<($1.frame,$1.id)}
        let attacks=steps.filter{$0.id>=0 && $0.velocity>0}.map {
            (key:Int($0.pitch),time:Double($0.frame)/44100)
        }

        // Comparison playback resets voices and mechanical noise before frame zero.
        guard ivoryScheduleComparison(piano.piano,steps,Int32(steps.count))==1 else {
            fatalError("Cannot schedule keyboard drill")
        }
        let lead=Int(IvoryComparisonLead),count=lead+(ms+740)*441/10
        var left=[Float](repeating:0,count:count),right=left
        ivoryRender(piano.piano,&left,&right,Int32(count))
        let gain=Float(draw(9...27))/100
        var pcm=(lead..<count).map{(left[$0]+right[$0])*gain}
        if draw(0...1)==1 {
            let delay=draw(220...1400),echo=Float(draw(8...25))/100*(draw(0...1)==0 ? -1:1)
            for i in pcm.indices.reversed() {
                if i>=delay {pcm[i]+=pcm[i-delay]*echo}
                pcm[i]+=Float(draw(-400...400))*0.000001
            }
        }
        if draw(0...1)==0 {return (pcm,44100,attacks)}
        let resampled=(0..<((pcm.count-1)*160/147)).map { j in
            let index=j*147/160,fraction=Float(j*147%160)/160
            return pcm[index]+fraction*(pcm[index+1]-pcm[index])
        }
        return (resampled,48000,attacks)
    }
}

#if TRAIN_ONSETS
extension OnsetExamples {
    static func export(_ dir:URL)throws {
        let out=dir.appendingPathComponent("onsets.f32")
        try Data().write(to:out)
        let file=try FileHandle(forWritingTo:out)
        defer {try? file.close()}
        var generator=OnsetExamples(seed:70091),rng:UInt32=1707
        for bank in [PianoBank.studio,.salamander,.modelB] {
            guard bank.available,let piano=Grand.select(bank),piano.bank==bank else {
                throw ImportError.bad("Missing training samples for \(bank)")
            }
            for trial in 0..<800 {
                let (pcm,rate,notes)=generator.render(piano)
                guard let ear=ChordFollower(rate:rate) else {throw ImportError.bad("Missing pitch classifier")}
                let labels=Dictionary(grouping:notes,by:{$0.key})
                var rows=[Float]()
                ear.observe={time,key,features in
                    // Keep the middle of the attack, excluding uncertain boundary
                    // frames. Thin the much larger population of negative frames.
                    let elapsed=labels[key]?.last(where:{$0.time<=time}).map{time-$0.time} ?? 100
                    let positive=(0.060...0.128).contains(elapsed)
                    if !positive {
                        if (0.036...0.157).contains(elapsed) {return}
                        rng=1664525 &* rng &+ 1013904223
                        let keep:UInt32=labels[key] != nil || features[features.endIndex-2]>0.25 ? 128:15
                        if (rng>>24)>=keep {return}
                    }
                    rows.append(trial%10==0 ? 1:0)
                    rows.append(positive ? 1:0)
                    rows.append(contentsOf:features)
                }
                _=ear.feed(pcm,start:0)
                try rows.withUnsafeBytes {try file.write(contentsOf:$0)}
                if trial%100==99 {print("Drills",bank,trial+1,"bytes",try file.offset())}
            }
        }
    }
}
#endif
