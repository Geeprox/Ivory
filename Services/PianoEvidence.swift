import Foundation
import Accelerate

/// Second pass for recordings with a stable pulse. The isolated piano is the
/// only source of new attacks. Neighbouring voices can veto an attack, and
/// comparisons with repeated figures can change its rank, never create it.
enum PianoEvidence {
    typealias Candidate=PianoLine.Candidate
    struct Context {
        var bass=[Int?](),harmony=[Int?]()
    }
    struct Event {
        let candidate:Candidate
        var reading:PianoReading
    }
    private struct Bin {
        var level:Float = -120, growth:Float=0, contrast:Float=0
        var voice:Float = -120, band:Float = -120
        var model:Float=0, trusted:Float=0
        var original:Candidate?
        var core:Float=0, sharp:Float=0, rich:Float=0
        var weak=false,strong=false
        var seed:Float=0, repeatClass:Float=0, repeatKey:Float=0
        var extra=false,lower=false
        var rank:Float=0,context:Float=0
        var prior:Bool {original != nil}
        var anchor:Bool {strong && (rich>0.47 || trusted>0.5) && core>0.54}
        var evidence:Float {strong ? core:0}
    }
    private static func unit(_ x:Float)->Float {min(1,max(0,x))}
    /// Sample the same frequency bins before, at, and just after an attack.
    /// Zero padding resolves close partials without stretching the analysis window.
    private final class Spectrum {
        let plan:FFTSetup
        var re=[Float](repeating:0,count:4096),im=[Float](repeating:0,count:4096)
        let window=PianoLine.hann.map(Float.init)
        let bins=(0..<116).map {key in Int((4096*440.0*pow(2.0,Double(key-69)/12)/Double(PianoStems.sampleRate)).rounded())}
        init?() {
            guard let setup=vDSP_create_fftsetup(12,FFTRadix(kFFTRadix2)) else {return nil}
            plan=setup
        }
        deinit {vDSP_destroy_fftsetup(plan)}
        func analyse(_ samples:[Float],_ time:Double)->[Float] {
            let start=Int((time*Double(PianoStems.sampleRate)).rounded())
            return re.withUnsafeMutableBufferPointer {x in
                im.withUnsafeMutableBufferPointer {y in
                    let a=x.baseAddress!,b=y.baseAddress!
                    vDSP_vclr(a,1,4096);vDSP_vclr(b,1,4096)
                    if start>=0 && start+2048<=samples.count {
                        samples.withUnsafeBufferPointer {src in
                            vDSP_vmul(src.baseAddress!+start,1,window,1,a,1,2048)
                        }
                    } else {
                        for k in 0..<2048 where samples.indices.contains(start+k) {a[k]=samples[start+k]*window[k]}
                    }
                    var split=DSPSplitComplex(realp:a,imagp:b)
                    vDSP_fft_zip(plan,&split,1,12,FFTDirection(FFT_FORWARD))
                    return bins.map {i in 20*log10f(0.000001+hypotf(a[i],b[i])/512)}
                }
            }
        }
    }
    private static func measure(_ s:PianoStems,_ time:Double,_ dsp:Spectrum)->[Bin] {
        var row=[Bin](repeating:Bin(),count:116)
        let before=dsp.analyse(s.piano,time-0.10)
        let piano=dsp.analyse(s.piano,time+0.003),tail=dsp.analyse(s.piano,time+0.057)
        let vocal=dsp.analyse(s.voice,time+0.003),v2=dsp.analyse(s.voice,time+0.057)
        let other=dsp.analyse(s.other,time+0.003),b2=dsp.analyse(s.other,time+0.057)
        for j in 25...114 {
            var o=Bin()
            let peak=max(piano[j],tail[j])
            o.level=peak;o.voice=max(vocal[j],v2[j]);o.band=max(other[j],b2[j])
            o.growth=peak-before[j]
            o.contrast=peak-max(piano[j-1],tail[j-1],piano[j+1],tail[j+1])
            o.sharp=unit((o.contrast-1)/9)
            let clean=unit((min(peak-o.voice-1,peak-o.band+1)+4)/17)
            let attack=unit((o.growth-3)/14)
            o.core=0.31*o.sharp+0.29*attack+0.27*unit((peak+49)/24)+0.13*clean
            o.strong=peak > -46 && o.contrast>2.5 && o.growth>5 && peak>o.voice+4 && peak>o.band+1
            o.weak=peak > -48 && o.contrast>1.5 && o.growth>3 && peak>o.voice && peak>o.band-4
            row[j]=o
        }
        for j in 35...96 {
            let partial=max(row[j+12].evidence,0.82*row[j+19].evidence)
            row[j].rich=partial
        }
        return row
    }
    static func trace(_ stems:PianoStems,grid:PianoLine.Grid,raw:[Candidate],primary:[Candidate],
                      context:inout Context,progress:(Double)->Bool)throws->[Event] {
        let duration=Double(stems.piano.count)/Double(PianoStems.sampleRate)
        let fallback={primary.map{Event(candidate:$0,reading:PianoReading(source:.attack,heard:$0.pitch,check:$0.merit<0.83,repeated:false))}}
        guard grid.regular,primary.count>=16,duration>5,let dsp=Spectrum() else {return fallback()}
        let count=1+Int(ceil((duration-grid.phase)/grid.step))
        let frames=0..<count
        let times=frames.map{grid.phase+Double($0)*grid.step}
        var rows=[[Bin]]()
        rows.reserveCapacity(count)
        for i in frames {
            if i%64==0 && !progress(0.98+0.015*Double(i)/Double(count)) {throw CancellationError()}
            rows.append(measure(stems,times[i],dsp))
        }
        for c in raw {
            let i=Int(grid.index(c.time)),j=c.pitch
            guard frames.contains(i),abs(c.time-times[i])<=0.08 else {continue}
            var bin=rows[i][j]
            bin.model=max(bin.model,c.merit)
            if c.trusted {bin.trusted=max(bin.trusted,c.merit)}
            rows[i][j]=bin
        }
        var clusters=[[Int]](repeating:[],count:count)
        for c in primary {
            let i=Int(grid.index(c.time))
            guard frames.contains(i) else {continue}
            rows[i][c.pitch].original=c
            clusters[i].append(c.pitch)
        }
        recurrence(&rows)
        rank(&rows,clusters:clusters)
        let roots=times.map{bassNote(stems.bass,at:$0)}
        let bass=roots.indices.map{i -> Int? in
            guard let n=roots[i] else {return nil}
            return [i-1,i+1].contains{roots.indices.contains($0) && roots[$0]==n} ? n:nil
        }
        let harmony=frames.map{i in chord(rows,at:i,bass:bass[i])}
        context=Context(bass:bass,harmony:harmony)
        // Use harmonic context only to break ties. Bass and vocal detections
        // can never supply attacks to the teaching part.
        for i in frames {
            guard let h=harmony[i] else {continue}
            let pcs=[h%12,(h+(h>=12 ? 3:4))%12,(h+7)%12]
            for j in 35...96 where pcs.contains(j%12) && rows[i][j].rank>0.70 {
                rows[i][j].context=0.036
            }
        }
        let path=route(rows,times:times)
        guard progress(0.999) else {throw CancellationError()}
        var found=[Event]()
        for (k,pair) in path.enumerated() {
            let (i,j)=pair
            guard times[i]>=0 && times[i]<duration else {continue}
            let x=rows[i][j]
            let local=path[max(0,k-2)...min(k+2,path.count-1)]
            guard local.filter({abs($0.0-i)<=7}).count>=3 else {continue}
            let neighbours=[k-1,k+1].filter(path.indices.contains).map{path[$0]}
            let near=neighbours.contains{abs($0.0-i)<=3 && abs($0.1-j)<8}
            if !near && x.rank<1.08 && !x.lower {continue}
            if !x.prior && !x.lower && !near && !(x.repeatKey>0.63 && x.level > -35) {continue}
            if k>0,path[k-1].1==j,i-path[k-1].0<=2,x.growth<9,!x.prior {continue}
            var event=event(x,j:j,at:times[i],upper:rows[i][j+12])
            event.reading.bass=bass[i];event.reading.harmony=harmony[i]
            if let prior=found.last,event.candidate.time-prior.candidate.time<0.115 {
                if prior.candidate.merit>=event.candidate.merit {continue}
                found.removeLast()
            }
            found.append(event)
        }
        // Recheck after removing weak neighbours. A single orphan should not
        // turn into a one-note lesson just because earlier hypotheses survived.
        let dense=found.indices.filter {i in
            let here=found[i].candidate.time
            return [i-1,i+1].contains {k in found.indices.contains(k) && abs(found[k].candidate.time-here)<1.3}
        }.map{found[$0]}
        return dense.isEmpty ? fallback():dense
    }
    // Short normalized autocorrelation on the isolated bass. Prefer the
    // first convincing period over its multiples, reject unvoiced frames.
    private static func bassNote(_ samples:[Float],at t:Double)->Int? {
        let begin=max(0,Int((t+0.025)*Double(PianoStems.sampleRate)))
        guard begin+3240<samples.count else {return nil}
        var x=[Float](),best:Float=0.78,note:Int?
        for k in stride(from:begin,to:begin+3240,by:8) {
            x.append((samples[k]+samples[k+2]+samples[k+4]+samples[k+6])*0.25)
        }
        let mean=x.reduce(0,+)/Float(x.count)
        for k in x.indices {x[k]-=mean}
        guard x.reduce(0,{$0+$1*$1})>0.044 else {return nil}
        for n in (26...54).reversed() {
            let lag=Float(PianoStems.sampleRate)/3520/exp2f(Float(n-69)/12)
            let j=Int(lag),mix=lag-Float(j)
            var dot:Float=0,aa:Float=0,bb:Float=0
            for k in 0..<292 {
                let a=x[k],b=x[k+j]+mix*(x[k+j+1]-x[k+j])
                dot+=a*b;aa+=a*a;bb+=b*b
            }
            let match=dot/max(0.000001,sqrt(aa*bb))
            if match>best+(note.map{$0-n>6 ? 0.038:0} ?? 0) {best=match;note=n}
        }
        return note
    }
    private static func chord(_ rows:[[Bin]],at i:Int,bass:Int?)->Int? {
        var chroma=Array(repeating:Float.zero,count:12)
        for k in max(0,i-2)...min(rows.count-1,i+2) {
            let weight:Float=k==i ? 1:0.78
            for j in 43...83 {
                let b=rows[k][j]
                guard b.contrast>1.5,b.level>b.voice+2,b.level > -49 else {continue}
                chroma[j%12]=max(chroma[j%12],weight*unit((b.level+51)/23))
            }
        }
        if let bass {chroma[bass%12]=max(chroma[bass%12],0.86)}
        var best:Float=0,runner:Float=0,winner:Int?
        for id in 0..<24 {
            let root=id%12,third=(root+(id>=12 ? 3:4))%12
            let score=chroma[root]+chroma[third]*0.96+chroma[(root+7)%12]*0.8+(bass.map{$0%12==root ? Float(0.4):0} ?? 0)
            if score>best {runner=best;best=score;winner=id} else {runner=max(runner,score)}
        }
        return best>1.32 && best-runner>0.125 ? winner:nil
    }
    private static func recurrence(_ rows:inout [[Bin]]) {
        let ids=rows.indices
        var pitchClass=[[Float]](repeating:[Float](repeating:0,count:12),count:rows.count)
        for i in ids {
            for j in 43...96 {
                let x=rows[i][j], seed=max(x.anchor ? x.core:0,x.prior ? 0.85:0)
                rows[i][j].seed=seed
                let strength=max(pitchClass[i][j%12],seed)
                pitchClass[i][j%12]=strength
            }
        }
        // Exclude the note itself from the context. At least two nearby
        // similar attacks must carry each comparison.
        for lag in [8,16,24,32,48,64,96,128,256,512] where lag<rows.count {
            var aligned=[Float](repeating:0,count:rows.count-lag)
            for i in aligned.indices {
                for p in 0..<12 {aligned[i]=max(aligned[i],pitchClass[i][p]*pitchClass[i+lag][p])}
            }
            for i in aligned.indices {
                var overlap:Float=0
                for d in -4...4 where d != 0 && aligned.indices.contains(i+d) {overlap+=aligned[i+d]}
                let context=unit(overlap/1.5)
                guard context>0 else {continue}
                for j in 35...96 {
                    let a=rows[i][j],b=rows[i+lag][j]
                    rows[i][j].repeatClass=max(a.repeatClass,pitchClass[i+lag][j%12]*context)
                    rows[i+lag][j].repeatClass=max(b.repeatClass,pitchClass[i][j%12]*context)
                    rows[i][j].repeatKey=max(a.repeatKey,b.seed*context)
                    rows[i+lag][j].repeatKey=max(b.repeatKey,a.seed*context)
                }
            }
        }
    }

