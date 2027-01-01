import Accelerate
import Foundation

/// Score-blind attack detector for acoustic piano. Runs on the analysis
/// queue, never on the input tap. Only the rolling window lives here.
final class ChordFollower {
    typealias Event=PitchFollower.Event
    private let rate:Double,divisor:Int,hop:Int
    private let plan:FFTSetup
    private let window:[Float],positions:[Float],weights:[[Float]]
    private var levels=[Float](repeating:0,count:88),previousLevels=[[Float]]()
    private static let model=load("ear",features:49,hidden:48)
    private static func load(_ name:String,features:Int,hidden:Int)->[[Float]]? {
        let url=Bundle.main.bundleURL.pathExtension=="app" ?
            Bundle.main.url(forResource:name,withExtension:"json"):URL(fileURLWithPath:"Resources/\(name).json")
        guard let url,let data=try? Data(contentsOf:url),
              let w=try? JSONDecoder().decode([[Float]].self,from:data),
              w.map(\.count)==[features*hidden,hidden,hidden*24,24,24,1],
              w.joined().allSatisfy(\.isFinite) else {return nil}
        return w.enumerated().map {index,matrix in
            if index%2==1 {return matrix}
            let rows=w[index+1].count,cols=matrix.count/rows
            return matrix.indices.map {matrix[($0%rows)*cols+$0/rows]}
        }
    }
    private static let onsetSize=115
    // The training drills cover MIDI 36 through 82. Outside this span
    // keep the existing pitch and harmonic rules.
    private static let trainedKeys=(36-21)...(82-21)
    private static let onsetModel=load("attacks",features:onsetSize,hidden:64)
    private var attackProbability=[Float](repeating:0,count:88)
    #if TRAIN_ONSETS
    var observe:((Double,Int,ArraySlice<Float>)->Void)?
    #endif
    private var samples:[Float],real=[Float](repeating:0,count:4096),imag=[Float](repeating:0,count:4096)
    private var head=0,step=0,sum:Float=0,phase=0,dc:Float=0
    private var previous:Float=0,strike = -1.0,noise:Float=0.00015
    private var upperOctave:(key:Int,threshold:Float)?
    private var air:Float=0
    private var trebleRises=[Double]()
    private var history=[[Float]]()
    private var attacks=[Float](repeating:0,count:88)
    private var oddAttack=[Bool](repeating:false,count:88)
    private struct Voice {
        var held=false
        var peak:Float=0
        var pending = -1.0
        var score:Float=0
        var last = -1.0
        var released = -1.0
        var stable=0
        var missing=0
        var recent=SIMD3<Float>(repeating:0)
        var leadingEdge = -1.0
        mutating func press(_ key:Int,level:Float,at estimate:Double,into events:inout [Event]) {
            let at=max(estimate,released)
            if held {events.append(Event(key:key,velocity:0,stamp:at))}
            let velocity=min(116,max(32,Int(89+19*log10(level/0.04))))
            events.append(Event(key:key,velocity:velocity,stamp:at))
            last=at;held=true;peak=level;pending = -1;missing=0
        }
    }
    private var voices=[Voice](repeating:Voice(),count:88)

    init?(rate:Double) {
        #if !TRAIN_ONSETS
        guard Self.onsetModel != nil else {return nil}
        #endif
        guard (8000...192000).contains(rate),let w=Self.model,
              let plan=vDSP_create_fftsetup(12,FFTRadix(kFFTRadix2)) else {return nil}
        weights=w
        self.rate=rate;self.plan=plan
        let div=max(1,Int((rate/12000).rounded())),hz=rate/Double(div)
        divisor=div;hop=Int((hz*0.016).rounded())
        let width=Int((hz*0.112).rounded())
        samples=Array(repeating:0,count:width)
        window=(0..<width).map {Float(0.5-0.5*cos(2*Double.pi*Double($0)/Double(width-1)))}
        let partials:[Double]=[1,2,3,4,5,6,7,8,10,12,0.5,1.0/3,0.25,0.2,1.5,2.0/3]
        var bins=[Float]()
        for k in 21...108 {
            for h in partials {
                for j in -1...1 {bins.append(Float(440*exp2(Double(k+j-69)/12)*4096/hz*h))}
            }
        }
        positions=bins
    }
    deinit {vDSP_destroy_fftsetup(plan)}

