import Foundation

/// A suggested harmonization of a user-selected line. The score stays
/// untouched. Teaching, the blind exercises and playback share these spans.
struct MelodyHarmony {
    struct Key {
        let tonic:Int,minor:Bool,flats:Bool
        var title:String {name(tonic)+(minor ? " 小调":" 大调")}
        func name(_ pitch:Int)->String {
            let spelling=flats ? ["C","D♭","D","E♭","E","F","G♭","G","A♭","A","B♭","B"]:
                ["C","C♯","D","D♯","E","F","F♯","G","G♯","A","A♯","B"]
            return spelling[pitch%12]
        }
        var chords:[Chord] {
            let roots=minor ? [0,3,5,7,8,10,7]:[0,2,4,5,7,9]
            let degrees=minor ? ["i","III","iv","v","VI","VII","V"]:["I","ii","iii","IV","V","vi"]
            return roots.indices.map {i in
                let root=(tonic+roots[i])%12,degree=degrees[i]
                let small=degree.lowercased()==degree
                return Chord(root:root,third:small ? 3:4,degree:degree,symbol:name(root)+(small ? "m":""))
            }
        }
    }
    struct Chord:Equatable {
        let root:Int,third:Int
        let degree:String,symbol:String
        var tones:[Int] {[root,(root+third)%12,(root+7)%12]}
        func contains(_ pitch:Int)->Bool {
            let x=(pitch+12-root)%12
            return x==0 || x==third || x==7
        }
        var tonic:Bool {degree=="I" || degree=="i"}
        var dominant:Bool {degree=="V" || degree=="v"}
        var preparation:Bool {["ii","IV","iv"].contains(degree)}
        // Root position keeps the meaning of the bass clear for a beginner.
        // Omit upper chord tones when the line dips into the bass register.
        func voicing(below pitch:Int,near previous:Int?=nil)->[Int] {
            let candidates=[24,36,48].map{$0+root}.filter{$0<=51 && $0<pitch-1}
            guard let bass=candidates.min(by:{a,b in
                func distance(_ n:Int)->Int {
                    abs(n-(previous ?? 44))+abs(n-44)+(n+7>=pitch-1 ? 36:0)+(n<33 ? 9:0)
                }
                return distance(a)<distance(b)
            }) else {return []}
            return [bass,bass+third,bass+7].filter{$0<pitch-1}
        }
    }
    struct Tone {
        let pitch:Int
        let weight:Double
        let strong:Bool
        let duration:Double
        var start:Double=0
    }
    struct Window {
        let bar:Int,slot:Int,beat:Int
        let offbeat:Bool
        let start:Double
        var end:Double
        var tones=[Tone]()
        var floor:Int {tones.map(\.pitch).min() ?? 21}
        var anchor:Tone {tones.max{$0.weight<$1.weight}!}
        var beatLabel:String {"第 \(beat+1) 拍"+(offbeat ? "后":"")}
        var label:String {"第 \(bar+1) 小节 · "+beatLabel}
        func fit(_ chord:Chord)->Double {
            var total=0.0,matched=0.0
            for tone in tones {
                total+=tone.weight
                if chord.contains(tone.pitch) {matched+=tone.weight}
            }
            return matched/max(0.001,total)
        }
    }
    struct Decision {
        let window:Window,chord:Chord,alternative:Chord
        let pitches:[Int]
        let newAttack:Bool
    }
    let key:Key
    let inferred:Bool
    let choices:[Chord]
    private(set) var decisions:[Decision]
    let suggested:[Chord]
    let pulse:Double

