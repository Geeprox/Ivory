import AVFoundation

/// A controlled pass over a local score. Use the same touch, hand planner,
/// instrument, tempo, pedal, render quantum and warm-up for each engine.
@main enum PianoRender {
    // Stream isolated voices through the production sampler and damper.
    // Bypass only the shared soundboard, key returns and sympathetic strings.
    // This measures the actual layer interpolation and keyboard transposition.
    static func decay(_ g:Grand,_ velocities:[Int])throws {
        let frames=44100*3
        var left=[Float](repeating:0,count:frames),right=left
        ivoryAcoustics(g.piano,0)
        for pitch in 21...108 {
            for velocity in velocities {
                for depth in [-1,127,0,40] {
                    g.reset()
                    ivoryRender(g.piano,&left,&right,4096)
                    if depth==127 {g.pedal(depth)}
                    g.play(1,pitch,velocity)
                    let split=22050
                    ivoryRender(g.piano,&left,&right,Int32(split))
                    if depth>=0 {
                        if depth==40 {g.pedal(depth)}
                        g.play(1,pitch,0)
                    }
                    left.withUnsafeMutableBufferPointer { l in
                        right.withUnsafeMutableBufferPointer { r in
                            ivoryRender(g.piano,l.baseAddress!+split,r.baseAddress!+split,Int32(frames-split))
                        }
                    }
                    for channel in [left,right] {
                        try channel.withUnsafeBytes { try FileHandle.standardOutput.write(contentsOf:Data($0)) }
                    }
                }
            }
        }
    }
    static func main() throws {
        let args=CommandLine.arguments
        let root=URL(fileURLWithPath:args[1])
        #if POP_V1
        precondition(PopTouch.shared?.version==1,"Missing baseline model")
        #elseif POP_CURRENT
        precondition(PopTouch.shared?.version==2,"Missing contextual model")
        #endif
        guard let bank=PianoBank(rawValue:args[2]) else {throw ImportError.bad("Unknown sample bank")}
        func instrument() throws -> Grand {
            guard let g=Grand.select(bank),g.bank==bank else {
                throw ImportError.bad("Requested sample bank unavailable")
            }
            return g
        }
        if args[3]=="--decay" {
            let velocities=args.dropFirst(4).compactMap{Int($0)}
            precondition(!velocities.isEmpty && velocities.allSatisfy{(1...127).contains($0)})
            try decay(instrument(),velocities)
            return
        }
        let format=AVAudioFormat(commonFormat:.pcmFormatFloat32,sampleRate:44100,channels:2,interleaved:true)!
        let block=AVAudioPCMBuffer(pcmFormat:Grand.format,frameCapacity:4096)!
        let channels=block.floatChannelData!
        let plain=args[3]=="--unshaped",reference=args[3]=="--piano-track"
        let right=args[3]=="--right-hand"
        for (i,path) in args.dropFirst(plain || reference || right ? 4:3).enumerated() {
            // A reset leaves the action noise generator at its current
            // position. A pedal movement in one piece must not change the
            // next piece's reference, even on older piano builds.
            let g=try instrument()
            let score:Score,keys:[Note],pedal:PedalPlan,clock:PhraseClock,voiced:[Note]
            if reference {
                // Listening reference only. Keep the original piano part's
                // velocity, note lengths, tempo and supplied CC64 events.
                let source=FileHandle.standardInput
                let header=source.readData(ofLength:4)
                let size=header.reduce(0){$0*256+Int($1)}
                guard header.count==4,(15...2_000_000).contains(size) else {throw ImportError.bad("Missing input")}
                score=try MIDIReader.decode(source.readData(ofLength:size),title:"")
                guard let track=score.tracks.first(where:{$0.sourceName=="PIANO"}) else {
                    throw ImportError.bad("No independent piano track")
                }
                keys=score.notes.filter{$0.track==track.id}
                let events=score.pedalEvents.filter{$0.track==track.id}
                pedal=events.isEmpty ? PedalPlan():PedalPlan.make(keys,events:events,focus:[track.id],
                    duration:score.duration,bpm:score.tempos[0].bpm)
                clock=PhraseClock()
                voiced=keys
            } else {
                score=try MIDIReader.read(URL(fileURLWithPath:path))
                let raw=Fingering.arrange(score,tracks:score.initialTracks,version:.playable)
                keys=Motion(raw,simplify:true,pedalEvents:score.pedalEvents).apply(raw)
                pedal=PedalPlan.performance(keys,score:score,focus:score.initialTracks)
                #if POP_CURRENT
                let take=Voicing.plan(keys,score,pedal:pedal)
                clock=PhraseClock(keys,score:score,contour:take.contour)
                voiced=plain ? keys:take.notes
                #else
                clock=PhraseClock(keys,score:score)
                #if LEGACY
                voiced=keys
                #else
                voiced=plain ? keys:Voicing.perform(keys,score)
                #endif
                #endif
            }
            // Isolate the hand only after the complete plan. Keep the
            // original pedal, balance and clock of the two-hand take.
            let line=right ? voiced.filter{!$0.left}:voiced
            let sourceKeys=right ? keys.filter{!$0.left}:keys
            guard !line.isEmpty,sourceKeys.count==line.count else {throw ImportError.bad("Empty comparison")}
            let events=Grand.sequence(line,plan:pedal,from:0,within:0..<score.duration,timing:clock)
            let attacks=events.filter{$0.id>=0 && $0.velocity>0}
            precondition(attacks.count==line.count)
            let index=Dictionary(uniqueKeysWithValues:attacks.map{(Int($0.id),$0)})
            let starts=Dictionary(uniqueKeysWithValues:score.notes.map{($0.id,$0.start)})
            let rows=zip(sourceKeys,line).map { pair -> [Double] in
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
            let started=ProcessInfo.processInfo.systemUptime
            guard g.schedule(events,rate:1,automatic:true) else {throw ImportError.bad("Timeline rejected")}
            print("Schedule ms", (ProcessInfo.processInfo.systemUptime-started)*1000)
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