    func feed(_ audio:[Float],start:Double)->[Event] {
        var events=[Event]()
        for (i,s) in audio.enumerated() {
            sum += s.isFinite ? max(-2,min(2,s)):0
            phase+=1
            if phase<divisor {continue}
            let x=sum/Float(divisor)
            sum=0;phase=0;dc+=0.008*(x-dc)
            samples[head]=x-dc;head=(head+1)%samples.count
            step+=1
            if step<hop {continue}
            step=0
            let time=start+Double(i)/rate
            var power:Float=0,bright:Float=0
            for k in 1...hop {
                let j=(head+samples.count-k)%samples.count
                let v=samples[j],d=v-2*samples[(j+samples.count-1)%samples.count]+samples[(j+samples.count-2)%samples.count]
                power+=v*v;bright+=d*d
            }
            let rms=sqrt(power/Float(hop))
            let treble=sqrt(bright/Float(hop))
            trebleRises.removeAll {time-$0>0.21}
            if treble>max(air*1.28,0.0003) {trebleRises.append(time-0.008)}
            if rms>max(0.0013,noise*4) && (rms>previous*1.7 || treble>max(air*1.75,0.00085)) && time-strike>0.16 {strike=time-0.01}
            air=0.65*air+0.35*treble
            previous=0.47*previous+0.53*rms
            if rms<max(0.001,noise*1.8) {noise=min(0.001,0.96*noise+0.04*rms)}
            let energy:[Float]
            if previous>max(0.00085,noise*2.5) {energy=analyse(at:time)}
            else {
                history.removeAll()
                levels=[Float](repeating:0,count:88)
                attackProbability=levels
                energy=levels
            }
            track(energy,at:time,events:&events)
        }
        return events
    }

    private func predict(_ input:[Float],_ size:Int,_ weights:[[Float]])->[Float] {
        let rows=input.count/size
        func dense(_ x:[Float],_ index:Int)->[Float] {
            let bias=weights[index+1],width=bias.count
            var output=[Float](repeating:0,count:rows*width)
            vDSP_mmul(x,1,weights[index],1,&output,1,vDSP_Length(rows),vDSP_Length(width),vDSP_Length(x.count/rows))
            for j in output.indices {
                let z=output[j]+bias[j%width]
                output[j]=width==1 ? 1/(1+expf(-z)):max(z,0)
            }
            return output
        }
        return dense(dense(dense(input,0),2),4)
    }

    // Measure the change in each key's partials over 48 and 96 ms.
    // Use the current spectral peak for all three frames. Normalising each
    // independently would hide a second strike of the same loud key.
    private func transients(_ input:[Float],_ voice:[Float],peak:Float,at time:Double) {
        #if !TRAIN_ONSETS
        guard let model=Self.onsetModel else {return}
        #endif
        let now=history.count-1
        var keys=[Int](),rows=[Float]()
        attackProbability=[Float](repeating:0,count:88)
        #if TRAIN_ONSETS
        let candidates=0...87
        #else
        let candidates=Self.trainedKeys
        #endif
        rows.reserveCapacity(12*Self.onsetSize)
        for k in candidates {
            let base=k*49
            guard levels[k]>0.0007,max(input[base+1],input[base+4],input[base+7])>0.26 else {continue}
            #if TRAIN_ONSETS
            let start=rows.count
            #endif
            keys.append(k)
            rows.append(contentsOf:input[base..<(base+49)])
            for lag in [6,3] {
                for j in stride(from:lag==6 ? 0:1,to:48,by:lag==6 ? 1:3) {
                    let z=positions[k*48+j],i=Int(z)
                    var before:Float=0
                    if now>=lag,i+1<2048 {
                        let prior=history[now-lag]
                        let value=prior[i]+(prior[i+1]-prior[i])*(z-Float(i))
                        before=log1pf(80*value/peak)/logf(81)
                    }
                    rows.append(input[base+j]-before)
                }
            }
            rows.append(voice[k])
            rows.append(attacks[k])
            #if TRAIN_ONSETS
            observe?(time,k+21,rows[start...])
            #endif
        }
        #if !TRAIN_ONSETS
        if keys.isEmpty {return}
        let values=predict(rows,Self.onsetSize,model)
        for (k,p) in zip(keys,values) {attackProbability[k]=p}
        #endif
    }

