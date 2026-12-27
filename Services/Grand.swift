import AVFoundation

enum PianoBank:String,CaseIterable {
    case automatic,salamander,modelB,steinway,garage,studio,system
    static let b=c5.deletingLastPathComponent().appendingPathComponent("ModelB",isDirectory:true)
    static let c5:URL = {
        if Bundle.main.bundleURL.pathExtension=="app" {
            return Bundle.main.bundleURL.appendingPathComponent("Contents/Resources/Salamander")
        }
        return URL(fileURLWithPath:"Resources/Salamander",isDirectory:true)
    }()
    static let wav=URL(fileURLWithPath:"/Library/Application Support/GarageBand/Instrument Library/Sampler/Sampler Files/Grand Piano")
    static let logic=URL(fileURLWithPath:"/Library/Application Support/Logic")
    static let exs=logic.appendingPathComponent("Sampler Instruments/01 Acoustic Pianos/Steinway Grand Piano 2.exs")
    static let caf=logic.appendingPathComponent("EXS Factory Samples/01 Acoustic Pianos/Steinway Piano_consolidated.caf")
    var title:String {
        switch self {
        case .automatic:return "自动选择"
        case .salamander:return "Yamaha C5 · Salamander"
        case .modelB:return "Steinway Model B · VCSL"
        case .steinway:return "Steinway Grand Piano 2"
        case .garage:return "GarageBand Grand Piano"
        case .studio:return "Ivory · 弦振钢琴"
        case .system:return "系统 GM · 大钢琴"
        }
    }
    var available:Bool {
        let fm=FileManager.default
        switch self {
        case .automatic,.studio:return true
        case .salamander:return fm.isReadableFile(atPath:Self.c5.appendingPathComponent("SHA256.json").path)
        case .modelB:return fm.isReadableFile(atPath:Self.b.appendingPathComponent("SHA256.json").path)
        case .steinway:return fm.isReadableFile(atPath:Self.exs.path) && fm.isReadableFile(atPath:Self.caf.path)
        case .garage:return fm.isReadableFile(atPath:Self.wav.path)
        case .system:return fm.isReadableFile(atPath:Instrument.bank.path)
        }
    }
    var detail:String {
        switch self {
        case .automatic:return "优先使用可用的钢琴采样，缺少采样时使用弦振钢琴。"
        case .salamander:return "内置实录 · 16 层力度 · 立体声"
        case .modelB:return "内置实录 · 3 层力度 · 踏板踩下与松开分别采样"
        case .steinway:return "来自本机 Logic 音色库，含独立踏板采样。"
        case .garage:return "来自本机 GarageBand 音色库。"
        case .studio:return "内置琴弦合成，支持半踏与共鸣，无需安装音色库。"
        case .system:return "使用 macOS 的通用 MIDI 音色，按谱面节拍播放。"
        }
    }
}

extension IvoryStep {
    init(frame:Int32,id:Int32,pitch:Int32,velocity:Int32) {
        self.init(frame:frame,id:id,pitch:pitch,velocity:velocity,elapsed:0,keyReleased:0,attackPedal:0,connection:0,returnFrames:0)
    }
}

