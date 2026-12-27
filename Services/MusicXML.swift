import Foundation

/// Interpret notated time in quarter notes, then apply the shared tempo map.
/// Keeping the part, staff and voice separate lets learners choose a real
/// line, even when the singer has a higher pitch than either piano staff.
enum MusicXML {
    static let formats=["musicxml","xml","mxl"]
    static func read(_ url:URL)throws->Score {
        let meta=try url.resourceValues(forKeys:[.isRegularFileKey,.fileSizeKey])
        guard meta.isRegularFile==true,(meta.fileSize ?? 0)<=ScoreContainer.limit else {
            throw ImportError.bad("请选择不超过 24 MB 的 MusicXML 文件。")
        }
        var score=try decode(Data(contentsOf:url),title:url.deletingPathExtension().lastPathComponent)
        score.url=url
        return score
    }
    private struct Lane:Hashable {
        let part:Int,staff:Int,voice:String
    }
    private struct Event {
        var lane:Lane,pitch:Int,start:Double,end:Double,velocity:Int
        var finger:Int?,tieIn:Bool,tieOut:Bool
    }
    private struct Bar {
        var length=0.0,meter=4.0
        var notes=[Event](),tempos=[(Double,Double)](),pedal=[(Double,Bool)]()
    }
    private struct PartData {
        var label:String,piano:Bool,vocal:Bool
        var staves=1
        var bars=[Bar]()
    }
    private struct Tie:Hashable {var part:Int,voice:String,pitch:Int}
    private static let invalid=ImportError.bad("乐谱的音高或时值不完整，请重新导出 MusicXML。")
    private static let tooLarge=ImportError.bad("乐谱过长，请按乐章导出。")
    private static let scale=["C":0,"D":2,"E":4,"F":5,"G":7,"A":9,"B":11]
    private static let units=["whole":4.0,"half":2,"quarter":1,"eighth":0.5,"16th":0.25,"32nd":0.125]

    private static func order(_ bars:[XMLElement])throws->[Int] {
        // Expand ordinary repeats including first and second endings.
        var start=0,pass=1,i=0,visits=0,ending=Set<Int>(),result=[Int]()
        while i<bars.count {
            visits+=1
            guard visits<=20000 else {throw tooLarge}
            var times=0,stop=false
            for line in bars[i].childrenNamed("barline") {
                if let mark=line.child("repeat") {
                    if mark.attr("direction")=="forward" {
                        if pass==1 {start=i}
                    } else if mark.attr("direction")=="backward" {
                        times=Int(mark.attr("times")) ?? 2
                        guard (1...16).contains(times) else {throw tooLarge}
                    }
                }
                if let e=line.child("ending") {
                    if e.attr("type")=="start" {
                        ending=Set(e.attr("number").split(separator:",").compactMap{Int($0.trimmingCharacters(in:.whitespaces))})
                    } else {stop=true}
                }
            }
            let play=ending.isEmpty || ending.contains(pass)
            if play {result.append(i)}
            if stop {ending=[]}
            if times>0 && pass<times {
                pass+=1;i=start;ending=[];continue
            }
            if times>0 && play || stop && times==0 {pass=1;start=i+1}
            // When the first ending was skipped, the second starts next.
            if times>0 && !play {ending=[]}
            i+=1
        }
        return result
    }