    private func analyse(at time:Double)->[Float] {
        var spectrum=[Float](repeating:0,count:2048)
        real.withUnsafeMutableBufferPointer {x in
            imag.withUnsafeMutableBufferPointer {y in
                let a=x.baseAddress!,b=y.baseAddress!
                vDSP_vclr(a,1,4096);vDSP_vclr(b,1,4096)
                for n in window.indices {a[n]=window[n]*samples[(head+n)%samples.count]}
                var split=DSPSplitComplex(realp:a,imagp:b)
                vDSP_fft_zip(plan,&split,1,12,FFTDirection(FFT_FORWARD))
                vDSP_zvabs(&split,1,&spectrum,1,2048)
            }
        }
        let peak=max(0.001,spectrum.max() ?? 0)
        let previous=history.first
        history.append(spectrum)
        if history.count>7 {history.removeFirst()}
        var input=[Float](repeating:0,count:88*49)
        for k in 0..<88 {
            var level:Float=0,flux:Float=0,partials:Float=0
            var oddFlux:Float=0,oddLevel:Float=0
            for j in 0..<48 {
                let z=positions[k*48+j],i=Int(z)
                guard i+1<spectrum.count else {continue}
                let value=spectrum[i]+(spectrum[i+1]-spectrum[i])*(z-Float(i))
                input[k*49+j]=log1pf(80*value/peak)/logf(81)
                if j%3==1 && j<9 {level+=value}
                if j%6==1 && j<21,let previous {
                    let prior=previous[i]+(previous[i+1]-previous[i])*(z-Float(i))
                    oddLevel+=value
                    oddFlux+=max(0,value-prior)
                }
                if j%3==1,j>=3,j<=22 {
                    partials+=value
                    flux+=max(0,value-1.3*(previous?[i] ?? 0))
                }
            }
            attacks[k]=flux/max(0.018*peak,partials)
            oddAttack[k]=previous==nil || oddFlux>0.10*max(0.018*peak,oddLevel)
            input[k*49+48]=Float(k)/87
            levels[k]=level*4/Float(window.count)
        }
        var result=predict(input,49,weights)
        transients(input,result,peak:peak,at:time)
        func amplitude(_ bin:Float)->Float {
            let i=Int(bin)
            guard bin>=0,i+1<spectrum.count else {return 0}
            return spectrum[i]+(spectrum[i+1]-spectrum[i])*(bin-Float(i))
        }
        let resolution=4096/Float(window.count)
        // Adjacent semitones can lie inside one analysis band in the bass.
        for k in 0..<88 {
            let i=k*49
            let fundamental=input[i+1],side=max(input[i],input[i+2])
            let third=input[i+7],floor=input[i+4]-0.45
            let supported=result[k]>0.89 && third>floor && max(input[i+13],input[i+19])>floor
            let narrow=positions[k*48+2]-positions[k*48+1]<resolution
            let risingBass=narrow && supported && floor>fundamental && attacks[k]>0.10
            let weak=fundamental<0.29 || (k>=15 && fundamental<side-0.055)
            if fundamental<0.23 || (weak && !risingBass) {
                result[k]=0
                continue
            }
            if !voices[k].held, third>0.95, third>fundamental+0.15,
               k+19<result.count, result[k+19]>0.5 {
                let z=positions[k*48+1]
                if max(amplitude(z-resolution),amplitude(z+resolution))>=0.8*amplitude(z) {
                    result[k]=0
                    continue
                }
            }
            if k>12 && fundamental<floor {
                guard supported else {result[k]=0;continue}
                let upper=k+12
                if upper<result.count, !voices[upper].held, oddAttack[k],
                   result[upper]<0.89 {
                    let j=upper*49
                    if max(input[j+4],input[j+7],input[j+13])<floor {result[upper]=0}
                }
            }
        }
        return result
    }

    private func restrikeWindow(_ probability:[Float],at t:Double,top:Float)
        ->(at:Double,prior:[Float],audible:[Int])? {
        guard history.count==7,previousLevels.count>=6 else {return nil}
        let at=t-Double((3*hop+window.count/2)*divisor)/rate
        guard trebleRises.contains(where:{abs($0-at)<=0.024}) else {return nil}
        let prior=previousLevels[previousLevels.count-6]
        let audible=voices.indices.filter {q in
            (probability[q]>0.5 && levels[q]>top*0.065) || (voices[q].held && prior[q]>top*0.065)
        }
        return (at,prior,audible)
    }