    init?(score:Score,line:[Note]) {
        guard !line.isEmpty,!score.tempos.isEmpty,Cue.group(line).allSatisfy({$0.notes.count==1}) else {return nil}
        let meter=PracticeMeter(score.meter)
        let windows=Self.windows(score,line,meter)
        guard !windows.isEmpty else {return nil}
        let key=Self.detect(windows,score.openingKey)
        let palette=key.chords
        let path=Self.path(windows,palette)
        var steps=[Decision]()
        for (i,w) in windows.enumerated() {
            let chord=palette[path[i]],last=steps.last
            let other=palette.filter{$0 != chord}.max{w.fit($0)<w.fit($1)}!
            let alternative=last.map{$0.chord != chord ? $0.chord:other} ?? other
            let pitches=chord.voicing(below:w.floor,near:last?.pitches.first)
            let attack=last==nil || last?.chord != chord || last?.window.bar != w.bar ||
                last?.pitches != pitches || w.start-(last?.window.end ?? 0)>0.24
            steps.append(Decision(window:w,chord:chord,alternative:alternative,pitches:pitches,newAttack:attack))
        }
        guard steps.contains(where:{!$0.pitches.isEmpty}) else {return nil}
        self.key=key;inferred=score.openingKey?.minor==nil
        choices=palette;decisions=steps;pulse=meter.quarters
        suggested=steps.map(\.chord)
    }

    // Re-evaluate bass register and repeated-key releases through the
    // join. Restore a whole notebook in a single pass.
    func replacing(_ index:Int,with chord:Chord)->Self {
        guard decisions.indices.contains(index),choices.contains(chord) else {return self}
        return replacing([index:chord])
    }
    func replacing(_ changes:[Int:Chord])->Self {
        guard let index=changes.keys.min(),decisions.indices.contains(index) else {return self}
        var copy=self
        for j in index..<decisions.count {
            let step=decisions[j],w=step.window
            let prior=j>0 ? copy.decisions[j-1]:nil
            let current=changes[j] ?? step.chord
            let tones=current.voicing(below:w.floor,near:prior?.pitches.first)
            let attack=prior?.chord != current || prior?.window.bar != w.bar ||
                prior?.pitches != tones || w.start-(prior?.window.end ?? 0)>0.24
            let other:Chord
            if current != suggested[j] {other=suggested[j]}
            else if let prior,prior.chord != current {other=prior.chord}
            else {other=choices.filter{$0 != current}.max{w.fit($0)<w.fit($1)}!}
            copy.decisions[j]=Decision(window:w,chord:current,alternative:other,pitches:tones,newAttack:attack)
        }
        return copy
    }

    // Split at the downbeat and the secondary accent, not on every note.
    // Work from sounding notes so long empty measures cost no extra space.
    private static func windows(_ score:Score,_ line:[Note],_ meter:PracticeMeter)->[Window] {
        let unit=meter.quarters,width=Double(meter.pulses)*unit
        let bars=(score.printed?.bars ?? []).map{score.beat(at:$0)}
        var result=[Window]()
        for (i,n) in line.enumerated() {
            let onset=score.beat(at:n.start)
            let release=i+1<line.count ? min(line[i+1].start,n.end):n.end
            let finish=score.beat(at:release)
            var t=onset
            while t<finish-0.00001 {
                var lo=0,hi=bars.count
                while lo<hi {
                    let m=(lo+hi)/2
                    if bars[m]<=t+0.00001 {lo=m+1} else {hi=m}
                }
                let bar=lo>0 ? lo-1:max(0,Int(floor((t+0.00001)/width)))
                let start=lo>0 ? bars[bar]:Double(bar)*width
                let end=lo>0 && lo<bars.count ? bars[lo]:max(start+width,lo>0 ? finish:start+width)
                let middle=start+width/2
                let split=meter.pulses%2==0 && end-start>=width-0.01 && middle<end-0.01
                let latter=split && t>=middle-0.00001
                let slot=latter ? meter.pulses/2:0
                let position=max(0,(t-start)/unit)
                let beat=Int(floor(position+0.06))
                let boundary=latter ? middle:start
                let until=min(finish,split && !latter ? middle:end)
                guard until>t else {return []}
                let length=(until-t)/unit
                let accent=abs(t-boundary)<unit*0.09
                let weight=(0.09+min(2,length))*(accent ? 1.65:1)*(t>onset+0.01 ? 0.85:1)
                let seconds=score.time(beat:t),stop=score.time(beat:until)
                let tone=Tone(pitch:n.pitch,weight:weight,strong:accent,duration:length,start:seconds)
                if let last=result.last,last.bar==bar,last.slot==slot,seconds-last.end<max(0.2,unit*60/score.tempo(at:seconds).bpm) {
                    let j=result.count-1
                    result[j].end=stop
                    result[j].tones.append(tone)
                } else {
                    guard result.count<32768 else {return []}
                    result.append(Window(bar:bar,slot:slot,beat:beat,offbeat:position-Double(beat)>0.09,
                                         start:seconds,end:stop,tones:[tone]))
                }
                t=until
            }
        }
        return result
    }

