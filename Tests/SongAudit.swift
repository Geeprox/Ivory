import Foundation

/// Run the same two separators, recognizers and teaching arrangement as
/// song import, without altering the user's song list or importing a score.
@main enum SongAudit {
    static func main() {
        setbuf(stdout,nil)
        let arguments=CommandLine.arguments
        guard arguments.count>=3 else {print("Usage: --songs file.flac ...");exit(2)}
        let work=URL(fileURLWithPath:arguments[1])
        var errors=0
        for (i,file) in arguments.dropFirst(2).enumerated() {
            let url=URL(fileURLWithPath:file)
            do {try analyze(url,work:work,index:i)}
            catch {print("ERROR",url.lastPathComponent,error);errors+=1}
        }
        if errors>0 {exit(1)}
    }
    static func analyze(_ url:URL,work:URL,index:Int)throws {
        let start=Date()
        let base=work.appendingPathComponent("song-\(index)")
        let report=base.appendingPathExtension("json")
        guard !FileManager.default.fileExists(atPath:report.path) else {
            throw ImportError.bad("该目录已存有上次的检测结果，请使用新的 IVORY_TASK。")
        }
        let model=work.appendingPathComponent("nmp.mlmodelc")
        func worker(_ name:String)->URL {URL(fileURLWithPath:"Resources/"+name+".py")}
        print("START",url.lastPathComponent)
        var last = -1
        func progress(_ v:Double)->Bool {
            let mark=Int(v*10)
            if mark>last {print(mark*10,"%",Int(Date().timeIntervalSince(start)),"s");last=mark}
            return true
        }
        var stems=try PianoStems.read(url,worker:worker("Separate")){progress(0.14*$0)}
        stems.second=try PianoStems.secondPiano(url,worker:worker("VerifyPiano")){progress(0.14+0.52*$0)}
        let length=Double(stems.voice.count)/22050
        // Isolated transient files for local spot checks. Never export stems.
        for (id,pcm) in [stems.piano,stems.voice,stems.other,stems.second].enumerated() {
            try pcm.withUnsafeBytes{try Data($0).write(to:base.appendingPathExtension("\(id).f32"))}
        }
        var candidates=[PianoLine.Candidate]()
        let score:Score
        do {
            score=try PianoLine.extract(stems,url:url,model:model,worker:worker("Transcribe"),inspect:{candidates=$0},progress:{progress(0.66+0.34*$0)})
        } catch ImportError.bad(let issue) where issue.hasPrefix("没有找到可信") || issue.hasPrefix("没找到足") {
            print("NO LINE",length,issue);return
        }
        let elapsed=Date().timeIntervalSince(start)
        let line=Fingering.arrange(score,tracks:score.initialTracks,version:.line)
        let cues=Cue.group(line)
        var phrases=Phrase.make(cues,start:score.exerciseTime)
        Phrase.reinforce(&phrases,cues:cues)
        let voice=try SongReader.infer([Float](repeating:0,count:SongReader.lead*SongReader.hop)+stems.voice,modelURL:model,progress:{_ in true})
        let vocal=(try? SongReader.candidates(voice.0,voice.1).0) ?? []
        var rows=[[String:Any]]()
        for n in line {
            let heard=n.reading?.heard ?? n.pitch
            let overlap=vocal.contains{$0.pitch==heard && abs(Double($0.frame)*SongReader.seconds-n.start)<0.095}
            let corroborated=candidates.contains{$0.pitch==heard && $0.trusted && abs($0.time-n.start)<0.095}
            rows.append(["start":n.start,"end":n.end,"pitch":n.pitch,"heard":heard,"finger":n.finger,
                "left":n.left,"velocity":n.velocity,"source":n.reading?.source.rawValue ?? "",
                "repeat":n.reading?.repeated ?? false,"vocal":overlap,"basic":corroborated])
        }
        let output:[String:Any]=["name":url.deletingPathExtension().lastPathComponent,
            "duration":length,"elapsed":elapsed,"tempo":score.tempos[0].bpm,"candidates":candidates.count,
            "skipped":score.skippedAttacks ?? 0,"notes":rows,"voiceCount":vocal.count,
            "phrases":phrases.map{[$0.span.lowerBound,$0.span.upperBound,$0.reinforced ? 1:0]},
            "exercise":score.exercise.map{Array($0)} ?? []]
        try JSONSerialization.data(withJSONObject:output,options:[.sortedKeys]).write(to:report)
        print("DONE",url.lastPathComponent,Int(length),"s, processing",Int(elapsed),"s, notes",line.count,
              "skipped",score.skippedAttacks ?? 0,"vocal coincidences",rows.filter{$0["vocal"] as? Bool==true}.count,
              "phrases",phrases.count,"reinforced",phrases.filter{$0.reinforced}.count)
        if let r=score.exercise {print("exercise",score.exerciseTime,line[r].map{($0.label,$0.finger)})}
        print("distribution",stride(from:0,to:length,by:10).map{t in line.filter{$0.start>=t && $0.start<t+10}.count})
    }
}
