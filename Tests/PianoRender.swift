import AVFoundation

/// A controlled pass over a local score. Use the same touch, hand planner,
/// instrument, tempo, pedal, render quantum and warm-up for each engine.
@main enum PianoRender {
    static func main() throws {
        let args=CommandLine.arguments
        let root=URL(fileURLWithPath:args[1])
        guard let bank=PianoBank(rawValue:args[2]),let g=Grand.select(bank),g.bank==bank else {
            throw ImportError.bad("Requested sample bank unavailable")
        }
        let format=AVAudioFormat(commonFormat:.pcmFormatFloat32,sampleRate:44100,channels:2,interleaved:true)!
        let block=AVAudioPCMBuffer(pcmFormat:Grand.format,frameCapacity:4096)!
        let channels=block.floatChannelData!
        let plain=args[3]=="--unshaped"
        for (i,path) in args.dropFirst(plain ? 4:3).enumerated() {
            let score=try MIDIReader.read(URL(fileURLWithPath:path))
            let raw=Fingering.arrange(score,tracks:score.initialTracks,version:.playable)
            let motion=Motion(raw,simplify:true,pedalEvents:score.pedalEvents)
            let keys=motion.apply(raw)
            let pedal=PedalPlan.performance(keys,score:score,focus:score.initialTracks)
            let clock=PhraseClock(keys,score:score)
            let line:[Note]
            #if LEGACY
            line=keys
            #else
            line=plain ? keys:Voicing.perform(keys,score)
            #endif
            guard !keys.isEmpty,keys.count==line.count else {throw ImportError.bad("Empty comparison")}
            let events=Grand.sequence(line,plan:pedal,from:0,within:0..<score.duration,timing:clock)
            let attacks=events.filter{$0.id>=0 && $0.velocity>0}
            precondition(attacks.count==line.count)
            let index=Dictionary(uniqueKeysWithValues:attacks.map{(Int($0.id),$0)})
            let starts=Dictionary(uniqueKeysWithValues:score.notes.map{($0.id,$0.start)})
            let rows=zip(keys,line).map { pair -> [Double] in
                let (k,n)=pair
                precondition(k.start==n.start && k.pitch==n.pitch && k.end==n.end && starts[k.id]==n.start)
                let frame=Double(index[n.id]!.frame)/44100
                precondition(abs(clock.score(frame)-n.start)<0.00002)
                return [Double(n.id),Double(n.pitch),Double(n.track),n.left ? 1:0,n.start,frame,n.end,
                        clock.play(n.end),Double(k.velocity),Double(n.velocity),Double(n.connection),n.earlyLift]
            }
            let report:[String:Any]=["events":rows,"pedal":events.filter{$0.id<0}.map{[$0.frame,$0.velocity]},
                                     "melody":score.melodyTrack ?? -1,"duration":score.duration]
            let base=root.appendingPathComponent("take-\(i)")
            try JSONSerialization.data(withJSONObject:report).write(to:base.appendingPathExtension("json"))
            g.reset();ivoryRender(g.piano,channels[0],channels[1],4096)
            guard g.schedule(events,rate:1,automatic:true) else {throw ImportError.bad("Timeline rejected")}
            let file=try AVAudioFile(forWriting:base.appendingPathExtension("wav"),settings:format.settings)
            var left=Int(ceil((score.duration+2)*44100))
            while left>0 {
                let frames=min(4096,left)
                ivoryRender(g.piano,channels[0],channels[1],Int32(frames))
                block.frameLength=AVAudioFrameCount(frames)
                try file.write(from:block)
                left-=frames
            }
            print(i,bank.rawValue,score.duration,"s",line.count,"played",score.notes.count,"input",score.hasHarmony,"harmony",pedal.events.count,"pedal changes")
        }
    }
}