/// Only the C5 and VCSL recordings travel with Ivory. Apple banks stay on the host.
final class Grand {
    static let format=AVAudioFormat(standardFormatWithSampleRate:44100,channels:2)!
    let piano:OpaquePointer
    let bank:PianoBank
    private(set) var count=0
    private(set) var pedalSamples=0
    static func select(_ preferred:PianoBank,reusing current:Grand?=nil)->Grand? {
        if preferred == .system && preferred.available {return nil}
        let order:[PianoBank]=[.salamander,.modelB,.steinway,.garage,.studio]
        let candidates=preferred == .automatic ? order:[preferred]+order.filter{$0 != preferred}
        for option in candidates where option.available {
            if let current,current.bank==option {return current}
            if let loaded=Grand(bank:option) {return loaded}
        }
        return nil
    }
    private init?(bank requested:PianoBank) {
        let folder=PianoBank.wav
        let files=requested == .garage ?
            ((try? FileManager.default.contentsOfDirectory(at:folder,includingPropertiesForKeys:nil)) ?? []):[]
        let hasWav=files.filter{$0.pathExtension.lowercased()=="wav"}.count>=50
        bank=requested
        guard let handle=ivoryCreate() else {return nil}
        piano=handle
        // All Ivory banks include the soundboard, sympathetic strings and key returns.
        // Only offline measurements bypass them to isolate the raw samples.
        ivoryAcoustics(handle,1)
        if bank == .salamander || bank == .modelB {
            guard loadBundled() else {return nil}
            ivoryPrepare(handle,bank == .salamander ? 440.8:439.5)
            return
        }
        if bank == .studio {
            count=Int(ivoryBuildStrings(handle))
            guard count==90 else {return nil}
            return
        }
        if bank == .steinway {
            guard loadSteinway() else {return nil}
            // Measured on this exact consolidated layout. Keep its stretch
            // but use the same concert A as the sympathetic strings.
            ivoryPrepare(handle,442)
            return
        }
        guard bank == .garage,hasWav else {return nil}
        for url in files.sorted(by:{$0.path<$1.path}) where url.pathExtension.lowercased()=="wav" {
            let name=url.deletingPathExtension().lastPathComponent.lowercased()
            guard let root=Int32(name.prefix(3)), (0...127).contains(root),
                  let suffix=name.split(separator:"_").last,["s","m","mf","h"].contains(suffix) else {continue}
            let layer:Int32=suffix=="s" ? 0:(suffix=="h" ? 2:1)
            let ped=name.contains("_ped_")
            autoreleasepool {
                guard let file=try? AVAudioFile(forReading:url,commonFormat:.pcmFormatInt16,interleaved:true),
                      file.processingFormat.sampleRate==44100,file.processingFormat.channelCount==2,
                      file.length>0,file.length<44100*60,
                      let buffer=AVAudioPCMBuffer(pcmFormat:file.processingFormat,frameCapacity:AVAudioFrameCount(file.length)),
                      (try? file.read(into:buffer)) != nil,
                      let data=buffer.audioBufferList.pointee.mBuffers.mData else {return}
                if ivorySample(handle,root,layer,ped ? 1:0,data.assumingMemoryBound(to:Int16.self),Int32(buffer.frameLength))==1 {
                    count+=1
                    if ped {pedalSamples+=1}
                }
            }
        }
        guard count>=50 else {return nil}
        ivoryPrepare(handle,440)
    }
    private final class Take {
        let url:URL,root:Int,layer:Int,pedal:Int
        var pcm:AVAudioPCMBuffer?
        init(_ url:URL,root:Int,layer:Int,pedal:Int) {
            self.url=url;self.root=root;self.layer=layer;self.pedal=pedal
        }
        func decode() {
            guard let file=try? AVAudioFile(forReading:url,commonFormat:.pcmFormatInt16,interleaved:true),
                  file.processingFormat.sampleRate==44100,file.processingFormat.channelCount==2,
                  (22050...485100).contains(file.length),
                  let buffer=AVAudioPCMBuffer(pcmFormat:file.processingFormat,frameCapacity:AVAudioFrameCount(file.length)),
                  (try? file.read(into:buffer)) != nil,Int64(buffer.frameLength)==file.length else {return}
            pcm=buffer
        }
    }
    private func loadBundled()->Bool {
        let b=bank == .modelB
        let roots=b ? stride(from:22,through:104,by:2):stride(from:21,through:108,by:3)
        var takes=[Take]()
        for pedal in 0...(b ? 1:0) {
            for root in roots {
                for layer in 1...(b ? 3:16) {
                    let url=b ? PianoBank.b.appendingPathComponent("\(root)-\(layer)-\(pedal).flac"):
                                PianoBank.c5.appendingPathComponent("\(root)-\(layer).flac")
                    takes.append(Take(url,root:root,layer:layer-1,pedal:pedal))
                }
            }
        }
        let width=min(4,max(1,ProcessInfo.processInfo.activeProcessorCount/2))
        for start in stride(from:0,to:takes.count,by:width) {
            let batch=takes[start...].prefix(width)
            DispatchQueue.concurrentPerform(iterations:batch.count) { offset in
                autoreleasepool {batch[start+offset].decode()}
            }
            for take in batch {
                guard let buffer=take.pcm,let pcm=buffer.audioBufferList.pointee.mBuffers.mData,
                      ivorySample(piano,Int32(take.root),Int32(take.layer),Int32(take.pedal),
                                  pcm.assumingMemoryBound(to:Int16.self),Int32(buffer.frameLength))==1 else {return false}
                take.pcm=nil
                count+=1
                pedalSamples+=take.pedal
            }
        }
        return b ? count==252 && pedalSamples==126:count==480
    }
    // Apple's consolidated Steinway has separate attacks per dynamic
    // and one shared decay per key. Only accept the layout used by this bank.
    private func loadSteinway()->Bool {
        let exs=PianoBank.exs,caf=PianoBank.caf
        guard let map=try? Data(contentsOf:exs),map.count==52756,
              map.range(of:Data("Steinway Piano_consolidated.caf".utf8)) != nil,
              let file=try? AVAudioFile(forReading:caf,commonFormat:.pcmFormatInt16,interleaved:true),
              file.processingFormat.sampleRate==44100,file.processingFormat.channelCount==2,
              file.length==45988864 else {return false}
        func value(_ index:Int)->Int {
            Int(UInt32(littleEndian:map.withUnsafeBytes{$0.loadUnaligned(fromByteOffset:index,as:UInt32.self)}))
        }
        // Four distinct dry takes, three with pedal. Group 19 duplicates 18.
        var coverage=[Set<Int>](repeating:[],count:7)
        for index in 0..<224 {
            let zone=124+index*212
            guard value(zone)==0x41000101,value(zone+4)==128,value(zone+8)==index,
                  value(zone+16)==0x534F4254 else {return false}
            let group=value(zone+172)
            guard group<=18 else {continue}
            let layer=group>=16 ? group-16:group/4
            let root=Int(map[zone+85]),pedal=group>=16
            guard value(zone+96)<value(zone+100),value(zone+200)<=value(zone+204) else {return false}
            let head=value(zone+96)..<value(zone+100)
            let tail=value(zone+200)..<(value(zone+204)+1)
            guard (21...108).contains(root),head.upperBound<=file.length,tail.upperBound<=file.length,
                  !head.isEmpty,!tail.isEmpty,head.count+tail.count<=44100*60,
                  coverage[layer+(pedal ? 4:0)].insert(root).inserted else {return false}
            let ok=autoreleasepool { ()->Bool in
                let frames=head.count+tail.count
                guard let buffer=AVAudioPCMBuffer(pcmFormat:file.processingFormat,
                                                   frameCapacity:AVAudioFrameCount(max(head.count,tail.count))) else {return false}
                var pcm=[Int16](repeating:0,count:frames*2)
                return pcm.withUnsafeMutableBufferPointer { output in
                    guard let target=output.baseAddress else {return false}
                    var pos=0
                    for span in [head,tail] {
                        file.framePosition=AVAudioFramePosition(span.lowerBound)
                        guard (try? file.read(into:buffer,frameCount:AVAudioFrameCount(span.count))) != nil,
                              Int(buffer.frameLength)==span.count,
                              let samples=buffer.audioBufferList.pointee.mBuffers.mData else {return false}
                        target.advanced(by:pos).update(from:samples.assumingMemoryBound(to:Int16.self),count:span.count*2)
                        pos+=span.count*2
                    }
                    return ivorySample(piano,Int32(root),Int32(layer),pedal ? 1:0,target,Int32(frames))==1
                }
            }
            guard ok else {return false}
            count+=1
            if pedal {pedalSamples+=1}
        }
        return count==198 && pedalSamples==78
    }
    deinit {ivoryDestroy(piano)}
    func source()->AVAudioSourceNode {
        AVAudioSourceNode(format:Self.format){[self] _,_,frames,list in
            let buffers=UnsafeMutableAudioBufferListPointer(list)
            guard buffers.count==2,let left=buffers[0].mData,let right=buffers[1].mData else {return kAudio_ParamError}
            ivoryRender(piano,left.assumingMemoryBound(to:Float.self),right.assumingMemoryBound(to:Float.self),Int32(frames))
            return noErr
        }
    }
    func play(_ id:Int,_ key:Int,_ velocity:Int) {
        if velocity>0 {ivoryStrike(piano,Int32(id),Int32(key),Int32(min(127,velocity)))}
        else {ivoryLift(piano,Int32(id))}
    }
    func pedal(_ level:Int){ivoryDamper(piano,Int32(min(127,max(0,level))))}
    func reset(){ivoryReset(piano)}
}
