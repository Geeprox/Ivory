import AVFoundation

/// Synth data is private to one serial queue, including graph mutation during import.
final class PianoAudio {
    private let queue=DispatchQueue(label:"studio.dailybits.Ivory.sound",qos:.userInteractive)
    private lazy var engine=AVAudioEngine()
    private lazy var room=AVAudioUnitReverb()
    private var connected=false
    private var samplers=[Instrument:AVAudioUnitSampler]()
    private var names=[Instrument:String]()
    private var channels=[Int:Instrument]()
    private var ringing=[Int:Note]()
    private var volume:Float=0.8
    private var roomMix:Float=14
    private var live:Set<Int>=[]
    private var grand:Grand?
    private var stringsNode:AVAudioSourceNode?
    private var onGrand=Set<Int>(),fallback=Set<Int>()
    private lazy var music=AVAudioMixerNode()
    // Querying the default audio device can wait on a HAL driver. Even
    // mainMixerNode connects the output unit. Never do this at view init.
    private func connect() {
        dispatchPrecondition(condition:.onQueue(queue))
        guard !connected else {return}
        engine.attach(music)
        engine.attach(room)
        room.loadFactoryPreset(.mediumHall)
        room.wetDryMix=roomMix
        engine.connect(music,to:room,format:nil)
        engine.connect(room,to:engine.mainMixerNode,format:nil)
        engine.mainMixerNode.outputVolume=volume
        connected=true
    }
    func configure(_ score:Score,bank:PianoBank = .automatic,completion:@escaping ([Int:String],String?,Bool,PianoBank?)->Void) {
        queue.async { [self] in
            connect()
            stopAll()
            let next=Grand.select(bank,reusing:grand)
            var requested=Set(score.tracks.map(\.instrument)).union([.piano])
            if next != nil {requested.remove(.piano)}
            if next !== grand || Set(samplers.keys) != requested {engine.stop()}
            if next !== grand {
                if let node=stringsNode {engine.detach(node);stringsNode=nil}
                grand=next
                if let next {
                    let node=next.source()
                    engine.attach(node)
                    engine.connect(node,to:music,format:Grand.format)
                    stringsNode=node
                }
            }
            for key in Array(samplers.keys) where !requested.contains(key) {
                if let synth=samplers.removeValue(forKey:key) {engine.detach(synth)}
                names.removeValue(forKey:key)
            }
            if let grand {names[.piano]=grand.bank.title}
            var problem:String?
            for key in requested where samplers[key]==nil {
                let synth=AVAudioUnitSampler()
                do {
                    engine.attach(synth)
                    engine.connect(synth,to:music,format:nil)
                    if key == .piano {
                        _=try Instrument.gm(0,false).load(synth)
                        names[key]=PianoBank.system.title
                    } else {names[key]=try key.load(synth)}
                    samplers[key]=synth
                    synth.volume = key == .piano ? 0.79:0.56
                } catch {engine.detach(synth);problem="有音色未载入，使用钢琴替代。"}
            }
            channels=Dictionary(uniqueKeysWithValues:score.tracks.map{($0.id,$0.instrument)})
            let actual:PianoBank?=grand?.bank ?? (samplers[.piano] != nil ? PianoBank.system:nil)
            if let actual,bank != .automatic,bank != actual {problem="所选音源不可用，已改用"+actual.title+"。"}
            if actual==nil {problem="未能载入钢琴音源，请切换音源后重试。"}
            else if !engine.isRunning {do {try engine.start()} catch {problem="无法启动音频输出。请检查声音设备并重新打开乐曲。"}}
            let labels=channels.mapValues{names[$0] ?? "替代音色"}
            let error=problem,running=engine.isRunning
            DispatchQueue.main.async{completion(labels,error,running,actual)}
        }
    }
    func set(volume:Float,ambience:Float) {
        queue.async { [self] in
            self.volume=volume;roomMix=ambience
            if connected {
                engine.mainMixerNode.outputVolume=volume
                room.wetDryMix=ambience
            }
        }
    }
    private func sampler(_ note:Note)->AVAudioUnitSampler? {samplers[channels[note.track] ?? .piano] ?? samplers[.piano]}
    private func off(_ note:Note) {
        if onGrand.remove(note.id) != nil {grand?.play(note.id,note.pitch,0);return}
        (fallback.remove(note.id) != nil ? samplers[.piano]:sampler(note))?.stopNote(UInt8(note.pitch),onChannel:UInt8(note.track%15))
    }
    private func stopAll(tail:Bool=false) {
        if let grand {ivoryEnd(grand.piano)}
        for n in ringing.values {off(n)}
        ringing.removeAll()
        for n in live {
            if let grand {grand.play(-1-n,n,0)}
            else {samplers[.piano]?.stopNote(UInt8(n),onChannel:15)}
        }
        live.removeAll()
        if !tail {grand?.reset()}
        setDamper(0)
    }
    private func setDamper(_ value:Int) {
        grand?.pedal(value)
        if let piano=samplers[.piano] {
            for channel in 0..<16 {piano.sendController(64,withValue:UInt8(clamping:value),onChannel:UInt8(channel))}
        }
    }
    func pedal(_ level:Int) {
        queue.async{[self] in setDamper(level)}
    }
    func click(accent:Bool) {
        queue.async { [self] in
            if let grand {ivoryClick(grand.piano,accent ? 1:0)}
        }
    }
    func silence(tail:Bool=false){queue.async{[self] in stopAll(tail:tail)}}
    // Enqueue only self-contained piano demonstrations. Wait mode, live
    // input, other instruments and fallback samplers remain interactive.
    func sequence(_ notes:[Note],plan:PedalPlan,start:Double,rate:Double,automatic:Bool,within interval:Range<Double>,timing:PhraseClock)->Bool {
        let events=Grand.sequence(notes,plan:plan,from:start,within:interval,timing:timing)
        return schedule(events,rate:rate,automatic:automatic)
    }
    func schedule(_ events:[IvoryStep],rate:Double,automatic:Bool)->Bool {
        return queue.sync {
            guard let grand,connected else {return false}
            return engine.isRunning && grand.schedule(events,rate:rate,automatic:automatic)
        }
    }
    func speed(_ rate:Double) {
        queue.async { [self] in if let grand {ivorySpeed(grand.piano,rate)} }
    }
    func retime(_ events:[IvoryStep],rate:Double)->Bool {
        guard !events.isEmpty,events.count<=16384 else {return false}
        return queue.sync { [self] in
            guard let grand,connected,engine.isRunning else {return false}
            return ivoryRetime(grand.piano,events,Int32(events.count),rate)==1
        }
    }
    func automatic(_ flag:Bool) {
        queue.async { [self] in if let grand {ivoryAutomatic(grand.piano,flag ? 1:0)} }
    }
    func advance(_ notes:[Note], stop:[Int],focus:Set<Int>,backing:Double,pianoFocus:Bool=false) {
        guard !notes.isEmpty || !stop.isEmpty else {return}
        queue.async { [self] in
            guard connected else {return}
            if !engine.isRunning {try? engine.start()}
            for id in stop {
                if let n=ringing.removeValue(forKey:id) {off(n)}
            }
            for n in notes {
                let gain = focus.contains(n.track) ? 1.0:backing
                if gain<=0 {continue}
                for (id,old) in ringing where old.pitch==n.pitch && old.track==n.track {
                    off(old);ringing.removeValue(forKey:id)
                }
                let velocity=UInt8(clamping:max(1,min(127,Int(Double(n.velocity)*sqrt(gain)))))
                let asPiano=pianoFocus && focus.contains(n.track)
                if let grand, asPiano || channels[n.track] == .piano || sampler(n)==nil {
                    grand.play(n.id,n.pitch,Int(velocity));onGrand.insert(n.id)
                } else if asPiano,let synth=samplers[.piano] {
                    synth.startNote(UInt8(n.pitch),withVelocity:velocity,onChannel:UInt8(n.track%15))
                    fallback.insert(n.id)
                } else {sampler(n)?.startNote(UInt8(n.pitch),withVelocity:velocity,onChannel:UInt8(n.track%15))}
                ringing[n.id]=n
            }
        }
    }
    func play(_ key:Int,velocity:Int) {
        queue.async { [self] in
            guard connected else {return}
            if !engine.isRunning {try? engine.start()}
            if let grand {
                if velocity>0 {live.insert(key)} else {live.remove(key)}
                grand.play(-1-key,key,velocity);return
            }
            guard let synth=samplers[.piano] else {return}
            if velocity>0 {live.insert(key);synth.startNote(UInt8(key),withVelocity:UInt8(velocity),onChannel:15)}
            else {live.remove(key);synth.stopNote(UInt8(key),onChannel:15)}
        }
    }
}
