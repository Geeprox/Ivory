import Foundation

private struct Reader {
    let bytes:[UInt8]
    var index=0, limit:Int
    init(_ data:Data) {bytes=Array(data);limit=data.count}
    mutating func number(_ n:Int=1) throws -> Int {
        guard index+n<=limit else {throw ImportError.bad("MIDI 数据不完整。")}
        var v=0
        for _ in 0..<n { v=(v<<8) | Int(bytes[index]); index+=1 }
        return v
    }
    mutating func delta() throws -> Int {
        var v=0
        for _ in 0..<4 {
            let byte=try number()
            v=(v<<7) | byte&127
            if byte<128 {return v}
        }
        throw ImportError.bad("MIDI 时间数据损坏。")
    }
    mutating func chunk() throws -> ArraySlice<UInt8> {
        let len=try delta()
        guard len<=limit-index else {throw ImportError.bad("MIDI 事件长度不正确。")}
        defer {index+=len}
        return bytes[index..<(index+len)]
    }
}

enum MIDIReader {
    static func pianoExcerpt(_ url:URL) throws -> Score {
        var score=try read(url)
        guard score.isNight else {throw ImportError.bad("钢琴音轨已变更，请重新导入 MIDI。")}
        score.initialTracks=[6,7]
        score.pianoExcerpt=true
        score.title+=" · 钢琴伴奏"
        return score
    }
    static func read(_ file:URL) throws -> Score {
        var url=file
        if file.pathExtension.lowercased()=="band" {
            if let project=try? GarageProject.read(file) {return project}
            let stem=file.deletingPathExtension()
            guard let midi=["mid","midi","MID","MIDI"].map({stem.appendingPathExtension($0)}).first(where:{FileManager.default.fileExists(atPath:$0.path)}) else {
                throw ImportError.bad("未能读取工程内的乐器音符。请打开导出的 MIDI，纯录音可导入混音音频。")
            }
            url=midi
        }
        let size=try url.resourceValues(forKeys:[.fileSizeKey,.isRegularFileKey])
        guard size.isRegularFile==true,(size.fileSize ?? 0)<64*1024*1024 else {throw ImportError.bad("请选择小于 64 MB 的 MIDI 文件。")}
        var score=try decode(Data(contentsOf:url),title:url.deletingPathExtension().lastPathComponent)
        score.url=url
        if file != url {score.openingNote="已读取同目录的 \(url.lastPathComponent)。工程内后续改动需重新导出。"}
        return score
    }
    struct Event {
        let start:Int, pitch:Int, velocity:Int, channel:Int
        var end:Int=0, release:Int=0
    }
    static func decode(_ data:Data,title:String) throws -> Score {
        var r=Reader(data)
        guard try r.number(4)==0x4d546864 else {throw ImportError.bad("文件不是标准 MIDI，请使用 .mid 或 .midi。")}
        let header=try r.number(4), format=try r.number(2), count=try r.number(2), division=try r.number(2)
        guard header>=6,format<2,count>0,division>0,division<32768 else {
            throw ImportError.bad("支持按拍计时的标准 MIDI 0 和 1 型文件。")
        }
        r.index=8+header
        var marks=[0:500000], names=[String](), sounds=[Instrument](), parts=[[Event]](), meter="4/4", allCount=0
        var openingKey:ScoreKey?
        var pedals=[[(Int,Bool)]]()
        for _ in 0..<count {
            guard try r.number(4)==0x4d54726b else {throw ImportError.bad("未找到 MIDI 音轨。")}
            let size=try r.number(4)
            guard size<=r.limit-r.index else {throw ImportError.bad("MIDI 音轨被截断。")}
            r.limit=r.index+size
            var tick=0, status=0, name="", program=[Int:Int](), used=[Int:Int]()
            var moves=[Int:[(Int,Bool)]]()
            var active=[Int:[Int]](), sustained=[Int:[Int]](), pedal=Set<Int>(), events=[Event]()
            while r.index<r.limit {
                tick+=try r.delta()
                let b=try r.number()
                if b>=128 { status=b } else if status>=128 && status<240 { r.index-=1 }
                else {throw ImportError.bad("MIDI 连续状态无效。")}
                if status==255 {
                    let kind=try r.number(), bytes=try r.chunk()
                    if kind==3 {name=String(decoding:bytes.prefix(300),as:UTF8.self).trimmingCharacters(in:.controlCharacters)}
                    if kind==81 && bytes.count==3 {let us=bytes.reduce(0){$0*256+Int($1)};if us>0 {marks[tick]=us}}
                    if kind==88 && bytes.count>=2 && tick==0 {meter="\(bytes.first!)/\(1<<min(7,Int(bytes.dropFirst().first!)))"}
                    if kind==89,tick==0,bytes.count==2,let value=bytes.first,let mode=bytes.last,mode<=1 {
                        let fifths=Int(Int8(bitPattern:value))
                        if (-7...7).contains(fifths) {openingKey=ScoreKey(fifths:fifths,minor:mode==1)}
                    }
                    if kind==47 {r.index=r.limit;break}
                    continue
                }
                if status==240 || status==247 {_=try r.chunk();continue}
                guard status<240 else {throw ImportError.bad("不支持的 MIDI 系统事件。")}
                let type=status>>4, ch=status&15, key=try r.number()
                let value=(type==12 || type==13) ? 0 : try r.number()
                guard key<128,value<128 else {throw ImportError.bad("MIDI 音符数据超出范围。")}
                let code=ch*128+key
                switch type {
                case 12:program[ch]=key
                case 11 where key==64:
                    if pedal.contains(ch) != (value>=64) {moves[ch,default:[]].append((tick,value>=64))}
                    if value>=64 {pedal.insert(ch)}
                    else {
                        pedal.remove(ch)
                        for i in sustained.removeValue(forKey:ch) ?? [] {events[i].release=tick}
                    }
                case 9 where value>0:
                    if used[ch]==nil {used[ch]=program[ch] ?? 0}
                    active[code,default:[]].append(events.count)
                    events.append(Event(start:tick,pitch:key,velocity:value,channel:ch))
                    allCount+=1
                    if allCount>500000 || active[code]!.count>1024 {throw ImportError.bad("音符过于密集，请导出较短的片段。")}
                case 8,9:
                    if let i=active[code]?.first {
                        active[code]?.removeFirst()
                        events[i].end=max(tick,events[i].start+1)
                        if pedal.contains(ch) {sustained[ch,default:[]].append(i)} else {events[i].release=events[i].end}
                    }
                default:break
                }
            }
            r.limit=r.bytes.count
            for i in events.indices {
                if events[i].end==0 {events[i].end=max(tick,events[i].start+division/2)}
                if events[i].release==0 {events[i].release=max(tick,events[i].end)}
            }
            for ch in used.keys.sorted() {
                let pc=used[ch] ?? 0
                let label=name.isEmpty ? (ch==9 ? "打击乐":pc==0 ? "钢琴":"音轨 \(parts.count+1)") : name
                names.append(used.count>1 ? "\(label) · \(ch+1)" : label)
                sounds.append(pc==0 && ch != 9 && (program[ch] != nil || name.isEmpty || name.lowercased().contains("piano") || name.contains("钢琴")) ? .piano:.gm(pc,ch==9))
                pedals.append(moves[ch] ?? [])
                parts.append(events.filter{$0.channel==ch})
            }
        }
        return try assemble(title:title,division:division,marks:marks,meter:meter,openingKey:openingKey,
                            names:names,sounds:sounds,parts:parts,pedals:pedals,data:data)
    }
    static func assemble(title:String,division:Int,marks:[Int:Int],meter:String,openingKey:ScoreKey?,
                         names:[String],sounds:[Instrument],parts:[[Event]],pedals:[[(Int,Bool)]],data:Data?)throws->Score {
        guard !parts.isEmpty else {throw ImportError.bad("文件中没有可播放的音符。")}
        var tempos=[Tempo](), lastTick=0, elapsed=0.0, us=500000
        for t in marks.keys.sorted() {
            elapsed+=Double(t-lastTick)*Double(us)/Double(division)/1e6
            us=marks[t]!
            tempos.append(Tempo(beat:Double(t)/Double(division),time:elapsed,bpm:6e7/Double(us)))
            lastTick=t
        }
        func seconds(_ t:Int) -> Double {
            let beat=Double(t)/Double(division)
            var lo=0,hi=tempos.count
            while lo+1<hi {let m=(lo+hi)/2;if tempos[m].beat<=beat {lo=m} else {hi=m}}
            let p=tempos[lo]
            return p.time + (beat-p.beat)*60/p.bpm
        }
        // GarageBand exports may add a mix name after the instrument.
        func role(_ label:String,_ names:[String])->Bool {
            names.contains{label==$0 || label.hasPrefix($0+" ")}
        }
        let night=names.count>=8 && role(names[0],["01 Mallet","01 Porcelain"]) &&
            role(names[6],["07 Steinway","07 Grand"]) && role(names[7],["08 Treble"])
        let cover=["Ivory Pop2Piano ","Ivory Melody ","Ivory Score ","Ivory Session ","Ivory Score Concert ","Ivory Session Concert ","Ivory Score Harmony "].contains {prefix in
            names==[prefix+"RH",prefix+"LH"] || names==[prefix+"RH"] || names==[prefix+"LH"]
        }
        var notes=[Note](), tracks=[Track](), selection=Set<Int>()
        for (id,events) in parts.enumerated() {
            var label=names[id],sound=sounds[id]
            if cover {
                let harmony=label.hasPrefix("Ivory Score Harmony ")
                label=label.hasSuffix("RH") ? (harmony ? "右手 · 旋律与内声":"右手 · 旋律"):(harmony ? "左手 · 低音与和弦":"左手 · 伴奏")
            }
            if night && [0,6,7].contains(id) {
                sound=id==0 && role(label,["01 Porcelain"]) ? .preset("VII Porcelain",10):Score.nightSounds[id]
                label=Score.nightNames[id]
            } else if (night || parts.count==1),let idx=Score.nightTags.firstIndex(of:label) {
                label=Score.nightNames[idx];sound=Score.nightSounds[idx]
            }
            if label=="05 Clock" {sound = .preset("VII 00F Clock",115);label=Score.nightNames[4]}
            if label=="06 Resonance" {sound = .preset("VII 00G Resonance",0);label=Score.nightNames[5]}
            if night ? [0,6,7].contains(id) : (sound == .piano || label.lowercased().contains("piano") || label.contains("钢琴")) {selection.insert(id)}
            tracks.append(Track(id:id,name:label,instrument:sound,count:events.count,sourceName:names[id]))
            for e in events {
                let start=seconds(e.start),end=max(start+0.018,seconds(e.end))
                notes.append(Note(id:notes.count,track:id,pitch:e.pitch,velocity:e.velocity,start:start,end:end,release:max(end,seconds(e.release))))
            }
        }
        if selection.isEmpty {selection.insert(0)}
        notes.sort{($0.start,$0.pitch,$0.id)<($1.start,$1.pitch,$1.id)}
        let duration=notes.map(\.release).max()!+0.45
        guard duration<1e7 else {throw ImportError.bad("乐曲时长异常。")}
        var schedule=[PedalEvent]()
        for (id,track) in pedals.enumerated() {
            for (t,down) in track {schedule.append(PedalEvent(time:seconds(t),down:down,track:id))}
        }
        return Score(title:title,tracks:tracks,notes:notes,tempos:tempos,duration:duration,meter:meter,isNight:night,initialTracks:selection,coverMIDI:cover ? data:nil,pedalEvents:schedule,openingKey:openingKey)
    }
}