    private func hasIndependentAttack(_ k:Int,audible:[Int],floor:Float,prominent:Bool)->Bool {
        let resolution=4096/Float(window.count)
        // In the bass two neighbouring fundamentals may share one bin.
        let narrow=positions[k*48+2]-positions[k*48+1]<resolution
        let allowDip = !narrow || audible.count==1 || attacks[k]>0.37
        guard allowDip || prominent else {return false}
        let width=2*resolution // Hann main lobe, from centre to first null.
        var bend:Float=0,total:Float=0,count=0
        var renewed=0,upperOdd=false
        // The chord can brighten even as every partial of this key fades.
        var rise=audible.count==1
        for j in stride(from:1,through:22,by:3) {
            let z=positions[k*48+j],i=Int(z)
            guard i+1<history[6].count,!audible.contains(where:{q in
                let f=positions[q*48+1]
                return q != k && abs(z-f*max(1,(z/f).rounded()))<width
            }) else {continue}
            func value(_ n:Int)->Float {
                let s=history[n]
                return s[i]+(s[i+1]-s[i])*(z-Float(i))
            }
            let before=value(0),middle=value(3),after=value(6)
            // A prominent repeated note can have no trough. Require two
            // unshared partials above the fundamental, including the 5th or
            // 7th. Neither is explained by an octave or the level estimate.
            if prominent && j>1 && after>1.4*before && after-before>2*floor {
                renewed+=1
                if j==13 || j==19 {upperOdd=true}
                if renewed>=2 && upperOdd {return true}
            }
            if !allowDip {continue}
            if after>max(before,floor) {rise=true}
            let baseline=(before+after)*0.5
            bend+=max(0,baseline-middle)
            // Scale the dip by the sound present on both sides, so the louder
            // of two successive strikes cannot set the threshold by itself.
            total+=min(before,after)
            // Both sides must clear the dip to rule out a simple decay or rise.
            if min(before,after)>max(1.04*middle,floor) {count+=1}
        }
        return rise && count>=2 && bend>0.20*(total+floor)
    }

    private func oddPartialRecovered(_ k:Int,framesAgo:Int,floor:Float)->Bool {
        let last=history.count-1
        let trough=history[last-framesAgo],current=history[last]
        for j in stride(from:7,through:19,by:6) {
            let z=positions[k*48+j],i=Int(z)
            guard i+1<current.count else {continue}
            let f=z-Float(i)
            let low=trough[i]+(trough[i+1]-trough[i])*f
            let high=current[i]+(current[i+1]-current[i])*f
            if high>max(1.3*low,low+floor) {return true}
        }
        return false
    }