    static func decode(_ input:Data,title:String)throws->Score {
        let root=try ScoreContainer.xml(ScoreContainer.unpack(input))
        guard ["score-partwise","score-timewise"].contains(root.localName ?? ""),
              let catalog=root.child("part-list") else {
            throw ImportError.bad("请选择 MusicXML 乐谱（.musicxml、.xml 或 .mxl）。PDF 和图片没有可直接演奏的音符。")
        }
        var parts=[PartData](),source=[XMLElement](),warnings=Set<String>(),meter="",total=0
        var openingKey:ScoreKey?
        let timewise=root.localName=="score-timewise"
        let measures=root.childrenNamed("measure")
        let definitions=catalog.childrenNamed("score-part")
        guard definitions.count<=128 else {throw tooLarge}
        for desc in definitions {
            let id=desc.attr("id"),name=desc.field("part-name")
            let instrument=desc.child("score-instrument")?.field("instrument-name") ?? ""
            let label=(name+" "+instrument).lowercased()
            let vocal=["vocal","voice","singer","soprano","tenor","chorus","人声","歌声","演唱"].contains{label.contains($0)}
            let keyed=["piano","pianoforte","keyboard","klavier","钢琴","鋼琴","ピアノ","pno."].contains{label.contains($0)}
            let program=Int(desc.child("midi-instrument")?.field("midi-program") ?? "") ?? -1
            let piano = !vocal && (keyed || (1...5).contains(program))
            let fallback=piano ? "钢琴":(instrument.isEmpty ? "声部 \(parts.count+1)":instrument)
            var part=PartData(label:name.contains(where:\.isLetter) ? name:fallback,piano:piano,vocal:vocal)
            let bars:[XMLElement]
            if timewise {
                bars=measures.compactMap{bar in bar.childrenNamed("part").first{$0.attr("id")==id}}
                guard bars.count==measures.count else {throw invalid}
            } else {
                bars=root.childrenNamed("part").first{$0.attr("id")==id}?.childrenNamed("measure") ?? []
            }
            guard !bars.isEmpty else {continue}
            if source.count<bars.count {source=bars}
            var div=1.0,span=4.0,shift=0,velocity=76
            for measure in bars {
                var bar=Bar(),cursor=0.0,anchor=0.0
                func duration(_ element:XMLElement)throws->Double {
                    guard let n=Double(element.field("duration")),n.isFinite,n>0,n/div<=256 else {throw invalid}
                    return n/div
                }
                for item in measure.elements {
                    switch item.localName {
                    case "attributes":
                        if openingKey==nil,part.bars.isEmpty,let key=item.child("key"),
                           let fifths=Int(key.field("fifths")),(-7...7).contains(fifths) {
                            let mode=key.field("mode")
                            if ["","major","minor"].contains(mode) {
                                openingKey=ScoreKey(fifths:fifths,minor:mode.isEmpty ? nil:mode=="minor")
                            }
                        }
                        if let d=Double(item.field("divisions")) {
                            guard d>0,d.isFinite else {throw invalid}
                            div=d
                        }
                        if let m=item.child("time"),let d=Double(m.field("beat-type")),d>0 {
                            let beats=m.field("beats").split(separator:"+").compactMap{Double($0)}.reduce(0,+)
                            if beats>0 && (0.01...256).contains(4*beats/d) {
                                span=4*beats/d
                                if meter.isEmpty {meter=m.field("beats")+"/"+m.field("beat-type")}
                            }
                        }
                        if let s=Int(item.field("staves")) {part.staves=max(1,s)}
                        if let trans=item.child("transpose") {
                            let c=Int(trans.field("chromatic")) ?? 0,oct=Int(trans.field("octave-change")) ?? 0
                            guard (-48...48).contains(c),(-8...8).contains(oct) else {throw invalid}
                            shift=c+12*oct
                        }
                    case "backup":cursor=max(0,cursor-(try duration(item)))
                    case "forward":cursor+=try duration(item)
                    case "sound","direction":
                        let dt=(Double(item.field("offset")) ?? 0)/div
                        guard dt.isFinite,(-256...256).contains(dt) else {throw invalid}
                        let t=max(0,cursor+dt)
                        let sound=item.localName=="sound" ? item:item.child("sound")
                        let items=item.childrenNamed("direction-type").flatMap(\.elements)
                        var bpm=Double(sound?.attr("tempo") ?? "")
                        if bpm==nil,let m=items.first(where:{$0.localName=="metronome"}),
                           let value=Double(m.field("per-minute")),let unit=units[m.field("beat-unit")] {
                            bpm=value*unit*(m.child("beat-unit-dot")==nil ? 1:1.5)
                        }
                        if let bpm,(1...1000).contains(bpm) {bar.tempos.append((t,bpm))}
                        if let v=Double(sound?.attr("dynamics") ?? ""),(0...1000).contains(v) {velocity=max(1,min(127,Int(v*0.9)))}
                        if let sound,["dalsegno","dacapo","tocoda","fine"].contains(where:{!sound.attr($0).isEmpty}) {
                            warnings.insert("跳转记号按谱面顺序播放")
                        }
                        if let p=items.first(where:{$0.localName=="pedal"}) {
                            switch p.attr("type") {
                            case "start","resume","sostenuto":bar.pedal.append((t,true))
                            case "stop","discontinue":bar.pedal.append((t,false))
                            case "change":bar.pedal+=[(t,false),(t+0.04,true)]
                            default:break
                            }
                        } else if let s=sound?.attr("damper-pedal"),!s.isEmpty {
                            bar.pedal.append((t,s=="yes" || (Double(s) ?? 0)>=50))
                        }
                    case "note":
                        if item.child("grace") != nil {warnings.insert("倚音未展开");continue}
                        let length=try duration(item)
                        if item.child("chord")==nil {anchor=cursor;cursor+=length}
                        bar.length=max(bar.length,anchor+length)
                        guard let pitch=item.child("pitch") else {continue}
                        let alter=Double(pitch.field("alter")) ?? 0
                        guard let step=scale[pitch.field("step")],let oct=Int(pitch.field("octave")),
                              (-1...10).contains(oct),(-6...6).contains(alter),alter.rounded()==alter else {throw invalid}
                        let key=12*(oct+1)+step+Int(alter)+shift
                        guard (21...108).contains(key) else {warnings.insert("已略过 88 键范围以外的音");continue}
                        let staff=Int(item.field("staff")) ?? 1
                        guard (1...128).contains(staff) else {throw invalid}
                        part.staves=max(part.staves,staff)
                        let lane=Lane(part:parts.count,staff:staff,voice:item.field("voice").isEmpty ? "1":item.field("voice"))
                        let notations=item.childrenNamed("notations")
                        let ties=(item.childrenNamed("tie")+notations.flatMap{$0.childrenNamed("tied")}).map{$0.attr("type")}
                        let finger=notations.compactMap{Int($0.child("technical")?.field("fingering") ?? "")}.first
                        bar.notes.append(Event(lane:lane,pitch:key,start:anchor,end:anchor+length,velocity:velocity,
                            finger:finger.flatMap{(1...5).contains($0) ? $0:nil},
                            tieIn:ties.contains("stop") || ties.contains("continue"),tieOut:ties.contains("start") || ties.contains("continue")))
                        total+=1
                        guard total<=50000 else {throw tooLarge}
                    default:break
                    }
                    bar.length=max(cursor,bar.length)
                }
                bar.meter=span
                part.bars.append(bar)
            }
            parts.append(part)
        }
        guard total>0 else {throw ImportError.bad("这份谱子中没有可在 88 键钢琴上弹奏的音符。")}
        var result=try assemble(parts,order:order(source),title:[root.field("movement-title"),root.child("work")?.field("work-title") ?? "",title].first{!$0.isEmpty} ?? "未命名乐谱",
                                meter:meter.isEmpty ? "自由拍":meter,warnings:warnings.sorted())
        result.openingKey=openingKey
        return result
    }

