import Foundation

/// The beginner bass and triad exercises keep their root positions. This
/// pass connects the same harmonic decisions across the entire melody.
struct ConcertBacking {
    struct Position {
        let start:Double,stop:Double,chord:MelodyHarmony.Chord
        let notes:[Int]
        let suffix:String
        let explanation:String
        let passing:Int?
        var symbol:String {
            chord.symbol+suffix
        }
    }
    private struct Frame {
        let shape:Accompaniment.Shape,chord:MelodyHarmony.Chord
        let ceiling:Int,bar:Int,suffix:String
        let resolution:Double?
        let rows:[[Int]]
    }
    let positions:[Position]
    let left:[Note]

    static func color(_ c:MelodyHarmony.Chord,tones:[MelodyHarmony.Tone])->String {
        guard let first=tones.first,first.strong,first.duration>=0.9 else {return ""}
        let distance=(first.pitch-c.root+12)%12
        if distance==10 && c.dominant && c.third==4 {return "7"}
        if distance==5 && c.third==4 && tones.dropFirst().first.map({$0.pitch==first.pitch-1})==true {return "sus4"}
        if distance==2 && first.duration>=1.4 && !c.dominant {return "add9"}
        return ""
    }

    private static func options(_ shape:Accompaniment.Shape,_ c:MelodyHarmony.Chord,
                                top:Int,reach:Float,color:String)->[[Int]] {
        let keys=color=="7" ? [c.root,(c.root+4)%12,(c.root+10)%12]:
            color=="sus4" ? [c.root,(c.root+5)%12,(c.root+7)%12]:c.tones
        var result=[[Int]]()
        for bass in 33...51 where keys.contains(bass%12) {
            if color=="sus4" && bass%12==(c.root+5)%12 {continue}
            let row=keys.map{bass+($0-bass%12+12)%12}.sorted()
            if row[2]<top-1 && Keys.x(row[2])-Keys.x(bass)<=reach+0.01 {
                result.append(row)
            }
        }
        if result.isEmpty && color.isEmpty {result=[shape.pitches.filter{$0<top-1}]}
        return result
    }

    private static func route(_ frames:[Frame])->[[Int]] {
        var costs=[Double](),previous=[[Int]]()
        for (i,frame) in frames.enumerated() {
            var next=[Double](),back=[Int]()
            for row in frame.rows {
                let bass=row[0]
                let cadence=i==0 || (i==frames.count-1 && frame.chord.tonic)
                let root=bass%12==frame.chord.root
                let local=Double(abs(bass-43))*0.22+(root ? 0:cadence ? 19:1.8)+(bass<36 ? 4:0)
                var best=Double.infinity,parent=0
                if i==0 {best=0}
                else {
                    for (k,prior) in frames[i-1].rows.enumerated() {
                        let common=row.filter{prior.contains($0)}.count
                        let jump=abs(bass-prior[0])
                        let travel=zip(row,prior).reduce(0){$0+abs($1.0-$1.1)}
                        let cost=costs[k]+Double(travel)*0.76+Double(max(0,jump-5)*2)-Double(common)*1.3
                        if cost<best {best=cost;parent=k}
                    }
                }
                back.append(parent);next.append(best+local)
            }
            costs=next;previous.append(back)
        }
        var result=[[Int]]()
        var k=costs.indices.min{costs[$0]<costs[$1]} ?? 0
        for i in frames.indices.reversed() {
            result.append(frames[i].rows[k]);k=previous[i][k]
        }
        return result.reversed()
    }