    private func track(_ probability:[Float],at t:Double,events:inout [Event]) {
        let top=levels.max() ?? 0
        let old=previousLevels.first ?? levels
        let restrike=restrikeWindow(probability,at:t,top:top)
        let struckRecently=trebleRises.contains{abs($0-(t-0.095))<0.040}
        lazy var spectrumPeak:Float=self.history.last?.max() ?? 0
        lazy var partialFloor:Float=0.018*spectrumPeak
        if t-strike<0.024 {
            let held=voices.indices.filter {voices[$0].held}
            upperOctave=nil
            if held.count==1,let bass=held.first,bass+12<probability.count {
                // At onset the analysis window still contains the ringing bass.
                upperOctave=(bass+12,max(0.16,4*probability[bass+12]))
            }
        }
        var active=0
        // A weak attack may not cause a broadband jump when another string
        // is ringing. Compare each harmonic stack to its own pre-attack level.
        for k in voices.indices {
            var v=voices[k]
            if v.held {v.peak=max(v.peak,levels[k])}
            let confidence=probability[k]
            let trigger=attackProbability[k]
            let recent=max(trigger,v.recent.max())
            let persistent=min(trigger,v.recent.x,v.recent.y)
            let prior=v.recent.x
            v.recent=SIMD3(trigger,prior,v.recent.y)
            let aboveBass=k>=12 && probability[k-12]>0.5 && levels[k-12]>0.1*top
            let supported=Self.trainedKeys.contains(k)
            if t-strike>=0.05 && t-strike<=0.14 && trigger>0.9 && confidence>0.8 {
                v.leadingEdge=strike
            }
            let revisiting=v.last>=0 && (v.held || t-v.last<=1.0)
            let stable=v.stable>=2
            var softUpper=false
            if let upperOctave,k==upperOctave.key,!v.held,oddAttack[k],
               t-strike>=0.05,t-strike<0.155,confidence>upperOctave.threshold {
                let bass=voices[k-12]
                softUpper=bass.held && bass.last>v.last && strike-bass.last>0.18
            }
            if (confidence>0.5 || softUpper) && levels[k]>0.0007 {
                active+=1
                let novel=levels[k]>max(0.0016,old[k]*2.4,top*0.065)
                if v.stable==0 || (novel && t-v.pending>0.14) {
                    v.pending=novel ? t-0.05 : -1
                    v.stable=0;v.score=0
                }
                v.stable+=1;v.score+=softUpper ? max(confidence,0.67):confidence
                v.missing=0
                let fresh=t-strike>=0.098 && t-strike<0.155 && strike>v.last+0.136
                let local=v.pending>v.last+0.14 && t-v.pending<0.15
                var repeated=false
                if v.held && fresh && levels[k]>top*0.12 {
                    repeated=attacks[k]>0.37 && levels[k]>old[k]*1.04
                    let alignedPriorFrames=zip(previousLevels.reversed(),history.dropLast().reversed())
                    if !repeated,let spectrum=history.last,
                       let (trough,reference)=alignedPriorFrames.min(by:{$0.0[k]<$1.0[k]}),
                       levels[k]>trough[k]*1.04 {
                        var flux:Float=0,partials:Float=0
                        for j in stride(from:4,through:22,by:3) {
                            let z=positions[k*48+j],i=Int(z)
                            guard i+1<spectrum.count else {continue}
                            let fraction=z-Float(i)
                            let value=spectrum[i]+(spectrum[i+1]-spectrum[i])*fraction
                            let before=reference[i]+(reference[i+1]-reference[i])*fraction
                            partials+=value
                            flux+=max(0,value-1.3*before)
                        }
                        let peak=max(0.001,spectrumPeak)
                        repeated=flux/max(0.018*peak,partials)>0.37
                    }
                }
                let ringing=v.last>=0 && old[k]>0.0007
                var onset:Double?
                var needsTreble=v.held || (ringing && !fresh && ![k-12,k+12].contains { q in
                    levels.indices.contains(q) && probability[q]>0.5 && levels[q]>top*0.12
                })
                if v.stable>=3 && (fresh || local && v.stable>=4) &&
                    (v.score/Float(v.stable)>0.66 || confidence>0.89) &&
                    (!v.held || local || repeated) && t-v.last>0.18 && (!ringing || oddAttack[k]) {
                    onset=fresh ? strike:v.pending
                } else if v.held && v.stable>=3 && confidence>0.90 && levels[k]>max(0.0016,top*0.35),
                          let dip=previousLevels.indices.min(by:{previousLevels[$0][k]<previousLevels[$1][k]}),
                          dip>0 && previousLevels.count-dip>=2 && previousLevels.count-dip<history.count,
                          min(old[k],levels[k])>previousLevels[dip][k]*1.45 {
                    let framesAgo=previousLevels.count-dip
                    let delay=framesAgo*hop+window.count/2
                    let at=t-Double(delay*divisor)/rate
                    // Beating in a chord can modulate the strongest bass note
                    // without a second hammer strike.
                    let overlap=probability.indices.contains{$0 != k && probability[$0]>0.5 && levels[$0]>top*0.065}
                    needsTreble=levels[k]<=max(top*0.75,v.peak*0.25) ||
                        (overlap && !oddPartialRecovered(k,framesAgo:framesAgo,floor:partialFloor))
                    if at-v.last>0.18 {onset=at}
                }
                // Shared partials alone cannot establish a second strike.
                if v.held,fresh,repeated,!local,onset != nil,levels[k]<old[k]*1.25,let spectrum=history.last,
                   let (trough,reference)=zip(previousLevels.reversed(),history.dropLast().reversed())
                       .min(by:{$0.0[k]<$1.0[k]}) {
                    let others=probability.indices.filter { q in
                        q != k && probability[q]>0.5 && levels[q]>max(top*0.065,trough[q]*2.4)
                    }
                    var gain:Float=0,own:Float=0,shared=false
                    for j in stride(from:1,through:19,by:6) {
                        let z=positions[k*48+j],i=Int(z)
                        guard i+1<spectrum.count else {continue}
                        if others.contains(where:{ q in
                            let f=positions[q*48+1]
                            return abs(z-f*max(1,(z/f).rounded()))<4096/Float(window.count)
                        }) {
                            shared=true
                            continue
                        }
                        let a=z-Float(i)
                        let value=spectrum[i]+a*(spectrum[i+1]-spectrum[i])
                        let before=reference[i]+a*(reference[i+1]-reference[i])
                        own+=value
                        gain+=max(0,value-before)
                    }
                    if shared && gain<=0.10*max(partialFloor,own) {onset=nil}
                }
                // Just after a dropout, a faint ringing note can cross the
                // confidence threshold again as the chord changes. Wait one
                // more hop unless the partials show a distinct new attack.
                let prominent=levels[k]>0.50*top
                if onset==nil,let restrike,v.held,v.stable>=3,confidence>0.90,
                   oddAttack[k] || restrike.audible.count==1,
                   v.stable>3 || prominent || attacks[k]>0.10 || restrike.audible.count==1,
                   levels[k]>max(0.0016,top*0.12,v.peak*0.25),restrike.at-v.last>0.18,
                   restrike.prior[k]>max(0.0007,v.peak*0.25),
                   hasIndependentAttack(k,audible:restrike.audible,floor:partialFloor,prominent:prominent) {
                    onset=restrike.at
                    needsTreble=false
                }
                if supported,onset != nil {
                    // A ringing note can cross the pitch threshold a second
                    // time. Look for a fresh envelope on that key, especially
                    // when the new bass also supplies its fundamental.
                    let strong=confidence>0.8 && attacks[k]>0.50 && levels[k]>0.25*top
                    if revisiting {
                        // In isolated octave practice the upper note may
                        // legitimately be much quieter than its bass.
                        let inChord=probability.indices.contains {q in
                            (q-k)%12 != 0 && (probability[q]>0.5 || voices[q].held) && levels[q]>0.065*top
                        }
                        if (recent<0.12 && !strong) || (inChord && aboveBass && max(trigger,prior)<0.75) {onset=nil}
                    } else if !softUpper {
                        if v.leadingEdge==strike && t-strike>0.18 && t-strike<0.23 && recent>0.65 && !struckRecently {
                            // A low note may stabilise several hops after the
                            // rest of its chord. Reuse the leading edge.
                            onset=strike
                        } else if !aboveBass && t-strike<=0.165 && recent<0.12 && !strong {
                            onset=nil
                        }
                    }
                }
                if let estimate=onset, !needsTreble || trebleRises.contains(where:{abs($0-estimate)<=0.048}) {
                    v.press(k+21,level:levels[k],at:estimate,into:&events)
                }
            } else {
                v.stable=0;v.missing+=1
                if v.held && v.missing>=5 {
                    v.released=t-0.05
                    events.append(Event(key:k+21,velocity:0,stamp:v.released));v.held=false
                }
            }
            // Only recover an already heard note. Three strong adjacent
            // frames and a separate hammer edge are required, never a score.
            if supported,persistent>=0.95,revisiting,t-v.last>0.275,struckRecently {
                // A new chord can brighten the upper partials of a decaying
                // note without replenishing its lower partials.
                let minimum=previousLevels.lazy.map{$0[k]}.min() ?? old[k]
                let renewed=levels[k]>old[k] || levels[k]>1.20*minimum
                let solid=stable && renewed && confidence>0.5 && levels[k]>max(0.0016,top*0.1)
                // The upper octave of an isolated bass strike can have
                // nearly the same envelope as the note itself. Only use
                // weaker pitch evidence within a chord.
                let octave=aboveBass && attacks[k]>0.37 && levels[k]>top*0.25 && confidence>0.35 &&
                    probability.indices.contains {q in
                        (q-k)%12 != 0 && probability[q]>0.5 && levels[q]>0.1*top
                    }
                if solid || octave {
                    v.press(k+21,level:levels[k],at:t-0.092,into:&events)
                }
            }
            voices[k]=v
        }
        if active==0 && previous<0.001 {levels=[Float](repeating:0,count:88)}
        previousLevels.append(levels)
        if previousLevels.count>7 {previousLevels.removeFirst()}
    }
}
