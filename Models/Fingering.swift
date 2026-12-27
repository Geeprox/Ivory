import Foundation

enum Arrangement:String, CaseIterable, Codable {
    // Raw values are part of existing practice history keys.
    case original="原始分轨", playable="双手改编", line="钢琴主线", easy="入门旋律"
    var label:String {
        switch self {
        case .original:return "按原谱"
        case .playable:return "双手弹奏"
        case .line:return "只弹旋律"
        case .easy:return "简化旋律"
        }
    }
}
enum Part:String,CaseIterable,Codable {
    case both="双手", left="左手", right="右手"
    func accepts(_ note:Note)->Bool {self == .both || (self == .left)==note.left}
}
struct Cue {
    var time:Double
    var notes:[Note]
    var pitches:Set<Int> {Set(notes.map(\.pitch))}
    static func group(_ notes:[Note]) -> [Cue] {
        var result=[Cue]()
        for n in notes {
            if let last=result.last,n.start-last.time<0.043 {
                let i=result.count-1
                result[i].notes.append(n)
            } else {result.append(Cue(time:n.start,notes:[n]))}
        }
        return result
    }
}
struct Assignment:Codable {var left:Bool;var finger:Int}

enum Fingering {
    // Mirrored natural finger positions, expressed in white-key widths from thumb.
    static let offsets:[Float] = [0,0,1.44,2.42,3.34,4.27]
    static func arrange(_ score:Score, tracks:Set<Int>, version:Arrangement, edits:[Int:Assignment]=[:],technique:Technique=Technique()) -> [Note] {
        if score.study != nil {return score.notes}
        var edits=edits
        if let range=score.exercise {
            let phrase=score.notes[range]
            let first=phrase.map(\.x).min()!
            for n in phrase where edits[n.id]==nil {
                edits[n.id]=Assignment(left:false,finger:Int(n.x-first)+1)
            }
        }
        let melodyOnly=score.isAudio && !score.isCover && version == .easy && tracks.contains(0)
        var raw=score.notes.filter{tracks.contains($0.track) && (21...108).contains($0.pitch) && (!melodyOnly || $0.track==0)}
        if score.isCover && (version == .line || version == .easy) {
            // Preserve rests in the right hand instead of filling them with bass.
            if let lane=score.melodyTrack,tracks.contains(lane) {raw=raw.filter{$0.track==lane}}
            raw=Cue.group(raw).compactMap{$0.notes.max{$0.pitch<$1.pitch}}
        } else if let sheet=score.printed,version == .line,let lane=sheet.order.first(where:tracks.contains) {
            // Preserve the selected voice, including its rests. Never insert
            // bass notes from a different staff between melodic attacks.
            raw=Cue.group(raw.filter{$0.track==lane}).compactMap{$0.notes.max{$0.pitch<$1.pitch}}
        } else if version == .line && !score.isPianoLine {
            raw=singleVoice(raw,clock:score)
            if !score.isAudio,technique.beginner,let anchor=Score.fivePosition(raw) {
                let first=raw[anchor].map(\.x).min()!
                for n in raw[anchor] where edits[n.id]==nil {
                    edits[n.id]=Assignment(left:false,finger:Int(n.x-first)+1)
                }
            }
        }
        if let sheet=score.printed,version != .line {
            for n in raw where edits[n.id]==nil {
                if let finger=sheet.fingers[n.id] {
                    edits[n.id]=Assignment(left:sheet.left[n.track] ?? n.left,finger:finger)
                }
            }
        }
        let recurring=version == .line ? motifSources(raw):[:]
        if technique.beginner,version == .line,let range=score.exercise,raw.count>=range.count {
            let model=Array(score.notes[range])
            for i in 0...(raw.count-range.count) where raw[i].start>model.last!.start {
                let figure=raw[i..<(i+range.count)]
                // Reuse a compact five-key exercise when both its melody
                // and rhythm return with enough time to prepare the hand.
                guard i>0,raw[i].start-raw[i-1].start>=0.235,
                      zip(figure,model).allSatisfy({a,b in a.pitch==b.pitch && abs((a.start-raw[i].start)-(b.start-model[0].start))<0.11}) else {continue}
                let first=model.map(\.x).min()!
                for n in figure where edits[n.id]==nil {
                    edits[n.id]=Assignment(left:false,finger:Int(n.x-first)+1)
                }
            }
        }
        var sides=version == .line ? phraseHands(raw,edits:edits,technique:technique):[:]
        if !recurring.isEmpty {
            let preferred=recurring.compactMapValues{sides[$0]}
            sides=phraseHands(raw,edits:edits,technique:technique,preferred:preferred)
        }
        var hands=[[Note](),[Note]()], split:Float=0.5
        let groups=Cue.group(raw)
        for (i,cue) in groups.enumerated() {
            var chord=cue.notes.sorted{$0.pitch<$1.pitch}
            let nearby=groups[max(0,i-4)...min(groups.count-1,i+5)].filter{abs($0.time-cue.time)<2.4}.flatMap(\.notes)
            let low=nearby.map(\.x).min()!, high=nearby.map(\.x).max()!
            if i==0 || cue.time-groups[max(0,i-1)].time>1.6 {split=0.5}
            if high-low>5.7 {
                let target=(high+low)/2
                split=i==0 ? target:0.64*split+0.36*target
            }
            if score.isNight && version != .line && cue.time < 14 { split=5.3 }
            if version != .original {
                var seen=Set<Int>()
                chord=chord.filter{seen.insert($0.pitch).inserted}
            }
            if version == .easy {
                if let prev=hands[1].last, cue.time-prev.start < 0.23 {continue}
                chord=[chord.last!]
            }
            if chord.count>=2 && chord.last!.x-chord.first!.x>technique.reach.width-0.25 {
                split=(chord.last!.x+chord.first!.x)/2
            }
            if score.isNight && version != .line {
                let beat=score.beat(at:cue.time)
                if beat<12 {split=5.26}
                else if beat>=59.9 && beat<108 {split=0}
                else if beat>=108 && beat<236 {split=2.42}
                else if beat>=236 && beat<303.9 {split=3.45}
            }
            var left=[Note](), right=[Note]()
            // Give the lower half of a wide solo figure to the free left hand.
            let freeBass=(score.isAudio || version == .line) && high-low>6.9 && !nearby.contains(where:{$0.track==1})
            for var n in chord {
                if version == .playable {n.start=cue.time}
                let lowSolo=freeBass && n.x<=low+4.32 && n.x<=high-3.5
                n.left=version == .line ? sides[n.id] ?? lowSolo : version != .easy && (score.isAudio ? (n.track==1 || lowSolo):n.x < split)
                if score.isCover && (version == .original || version == .playable) {n.left=n.track != score.melodyTrack}
                if version == .original || version == .playable,let left=score.printed?.left[n.track] {n.left=left}
                if let override=edits[n.id] {n.left=override.left}
                if n.left {left.append(n)} else {right.append(n)}
            }
            for h in 0...1 {
                var line=h==0 ? left:Array(right.reversed())
                if version == .playable, let edge=line.first {
                    line=Array(line.filter{abs($0.x-edge.x)<=technique.reach.width || edits[$0.id] != nil}.prefix(5))
                }
                hands[h].append(contentsOf:line)
            }
        }
        var clearance=[Int:Float]()
        if score.hasHarmony && version == .playable {
            // A held melody can span several changes in the other hand.
            // Measure the distance to every overlapping key, including
            // the near edge of a chord, before choosing the outside finger.
            for (h,line) in hands.enumerated() {
                let other=hands[1-h]
                for n in line {
                    let begin=other.lowerBound(n.start-0.19)
                    for m in other[begin...] {
                        if m.start>n.end+0.19 {break}
                        let distance=abs(n.x-m.x)+Float(max(0,m.start-n.end,n.start-m.end))*5
                        for id in [n.id,m.id] {
                            clearance[id]=min(clearance[id] ?? 20,distance)
                        }
                    }
                }
            }
        } else if version == .line || score.referenceName != nil {
            for i in raw.indices {
                for j in max(0,i-2)...min(i+2,raw.count-1) {
                    let otherHand=version == .line ? sides[raw[i].id] != sides[raw[j].id]:raw[i].track != raw[j].track
                    guard otherHand else {continue}
                    let t=abs(raw[i].start-raw[j].start)
                    if t<0.44 {
                        let span=abs(raw[i].x-raw[j].x)
                        clearance[raw[i].id]=min(clearance[raw[i].id] ?? 20,span+Float(t)*2)
                    }
                }
            }
        }
        for h in 0...1 {
            hands[h].sort{($0.start,$0.id)<($1.start,$1.id)}
            if version != .original {
                // The source often overlaps note-offs to simulate resonance. Preserve
                // acoustic release but free the finger for the following stroke.
                let cues=Cue.group(hands[h])
                var offset=0
                for (i,c) in cues.enumerated() {
                    for _ in c.notes {
                        hands[h][offset].start=c.time
                        if i+1<cues.count {
                            let dt=cues[i+1].time-c.time
                            let current=hands[h][offset]
                            if c.notes.count==1 && cues[i+1].notes.count==1 && technique.touch != .detached {
                                let next=cues[i+1].time
                                let connected=technique.touch == .joined && next-current.end<min(0.10,dt*0.26)
                                hands[h][offset].end=connected ? next:min(current.end,next)
                            } else if score.referenceName != nil && technique.touch == .natural {
                                // The authored melody already has articulation and rests.
                                // Let the wrist planner decide if a physical lift is needed.
                                hands[h][offset].end=min(current.end,cues[i+1].time-0.008)
                            } else if dt<0.73 {
                                hands[h][offset].end=technique.lift(current,interval:dt)
                            } else if technique.touch == .detached {
                                hands[h][offset].end=min(current.end,current.start+0.25)
                            } else {hands[h][offset].end=min(current.end,cues[i+1].time-0.064)}
                        } else if technique.touch == .detached {
                            let n=hands[h][offset]
                            hands[h][offset].end=min(n.end,n.start+0.25)
                        }
                        offset+=1
                    }
                }
            }
            if version == .line {
                let seq=hands[h]
                var a=0
                while a<seq.count {
                    var b=a+1
                    while b<seq.count && seq[b].start-seq[b-1].start<0.66 && abs(seq[b].x-seq[b-1].x)<5.4 {b+=1}
                    let run=seq[a..<b]
                    let xs=run.map(\.x),low=xs.min()!
                    if xs.max()!-low==4 && Set(xs).count>=3 && run.allSatisfy({!Keys.black($0.pitch)}) {
                        for n in run where edits[n.id]==nil {
                            let index=Int(n.x-low)
                            edits[n.id]=Assignment(left:h==0,finger:h==0 ? 5-index:1+index)
                        }
                    }
                    a=b
                }
            }
            assign(&hands[h],edits:edits,solo:version == .line || score.referenceName != nil,technique:technique,clearance:clearance,
                   clearanceCost:score.hasHarmony && h==1 && version == .playable ? 28:8)
            if score.hasHarmony && version == .playable {
                prepareRuns(&hands[h],fixed:edits,clearance:clearance)
            }
            if version == .line {
                // The first occurrence proposes (but never forces) fingering on
                // exact returns of the same rhythmic and melodic figure.
                let played=Dictionary(uniqueKeysWithValues:hands[h].map{($0.id,$0.finger)})
                var hints=motifSources(hands[h]).compactMapValues{played[$0]}
                for (id,original) in recurring where played[id] != nil {
                    if let prior=played[original] {hints[id]=prior}
                }
                if !hints.isEmpty {assign(&hands[h],edits:edits,solo:true,technique:technique,hints:hints,clearance:clearance)}
            }
            if version != .original {
                // Elide overlapping MIDI tails that pin a wrist across incompatible positions.
                for i in hands[h].indices {
                    let n=hands[h][i]
                    if technique.touch != .natural {hands[h][i].release=n.end}
                    if score.referenceName != nil && technique.touch == .natural {continue}
                    var k=i+1
                    while k<hands[h].count && hands[h][k].start<n.end+0.14 {
                        let other=hands[h][k]
                        let dx=other.x-n.x
                        let travel=abs(dx-(offsets[other.finger]-offsets[n.finger])*(h==0 ? -1:1))
                        let gap=other.start-n.start
                        if gap>0.046 && (travel>1.6 || n.finger==other.finger || (dx*Float(other.finger-n.finger)*(h==0 ? -1:1))<0) {
                            let finish=max(n.start+0.055,other.start-min(0.145,Double(travel)*0.025+0.035))
                            hands[h][i].end=min(n.end,finish)
                            hands[h][i].release=min(n.release,finish)
                            break
                        }
                        k+=1
                    }
                }
                var following=[Int:Double]()
                for i in hands[h].indices.reversed() {
                    let n=hands[h][i]
                    if let t=following[n.finger],t>n.start {
                        hands[h][i].end=min(n.end,t-0.006)
                        hands[h][i].release=min(n.release,t-0.006)
                    }
                    following[n.finger]=n.start
                }
            }
        }
        var performance=(hands[0]+hands[1]).sorted{($0.start,$0.pitch,$0.id)<($1.start,$1.pitch,$1.id)}
        if score.hasHarmony && version == .playable && technique.touch == .natural,
           let track=score.melodyTrack {
            shape(&performance,melody:track)
        }
        return performance
    }