    private static func assemble(_ parts:[PartData],order:[Int],title:String,meter:String,warnings:[String])throws->Score {
        var raw=[Event](),ties=[Tie:Int](),marks=[Double:Double](),pedals=[(Double,Int,Bool)]()
        var offset=0.0,starts=[Double]()
        for i in order {
            starts.append(offset)
            var length=0.0,span=4.0
            for (part,section) in parts.enumerated() where section.bars.indices.contains(i) {
                let b=section.bars[i]
                length=max(length,b.length);span=b.meter
                for (at,bpm) in b.tempos {marks[offset+at]=bpm}
                for (at,down) in b.pedal {pedals.append((offset+at,part,down))}
                for var n in b.notes {
                    n.start+=offset;n.end+=offset
                    let key=Tie(part:part,voice:n.lane.voice,pitch:n.pitch)
                    if n.tieIn,let prev=ties[key],abs(raw[prev].end-n.start)<0.0001 {
                        raw[prev].end=n.end
                        if !n.tieOut {ties[key]=nil}
                    } else {
                        ties[key]=n.tieOut ? raw.count:nil
                        raw.append(n)
                        guard raw.count<=50000 else {throw tooLarge}
                    }
                }
            }
            offset+=length>0 ? length:span
            guard offset.isFinite,offset<200000 else {throw tooLarge}
        }
        guard !raw.isEmpty else {throw invalid}
        var info=PrintedScore()
        info.warnings=warnings
        if marks[0]==nil {marks[0]=90;info.warnings.append("未标起始速度，暂用 ♩ 90")}
        var tempos=[Tempo]()
        for beat in marks.keys.sorted() {
            let time=tempos.last.map{$0.time+(beat-$0.beat)*60/$0.bpm} ?? 0
            tempos.append(Tempo(beat:beat,time:time,bpm:marks[beat]!))
        }
        func seconds(_ beat:Double)->Double {
            var lo=0,hi=tempos.count
            while lo+1<hi {
                let m=(lo+hi)/2
                if tempos[m].beat<=beat {lo=m} else {hi=m}
            }
            let t=tempos[lo]
            return t.time+(beat-t.beat)*60/t.bpm
        }
        info.bars=starts.map(seconds)
        let groups=Dictionary(grouping:raw,by:\.lane)
        let lanes=groups.keys.sorted{($0.part,$0.staff,$0.voice)<($1.part,$1.staff,$1.voice)}
        guard lanes.count<=256 else {throw tooLarge}
        var ids=[Lane:Int](),tracks=[Track](),piano=Set<Int>(),other=Set<Int>()
        for (id,lane) in lanes.enumerated() {
            ids[lane]=id
            let part=parts[lane.part]
            let staff=part.staves>1 ? (lane.staff==1 ? "上谱表":lane.staff==2 ? "下谱表":"谱表 \(lane.staff)"):""
            let voice=lanes.contains{$0.part==lane.part && $0.staff==lane.staff && $0.voice != lane.voice} ? "声部 \(lane.voice)":""
            let label=[part.label,staff,voice].filter{!$0.isEmpty}.joined(separator:" · ")
            tracks.append(Track(id:id,name:label,instrument:.piano,count:groups[lane]!.count,sourceName:part.label))
            if part.piano {piano.insert(id)}
            if !part.vocal {other.insert(id)}
            if part.staves==2 {info.left[id]=lane.staff==2}
        }
        let focus=piano.isEmpty ? (other.isEmpty ? Set(ids.values):other):piano
        if piano.isEmpty {info.warnings.append("未标明钢琴声部，请在「音轨」中选择")}
        // Start with the upper piano voice. An explicit solo selection always wins.
        info.order=Array(lanes.indices).sorted{a,b in
            let x=lanes[a],y=lanes[b]
            return (x.staff,x.voice=="1" ? 0:1,-tracks[a].count,a)<(y.staff,y.voice=="1" ? 0:1,-tracks[b].count,b)
        }
        var notes=[Note]()
        for (id,e) in raw.enumerated() {
            let start=seconds(e.start),end=seconds(e.end),track=ids[e.lane]!
            guard end>start,end<1e7 else {throw invalid}
            if let f=e.finger {info.fingers[id]=f}
            notes.append(Note(id:id,track:track,pitch:e.pitch,velocity:e.velocity,start:start,end:end,release:end,
                              left:info.left[track] ?? (e.pitch<60),finger:e.finger ?? 0))
        }
        notes.sort{($0.start,$0.pitch,$0.id)<($1.start,$1.pitch,$1.id)}
        let duration=max(seconds(offset),notes.map(\.end).max()!)+0.45
        var pedal=[PedalEvent]()
        for (at,part,down) in pedals {
            for (id,lane) in lanes.enumerated() where lane.part==part {
                pedal.append(PedalEvent(time:seconds(at),down:down,track:id))
            }
        }
        let opening=info.warnings.first ?? "已读取乐谱 · \(order.count) 小节 · \(focus.count) 个声部"
        return Score(title:title,tracks:tracks,notes:notes,tempos:tempos,duration:duration,meter:meter,
            isNight:false,initialTracks:focus,openingNote:opening,pedalEvents:pedal,printed:info)
    }
}