    private static func detect(_ windows:[Window],_ signature:ScoreKey?)->Key {
        var energy=Array(repeating:0.0,count:12)
        for w in windows {for note in w.tones {energy[note.pitch%12]+=note.weight}}
        let total=max(0.01,energy.reduce(0,+))
        let last=windows.last!.tones.last!.pitch%12
        let first=windows[0].anchor.pitch%12
        var best = -Double.infinity,result=Key(tonic:0,minor:false,flats:false)
        for major in 0..<12 where signature==nil || major==signature?.major {
            for minor in [false,true] where signature?.minor==nil || minor==signature?.minor {
                let tonic=(major+(minor ? 9:0))%12
                var value=0.0
                for step in [0,2,4,5,7,9,11] {value+=energy[(major+step)%12]/total*6}
                if minor {value+=energy[(tonic+11)%12]/total*4}
                value+=(energy[tonic]*1.6+energy[(tonic+7)%12]*0.85+energy[(tonic+(minor ? 3:4))%12]*0.5)/total
                if last==tonic {value+=0.72}
                if first==tonic {value+=0.24}
                if value>best {
                    best=value
                    let flats=signature.map{$0.fifths<0} ?? [1,3,5,8,10].contains(major)
                    result=Key(tonic:tonic,minor:minor,flats:flats)
                }
            }
        }
        return result
    }

    // Dynamic programming over the entire melody. A local non-chord tone
    // must outweigh the cost of changing harmony and its effect on the next
    // accent. Cadence bonuses are preferences, never mandatory endings.
    private static func path(_ spans:[Window],_ chords:[Chord])->[Int] {
        var previous=chords.map{_ in 0.0},history=[[Int]]()
        for (i,w) in spans.enumerated() {
            var scores=previous,parents=Array(repeating:0,count:chords.count)
            let anchor=w.anchor
            for (j,c) in chords.enumerated() {
                var fit=w.fit(c)*3.2
                if c.contains(anchor.pitch) {fit+=0.5}
                if c.root==anchor.pitch%12 {fit+=0.16}
                if c.tonic {fit+=i==spans.count-1 ? 1.1:i==0 ? 0.7:0.08}
                if c.degree=="V" {fit+=0.05}
                if c.voicing(below:w.floor).isEmpty {fit-=2.5}
                if i==0 {scores[j]=fit;continue}
                var best = -Double.infinity
                for (k,p) in chords.enumerated() {
                    var value=previous[k]
                    if k != j {
                        value-=w.beat==0 ? 0.5:1.2
                        if p.preparation && c.dominant {value+=0.42}
                        if p.dominant && c.tonic {value+=0.52}
                        if p.tonic && c.preparation {value+=0.2}
                        if p.root==c.root {value-=0.5}
                    }
                    if value>best {best=value;parents[j]=k}
                }
                scores[j]=best+fit
            }
            history.append(parents);previous=scores
        }
        var cursor=previous.indices.max{previous[$0]<previous[$1]}!
        var path=Array(repeating:0,count:spans.count)
        for i in spans.indices.reversed() {path[i]=cursor;cursor=history[i][cursor]}
        return path
    }
}
