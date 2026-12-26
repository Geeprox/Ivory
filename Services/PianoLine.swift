import Foundation

/// Trace a single piano line through two independent estimates. Vocal
/// activity can veto a candidate, but neither voice nor MIDI can add one.
enum PianoLine {
    struct Candidate {
        let tone:SongReader.Tone
        let power:Float, vocal:Float, band:Float, rise:Float, voicePitch:Float
        let attack:Float
        var fading:Float=0
        var pitch:Int {tone.pitch}
        var time:Double {Double(tone.frame)*SongReader.seconds}
        var merit:Float {
            let sustain=min(1,Float(tone.end-tone.frame)/25)
            let energy=max(-0.3,min(0.24,(power+40)*0.016))
            let transient=min(0.25,max(-0.18,rise*0.016))
            let competition=max(0,vocal-power+8)*0.013+max(0,band-power+4)*0.009
            return tone.salience+attack*0.25+sustain*0.10+energy+transient-competition-fading
        }
        var trusted:Bool {
            if power < -54 || power < vocal-1.0 || power < band+0.5 {return false}
            if voicePitch>0.32 && power<vocal+9 {return false}
            if voicePitch>0.55 && power<vocal+14 {return false}
            return merit>0.50 && (attack>=0.28 || rise>5)
        }
    }
    private static func resonance(_ song:[Float],_ position:Int,_ pitch:Int,partials:Int=4)->Float {
        // 93ms Hann window, fundamental and first three overtones.
        let frequency=440*pow(2.0,Double(pitch-69)/12)
        if position>=song.count || position+2048<=0 {return -120}
        var power=0.0
        for harmonic in 1...partials {
            let omega=2*Double.pi*Double(harmonic)*frequency/Double(PianoStems.sampleRate)
            if omega>Double.pi*0.93 {break}
            let k=2*cos(omega)
            var s=0.0,t=0.0
            for i in 0..<2048 {
                let ix=position+i
                let v=ix<0 || ix>=song.count ? 0:Double(song[ix])*hann[i]
                let a=v+k*s-t
                t=s;s=a
            }
            power+=max(0,s*s+t*t-k*s*t)/Double(harmonic)
        }
        return Float(10*log10(1e-12+power/262144))
    }
    static let hann=(0..<2048).map{0.5-0.5*cos(Double($0)*Double.pi/1024)}
    static func read(_ url:URL,progress:(Double)->Bool) throws -> Score {
        var stems=try PianoStems.read(url){progress($0*0.14)}
        stems.second=try PianoStems.secondPiano(url){progress(0.14+$0*0.52)}
        guard let model=Bundle.main.url(forResource:"nmp",withExtension:"mlmodelc") else {throw ImportError.bad("找不到音高识别模型。")}
        return try extract(stems,url:url,model:model,progress:{progress(0.66+0.34*$0)})
    }
    static func extract(_ stems:PianoStems,url:URL,model:URL,
                        worker:URL?=Bundle.main.url(forResource:"Transcribe",withExtension:"py"),
                        inspect:([Candidate])->Void={_ in},progress report:(Double)->Bool={_ in true}) throws -> Score {
        let dual = !stems.second.isEmpty
        func progress(_ value:Double)->Bool {report(dual ? value*0.54:value)}
        let dur=Double(stems.piano.count)/Double(PianoStems.sampleRate)
        let pad=[Float](repeating:0,count:SongReader.lead*SongReader.hop)
        let (level,onset)=try SongReader.infer(pad+stems.piano,modelURL:model){progress(0.4*$0)}
        let (vocals,_)=try SongReader.infer(pad+stems.voice,modelURL:model){progress(0.4+0.4*$0)}
        let tones:[SongReader.Tone],pulse:[Float]
        do {(tones,pulse)=try SongReader.candidates(level,onset)}
        catch ImportError.bad where dual {tones=[];pulse=[]}
        var choices=[Candidate]()
        for (i,tone) in tones.enumerated() {
            if i%64==0 && !progress(0.8+0.18*Double(i)/Double(tones.count)) {throw CancellationError()}
            let frame=tone.frame*SongReader.hop
            let p=tone.pitch
            let power=resonance(stems.piano,frame+96,p)
            var voicePitch:Float=0,attack:Float=0
            for j in -2...6 {
                let index=(tone.frame+j)*88+p-21
                if vocals.indices.contains(index) {
                    voicePitch=max(voicePitch,vocals[index])
                    attack=max(attack,onset[index])
                }
            }
            choices.append(Candidate(tone:tone,power:power,vocal:resonance(stems.voice,frame+96,p),
                                     band:resonance(stems.other,frame+96,p),
                                     rise:power-resonance(stems.piano,frame-2100,p),voicePitch:voicePitch,attack:attack,
                                     fading:min(0.31,max(0,power-resonance(stems.piano,frame+1540,p)-4)*0.047)))
        }
        inspect(choices)
        let filtered=choices.filter{$0.trusted && (35...96).contains($0.pitch)}
        let grid=beatGrid(filtered,backup:SongReader.tempo(pulse))
        let high=trebleAttacks(filtered,grid:grid,stems:stems,vocals:vocals)
        let primary=select((filtered+high).sorted{$0.time<$1.time},grid:grid)
        var context=PianoEvidence.Context()
        let interpreted=try PianoEvidence.trace(stems,grid:grid,raw:choices,primary:primary,context:&context,progress:progress)
        if dual {
            let (notes,skipped)=try PianoConsensus.decode(stems,grid:grid,first:interpreted,context:context,worker:worker) {
                report(0.54+$0*0.46)
            }
            guard !notes.isEmpty else {throw ImportError.bad("没有找到可信的钢琴主线。请试试钢琴更清晰的录音或钢琴分轨。")}
            guard report(1) else {throw CancellationError()}
            let track=Track(id:0,name:"钢琴伴奏主线",instrument:.piano,count:notes.count,sourceName:"Consensus")
            let clip=PianoStems(piano:stems.second,voice:[],other:[])
            return Score(url:url,title:url.deletingPathExtension().lastPathComponent,tracks:[track],notes:notes,
                         tempos:[Tempo(beat:0,time:grid.regular ? grid.phase:0,bpm:grid.bpm)],duration:dur,meter:"估速",isNight:false,
                         initialTracks:[0],openingNote:"已自动筛选钢琴主线 · "+String(notes.count)+" 个练习音",
                         isAudio:true,isolatedPiano:clip.audition(),skippedAttacks:skipped)
        }
        // Single-pass baseline for the comparison suite.

        let line=interpreted.map(\.candidate)
        guard !line.isEmpty else {throw ImportError.bad("没有找到可信的钢琴主线。请试试钢琴更清晰的版本，或导入钢琴分轨。")}
        var notes=[Note]()
        for (i,c) in line.enumerated() {
            let next=i+1<line.count ? line[i+1].time:dur
            var end=min(next-0.018,dur,c.time+1.8,max(c.time+0.118,Double(c.tone.end)*SongReader.seconds))
            // A detected onset can split the same string twice under a sung
            // syllable. Follow its decay only if the piano remains audible.
            if next-c.time>0.31 && end-c.time<0.25 {
                for delay in [0.18,0.26,0.34,0.42] where delay+0.06<next-c.time {
                    let pos=Int((c.time+delay)*Double(PianoStems.sampleRate))
                    let tail=resonance(stems.piano,pos,c.pitch)
                    guard tail>max(-49,c.power-15),tail>resonance(stems.voice,pos,c.pitch)-1 else {break}
                    end=max(end,c.time+delay+0.04)
                }
            }
            if end<=c.time {continue}
            var reading=interpreted[i].reading
            let window=(max(0,c.tone.frame-5)...(c.tone.frame+5))
            let vocalMatch=window.contains {frame in
                let k=frame*88+c.pitch-21
                return vocals.indices.contains(k) && vocals[k]>0.37
            }
            // Flag disputed attacks for listening. Coincidence alone cannot
            // disprove a piano attack when voice and piano share a note.
            if vocalMatch || (reading.bass==nil && !reading.repeated && !c.trusted) {reading.check=true}
            notes.append(Note(id:notes.count,track:0,pitch:c.pitch,velocity:min(104,max(44,Int(68+(c.power+36)*1.23))),
                              start:c.time,end:end,release:end,reading:reading))
        }
        let track=Track(id:0,name:"钢琴伴奏主线",instrument:.piano,count:notes.count,sourceName:"Separated piano")
        guard progress(1),!notes.isEmpty else {throw CancellationError()}
        return Score(url:url,title:url.deletingPathExtension().lastPathComponent,tracks:[track],notes:notes,
                     tempos:[Tempo(beat:0,time:grid.regular ? grid.phase:0,bpm:grid.bpm)],duration:dur,meter:"估速",isNight:false,
                     initialTracks:[0],openingNote:"已提取钢琴主线 · 可切换到分离试听",isAudio:true,isolatedPiano:stems.audition())
    }