    // A chord may use the outside digit that the next melodic figure needs.
    // Fit the whole figure over one hand position instead of walking an
    // extended finger along successive keys. Keep unisons and edits intact.
    private static func prepareRuns(_ line:inout [Note],fixed:[Int:Assignment],clearance:[Int:Float]) {
        guard line.count>=5 else {return}
        let sign:Float=line[0].left ? -1:1
        for i in 2..<(line.count-2) {
            let last=line[i-1],a=line[i],b=line[i+1],c=line[i+2]
            guard last.start==line[i-2].start,a.start-last.start>=0.285,a.start-last.start<=0.62,
                  b.start>a.start,c.start>b.start,b.start-a.start<=0.53,c.start-b.start<=0.53,
                  i+3==line.count || c.start<line[i+3].start,
                  (c.x-b.x)*(b.x-a.x)>0,abs(c.x-a.x)<=3.8,abs(a.x-last.x)<=2.4,
                  a.finger==b.finger || b.finger==c.finger else {continue}
            let run=[a,b,c]
            guard run.allSatisfy({fixed[$0.id]==nil && (clearance[$0.id] ?? 10)>4.25}) else {continue}
            let upward=(c.x-a.x)*sign>0
            var best:Float = .infinity
            var hand=[Int]()
            for mask in 1..<32 where mask.nonzeroBitCount==3 {
                var f=(1...5).filter{mask & (1<<($0-1)) != 0}
                if !upward {f.reverse()}
                let centers=zip(run,f).map{$0.x*sign-offsets[$1]}
                let shift=abs(centers[0]-(last.x*sign-offsets[last.finger]))
                guard shift<Float(a.start-last.start)*16 else {continue}
                var price=shift*0.38
                for j in 0..<3 {
                    if Keys.black(run[j].pitch) && (f[j]==1 || f[j]==5) {price+=2}
                    if j>0 {
                        let d=abs(centers[j]-centers[j-1])
                        price+=d*d*1.4
                    }
                }
                if i+3<line.count && line[i+3].pitch==c.pitch && f[2] != line[i+3].finger {price+=2}
                if price<best {hand=f;best=price}
            }
            if !hand.isEmpty {for j in 0..<3 {line[i+j].finger=hand[j]}}
        }
    }
    // Follow the emphasis and rests already in the upper voice. No random
    // timing, repeated bar pattern or alteration to the lesson's beat clock.
    private static func shape(_ notes:inout [Note],melody:Int) {
        let line=Cue.group(notes.filter{$0.track==melody}).compactMap{$0.notes.max{$0.pitch<$1.pitch}}
        guard line.count>1 else {return}
        let leaders=Set(line.map(\.id))
        let pianist=PianistProfile.shared
        var curve=Array(repeating:0.0,count:line.count)
        var touch=[Int:Double]()
        var begin=0
        for i in line.indices {
            let n=line[i]
            let gap=i+1<line.count ? line[i+1].start-n.end:Double.infinity
            let next=i+1<line.count ? line[i+1].start-n.start:Double.infinity
            let breakHere=gap>0.51 || next>1.10 || (n.start-line[begin].start>5 && next>0.58)
            if !breakHere {continue}
            let phrase=line[begin...i]
            if phrase.count>2 {
                // A strong, sustained or high note can carry the crest. Do
                // not impose a swell at the midpoint of every phrase.
                func salience(_ a:Note)->Double {
                    Double(a.velocity)*0.60+Double(a.pitch)*0.45+min(0.84,a.end-a.start)*5
                }
                let peak=phrase.max{salience($0)<salience($1)}!.start
                for j in begin...i {
                    let t=line[j].start
                    let span=t<peak ? peak-line[begin].start:n.start-peak
                    let distance=abs(peak-t)/max(0.13,span)
                    let arc=cos(Double.pi*distance)
                    let trailing=t>peak ? min(1,distance*distance):0
                    curve[j]=arc*5-2-3*trailing
                    // Share the weight across neighbouring notes in the
                    // phrase, especially a repeated note or short pickup.
                    let key=line[j]
                    var v=Double(key.velocity)
                    for k in [j-1,j+1] where k>=begin && k<=i {
                        let nearby=max(0,1-abs(line[k].start-t)/1.12)
                        v+=Double(line[k].velocity-key.velocity)*0.32*nearby
                    }
                    if j>begin && line[j-1].pitch==key.pitch {v-=3.5}
                    if j<i && line[j+1].start-t<0.30 {v-=3}
                    touch[key.id]=v
                }
            }
            begin=i+1
        }
        var last=[Int:Double](),cursor=0
        // Put weight on a destination, then release it through the answering
        // notes. A longer line carries its own dynamic level across beat groups.
        // Local contrast is drawn from like intervals, not random velocity jitter.
        var carry=[Int:Double]()
        if let p=pianist {
            for i in line.indices {
                let n=line[i]
                var total=0.0,weight=0.0
                for k in max(0,i-8)...min(line.count-1,i+8) {
                    let distance=abs(n.start-line[k].start)
                    let w=max(0,1-distance/2.7)
                    total+=w*Double(line[k].velocity)
                    weight+=w
                }
                let surrounding=total/weight
                let level=min(4.0,max(-5.0,(surrounding-81)*0.82))
                let raw=Double(n.velocity)
                let distance=i==0 ? 0:abs(n.pitch-line[i-1].pitch)
                let sample=p.touch(distance)
                let contrast=min(1.0,sample.delta/p.leap.delta)
                let emphasis=(raw-surrounding)*contrast*0.33
                let center=p.experiment1.neutral+2.2
                let departure=(touch[n.id] ?? raw)+curve[i]-77
                let target=center+level+departure*p.span/20+emphasis
                touch[n.id]=max(50,min(104,target))-curve[i]
                if i+1<line.count {
                    let next=line[i+1],dt=next.start-n.start
                    let interval=abs(next.pitch-n.pitch)
                    let gap=max(0,next.start-n.end)
                    guard dt<=0.82,dt>0.10,gap<min(0.105,dt*0.38) else {continue}
                    let pair=p.touch(interval)
                    // Map measured overlap to acoustic carry. The hand planner
                    // remains authoritative on finger contact and repetitions.
                    let target=p.overlap(dt)
                    let fraction=min(1,target/0.046)
                    let weight=max(0,1-gap/(0.09+target))
                    carry[n.id]=weight*(0.62+0.38*fraction)*min(1,1+pair.overlap)
                }
            }
        }
        var prior=[Int:Double](),next=[Int:Double](),following=[Int:Double]()
        // Distinguish a moving inner voice from a succession of accents.
        // Use one time per track and chord so a second chord member never
        // becomes a zero-length subdivision.
        for group in Cue.group(notes).reversed() {
            for a in group.notes {next[a.id]=following[a.track]}
            for a in group.notes {following[a.track]=group.time}
        }
        let groups=Cue.group(notes)
        var index=0
        for group in groups {
            let t=group.time
            while cursor+1<line.count && line[cursor+1].start<=t {cursor+=1}
            let lead=line[cursor]
            var contour=curve[cursor]
            if cursor+1<line.count {
                let span=line[cursor+1].start-lead.start
                let phase=max(0,min(1,(t-lead.start)/span))
                contour+=(curve[cursor+1]-contour)*phase
            }
            if t<lead.start || t>lead.end+0.55 {contour=0}
            let bass=group.notes.filter{$0.track != melody}.map(\.pitch).min()
            let layerCount=group.notes.filter{!leaders.contains($0.id)}.count
            let peakVelocity=group.notes.first{leaders.contains($0.id)}.map{(touch[$0.id] ?? Double($0.velocity))+contour}
            for _ in group.notes {
                let a=notes[index]
                let repeated=max(0,1-(a.start-(last[a.pitch] ?? -2))/0.46)
                last[a.pitch]=a.start
                var v=Double(a.velocity)
                let before=t-(prior[a.track] ?? -10)
                let after=(next[a.id] ?? t+10)-t
                let connected=min(1,max(0,(0.79-min(before,after))/0.49))
                let flowing=min(1,max(0,(0.50-max(before,after))/0.26))
                let articulated=a.end-t<min(0.115,after*0.48)
                if leaders.contains(a.id) {
                    v=(touch[a.id] ?? v)+contour-3.5*repeated
                    v=min(108,max(51,v))
                    let bridge=carry[a.id] ?? 0
                    notes[index].connection=Float(articulated ? 0.30*connected:
                        min(1,0.62*connected+0.79*bridge))
                } else {
                    let foundation=a.pitch==bass
                    let underLine=t>=lead.start && t<lead.end+0.28
                    let inner=a.track==melody || a.pitch>=53
                    v+=0.52*contour-4*repeated
                    if underLine {v-=inner ? 5:2}
                    if peakVelocity != nil {v-=inner ? 3:1}
                    if layerCount>1 {v-=Double(layerCount-1)*(foundation ? 0.8:1.65)}
                    if a.pitch<45 {v-=2}
                    if let peakVelocity {v=min(v,peakVelocity-(foundation ? 14:22))}
                    let passing=flowing*(a.pitch<46 ? 0.30:1.0)
                    v-=passing*(underLine ? 5.5:3)
                    if let p=pianist {
                        // Keep a bass line audible without hammering every
                        // inner subdivision at the same level as the bass.
                        let bed=p.backing.delta*0.17
                        if foundation && a.pitch<51 {v+=bed}
                        if underLine {v-=0.9+0.42*passing*bed}
                    }
                    notes[index].connection=Float(min(1,0.65*connected+0.42*passing)*(articulated ? 0.55:1))
                    v=min(74,max(27,v))
                }
                notes[index].velocity=Int(v.rounded())
                index+=1
            }
            for a in group.notes {prior[a.track]=t}
        }
    }
    // For a monophonic score both hands are available. Keep a running
    // position for each hand and compare complete continuations, not just
    // the midpoint of a sliding pitch window. A change of hands costs more
    // between neighbours than across a leap or at a rest.
    private static func phraseHands(_ line:[Note],edits:[Int:Assignment],technique:Technique,preferred:[Int:Bool]=[:])->[Int:Bool] {
        struct Route {
            var last=[-1,-1],side=1,from=0
            var cost:Float=0
        }
        var beam=[Route()],links=[[(Int,Int)]]()
        for (i,n) in line.enumerated() {
            var options=[Route]()
            for (idx,r) in beam.enumerated() {
                for side in 0...1 {
                    if let e=edits[n.id],e.left != (side==0) {continue}
                    let sign:Float=side==0 ? -1:1
                    var candidate=r
                    var price=max(0,-sign*(n.x+1))*0.12
                    if side==0 {price+=0.07}
                    if let same=preferred[n.id],same != (side==0) {
                        price+=technique.beginner ? 3.5:0.86
                    }
                    if i>0 && r.side != side {
                        let prev=line[i-1],jump=abs(prev.x-n.x)
                        let time=Float(n.start-prev.start)
                        price+=max(0.20,2.7-0.5*jump)*max(0.14,1.25-time)
                        if (n.x-prev.x)*sign<=0 {price+=max(0,0.90-time)*10}
                    }
                    if r.last[side]>=0 {
                        let prev=line[r.last[side]],time=Float(n.start-prev.start)
                        let d=abs(n.x-prev.x)
                        price+=max(0,d-3.7*technique.stretch)*max(0,0.62-time)*(technique.beginner ? 2.25:1.7)
                        price+=max(0,d-technique.reach.width)*max(0,0.72-time)*3
                        price+=max(0,d-4.6-13*time)*2
                        if time<0.36 && d>technique.reach.width {
                            price+=max(0,0.42-time)*55+5.5
                        }
                    }
                    if r.last[1-side]>=0 {
                        let prev=line[r.last[1-side]]
                        let time=Float(n.start-prev.start)
                        let clearance=(n.x-prev.x)*sign
                        price+=max(0,3.0-clearance)*max(0,0.57-time)*2
                    }
                    candidate.last[side]=i;candidate.side=side;candidate.from=idx
                    candidate.cost+=price
                    options.append(candidate)
                }
            }
            var seen=Set<Int>()
            beam=Array(options.sorted{$0.cost<$1.cost}.filter{r in
                seen.insert((r.last[1-r.side]+1)*2+r.side).inserted
            }.prefix(14))
            links.append(beam.map{($0.from,$0.side)})
        }
        var k=0,sides=[Int:Bool]()
        for i in line.indices.reversed() {
            let (parent,side)=links[i][k]
            sides[line[i].id]=side==0;k=parent
        }
        return sides
    }
    /// Trace a single line through polyphonic MIDI. Favour a projected upper
    /// voice, but discount weak high ornaments and large, rapid register jumps.
    static func singleVoice(_ input:[Note],clock:Score)->[Note] {
        var pools=[[Note]]()
        // MIDI chord attacks are often slightly staggered. Use a fraction
        // of the local beat so a fast melodic neighbour gets its own attack.
        var width=0.043
        for n in input {
            if let first=pools.last?.first,n.start-first.start<width {pools[pools.count-1].append(n)}
            else {
                width=clock.isAudio ? 0.118:max(0.043,min(0.085,6.0/clock.tempo(at:n.start).bpm))
                pools.append([n])
            }
        }
        var links=[[Int]](),cost=[Double]()
        for i in pools.indices {
            let sorted=pools[i].sorted{a,b in a.pitch==b.pitch ? a.velocity>b.velocity:a.pitch>b.pitch}
            var seen=Set<Int>()
            pools[i]=Array(sorted.filter{seen.insert($0.pitch).inserted}.prefix(10))
            var prev=[Int](),row=[Double]()
            for n in pools[i] {
                let distance=Double(pools[i][0].pitch-n.pitch)
                let weight=min(1.1,distance*0.065)+0.004*Double(112-n.velocity)+max(0,0.24-(n.end-n.start))
                var best=i==0 ? 0:Double.infinity,link=0
                if i>0 {
                    let subdivision=15.0/clock.tempo(at:n.start).bpm
                    for (j,p) in pools[i-1].enumerated() {
                        let jump=max(0,Double(abs(n.pitch-p.pitch))-3)
                        let gap=n.start-p.start
                        var score=cost[j]+min(0.9,jump*0.065)*max(0,1.2-gap)
                        // In a rolled chord favour a note that carries the
                        // preceding pulse. Never quantize the actual onset.
                        if !clock.isAudio && pools[i].count>1 && gap<4*subdivision {
                            let steps=gap/subdivision
                            score+=min(0.26,abs(steps-steps.rounded())*0.78)
                        }
                        if score<best {best=score;link=j}
                    }
                }
                row.append(best+weight);prev.append(link)
            }
            links.append(prev);cost=row
        }
        guard var k=cost.indices.min(by:{cost[$0]<cost[$1]}) else {return []}
        var melody=[Note]()
        for i in pools.indices.reversed() {
            var n=pools[i][k];k=links[i][k]
            if let next=melody.last {
                if next.start-n.start<(clock.isAudio ? 0.115:0.043) {continue}
                n.end=min(n.end,next.start-0.016)
            }
            n.release=n.end
            melody.append(n)
        }
        return melody.reversed()
    }
    // Beam search. Enforce the order of held fingers and prefer small changes of thumb position.
    private struct State {
        var cost:Float, anchor:Float
        var held:[Int], last:Int, previous:Int
    }
    private static func motifSources(_ ns:[Note])->[Int:Int] {
        var hints=[Int:Int](),seen=[[Int]:Int]()
        for size in (4...7).reversed() where ns.count>=size {
            for i in 0...(ns.count-size) {
                let part=ns[i..<(i+size)]
                let gaps=zip(part,part.dropFirst()).map{$1.start-$0.start}
                guard gaps.allSatisfy({$0<0.74}),Set(part.map(\.pitch)).count>=3 else {continue}
                let key=part.map(\.pitch)+gaps.map{Int(($0/0.17).rounded())}
                guard let prev=seen[key] else {seen[key]=i;continue}
                guard prev+size<=i else {continue}
                for k in 0..<size where hints[ns[i+k].id]==nil {
                    hints[ns[i+k].id]=ns[prev+k].id
                }
            }
        }
        return hints
    }
    static func assign(_ line:inout [Note], edits:[Int:Assignment],solo:Bool,technique:Technique?,hints:[Int:Int]=[:],clearance:[Int:Float]=[:],clearanceCost:Float=8,priorTable:[Float]=PlayingProfile.prior,strength:Float=1) {
        guard let first=line.first else {return}
        let mirror:Float=first.left ? -1:1
        let stretch=technique?.stretch ?? 1
        var beam=[State(cost:0,anchor:first.x*mirror-2,held:Array(repeating:-1,count:6),last:0,previous:0)]
        var path=[[(Int,Int)]]()
        for (i,n) in line.enumerated() {
            let pos=n.x*mirror, black=Keys.black(n.pitch)
            var options=[State]()
            for (idx,prior) in beam.enumerated() {
                for f in 1...5 {
                    if let edit=edits[n.id],edit.finger != f {continue}
                    let base=pos-offsets[f]*(0.54+0.46*stretch)
                    var cost=prior.cost+(black && (f==1 || f==5) ? 1.25:0)
                    if let tech=technique {
                        if let hint=hints[n.id],f != hint {cost+=tech.beginner ? 6.5:2.1}
                        // Allow both palms to fit across a rapid hand-off.
                        if let gap=clearance[n.id] {
                            let conflict=max(0,offsets[f]+0.27-gap*0.5)
                            cost+=min(clearanceCost,conflict*conflict*3.8)
                        }
                        if black {cost-=strength*0.20*log((PlayingProfile.shared.usage[f+4]+1)/(PlayingProfile.shared.usage[f-1]+1))}
                    }
                    var held=prior.held
                    for j in 1...5 where held[j]>=0 {
                        let prev=line[held[j]]
                        if prev.end<=n.start+0.035 || prev.pitch==n.pitch {held[j] = -1;continue}
                        let d=pos-prev.x*mirror
                        if f==j || (d>0) != (f>j) || abs(d)>7.2*stretch {
                            cost += n.start-prev.start<0.045 ? 180:4+min(Float(prev.end-n.start)*8,9)
                            held[j] = -1
                        } else {
                            let over=abs(d)-abs(offsets[j]-offsets[f])*(min(f,j)==1 ? 1.7:1.22)*stretch
                            cost+=max(0,over)*4
                        }
                    }
                    if i>0 {
                        let p=line[i-1],dt=Float(n.start-p.start)
                        let changed=abs(base-prior.anchor)
                        let crossing=(pos-p.x*mirror)*Float(f-prior.last)<0
                        let crossOK=(f==1 || prior.last==1) && dt>0.08 && abs(pos-p.x*mirror)<2.4
                        let reposition=(solo && dt>0.56) || (solo && technique != nil && dt>0.28 && n.start-p.end>0.19)
                        if let tech=technique,dt<0.72 {
                            if solo && dt>0.04 {
                                let budget=max(0.75,(dt-0.03)*30-0.74)
                                let excess=max(0,changed-budget)
                                cost+=excess*excess*4.8
                                let travel=max(0,changed-0.6)
                                cost+=min(3,0.47/max(0.12,dt))*travel*travel*0.28
                            }
                            let dp=(n.pitch-p.pitch)*(n.left ? -1:1)
                            let learned=PlayingProfile.price(prior.last,f,dp,dt<0.043,priorTable)*strength
                            cost+=learned*(dt<0.043 ? 1.55:1.18)*(reposition ? 0.22:1)
                            if !reposition && dt>0.04 {
                                if tech.touch == .joined && f==prior.last && dp != 0 {cost+=4}
                                if crossing && !crossOK {cost+=tech.beginner ? 8:2}
                                if crossing && crossOK && tech.beginner {cost+=1}
                                if crossOK && crossing && !tech.beginner {cost-=solo ? 3.4:0.9}
                                if tech.touch == .detached {cost-=min(4,changed)*0.35}
                            }
                        }
                        cost+=min(7,changed)*(crossing && crossOK ? 0.48:1.65)/max(1,dt*3)*(reposition ? 0.08:1)
                        if solo && crossing && !reposition && abs(pos-p.x*mirror)<3.2 {cost+=3.6}
                        if p.pitch==n.pitch {cost+=f==prior.last ? 0:2.8}
                        else if f==prior.last {cost+=dt<0.4 ? 5:1}
                        else if crossing && !reposition {cost+=crossOK ? 1.1:6}
                    } else {cost+=0.09*abs(Float(3-f))}
                    held[f]=i
                    options.append(State(cost:cost,anchor:base,held:held,last:f,previous:idx))
                }
            }
            options.sort{$0.cost<$1.cost}
            beam.removeAll(keepingCapacity:true)
            var counts=Array(repeating:0,count:6)
            for s in options where counts[s.last]<2 {beam.append(s);counts[s.last]+=1}
            path.append(beam.map{($0.previous,$0.last)})
        }
        var index=0
        for i in line.indices.reversed() {
            let (prior,f)=path[i][index]
            line[i].finger=f
            index=prior
        }
    }
}
