import AVFoundation
import CoreML
import Foundation

/// The bundled transcription model supplies pitch and attack probabilities only.
/// Segmentation, beat estimation, voice leading and piano reduction run locally.
enum SongReader {
    static var nightURL:URL {
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Music/GarageBand/夜的第七章-节奏低频精修/夜的第七章-纯伴奏.m4a")
    }
    static let formats=["mp3","m4a","wav","aiff","aif","flac","caf","aac"]
    static let hz=22050, hop=256, width=88, lead=15
    static let seconds=Double(hop)/Double(hz)
    static func audio(_ url:URL) -> Bool {formats.contains(url.pathExtension.lowercased())}
    private static func mono(_ file:AVAudioFile,progress:(Double)->Bool) throws -> [Float] {
        let rate=file.processingFormat.sampleRate
        guard rate>0,file.length>0,let target=AVAudioFormat(standardFormatWithSampleRate:Double(hz),channels:1),
              let converter=AVAudioConverter(from:file.processingFormat,to:target),
              let input=AVAudioPCMBuffer(pcmFormat:file.processingFormat,frameCapacity:32768),
              let output=AVAudioPCMBuffer(pcmFormat:target,frameCapacity:16384) else {throw ImportError.bad("无法解码这首歌。请选择本地无保护的音频文件。")}
        var samples=[Float](repeating:0,count:lead*hop)
        var issue:NSError?,readError:Error?
        let length=file.length
        var remaining=length
        while true {
            guard progress(0.08*(1-Double(remaining)/Double(length))) else {throw CancellationError()}
            let status=converter.convert(to:output,error:&issue){count,flag in
                do {
                    guard remaining>0 else {flag.pointee = .endOfStream;return nil}
                    try file.read(into:input,frameCount:UInt32(min(remaining,Int64(min(input.frameCapacity,count)))))
                    remaining-=Int64(input.frameLength)
                    if input.frameLength>0 {flag.pointee = .haveData;return input}
                } catch {readError=error}
                flag.pointee = .endOfStream;return nil
            }
            if let err=readError ?? issue {throw err}
            if output.frameLength>0 {
                samples.append(contentsOf:UnsafeBufferPointer(start:output.floatChannelData![0],count:Int(output.frameLength)))
            }
            if status == .endOfStream || status == .error || output.frameLength==0 {break}
        }
        return samples
    }
    static func read(_ url:URL, modelURL:URL?=Bundle.main.url(forResource:"nmp",withExtension:"mlmodelc"),
                     progress:(Double)->Bool={_ in true}) throws -> Score {
        guard let modelURL else {throw ImportError.bad("找不到音频识别模型。")}
        let file=try AVAudioFile(forReading:url)
        guard progress(0) else {throw CancellationError()}
        let duration=Double(file.length)/file.processingFormat.sampleRate
        let pcm=try mono(file,progress:progress)
        let (levels,attacks)=try infer(pcm,modelURL:modelURL,progress:progress)
        return try arrange(levels,attacks,duration:duration,url:url)
    }
    static func infer(_ pcm:[Float],modelURL:URL,progress:(Double)->Bool) throws -> ([Float],[Float]) {
        let config=MLModelConfiguration()
        config.computeUnits = .cpuOnly
        let model=try MLModel(contentsOf:modelURL,configuration:config)
        let samples=max(0,pcm.count-lead*hop)
        guard samples>hop else {throw ImportError.bad("音频太短，无法编配。")}
        guard let shape=model.modelDescription.inputDescriptionsByName["input_2"]?.multiArrayConstraint?.shape else {throw ImportError.bad("音频模型输入无效。")}
        let x=try MLMultiArray(shape:shape,dataType:.float32)
        let features=try MLDictionaryFeatureProvider(dictionary:["input_2":x])
        let frames=(samples+hop-1)/hop
        var levels=[Float](),attacks=[Float](),start=0
        levels.reserveCapacity(frames*width);attacks.reserveCapacity(frames*width)
        while start<samples {
            guard progress(0.08+0.91*Double(start)/Double(samples)) else {throw CancellationError()}
            try autoreleasepool {
                let ptr=x.dataPointer.assumingMemoryBound(to:Float.self)
                let n=min(x.count,pcm.count-start)
                pcm.withUnsafeBufferPointer{ptr.update(from:$0.baseAddress!+start,count:n)}
                if n<x.count {(ptr+n).update(repeating:0,count:x.count-n)}
                let out=try model.prediction(from:features)
                guard let y=out.featureValue(for:"Identity_1")?.multiArrayValue,
                      let attack=out.featureValue(for:"Identity_2")?.multiArrayValue,
                      y.count%width==0,attack.count==y.count else {throw ImportError.bad("音频模型返回了未知格式。")}
                let rows=y.count/width-2*lead
                guard rows>0 else {throw ImportError.bad("音频识别窗口太短。")}
                let keep=min(frames-levels.count/width,rows)
                func emit(_ a:MLMultiArray,_ array:inout [Float]) {
                    let range=lead*width..<(lead+keep)*width
                    if a.dataType == .float32 && a.strides.last?.intValue==1 && a.strides.dropLast().last?.intValue==width {
                        array.append(contentsOf:UnsafeBufferPointer(start:a.dataPointer.assumingMemoryBound(to:Float.self)+range.lowerBound,count:range.count))
                    } else {for i in range {array.append(a[i].floatValue)}}
                }
                emit(y,&levels);emit(attack,&attacks)
                start+=rows*hop
            }
        }
        guard progress(0.99) else {throw CancellationError()}
        return (levels,attacks)
    }
    struct Tone {
        var frame:Int, end:Int, pitch:Int, salience:Float
    }
    static func candidates(_ levels:[Float],_ attacks:[Float]) throws -> ([Tone],[Float]) {
        let frames=levels.count/width
        var tones=[Tone]()
        var pulse=[Float](repeating:0,count:frames)
        guard frames>8 else {throw ImportError.bad("音频太短，无法找出乐句。")}
        for p in 0..<width {
            func amp(_ i:Int)->Float {levels[i*width+p]}
            func on(_ i:Int)->Float {attacks[i*width+p]}
            var i=1
            while i<frames-4 {
                let rising=amp(i)>0.37 && amp(i-1)<=0.37
                let attack=on(i)>=0.31 && on(i)>=on(i-1) && on(i)>on(i+1)
                if !rising && !attack {i+=1;continue}
                let start=i
                var peak:Float=0, sum:Float=0, drop=0
                while i<frames {
                    if i>start+6 && i+1<frames && on(i)>0.45 && on(i)>on(i-1) && on(i)>=on(i+1) {break}
                    let value=amp(i)
                    sum+=value;peak=max(peak,value)
                    drop=value<0.20 ? drop+1:0
                    i+=1
                    if drop>=5 {break}
                }
                let length=i-start-drop
                if length>=6 && peak>=0.32 {
                    let salience=0.42*peak+0.32*sum/Float(max(1,length))+0.26*on(start)
                    tones.append(Tone(frame:start,end:i-drop,pitch:p+21,salience:salience))
                    pulse[start]+=salience
                }
            }
        }
        guard !tones.isEmpty else {throw ImportError.bad("没找到足够清楚的音高。请尝试旋律更清晰的歌曲或钢琴分轨。")}
        tones.sort{($0.frame,$0.pitch)<($1.frame,$1.pitch)}
        return (tones,pulse)
    }
    private static func arrange(_ levels:[Float],_ attacks:[Float],duration:Double,url:URL) throws -> Score {
        let (tones,pulse)=try candidates(levels,attacks)
        let frames=levels.count/width
        let bpm=tempo(pulse)
        // Separate two monophonic voices, rejecting weak harmonics and very fast duplicates.
        var voices=[[Tone](),[Tone]()], index=0
        while index<tones.count {
            let begin=index
            while index<tones.count && tones[index].frame<=tones[begin].frame+6 {index+=1}
            let chord=tones[begin..<index]
            for hand in 0..<2 {
                let bass=hand==1
                let last=voices[hand].last
                func rank(_ tone:Tone)->Float {
                    let jump=last.map{abs(tone.pitch-$0.pitch)} ?? 0
                    let motion=last.map{tone.frame-$0.end<45} ?? false
                    let range=Float(bass ? 52-tone.pitch:tone.pitch-61)
                    let i=tone.frame*width+tone.pitch-21
                    let before=levels[max(0,tone.frame-4)*width+tone.pitch-21]
                    let after=levels[min(frames-1,tone.frame+4)*width+tone.pitch-21]
                    // A ringing note can peak again at another instrument's attack.
                    // Prefer an independently rising pitch over a lingering resonance.
                    let fresh=max(-0.15,min(0.5,after-before))
                    let emphasis=attacks[i]*0.26 + fresh*0.19
                    let repeated:Float=motion && jump==0 && chord.count>1 ? 0.08:0
                    let continuity=Float(motion ? min(12,jump):0)*0.006
                    return tone.salience*0.72+min(0.14,range*0.006)+emphasis-continuity-repeated
                }
                let pool=chord.filter{(bass ? (26...54):(55...93)).contains($0.pitch)}
                guard var chosen=pool.max(by:{rank($0)<rank($1)}) else {continue}
                if let last {
                    let gap=chosen.frame-last.frame
                    if gap < (bass ? 21:10) {continue}
                    if chosen.pitch==last.pitch && gap<16 {continue}
                }
                // Octave placement is part of the arrangement. Preserve pitch class.
                if bass && chosen.pitch<36 {chosen.pitch+=12}
                if !bass && chosen.pitch>88 {chosen.pitch-=12}
                voices[hand].append(chosen)
            }
        }
        var notes=[Note](), tracks=[Track]()
        for (id,line) in voices.enumerated() where !line.isEmpty {
            tracks.append(Track(id:id,name:id==0 ? "主旋律":"低音",instrument:.piano,count:line.count,sourceName:"Audio"))
            for (i,n) in line.enumerated() {
                let t=Double(n.frame)*seconds
                let next=i+1<line.count ? Double(line[i+1].frame)*seconds:duration
                let end=min(next-0.008,t+1.7,Double(n.end)*seconds)
                if end<=t {continue}
                notes.append(Note(id:notes.count,track:id,pitch:n.pitch,velocity:min(108,max(43,Int(32+n.salience*75))),start:t,end:end,release:min(duration,end+0.08),left:id==1))
            }
        }
        guard !notes.isEmpty else {throw ImportError.bad("未识别到可用的钢琴声部。")}
        notes.sort{($0.start,$0.pitch)<($1.start,$1.pitch)}
        return Score(url:url,title:url.deletingPathExtension().lastPathComponent,tracks:tracks,notes:notes,
                     tempos:[Tempo(beat:0,time:0,bpm:bpm)],duration:duration,meter:"估速",isNight:false,
                     initialTracks:Set(tracks.map(\.id)),openingNote:"已生成钢琴改编，点击「原曲」可对照试听。",isAudio:true)
    }
    static func tempo(_ pulse:[Float])->Double {
        if pulse.count<180 {return 90}
        var best:Float=0,bpm=90.0
        for lag in 32...84 {
            var sum:Float=0
            for i in lag+2..<(pulse.count-2) where pulse[i]>0 {
                let j=i-lag
                sum+=pulse[i]*(pulse[j]+0.7*(pulse[j+1]+pulse[j-1])+0.25*(pulse[j+2]+pulse[j-2]))
            }
            if sum>best {best=sum;bpm=60/(Double(lag)*seconds)}
        }
        return bpm
    }
}
