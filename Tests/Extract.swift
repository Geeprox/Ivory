import AVFoundation
@main enum Check {
    static func main() {
        setbuf(stdout,nil)
        let dir=URL(fileURLWithPath:CommandLine.arguments[1]),url=PracticeFiles.recording
        let model=dir.appendingPathComponent("nmp.mlmodelc")
        func stem(_ i:Int)throws->[Float] {
            let data=try Data(contentsOf:dir.appendingPathComponent("stem\(i).f32"))
            return data.withUnsafeBytes{Array($0.bindMemory(to:Float.self))}
        }
        do {
            var stems=try PianoStems(piano:stem(0),voice:stem(1),other:stem(2),bass:stem(3))
            let worker=URL(fileURLWithPath:"Resources/Transcribe.py")
            if !CommandLine.arguments.contains("--baseline") {stems.second=try stem(4)}
            var all=[PianoLine.Candidate]()
            let song=try PianoLine.extract(stems,url:url,model:model,worker:worker,inspect:{all=$0})
            print("Isolated",song.duration,song.notes.count,song.tempos[0].bpm,"candidates",all.count,all.filter{$0.trusted}.count)
            print("Skipped candidate groups",song.skippedAttacks ?? -1)
            print("Source types",Dictionary(grouping:song.notes,by:{$0.reading?.source.rawValue ?? "none"}).mapValues(\.count),"check",song.notes.filter{$0.reading?.check==true}.count)
            print("stable bass",song.notes.filter{$0.reading?.bass != nil}.count,"chords",song.notes.filter{$0.reading?.harmony != nil}.count)
            print("Rapid octave jumps",zip(song.notes,song.notes.dropFirst()).filter{abs($0.pitch-$1.pitch)>=12 && $1.start-$0.start<0.36}.count)
            let player=try AVAudioPlayer(data:song.isolatedPiano!)
            print("Stem duration",player.duration)
            print("First notes",song.notes.prefix(35).map{String(format:"%.2f ",$0.start)+$0.label})
            guard let r=song.exercise else {throw ImportError.bad("缺少适合起步的练习句")}
            let arranged=Fingering.arrange(song,tracks:[0],version:.line)
            precondition(arranged[r].map(\.pitch)==song.notes[r].map(\.pitch))
            precondition(arranged[r].map(\.pitch)==song.notes[r].map(\.pitch))
            precondition(zip(arranged,arranged.dropFirst()).allSatisfy{$0.end>$0.start && $0.end<=$1.start})
            print("Exercise",song.exerciseTime,arranged[r].map(\.finger))
            let old=try SongReader.read(url,modelURL:model)
            let referenceFile=dir.appendingPathComponent("comparison.mid")
            if !FileManager.default.fileExists(atPath:referenceFile.path) {
                try FileManager.default.copyItem(at:PracticeFiles.midi,to:referenceFile)
            }
            let ref=try MIDIReader.read(referenceFile)
            let benchmark=ref.notes.filter{[6,7].contains($0.track)}
            let referenceBytes=try referenceFile.resourceValues(forKeys:[.fileSizeKey]).fileSize ?? 0
            let alignment=song.notes[r].map{n in benchmark.filter{$0.pitch==n.pitch}.map{abs($0.start-n.start)}.min() ?? 99}
            print("MIDI reference bytes",referenceBytes,"first exercise offsets in ms",alignment.map{Int(($0*1000).rounded())})
            print("Reference only",benchmark.prefix(28).map{String(format:"%.2f ",$0.start)+$0.label})
            let voice=try SongReader.infer([Float](repeating:0,count:SongReader.lead*SongReader.hop)+stems.voice,modelURL:model,progress:{_ in true})
            let voiceTones=try SongReader.candidates(voice.0,voice.1).0
            let voiceRows=voiceTones.map{[Double($0.frame)*SongReader.seconds,Double($0.end)*SongReader.seconds,Double($0.pitch)]}
            try JSONEncoder().encode(voiceRows).write(to:dir.appendingPathComponent("voice.json"))
            let reference=benchmark.map{[$0.start,$0.end,Double($0.pitch),Double($0.velocity),Double($0.track)]}
            try JSONEncoder().encode(reference).write(to:dir.appendingPathComponent("reference.json"))
            for line in [old.notes.filter{$0.track==0},song.notes] {
                let matched=line.filter{n in benchmark.contains{abs(n.start-$0.start)<0.11 && n.pitch==$0.pitch}}
                let vocal=line.filter{n in voiceTones.contains{n.pitch==$0.pitch && abs(n.start-Double($0.frame)*SongReader.seconds)<0.095}}
                let suspect=vocal.filter{n in !matched.contains{$0.id==n.id}}
                print("count \(line.count) piano reference \(matched.count), vocal overlap \(vocal.count) of which unconfirmed \(suspect.count)")
                print("density",stride(from:0,to:225,by:10).map{i in line.filter{$0.start>=Double(i) && $0.start<Double(i+10)}.count})
                print("reference fit offsets",stride(from:-0.18,through:0.18,by:0.03).map{off in line.filter{n in benchmark.contains{abs(n.start-$0.start+off)<0.06 && n.pitch==$0.pitch}}.count})
            }
            // Negative control from the same recording, not a synthetic tone.
            // Run a voice-only clip through separation AGAIN from PCM.
            if CommandLine.arguments.contains("--check-song") {
            for start in [72,157] {
            let voiceOnly=dir.appendingPathComponent("voice-control-\(start).wav")
            let vocalClip=Array(stems.voice[(start*22050)..<((start+16)*22050)])
            let clip=PianoStems(piano:vocalClip,voice:[],other:[])
            try clip.audition().write(to:voiceOnly)
            var blind=try PianoStems.read(voiceOnly,worker:URL(fileURLWithPath:"Resources/Separate.py")){_ in true}
            blind.second=try PianoStems.secondPiano(voiceOnly,worker:URL(fileURLWithPath:"Resources/VerifyPiano.py")){_ in true}
            let baseline=try SongReader.read(voiceOnly,modelURL:model)
            print("Voice-only control raw",baseline.notes.count,"RMS",sqrt(vocalClip.reduce(Float.zero){$0+$1*$1}/Float(vocalClip.count)))
            var leaked=0
            do {
                let control=try PianoLine.extract(blind,url:voiceOnly,model:model,worker:worker)
                print("Voice-only control line",control.notes.map{($0.start,$0.label)})
                leaked=control.notes.count
            } catch ImportError.bad(let text) {
                guard text.hasPrefix("没有找到可信") || text.hasPrefix("没找到足够") else {throw ImportError.bad(text)}
                print("Voice-only control rejected",text)
            }
            guard leaked==0 else {throw ImportError.bad("人声对照组产生了错误音符")}
            }
            }
            for c in all where c.time<44.2 && c.time>43.3 {
                let match=benchmark.contains{$0.pitch==c.pitch && abs(c.time-$0.start)<0.11}
                let chosen=song.notes.contains{$0.pitch==c.pitch && abs(c.time-$0.start)<0.01}
                print(String(format:"%.2f",c.time),Keys.name(c.pitch),match ? "✓":"-",chosen ? "play":c.trusted ? "pool":"skip",[c.power,c.vocal,c.band,c.rise].map{Int($0)},[c.merit,c.voicePitch,c.attack].map{Int($0*100)})
            }
            let stats=all.map{c in
                [c.time,Double(c.pitch),Double(c.power),Double(c.vocal),Double(c.band),Double(c.rise),Double(c.voicePitch),Double(c.attack),Double(c.merit),Double(c.tone.salience),Double(c.tone.end)*SongReader.seconds,c.trusted ? 1.0:0.0]
            }
            try JSONEncoder().encode(stats).write(to:dir.appendingPathComponent("features.json"))
            let output=song.notes.map{n -> [Double] in
                var entry=[n.start,n.end,Double(n.pitch),Double(n.velocity)]
                entry.append(Double(n.reading?.bass ?? -1))
                entry.append(Double(n.reading?.harmony ?? -1))
                entry.append(n.reading?.check == true ? 1:0)
                entry.append(Double(n.reading?.heard ?? n.pitch))
                entry.append(n.reading?.source == .agreement ? 1:0)
                return entry
            }
            try JSONEncoder().encode(output).write(to:dir.appendingPathComponent("line.json"))
        } catch {print(error);exit(1)}
    }
}
