import Accelerate
import AVFoundation
import QuartzCore

/// A single-line acoustic input. Operates on small mono windows and never
/// reads the expected note. No samples are retained after the take.
struct PitchFollower {
    struct Event {
        var key:Int,velocity:Int,stamp:Double
    }
    let sampleRate:Double
    private let divisor:Int
    private var signal=[Float](repeating:0,count:640)
    private var sum:Float=0,dc:Float=0
    private var position=0,decimate=0,hop=0
    private var floor:Float=0.0006,previous:Float=0,peak:Float=0
    private var pending=0,streak=0,silent=0,current=0
    private var agreedAtOnset=false
    private var strike = -1.0, last = -1.0, onset=0.0
    private let basis:[Float]
    private let window=(0..<512).map{0.5-0.5*cosf(Float($0)*2*Float.pi/511)}
    private var history=[[Float]]()
    private var spectralPitch=0,spectralTime = -1.0,brightAttack = -1.0
    init(rate:Double) {
        let div=max(1,Int((rate/11500).rounded()))
        sampleRate=rate;divisor=div
        basis=(36...108).map {key in
            let hz=440.0*exp2(Double(key-69)/12)
            return Float(2*cos(2*Double.pi*hz*Double(div)/rate))
        }
    }
    // Look for a *new* group of partials. A sustained chord can have a
    // very convincing autocorrelation period below the actual attack.
    private mutating func novelty(_ buf:[Float],at t:Double) {
        let x=zip(buf.suffix(512),window).map(*)
        var power=[Float]()
        for k in basis {
            var a:Float=0,b:Float=0
            for v in x {let next=v+k*a-b;b=a;a=next}
            power.append(sqrt(max(0,a*a+b*b-k*a*b))/128)
        }
        history.append(power)
        if history.count>8 {history.removeFirst()}
        guard let old=history.first,history.count>=6 else {return}
        var best:Float=0.0016,pitch=0
        let diff=zip(power,old).map{max(0,$0-1.10*$1)}
        for i in 0...60 {
            guard diff[i]>0.001, diff[i]>power[i]*0.24 else {continue}
            let third=i+19<power.count ? diff[i+19]:0
            let value=diff[i]+0.52*min(diff[i+12],diff[i]*1.8)+0.32*third
            if value>best {best=value;pitch=i+36}
        }
        // Hammer noise and higher partials have a far shorter tail than
        // the fundamentals. Use their rise to detect a strike under pedal.
        let air=power.suffix(28).reduce(0,+)
        if air>0.003 && air>old.suffix(28).reduce(0,+)*1.65 {brightAttack=t}
        if pitch>0 && best>peak*0.23 {spectralPitch=pitch;spectralTime=t}
    }
    mutating func feed(_ audio:[Float],start:Double)->[Event] {
        var events=[Event]()
        for (i,s) in audio.enumerated() {
            guard s.isFinite else {continue}
            sum+=s;decimate+=1
            if decimate<divisor {continue}
            let x=sum/Float(divisor);sum=0;decimate=0
            dc+=0.011*(x-dc)
            signal[position]=x-dc
            position=(position+1)%signal.count
            hop+=1
            if hop<112 {continue}
            hop=0
            let t=start+Double(i)/sampleRate
            let buf=Array(signal[position...])+Array(signal[..<position])
            let rms=sqrt(buf.suffix(112).reduce(0){$0+$1*$1}/112)
            let threshold=max(0.0014,floor*3.2)
            if rms>threshold && rms>previous*1.58 && t-last>0.086 && t-strike>0.064 {strike=t-0.008}
            previous=previous*0.4+rms*0.6
            peak=max(rms,peak*0.96)
            if rms>threshold || !history.isEmpty {novelty(buf,at:t)}
            if rms<threshold || rms<peak*0.095 {
                silent+=1
                floor=max(0.00018,min(0.003,0.974*floor+0.026*rms))
                if silent>=4 {
                    if current>0 {events.append(Event(key:current,velocity:0,stamp:t-0.028))}
                    current=0;pending=0;streak=0
                    if silent>9 {history=[];spectralPitch=0}
                }
                continue
            }
            silent=0
            // A partial window can make the hammer's second harmonic win
            // an octave early. Wait for one window, retaining the strike time.
            if t-strike<0.044 {continue}
            let emerging=spectralPitch>0 && t-spectralTime<0.042 && spectralTime-last>0.115
            let yin=estimate(buf,rate:sampleRate/Double(divisor))
            var candidate=yin
            if emerging,current>0,spectralPitch != current, t-last>0.132,t-strike<0.085,strike>last+0.107 {
                // Adjacent notes ringing under pedal can beat loudly enough
                // to cross the amplitude threshold without a new hammer.
                if candidate==current && abs(spectralPitch-current)==1 && brightAttack<strike-0.01 {
                    strike=last;streak=0;continue
                }
                let harmonic=abs((candidate ?? spectralPitch)-spectralPitch)
                if candidate==nil || harmonic==1 || harmonic==19 || harmonic==24 || harmonic>26 ||
                    (candidate==current && spectralPitch-current != 12) {
                    candidate=spectralPitch
                }
            }
            if emerging,current>0,spectralPitch != current,pending==spectralPitch,
               streak>0,agreedAtOnset,t-onset<0.085,candidate==nil || candidate==spectralPitch-24 {
                candidate=spectralPitch
            }
            var supported=spectralPitch
            if emerging,current>0,t-strike>0.105,candidate != spectralPitch,
               let key=unmaskedPitch(buf,yin:yin) {
                candidate=key;supported=key
            }
            guard let pitch=candidate else {streak=0;continue}
            if current>0 && t-strike>0.105 && !emerging && pitch != current {streak=0;continue}
            if pending != pitch {pending=pitch;streak=0}
            if streak==0 {
                onset=t-0.024
                agreedAtOnset=emerging && yin==spectralPitch
            }
            streak+=1
            let fresh=strike>last+0.053 && t-strike<0.105
            let shifted=abs(current-pitch)
            if current>0 && !fresh && (shifted==0 || !emerging || t-last<0.15 || supported != pitch || peak>1.8*rms) {continue}
            guard streak >= (fresh ? 2:4),t-last>0.092 else {continue}
            let stamp=fresh ? strike:onset
            if stamp-last<0.116 {continue}
            // Adjacent fundamentals beat against one another under pedal.
            // Only report a semitone change after a distinct attack or gap.
            if current>0 && shifted==1 && !fresh && (t-brightAttack>0.09 || brightAttack-last<0.14) &&
                !(streak>=5 && spectralPitch==pitch && t-last>0.25 && peak<1.45*rms) {continue}
            if current>0 {events.append(Event(key:current,velocity:0,stamp:stamp))}
            current=pitch;last=stamp
            let velocity=min(115,max(34,Int(96+21*log10(rms/0.05))))
            events.append(Event(key:pitch,velocity:velocity,stamp:stamp))
        }
        return events
    }
    private func unmaskedPitch(_ buf:[Float],yin:Int?)->Int? {
        guard let old=history.first,let now=history.last else {return nil}
        // Subtract a period of the held key. Its harmonics repeat even
        // when a second key arrives without a clear change in level.
        let rate=sampleRate/Double(divisor)
        let period=rate/(440*exp2(Double(current-69)/12))
        let lag=Int(period),fraction=Float(period-Double(lag))
        let residual=((lag+1)..<buf.count).map { i -> Float in
            let j=i-lag
            return buf[i]-(buf[j]+fraction*(buf[j-1]-buf[j]))
        }
        guard let key=estimate(residual,rate:rate),key != current,
              yin==current || (yin ?? 0)<key,key<=spectralPitch+1 else {return nil}
        let i=key-36
        func rise(_ band:Int)->Float {
            guard now.indices.contains(band) else {return 0}
            let change=now[band]-1.10*old[band]
            return change>0.24*now[band] ? change:0
        }
        // A shorter period can be an overtone. Check for a lower
        // fundamental that rose just before its higher partials.
        func lowerRise(_ band:Int)->Float {
            guard band>=0 else {return 0}
            let top=history.suffix(4).reduce(Float(0)){max($0,$1[band])}
            return top-1.10*old[band]
        }
        let upper=max(rise(i+12),rise(i+19))
        let lower=max(lowerRise(i-12),lowerRise(i-19))
        guard rise(i)>0.001,upper>max(0.001,lower) else {return nil}
        return key
    }
    private func estimate(_ x:[Float],rate:Double)->Int? {
        // Cumulative mean normalized difference on recent samples. A short
        // window responds quickly to a new key while a longer one resolves bass.
        let maxLag=min(210,Int(ceil(rate/62)))
        var curve=[Float](repeating:1,count:maxLag+1)
        var integral:Float=0
        let length=min(328,x.count-maxLag)
        for lag in 1...maxLag {
            var d:Float=0
            for i in (x.count-length)..<x.count {
                let delta=x[i]-x[i-lag]
                d+=delta*delta
            }
            integral+=d
            curve[lag]=d*Float(lag)/max(0.000001,integral)
        }
        let start=max(2,Int(rate/2220))
        guard start<maxLag else {return nil}
        var choice=0
        for i in start..<maxLag where curve[i]<=curve[i-1] && curve[i]<curve[i+1] {
            if curve[i]<0.16 {choice=i;break}
            if curve[i]<0.27 && curve[i]<curve[choice] {choice=i}
        }
        guard choice>0 else {return nil}
        let a=curve[choice-1],b=curve[choice],c=curve[choice+1]
        let delta=Double(0.5*(a-c)/max(0.000001,a+c-2*b))
        let note=69+12*log2(rate/(Double(choice)+delta)/440)
        guard note.isFinite,abs(note.rounded()-note)<0.45,(35.5...96.4).contains(note) else {return nil}
        return Int(note.rounded())
    }
}

