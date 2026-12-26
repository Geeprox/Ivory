import AVFoundation

@main enum CoverTest {
    static let work=URL(fileURLWithPath:CommandLine.arguments[1])
    static func check(_ pass:Bool,_ message:String) throws {
        if !pass {throw ImportError.bad(message)}
    }
    static func main() {
        setbuf(stdout,nil)
        do {
            let studio=ProcessInfo.processInfo.environment["IVORY_STUDIO"]=="1"
            let compare=ProcessInfo.processInfo.environment["IVORY_SAME_TOUCH"]=="1"
            let b=ProcessInfo.processInfo.environment["IVORY_MODEL_B"]=="1"
            guard let g=Grand.select(b ? .modelB:studio ? .studio:compare ? .steinway:.automatic) else {throw ImportError.bad("No local piano samples")}
            try check(!b || g.bank == .modelB,"Expected bundled VCSL")
            try check(!compare || g.bank == .steinway,"Expected local Steinway")
            try check(ProcessInfo.processInfo.environment["IVORY_C5"] != "1" || g.bank == .salamander,"Expected bundled Yamaha C5")
            if compare || ProcessInfo.processInfo.environment["IVORY_C5"]=="1" {
                try check(PianistProfile.shared != nil,"Missing pianist profile")
            }
            try check(!studio || g.bank == .studio,"Expected internal source")
            print("Bank",g.bank.title,g.count)
            for path in CommandLine.arguments.dropFirst(2) {
                try render(URL(fileURLWithPath:path),g)
            }
        } catch {
            print("Failed:",error.localizedDescription)
            exit(1)
        }
    }
    static func render(_ url:URL,_ g:Grand) throws {
        let name=url.deletingPathExtension().lastPathComponent.components(separatedBy:" - ").last ?? "Ivory"
        let root=URL(fileURLWithPath:"Lessons",isDirectory:true)
        let start=Date()
        let score:Score
        let candidate=work.appendingPathComponent(name+"-旋律版.mid")
        let expression=ProcessInfo.processInfo.environment["IVORY_EXPRESSION"]=="1"
        if expression {
            score=try MIDIReader.read(url)
            try check(score.hasHarmony && (name.hasSuffix("-和声版") || name.hasSuffix("-校订版")),"Expected an existing harmony lesson")
        } else if ProcessInfo.processInfo.environment["IVORY_RENDER_AUDIT"]=="1" {
            var saved=try MIDIReader.read(candidate)
            let input=try AVAudioFile(forReading:url)
            saved.duration=max(saved.duration,Double(input.length)/input.processingFormat.sampleRate)
            score=saved
        } else {
            score=try CoverReader.read(url,worker:URL(fileURLWithPath:"Resources/Cover.py"),job:Progress(totalUnitCount:100)) {p in
                if p==0.25 || p==0.70 || p==0.96 {print(name,p,Date().timeIntervalSince(start))}
                return true
            }
        }
        let staging=ProcessInfo.processInfo.environment["IVORY_CHECK_ONLY"]=="1"
        let baseline=staging && ProcessInfo.processInfo.environment["IVORY_BASELINE"]=="1"
        let internalRender=staging && !baseline && ProcessInfo.processInfo.environment["IVORY_STUDIO"]=="1"
        let suffix=ProcessInfo.processInfo.environment["IVORY_SAME_TOUCH"]=="1" ? "-琴手版":"-演绎版"
        let title=expression ? String(name.dropLast(4))+(baseline ? "-基准":internalRender ? "-弦振版":suffix):name+"-"+score.arrangementName
        if baseline && FileManager.default.fileExists(atPath:work.appendingPathComponent(title+".json").path) {
            throw ImportError.bad("Choose a fresh task to stage a new baseline")
        }
        let dest=root.appendingPathComponent(title+".mid")
        let demo=root.appendingPathComponent(title+".mp3")
        let fm=FileManager.default
        let rendered=work.appendingPathComponent(title+".mp3")
        // Only refresh a preview produced by this locked task. Preserve
        // previous lessons and any locally edited or replaced files.
        let refresh=ProcessInfo.processInfo.environment["IVORY_REFRESH_PREVIEW"]=="1" &&
            fm.fileExists(atPath:rendered.path) && fm.contentsEqual(atPath:rendered.path,andPath:demo.path)
        if ProcessInfo.processInfo.environment["IVORY_REQUIRE_REFERENCE"]=="1" {
            try check(score.referenceName != nil,"No matching local reference")
        }
        try check(score.followsMelody,"Expected a melody-led arrangement")
        guard let bytes=score.coverMIDI else {throw ImportError.bad("Missing MIDI")}
        let mid=work.appendingPathComponent(title+".mid")
        try bytes.write(to:mid,options:.atomic)
        let reloaded=try MIDIReader.read(mid)
        try check(reloaded.isCover && reloaded.notes.count==score.notes.count && reloaded.canPhrase,"MIDI round trip")
        let main=Fingering.arrange(score,tracks:score.initialTracks,version:.line)
        let easy=Fingering.arrange(reloaded,tracks:score.initialTracks,version:.easy)
        let full=Fingering.arrange(score,tracks:score.initialTracks,version:.playable)
        let again=Fingering.arrange(reloaded,tracks:reloaded.initialTracks,version:.playable)
        try check(full.map(\.pitch)==again.map(\.pitch) && full.map(\.left)==again.map(\.left),"Inconsistent hands")
        try check(main.allSatisfy{$0.track==score.melodyTrack} && Cue.group(main).count==main.count && !main.isEmpty && !easy.isEmpty,"Melody must be monophonic")
        var held=[Note]()
        for n in reloaded.notes {
            held.removeAll{$0.end<=n.start+0.00001}
            try check(held.allSatisfy{p in
                if p.track==n.track {return p.pitch != n.pitch}
                return (p.track==score.melodyTrack ? p.pitch-n.pitch:n.pitch-p.pitch)>=5
            },"Conflicting hands at \(n.start)")
            held.append(n)
        }
        let path=Motion(full,simplify:true,pedalEvents:score.pedalEvents)
        let notes=path.apply(full)
        let timing=PhraseClock(notes,score:score)
        if score.referenceName != nil {
            let wanted=score.notes.filter{$0.track==score.melodyTrack}
            let performed=notes.filter{$0.track==score.melodyTrack}
            try check(wanted.count==performed.count && zip(wanted,performed).allSatisfy{abs($0.start-$1.start)<0.002 && $0.pitch==$1.pitch},"Changed right-hand entry in playback")
        }
        let cues=Cue.group(notes)
        let phrases=Phrase.make(cues,start:score.exerciseTime)
        try check(phrases.flatMap{Array($0.span)}==Array(cues.indices),"Incomplete practice phrases")
        try check(notes.allSatisfy{(1...5).contains($0.finger) && $0.start<$0.end},"Infeasible note")
        let plan=PedalPlan.performance(notes,score:score,focus:score.initialTracks)
        if score.hasHarmony {
            let top=Cue.group(notes.filter{!$0.left}).compactMap{$0.notes.max{$0.pitch<$1.pitch}}
            try check(top.map(\.id)==main.map(\.id),"Lost melody in full performance")
            let sizes=Cue.group(notes).map{$0.notes.count}
            print("HARMONY",title,"chords",sizes.filter{$0>=3}.count,"max",sizes.max() ?? 0,"pedal",plan.recorded,"omitted",path.omitted.count)
            try check(notes.count==score.notes.count && path.limitedNotes.isEmpty,"Unplayable reference")
            let original=Dictionary(uniqueKeysWithValues:score.notes.map{($0.id,$0)})
            try check(notes.allSatisfy{n in
                guard let src=original[n.id] else {return false}
                return src.pitch==n.pitch && abs(src.start-n.start)<0.002 && n.end<=src.end+0.001
            },"Changed pitch, attack or extended a rest")
            let leads=Set(top.map(\.id))
            if staging {
                let rows:[[String:Any]]=notes.map { n in
                    ["id":n.id,"pitch":n.pitch,"velocity":n.velocity,"start":n.start,
                     "end":n.end,"finger":n.finger,"left":n.left,"top":leads.contains(n.id),
                     "written":original[n.id]!.end,"sourceVelocity":original[n.id]!.velocity]
                }
                let stamps=notes.map{timing.play($0.start)}
                let data=try JSONSerialization.data(withJSONObject:["notes":rows,"pedal":plan.events.map(\.time),"performed":stamps])
                try data.write(to:work.appendingPathComponent(title+".json"),options:.atomic)
            }
            func range(_ keys:[Note])->String {
                let sorted=keys.filter{leads.contains($0.id)}.map(\.velocity).sorted()
                return "\(sorted[sorted.count/10])–\(sorted[sorted.count*9/10])"
            }
            print("Melody velocity P10–90",range(score.notes),"→",range(notes),"modified",notes.filter{original[$0.id]!.velocity != $0.velocity}.count)
        }
        let ranges=zip(cues,cues.dropFirst()).map{$1.time-$0.time}
        print(title,"duration",score.duration,"generated",score.notes.count,"played",notes.count,
              "left",notes.filter(\.left).count,"melody",main.count,"easy",easy.count,"phrases",phrases.count,
              "pedals",plan.events.filter(\.down).count,"limited",path.limitedNotes.count,
              "maxGap",ranges.max() ?? 0,"first/last",cues.first!.time,cues.last!.time)
        let events=Grand.sequence(notes,plan:plan,from:0,timing:timing)
        let attacks=Dictionary(uniqueKeysWithValues:events.filter{$0.id>=0 && $0.velocity>0}.map{(Int($0.id),Double($0.frame)/44100)})
        try check(notes.allSatisfy{abs(timing.score(attacks[$0.id] ?? -1)-$0.start)<0.000014},"Sample and display clocks disagree")
        let cc=events.filter{$0.id<0}
        try check(cc.count==plan.events.count && zip(cc,plan.events).allSatisfy{
            abs(timing.score(Double($0.frame)/44100)-$1.time)<0.000014 && ($0.velocity>0)==$1.down
        },"Pedal clock mismatch")
        print("Max performance offset ms",1000*notes.map{abs(timing.play($0.start)-$0.start)}.max()!)
        if score.hasHarmony {
            for (_,n) in notes.enumerated().filter({$0.offset%41==0}) {
                let t=n.start+min(0.070,(n.end-n.start)*0.5)
                let resume=Grand.sequence(notes,plan:plan,from:t,timing:timing)
                let frame=resume.first{$0.id==n.id && $0.velocity>0}
                try check(frame?.frame==0 && frame?.elapsed==Int32(((timing.play(t)-timing.play(n.start))*44100).rounded()),"Incorrect string age after seek")
                for speed in [0.5,1.0,1.25] {
                    let clock=StageClock(origin:t,host:1,speed:speed,limit:score.duration,timing:timing)
                    let end=1+(timing.play(n.end)-timing.play(t))/speed
                    try check(abs(clock.score(end)-n.end)<0.000001,"Variable speed hand release")
                }
            }
        }
        try check(events.filter{$0.id>=0 && $0.velocity>0}.count==notes.count,"Scheduled note count")
        let wav=work.appendingPathComponent(title+".wav")
        let mp3=work.appendingPathComponent(title+".mp3")
        let disk=AVAudioFormat(commonFormat:.pcmFormatFloat32,sampleRate:44100,channels:2,interleaved:true)!
        var output:AVAudioFile?
        g.reset()
        var pos=0,peak:Float=0
        let buffer=AVAudioPCMBuffer(pcmFormat:Grand.format,frameCapacity:32768)!
        let l=buffer.floatChannelData![0],r=buffer.floatChannelData![1]
        func fill(_ end:Int) throws {
            while end>pos {
                let size=min(32768,end-pos)
                buffer.frameLength=AVAudioFrameCount(size)
                ivoryRender(g.piano,l,r,Int32(size))
                for i in 0..<size {peak=max(peak,abs(l[i]),abs(r[i]))}
                try output!.write(from:buffer)
                pos+=size
            }
        }
        if staging && expression {
            let melody=Set(main.map(\.id))
            let solo=Grand.sequence(notes.filter{melody.contains($0.id)},plan:plan,from:0,timing:timing)
            output=try AVAudioFile(forWriting:work.appendingPathComponent(title+"-solo.wav"),settings:disk.settings)
            try check(g.schedule(solo,rate:1,automatic:true),"Missing melody")
            try fill(Int((score.duration+1.5)*44100))
            output=nil
            g.reset()
            pos=0;peak=0
        }
        output=try AVAudioFile(forWriting:wav,settings:disk.settings)
        try check(g.schedule(events,rate:1,automatic:true),"Missing audio sequence")
        try fill(Int((score.duration+1.5)*44100))
        output=nil
        try check(peak>0.001 && peak.isFinite,"Silent preview")
        let ff=Process()
        ff.executableURL=URL(fileURLWithPath:"/opt/homebrew/bin/ffmpeg")
        ff.arguments=["-v","error","-y","-i",wav.path,"-af","volume=\(0.91/peak)","-b:a","192k","-metadata","title="+title,mp3.path]
        try ff.run();ff.waitUntilExit()
        try check(ff.terminationStatus==0,"Audio encode failed")
        let player=try AVAudioPlayer(contentsOf:mp3)
        try check(abs(player.duration-score.duration-1.5)<0.3,"Truncated audio")
        if ProcessInfo.processInfo.environment["IVORY_CHECK_ONLY"]=="1" {
            print("Staged for validation",title)
        } else if expression {
            if refresh {try Data(contentsOf:mp3).write(to:demo,options:.atomic)}
            else if !fm.fileExists(atPath:demo.path) {try fm.copyItem(at:mp3,to:demo)}
            try check(fm.contentsEqual(atPath:mp3.path,andPath:demo.path),"Existing preview retained, please compare staged version")
        } else if !fm.fileExists(atPath:dest.path) && !fm.fileExists(atPath:demo.path) {
            try fm.copyItem(at:mid,to:dest);try fm.copyItem(at:mp3,to:demo)
            try check(fm.contentsEqual(atPath:mid.path,andPath:dest.path) && fm.contentsEqual(atPath:mp3.path,andPath:demo.path),"Copy failed")
        } else if refresh {
            try check(fm.contentsEqual(atPath:mid.path,andPath:dest.path),"The score changed")
            try Data(contentsOf:mp3).write(to:demo,options:.atomic)
            try check(fm.contentsEqual(atPath:mp3.path,andPath:demo.path),"Refresh failed")
        } else {print("Existing lesson retained. New output is in the test directory only.")}
        print(title,"verified",player.duration,"elapsed",Date().timeIntervalSince(start))
    }
}