    struct Grid {
        var bpm:Double,phase:Double,regular:Bool
        var step:Double {15/bpm}
        func index(_ t:Double)->Double {((t-phase)/step).rounded()}
        func error(_ t:Double)->Double {regular ? abs((t-phase)/step-index(t)):0}
    }
    /// Recover a subdivision from the periodicity of the cleaner piano attacks.
    /// A poor fit leaves expressive or varying-tempo performances unquantized.
    static func beatGrid(_ candidates:[Candidate],backup:Double)->Grid {
        let beats=candidates.filter{$0.rise>4 && $0.power > -44}
        guard beats.count>10 else {return Grid(bpm:backup,phase:0,regular:false)}
        let w=beats.map{Double($0.attack*$0.attack)*min(1,Double($0.rise)/15)}
        let times=beats.map{$0.time}
        func fit(_ bpm:Double)->(Double,Double) {
            let f=Double.pi*bpm/30
            var c=0.0,s=0.0,r=0.0,u=0.0
            for i in times.indices {
                let t=f*times[i]*2, a=cos(t),b=sin(t)
                c+=w[i]*(2*a*a-1);s+=w[i]*2*a*b;r+=w[i]*a;u+=w[i]*b
            }
            return (hypot(c,s)+0.34*hypot(r,u),atan2(s,c)/(4*f))
        }
        var bpm=backup,phase=0.0,best=0.0
        for step in [0.05,0.002] {
            let lo=step>0.01 ? 65:bpm-0.1,hi=step>0.01 ? 154:bpm+0.1
            for speed in stride(from:lo,through:hi,by:step) {
                let (value,offset)=fit(speed)
                if value>best {bpm=speed;phase=offset;best=value}
            }
        }
        return Grid(bpm:bpm,phase:phase,regular:best>0.34*w.reduce(0,+))
    }
    // In the upper register the second harmonic can dominate a very short
    // fundamental. A missing subdivision is considered only near a known
    // treble phrase. Both partials must rise in the piano stem itself.
    private static func trebleAttacks(_ tones:[Candidate],grid:Grid,stems:PianoStems,vocals:[Float])->[Candidate] {
        guard grid.regular else {return []}
        var slots=Set<Int>(),found=Set<Int>()
        for c in tones where c.pitch>=70 && c.pitch<=85 && c.rise>5 {
            let k=Int(grid.index(c.time))
            found.insert(k)
            slots.formUnion([k-1,k+1])
        }
        var recovered=[Candidate]()
        for k in slots.subtracting(found).sorted() {
            let t=Double(k)*grid.step+grid.phase
            let frame=Int((t/SongReader.seconds).rounded())
            guard frame>=12,frame+13<stems.piano.count/SongReader.hop else {continue}
            var best:Candidate?
            for pitch in 71...84 {
                let vi=frame*88+pitch-21
                if (-2...4).contains(where:{vocals[vi+$0*88]>0.29}) {continue}
                for offset in [-510,480,1240,1690] {
                    let pos=frame*SongReader.hop+offset
                    func db(_ data:[Float],_ p:Int,_ back:Int=0)->Float {resonance(data,pos-back,p,partials:1)}
                    // A short treble attack can peak in the overtone up to
                    // 60 ms before the fundamental becomes audible.
                    let delay=offset>=1240 ? 1210:0
                    let upper=db(stems.piano,pitch+12,delay)
                    guard upper > -48,upper-db(stems.piano,pitch+12,2270+delay)>14 else {continue}
                    let base=db(stems.piano,pitch)
                    let growth=base-db(stems.piano,pitch,2270)
                    guard base > -44,growth>6,abs(upper-base)<11,
                          base>db(stems.piano,pitch-12)+3,
                          base>db(stems.piano,pitch-1)+5,base>db(stems.piano,pitch+1)+5 else {continue}
                    let voice=db(stems.voice,pitch),band=db(stems.other,pitch)
                    guard base>voice+7,base>band+6,upper>db(stems.voice,pitch+12,delay)+7 else {continue}
                    let note=SongReader.Tone(frame:frame,end:frame+12,pitch:pitch,salience:0.55)
                    let c=Candidate(tone:note,power:base,vocal:voice,band:band,rise:growth,voicePitch:0,attack:0.65)
                    if c.merit>(best?.merit ?? 0.66) {best=c}
                }
            }
            if let best {recovered.append(best)}
        }
        return recovered
    }
    /// Dynamic programming over concurrent pitches with a rest between phrases.
    private static func select(_ candidates:[Candidate],grid:Grid)->[Candidate] {
        var groups=[[Candidate]]()
        for c in candidates {
            if grid.regular && grid.error(c.time)>0.32 && c.rise<16 {continue}
            if c.rise<2.6 && (c.rise<0 || c.vocal>c.power-5 || c.attack<0.65 || grid.error(c.time)>0.16) {continue}
            if let first=groups.last?.first,grid.regular ? grid.index(first.time)==grid.index(c.time):c.time-first.time<0.115 {groups[groups.count-1].append(c)}
            else {groups.append([c])}
        }
        var line=[Candidate](),cost=[[Float]](),link=[[Int]]()
        for (i,group) in groups.enumerated() {
            var row=[Float](),parent=[Int]()
            let highest=group.filter{$0.pitch<=85}.map(\.pitch).max() ?? group.map(\.pitch).max()!
            for c in group {
                let octave=group.contains{$0.pitch==c.pitch-12 && $0.power>=c.power-6 && $0.rise>7}
                let partial:Float=(octave && c.pitch>=82 ? 0.6:0)+Float(max(0,c.pitch-84))*0.034
                let bias=min(0.42,Float(max(0,highest-c.pitch))*0.021)+Float(max(0,54-c.pitch))*0.018
                let rank=c.merit-bias-partial-Float(grid.error(c.time))*0.50
                var best:Float = -.infinity,choice=0
                if i>0 {
                    for (j,last) in groups[i-1].enumerated() {
                        let jump=Float(abs(c.pitch-last.pitch))
                        let gap=Float(c.time-last.time)
                        let travel=min(0.42,max(0,jump-3)*0.025)*max(0,min(1,1.40-gap))
                        let repeated:Float=jump==0 && c.rise<7 ? 0.28:0
                        let value=cost[i-1][j]-travel-repeated
                        if value>best {best=value;choice=j}
                    }
                } else {best=0}
                row.append(rank+best);parent.append(choice)
            }
            cost.append(row);link.append(parent)
        }
        guard let last=cost.last,var chosen=last.indices.max(by:{last[$0]<last[$1]}) else {return []}
        for i in groups.indices.reversed() {line.append(groups[i][chosen]);chosen=link[i][chosen]}
        var kept=[Candidate]()
        for c in line.reversed() {
            if let last=kept.last {
                let gap=c.time-last.time
                if gap<0.118 || (gap<0.22 && last.pitch==c.pitch && c.rise<2) {
                    if c.merit>last.merit {kept[kept.count-1]=c}
                    continue
                }
            }
            kept.append(c)
        }
        // Skip orphaned transients that do not form a phrase in a long mix.
        if kept.count<12 {return kept}
        return kept.indices.compactMap {i in
            let lo=max(0,i-2),hi=min(kept.count-1,i+2)
            return kept[lo...hi].filter{abs($0.time-kept[i].time)<1.28}.count>=3 ? kept[i]:nil
        }
    }
}