final class AcousticInput {
    private var engine:AVAudioEngine?
    private let analysis=DispatchQueue(label:"studio.dailybits.Ivory.pitch",qos:.userInitiated)
    private var generation=0
    private var observer:NSObjectProtocol?
    final class Pickup {
        // RMS thresholds are in normalized PCM, independent of the output volume.
        private let quiet:Float=0.0003,attack:Float=0.001
        private var selected=0
        private var tail:Int?
        private var recent:[Float]

        init(channels:Int) {
            recent=[Float](repeating:0,count:channels)
        }

        func copy(_ buffer:AVAudioPCMBuffer)->[Float] {
            let frames=Int(buffer.frameLength),count=Int(buffer.format.channelCount)
            guard frames>0,count>0,count==recent.count,!buffer.format.isInterleaved,
                  let channels=buffer.floatChannelData else {return []}
            func rms(_ index:Int)->Float {
                var level:Float=0
                vDSP_rmsqv(channels[index],1,&level,vDSP_Length(frames))
                return level
            }
            let current=selected,level=rms(current)
            let active=level.isFinite && level>0
            let onset=active && level>max(attack,2*recent[current])
            let sustained=active && !onset && recent[current]>attack
            // A stereo tail can dip briefly on one side. Keep a 100 ms peak
            // half-life so a change in balance alone cannot switch the input.
            let decay=Float(exp2(-Double(frames)/(0.1*buffer.format.sampleRate)))
            var best:Float=level.isFinite ? 0:-1,tailLevel:Float=0
            for index in 0..<count {
                let other=index==current ? level:rms(index)
                guard other.isFinite else {recent[index]=0;continue}
                if index==tail {tailLevel=other}
                if index != current && other>best && !onset {
                    let newSource=sustained && recent[index]<quiet && other>attack
                    if !active || newSource || (other>4*level && other>2*recent[index]) {
                        best=other;selected=index
                    }
                }
                recent[index]=max(other,recent[index]*decay)
            }
            if !level.isFinite && best<0 {tail=nil;return [Float](repeating:0,count:frames)}
            if selected != current {
                tail=sustained ? current:nil
                tailLevel=level
            }
            // End an overlap at the noise floor, without waiting for digital zero.
            // Check polarity at attacks. Unrelated notes can briefly line up in decay.
            if tailLevel<quiet {tail=nil}
            if let old=tail,selected != current || onset {
                var dot:Float=0
                vDSP_dotpr(channels[selected],1,channels[old],1,&dot,vDSP_Length(frames))
                let primary=selected==current ? level:best
                if abs(dot)>=0.98*Float(frames)*primary*tailLevel {
                    selected=current;tail=nil
                }
            }
            var samples=Array(UnsafeBufferPointer(start:channels[selected],count:frames))
            if let old=tail {
                vDSP_vadd(channels[selected],1,channels[old],1,&samples,1,vDSP_Length(frames))
            }
            return samples
        }
    }
    final class Stream {
        var detector:PitchFollower
        let chords:ChordFollower?
        init(_ rate:Double,polyphonic:Bool)throws {
            detector=PitchFollower(rate:rate)
            chords=polyphonic ? ChordFollower(rate:rate):nil
            if polyphonic && chords==nil {throw ImportError.bad("和弦识别模型不可用。")}
        }
        func feed(_ audio:[Float],start:Double)->[PitchFollower.Event] {
            chords?.feed(audio,start:start) ?? detector.feed(audio,start:start)
        }
    }
    func stop() {
        generation+=1
        if let observer {NotificationCenter.default.removeObserver(observer);self.observer=nil}
        if let engine {engine.stop();engine.inputNode.removeTap(onBus:0);self.engine=nil}
    }
    deinit {stop()}
    func start(polyphonic:Bool,key:@escaping (PitchFollower.Event)->Void,failure:@escaping (String)->Void)throws {
        stop()
        guard AVCaptureDevice.authorizationStatus(for:.audio) == .authorized else {throw ImportError.bad("没有麦克风权限")}
        let fresh=AVAudioEngine(),id=generation
        let input=fresh.inputNode,format=input.outputFormat(forBus:0)
        guard format.channelCount>0,(8000...192000).contains(format.sampleRate),format.commonFormat == .pcmFormatFloat32,
              !format.isInterleaved else {throw ImportError.bad("没有可用的麦克风输入。请在系统声音设置中选好设备。")}
        let stream=try Stream(format.sampleRate,polyphonic:polyphonic)
        let pickup=Pickup(channels:Int(format.channelCount))
        input.installTap(onBus:0,bufferSize:512,format:nil){[weak self] buffer,when in
            let copy=pickup.copy(buffer)
            guard !copy.isEmpty else {return}
            let stamp=when.isHostTimeValid ? AVAudioTime.seconds(forHostTime:when.hostTime):CACurrentMediaTime()-Double(copy.count)/format.sampleRate
            self?.analysis.async { [weak self] in
                let found=stream.feed(copy,start:stamp)
                if !found.isEmpty {
                    DispatchQueue.main.async{[weak self] in
                        guard self?.generation==id else {return}
                        for event in found {key(event)}
                    }
                }
            }
        }
        engine=fresh
        do {try fresh.start()} catch {stop();throw error}
        observer=NotificationCenter.default.addObserver(forName:.AVAudioEngineConfigurationChange,object:fresh,queue:.main){[weak self] _ in
            guard self?.generation==id else {return}
            self?.stop();failure("输入设备已切换，请重新开启麦克风。")
        }
    }
}