    private static func rank(_ rows:inout [[Bin]],clusters:[[Int]]) {
        let frames=rows.indices
        var high=[Set<Int>](repeating:[],count:rows.count)
        for i in frames {
            let nearby=clusters[max(0,i-28)..<min(i+28,rows.count)].flatMap{$0}.sorted()
            let center=nearby.count>2 ? min(74,max(62,nearby[nearby.count/2])):65
            for j in 35...96 {
                var x=rows[i][j]
                let fundamental=x.trusted>0 && x.growth>2 && x.level > -44
                let supported=x.strong && x.core>0.62 && (x.rich>0.45 || x.repeatClass>0.53 || x.model>0.55)
                let soft=x.weak && x.core>0.50 && x.repeatClass>0.56 && (x.rich>0.46 || x.model>0.37 || x.repeatKey>0.66)
                let familiar=fundamental && x.repeatKey>0.6 && x.level>max(x.voice+1,x.band-1)
                let clear=x.level > -40 && x.growth>7 && x.contrast>2.5
                let echoed=x.repeatKey>0.6 && x.level > -38 && x.contrast>1.5
                x.extra=(supported || soft || familiar) && (clear || echoed) && ((52...84).contains(j) || x.repeatKey>0.59) &&
                        (x.growth>=10 || (x.repeatKey>0.67 && x.rich>0.5))
                if j>=83 && j-center>=9 && (x.prior || (x.strong && x.core>0.60 && x.repeatClass>0.45)) {
                    high[i].insert(j)
                }
                x.rank=(x.prior ? 0.44:0)+0.35*x.core+0.12*x.sharp+0.15*x.rich
                x.rank+=0.18*unit(x.trusted)+0.22*x.repeatClass+0.15*x.repeatKey
                rows[i][j]=x
            }
        }
        for i in frames {
            let nearbyHigh=(-4...4).contains{$0 != 0 && frames.contains(i+$0) && !high[i+$0].isEmpty}
            for j in 35...96 {
                var x=rows[i][j]
                // A second partial is sometimes stronger than the string's
                // fundamental. Require either supporting partials or a recurring
                // high-register figure. Keep the source pitch for comparison.
                if (72...84).contains(j) {
                    let top=rows[i][j+12],third=rows[i][j+19]
                    let harmonic=top.strong && top.core>0.62 && (top.prior || top.extra)
                    let partials=x.level>x.voice-7 && ((x.level > -45 && x.growth>4) || (third.level > -50 && third.growth>5))
                    let repeats=x.repeatClass>0.62 && x.repeatKey>0.60
                    let response=high[i].contains(j+12) && nearbyHigh && (top.core>0.48 || top.prior)
                    x.lower=(harmonic && (partials || repeats)) || response
                    if x.lower {x.rank=max(x.rank,top.rank+0.16)}
                }
                x.rank-=0.042*Float(max(0,j-83)+max(0,54-j))
                if !x.lower {
                    if (x.level < -40 && x.growth<3) || x.growth<0 {x.rank-=0.32}
                    if x.level<x.voice-3 {x.rank-=0.25}
                }
                if x.rich>0.55 && x.strong {x.rank+=0.10}
                if j>=72 && rows[i][j-12].anchor {x.rank-=0.18}
                rows[i][j]=x
            }
        }
    }
    private static func route(_ rows:[[Bin]],times:[Double])->[(Int,Int)] {
        var pitches=[[Int]](),scores=[Float](),links=[[Int]](),ids=[Int]()
        for i in rows.indices {
            let options=(35...96).filter {j in
                let x=rows[i][j]
                return x.lower || (x.prior && x.rank>0.58) || (x.extra && x.rank>=0.60)
            }
            guard !options.isEmpty else {continue}
            var next=[Float](),link=[Int]()
            for j in options {
                var best:Float=0,parent=0
                if let last=ids.last,let prev=pitches.last {
                    best = -.infinity
                    let spacing=unit(1.62-Float(times[i]-times[last])*1.38)
                    for k in prev.indices {
                        let distance=abs(j-prev[k])
                        let travel=min(0.52,Float(max(0,distance-3))*0.057)*spacing
                        let repeated:Float=distance==0 ? (rows[i][j].growth<8 ? 0.48:0.09):0
                        let value=scores[k]-travel-repeated
                        if value>best {best=value;parent=k}
                    }
                }
                next.append(best+rows[i][j].rank+rows[i][j].context);link.append(parent)
            }
            pitches.append(options);links.append(link);ids.append(i);scores=next
        }
        guard var j=scores.indices.max(by:{scores[$0]<scores[$1]}) else {return []}
        var out=[(Int,Int)]()
        for k in ids.indices.reversed() {out.append((ids[k],pitches[k][j]));j=links[k][j]}
        return out.reversed()
    }
    private static func event(_ x:Bin,j:Int,at t:Double,upper:Bin)->Event {
        let change=x.lower && !x.prior && !x.anchor
        let src=change ? upper:x
        let type:PianoReading.Source=x.prior ? .attack:change ? .octave:.echo
        let reading=PianoReading(source:type,heard:change ? j+12:j,
                                 check:change || x.rank<1.05 || (x.level<x.voice+2 && x.repeatKey<0.67),
                                 repeated:x.repeatKey>0.59)
        if let c=x.original {return Event(candidate:c,reading:reading)}
        let frame=src.original?.tone.frame ?? Int((t/SongReader.seconds).rounded())
        let end=src.original?.tone.end ?? frame+Int(0.155/SongReader.seconds)
        let tone=SongReader.Tone(frame:frame,end:end,pitch:j,salience:src.core)
        let c=Candidate(tone:tone,power:src.level,vocal:src.voice,band:src.band,rise:src.growth,
                        voicePitch:0,attack:src.sharp)
        return Event(candidate:c,reading:reading)
    }
}