    init?(shapes:[Accompaniment.Shape],guide:MelodyHarmony,song:Score,track:Int,
          technique:Technique,firstID:Int) {
        guard shapes.count>=4 else {return nil}
        var frames=[Frame]()
        for shape in shapes {
            let i=guide.index(at:shape.start)
            let decision=guide.decisions[i]
            let region=guide.decisions[i...].prefix{$0.window.start<shape.end-0.0001}
            let tones=region.flatMap{$0.window.tones}
            let ceiling=tones.map(\.pitch).min() ?? decision.window.floor
            var suffix=Self.color(decision.chord,tones:tones)
            let change=tones.dropFirst().first?.start
            if suffix=="sus4",let change,change-shape.start<0.1 || shape.end-change<0.1 {suffix=""}
            var rows=Self.options(shape,decision.chord,top:ceiling,reach:technique.reach.width,color:suffix)
            if rows.first?.count != 3 && !suffix.isEmpty {
                suffix=""
                rows=Self.options(shape,decision.chord,top:ceiling,reach:technique.reach.width,color:"")
            }
            guard let row=rows.first,!row.isEmpty else {return nil}
            frames.append(Frame(shape:shape,chord:decision.chord,ceiling:ceiling,bar:decision.window.bar,
                                suffix:suffix,resolution:suffix=="sus4" ? change:nil,rows:rows))
        }
        let route=Self.route(frames)
        let scale=Set(guide.choices.flatMap(\.tones))
        var path=[Position](),notes=[Note]()
        for (i,frame) in frames.enumerated() {
            let row=route[i],bass=row[0],start=frame.shape.start,end=frame.shape.end
            let beat=song.beat(at:start),width=song.beat(at:end)-beat
            let span=Int(floor(width/guide.pulse+0.16))
            let next=i+1<frames.count ? route[i+1][0]:nil
            let phraseEnd=next==nil || frames[i+1].shape.start-end>0.40
            var passing:Int?
            if let next,!phraseEnd,span>=4,(3...4).contains(abs(next-bass)),frame.suffix.isEmpty {
                let between=(min(bass,next)+1)..<max(bass,next)
                passing=between.filter{scale.contains($0%12) && $0<frame.ceiling-1 &&
                    abs($0-next)<=2 && abs($0-bass)<=2}.min{abs($0-next)<abs($1-next)}
            }
            let common=i>0 ? row.first{route[i-1].contains($0)}:nil
            let name=guide.key.name
            let slash=bass%12==frame.chord.root ? "":"/"+name(bass)
            let hint:String
            if frame.suffix=="7" {hint="旋律落在七音，让它带向下一和弦。"}
            else if frame.suffix=="sus4" {hint="四音先悬着，等旋律下行再落到三音。"}
            else if frame.suffix=="add9" {hint="右手长音是九音，左手保留三和弦。"}
            else if let passing {hint="末拍经过 "+name(passing)+"，走向下一处低音。"}
            else if let common {hint="手指留在 "+name(common)+" 附近，其他音就近移动。"}
            else if !slash.isEmpty {hint="用 "+name(bass)+" 作低音，缩短左手移动距离。"}
            else {hint="左手轻一点，让右手唱出旋律。"}
            path.append(Position(start:start,stop:frame.resolution ?? end,chord:frame.chord,notes:row,
                                 suffix:frame.suffix+slash,explanation:hint,passing:passing))
            // Restrict every attack to the printed pulse. Leave the end
            // of a phrase open and let the melody sustain above it.
            func add(_ key:Int,_ onset:Double,_ until:Double,_ velocity:Int) {
                let stop=until-min(0.028,(until-onset)*0.06)
                guard stop>onset+0.045,key>=21,key<frame.ceiling-1 else {return}
                notes.append(Note(id:firstID+notes.count,track:track,pitch:key,velocity:velocity,
                                  start:onset,end:stop,release:stop,left:true))
            }
            // Both voices resolve together, even across a tempo change.
            // Keep the other two fingers down instead of repeating the chord.
            if let at=frame.resolution,let fourth=row.firstIndex(where:{$0%12==(frame.chord.root+5)%12}) {
                var resolved=row
                resolved[fourth]-=1
                for (j,key) in row.enumerated() {add(key,start,j==fourth ? at:end,j==0 ? 46:37)}
                add(resolved[fourth],at,end,35)
                path.append(Position(start:at,stop:end,chord:frame.chord,notes:resolved,
                                     suffix:slash,explanation:"四音落到三音，其他两个音继续保持。",passing:nil))
                continue
            }
            if row.count<2 || span<2 || end-start<0.46 || phraseEnd {
                for (j,key) in row.enumerated() {add(key,start,end,j==0 ? 46:37)}
                continue
            }
            let broken=frame.bar/4%2==1 || guide.pulse==1.5
            let unit=guide.pulse==1.5 && broken ? 0.5:guide.pulse
            let count=max(1,min(12,Int(floor(width/unit+0.16))))
            for j in 0..<count {
                let t=song.time(beat:beat+unit*Double(j))
                let stop=j==count-1 ? end:min(end,song.time(beat:beat+unit*Double(j+1)))
                if j==0 {add(bass,t,stop,50)}
                else if j==count-1,let passing {add(passing,t,stop,38)}
                else if broken {
                    let sequence=[0,1,row.count-1,1]
                    add(row[sequence[j%4]],t,stop,j%2==0 ? 44:39)
                } else if j==1 || (j==2 && count>3) {
                    let length=j==1 && count>3 ? stop:passing==nil ? end:stop
                    for key in row.dropFirst() {add(key,t,length,j==1 ? 40:36)}
                }
            }
        }
        guard !notes.isEmpty else {return nil}
        Fingering.assign(&notes,edits:[:],solo:false,technique:technique)
        positions=path;left=notes
    }
    func position(at time:Double)->Position? {
        var l=0,r=positions.count
        while l<r {
            let m=(l+r)/2
            if positions[m].start<=time+0.001 {l=m+1} else {r=m}
        }
        return l>0 && positions[l-1].stop>time ? positions[l-1]:nil
    }
}
