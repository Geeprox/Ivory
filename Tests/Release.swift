import AVFoundation

@main enum ReleaseTest {
    static func checkSampleDecay(_ piano:Grand) throws {
        let count=44100
        func decay(_ left:UnsafePointer<Float>,_ right:UnsafePointer<Float>)->Double {
            func power(_ start:Int)->Double {
                var sum=0.0
                for i in start..<(start+8820) {
                    sum+=Double(left[i]*left[i]+right[i]*right[i])
                }
                return sum
            }
            return 10*log10(power(33075)/power(11025))
        }
        var differences=[Double]()
        for pitch in [36,48,60,72,84] {
            for pedal in 0...1 {
                let url=PianoBank.b.appendingPathComponent("\(pitch)-2-\(pedal).flac")
                let file=try AVAudioFile(forReading:url)
                let buffer=AVAudioPCMBuffer(pcmFormat:file.processingFormat,frameCapacity:AVAudioFrameCount(count))!
                try file.read(into:buffer)
                precondition(file.processingFormat.channelCount==2 && file.processingFormat.sampleRate==44100 && buffer.frameLength==count)
                let pcm=buffer.floatChannelData!
                let reference=decay(pcm[0],pcm[1])
                var l=[Float](repeating:0,count:count),r=l
                piano.reset()
                ivoryRender(piano.piano,&l,&r,5292)
                piano.pedal(127*pedal)
                piano.play(13,pitch,73)
                ivoryRender(piano.piano,&l,&r,Int32(count))
                let delta=decay(l,r)-reference
                print("Model B decay vs recording",pitch,pedal,delta,"dB")
                differences.append(delta)
            }
        }
        precondition(differences.allSatisfy{$0.isFinite && abs($0)<1.5})
    }

    static func checkRecordedDamper() throws {
        let track:[UInt8]=[0,144,60,75, 10,176,64,24, 10,176,64,44, 10,176,64,95,
                           10,128,60,0, 10,176,64,86, 10,176,64,34, 10,176,64,0, 0,255,47,0]
        let header:[UInt8]=[77,84,104,100,0,0,0,6,0,0,0,1,0,100,77,84,114,107,0,0,0,UInt8(track.count)]
        let score=try MIDIReader.decode(Data(header+track),title:"Controller")
        let plan=PedalPlan.performance(score.notes,score:score,focus:[0])
        func levels(_ start:Double,_ end:Double=1)->[Int32] {
            Grand.sequence(score.notes,plan:plan,from:start,within:0..<end)
                .filter{$0.id<0}.map(\.velocity)
        }
        precondition(plan.events.map(\.down)==[true,false])
        precondition(plan.cues.map(\.level)==[24,95,34,0])
        precondition(abs(score.notes[0].release-0.30)<1e-6)
        precondition(levels(0)==[24,44,95,86,34,0],"Recorded pedal depths were discarded")
        precondition(levels(0.12,0.14)==[44,0] && levels(0.26)==[86,34,0])
        precondition(levels(0.32)==[34,0] && levels(0.36).isEmpty)
        let tail=Grand.sequence(score.notes,plan:plan,from:0.32).first{$0.id>=0}
        precondition(tail?.keyReleased==1 && tail?.release.frames==882)
        precondition(Grand.sequence(score.notes,plan:plan,from:0.36).isEmpty)
        let stream=(0..<17000).map {PedalEvent(time:Double($0)*0.001,level:20+$0%35)}
        let dense=PedalPlan.make(score.notes,events:stream,focus:[0],duration:18,bpm:90)
        let compact=Grand.sequence(score.notes,plan:dense,from:0)
        precondition(compact.count<=16384 && compact.filter{$0.id>=0}.count==2)
        let values=compact.filter{$0.id<0}.map(\.velocity)
        precondition(values.first==20 && values.max()==54 && values.last==0 && values.count>16000)
        func resume(_ first:Int,_ second:Int,_ delay:Double,_ rate:Double=1)->IvoryStep? {
            let data=[PedalEvent(time:0,level:first),PedalEvent(time:score.notes[0].end+delay,level:second)]
            let plan=PedalPlan.make(score.notes,events:data,focus:[0],duration:2,bpm:90)
            let start=score.notes[0].end+delay+0.04
            return Grand.sequence(score.notes,plan:plan,from:start,rate:rate).first{$0.id>=0}
        }
        let quiet=resume(10,60,0.4)!,raised=resume(60,10,0.4)!
        precondition(quiet.release.cutoff==raised.release.cutoff && quiet.release.gain<raised.release.gain)
        precondition(resume(10,127,0.02)!.release.damping==1)
        precondition(resume(10,127,0.02,0.25)!.release.damping<1)
        precondition(resume(10,127,0.4)!.release.damping<1)
        print("Recorded damper depth, teaching edges, seek and loop release passed")
    }

    static func checkPhrasing() {
        guard let model=PianistPhrasing.shared else { fatalError("Missing or invalid phrasing weights") }
        precondition(model.level[4]>0 && model.duration.contains{$0<0})
        // Equal-pitch pulses with a deliberate crescendo and a superimposed
        // accent on alternate attacks. Include a mid-phrase tempo change.
        let track=Track(id:0,name:"Pulse",instrument:.piano,count:32,sourceName:"Ivory Score Harmony RH")
        var score=Score(title:"Pulse",tracks:[track],notes:[],
                        tempos:[Tempo(beat:0,time:0,bpm:120),Tempo(beat:8,time:4,bpm:90)],
                        duration:10,meter:"4/4",isNight:false,initialTracks:[0],coverMIDI:Data())
        for i in 0..<32 {
            let t=score.time(beat:Double(i)/2)
            score.notes.append(Note(id:i,track:0,pitch:60,velocity:55+i+(i%2)*11,
                                    start:t,end:t+0.22,release:t+0.22))
        }
        let notes=Voicing.perform(score.notes,score)
        guard let pop=PopTouch.shared else {fatalError("Missing or invalid pop parameters")}
        let lane=PopContext(score.notes,score:score,lead:true)
        let direct=pop.interpret(score.notes,line:score.notes,score:score,sustained:{_ in false}).notes
        precondition(notes.map(\.velocity)==direct.map(\.velocity))
        precondition(zip(notes,score.notes).allSatisfy{n,src in
            n.id==src.id && n.start==src.start && n.end==src.end && n.pitch==src.pitch &&
            n.release==src.release && abs(n.velocity-src.velocity)<=9 &&
            n.connection==0  // Repeated keys do not acquire fictitious legato.
        })
        // Neither velocity nor key release is available to the trained
        // heads as a feature. Changing the targets must leave inputs fixed.
        var changed=score.notes
        for j in changed.indices {changed[j].velocity=50;changed[j].end=changed[j].start+0.1}
        func features(_ lane:PopContext)->[[Float]] {
            var rows=[[Float]]()
            lane.visit {_,_,x in rows.append(x)}
            return rows
        }
        precondition(features(lane)==features(PopContext(changed,score:score,lead:true)))
        for i in 32..<132 {
            let t=score.time(beat:Double(i)/2+4)
            changed.append(Note(id:i,track:0,pitch:60,velocity:60,start:t,end:t+0.1,release:t+0.1))
        }
        let spaced=PopContext(changed,score:score,lead:true)
        precondition(spaced.phrases.first==0..<32 && spaced.phrases.count>=3)
        precondition(spaced.phrases.flatMap{Array($0)}==Array(changed.indices))
        precondition(spaced.passages==[0..<32,32..<132])
        let context=features(spaced)
        precondition(context.allSatisfy{$0.count==96 && $0.allSatisfy{$0.isFinite && abs($0)<=1}})
        changed[32].pitch+=7
        let varied=features(PopContext(changed,score:score,lead:true))
        precondition(context[31]==varied[31] && context[40] != varied[40])
        let partner=features(PopContext(score.notes,score:score,lead:true,partner:score.notes))
        precondition(partner[4] != features(lane)[4])
        print("Pop model, feature isolation, phrase boundaries and repeats passed")
        func movement(_ line:[Note])->Int {
            zip(line,line.dropFirst()).reduce(0){$0+abs($1.0.velocity-$1.1.velocity)}
        }
        precondition(movement(notes)<movement(score.notes))
        precondition(notes.suffix(8).map(\.velocity).reduce(0,+)-notes.prefix(8).map(\.velocity).reduce(0,+)>8*16)
        let clock=PhraseClock(score.notes,score:score)
        var last=0.0
        for j in 1...1000 {
            let time=Double(j)/100,stamp=clock.play(time)
            precondition(abs(stamp-time)<=0.010001 && abs(clock.score(stamp)-time)<0.000001)
            precondition(abs(stamp-last-0.01)<=0.000181)
            last=stamp
        }
        precondition(last==score.duration)
        checkContour(score)
        var pickup=score
        pickup.notes=[72,67,63,60,48,60].enumerated().map { i,pitch in
            let t=Double(min(4,i))*0.35
            return Note(id:i,track:i==4 ? 1:0,pitch:pitch,velocity:72,start:t,
                        end:t+0.30,release:t+0.30,left:i==4)
        }
        pickup.pedalEvents=[PedalEvent(time:1.37,down:true),PedalEvent(time:2.4,down:false)]
        func plan(_ s:Score,_ natural:Bool=true)->PedalPlan {
            PedalPlan.performance(s.notes,score:s,focus:s.initialTracks,natural:natural)
        }
        let foot=plan(pickup)
        precondition(foot.coordinated && foot.events.map(\.down)==[true,false,true,false])
        precondition(foot.down(0.29) && foot.down(1.40) && !foot.down(1.46) && foot.down(1.52))
        precondition(!plan(pickup,false).down(0.29))
        var mixed=pickup
        mixed.pedalEvents[0]=PedalEvent(time:1.37,level:100)
        mixed.pedalEvents.append(PedalEvent(time:2.45,level:30))
        let coordinated=plan(mixed)
        precondition(coordinated.down(0.29) && coordinated.level(0.29)>0 && coordinated.level(1.52)==100)
        precondition(coordinated.level(2.46)==30)
        var scale=pickup
        scale.notes[1].pitch=70
        precondition(plan(scale).events.count==2)
        var rest=pickup
        rest.notes[1].end-=0.15
        precondition(plan(rest).events.count==2)
        var detached=pickup
        detached.notes[4].end=1.47
        precondition(plan(detached).events.count==2)
        var long=score
        long.notes[2].end=long.notes[2].start+1.0
        long.notes[2].release=long.notes[2].end
        long.notes[2].earlyLift=0.045
        long.notes.removeSubrange(3...5)
        let repeated=Voicing.perform(long.notes,long)
        precondition(repeated[2].connection>0.70 && repeated[1].connection==0)
        precondition(repeated[1].end<repeated[2].start)
        score.printed=PrintedScore()
        precondition(!PopTouch.applies(score.notes,score))
        precondition(Voicing.perform(score.notes,score).map(\.velocity)==score.notes.map(\.velocity))
        print("Phrase continuity, crescendo, clock bounds and printed score passed")
    }

    // A single rising and falling line that crosses multiple local phrases.
    // The two repeated backing keys have no dynamics of their own.
    static func checkContour(_ pulse:Score) {
        var score=pulse
        score.tempos=[Tempo(beat:0,time:0,bpm:120)]
        score.duration=29
        score.tracks.append(Track(id:1,name:"Bass",instrument:.piano,count:112,sourceName:"Ivory Score Harmony LH"))
        score.initialTracks=[0,1]
        score.notes=[]
        for i in 0..<56 {
            let t=Double(i)*0.5
            for (j,pitch) in [67,48,55].enumerated() {
                score.notes.append(Note(id:3*i+j,track:j==0 ? 0:1,pitch:pitch,velocity:j==0 ? 90-abs(30-i):46,
                                        start:t,end:t+0.43,release:t+0.43,left:j != 0))
            }
        }
        let take=Voicing.plan(score.notes,score)
        guard let contour=take.contour else {fatalError("Missing shared direction")}
        let voiced=Grand.sequence(take.notes,plan:PedalPlan(),from:0)
        let leaders=voiced.filter{$0.singingFrames>0}
        precondition(leaders.count==56 && leaders.allSatisfy{$0.velocity>0 && $0.pitch==67})
        precondition(score.notes.allSatisfy{!$0.singing})
        let travel=Note(id:4,track:0,pitch:65,velocity:60,start:0,end:0.25,release:0.25,
                        connection:1,singing:true,earlyLift:0.125)
        let clipped=Grand.sequence([travel],plan:PedalPlan(),from:0,within:0..<0.30)
        precondition(clipped[0].singingFrames==13230 && clipped[1].frame==11025)
        let resumed=Grand.sequence([travel],plan:PedalPlan(),from:0.1,within:0..<0.30)
        precondition(resumed[0].singingFrames==13230 && resumed[0].elapsed==4410)
        guard let recorded=BeatDynamics.shared else {fatalError("Missing performance statistics")}
        var even=score.notes.filter{$0.track==0}
        for i in even.indices {even[i].velocity=74}
        let flat=recorded.corrections(even,score:score)
        precondition(flat.count==54 && flat.values.allSatisfy{abs($0)<1e-9})
        var extra=even[30]
        extra.id=999;extra.pitch=48;extra.left=true;extra.track=1
        let backing=recorded.corrections(even+[extra],score:score)
        precondition(backing[30]! < 0 && backing[29]! > 0 && backing[31]! > 0)
        even.remove(at:29)
        precondition(recorded.corrections(even+[extra],score:score)[30]==nil)
        // The first chord has no previous melody ringing under it. The
        // same voicing in the middle of a phrase has more accumulated power.
        extra.velocity=58
        let melody=Set(even.map(\.id))
        let opening=BeatDynamics.balance([even[28],even[29],extra,even[30]],melody:melody)
        let alone=BeatDynamics.balance([even[29],extra,even[30]],melody:melody)
        precondition(opening[extra.id] == alone[extra.id] && opening[extra.id]! > 0)
        precondition(opening[extra.id] == opening[even[29].id] && opening[even[28].id] == nil)
        extra.start+=1;extra.end+=1;extra.release+=1
        let middle=BeatDynamics.balance([even[29],even[30],even[31],extra,even[32]],melody:melody)
        precondition(middle[extra.id]! < 0 && middle[even[31].id] == middle[extra.id])
        print("PASS recorded beat dynamics, joint energy, no correction across empty beats")
        let points=contour.points
        precondition(points.count==56 && points[30].level>points[3].level+3 &&
                     points[30].level>points[54].level+3)
        precondition(points[15].offset<0 && points[45].offset>0)
        precondition(contour.at(score.duration+3).level==0)
        precondition(zip(points,points.dropFirst()).allSatisfy{abs($0.level-$1.level)<2})
        func mean(_ range:Range<Int>,_ part:Int)->Double {
            range.map{Double(take.notes[3*$0+part].velocity)}.reduce(0,+)/Double(range.count)
        }
        precondition(mean(26..<34,1)+mean(26..<34,2)>mean(2..<10,1)+mean(2..<10,2))
        precondition(take.notes.indices.contains{j in j%3==1 && take.notes[j].velocity != take.notes[j+1].velocity})
        let clock=PhraseClock(score.notes,score:score,contour:contour)
        let replay=PhraseClock(score.notes,score:score)
        for i in 0...2900 {
            let t=Double(i)*0.01
            precondition(abs(clock.play(t)-replay.play(t))<1e-9 && abs(clock.score(clock.play(t))-t)<1e-8)
        }
        var concert=score
        concert.tracks[0]=Track(id:0,name:"Pulse",instrument:.piano,count:56,sourceName:"Ivory Score Concert RH")
        precondition(Voicing.plan(concert.notes,concert).contour != nil)
        score.study = .staccato
        precondition(Voicing.plan(score.notes,score).contour==nil)
        print("PASS shared 56-beat contour, independent inner voices and identical replay clock")
    }

    static func checkFingerChange(_ g:Grand) {
        let keys=[Note(id:1,track:0,pitch:60,velocity:82,start:0.40,end:0.70,release:0.70,finger:1),
                  Note(id:2,track:0,pitch:62,velocity:88,start:0.70,end:1.03,release:1.03,finger:2)]
        let played=Motion(keys,fixed:[1,2]).apply(keys)
        let queue=Grand.sequence(played,plan:PedalPlan(),from:0.40)
        let held=[IvoryStep(frame:0,id:1,pitch:60,velocity:82),
                  IvoryStep(frame:13230,id:1,pitch:60,velocity:0),
                  IvoryStep(frame:13230,id:2,pitch:62,velocity:88),
                  IvoryStep(frame:27783,id:2,pitch:62,velocity:0)]
        var early=held
        early[1].frame-=2205
        let chords=[60,64,67,71].enumerated().map { i,pitch in
            Note(id:i,track:0,pitch:pitch,velocity:76,start:i<2 ? 0.35:0.95,
                 end:i<2 ? 0.95:1.40,release:i<2 ? 0.95:1.40,finger:i%2==0 ? 1:3)
        }
        let planned=Motion(chords,fixed:[0,1,2,3],simplify:true).apply(chords)
        let dry=Grand.sequence(planned,plan:PedalPlan(),from:0.35)
        var instant=dry
        for i in instant.indices {instant[i].returnFrames=0}
        var baseline=chords
        for i in 0...1 {baseline[i].end=0.95-0.176;baseline[i].release=baseline[i].end}
        let old=Grand.sequence(baseline,plan:PedalPlan(),from:0.35)
        ivoryAcoustics(g.piano,0)
        for rate in [0.5,1.0] {
            let count=Int(31000/rate)
            func render(_ plan:[IvoryStep])->[Float] {
                var l=[Float](repeating:0,count:count),r=l
                g.reset()
                ivoryRender(g.piano,&l,&r,8192)
                precondition(g.schedule(plan,rate:rate,automatic:true))
                ivoryRender(g.piano,&l,&r,Int32(count))
                return l+r
            }
            func level(_ x:[Float],before frame:Int=13230)->Double {
                let change=Int(Double(frame)/rate)
                let window=1544
                return sqrt((change-window..<change).reduce(0.0){s,i in
                    s+Double(x[i]*x[i]+x[count+i]*x[count+i])
                }/Double(window*2))
            }
            let reference=render(held),cut=render(early),output=render(queue)
            let error=zip(reference,output).map{abs($0-$1)}.max()!
            let loss=20*log10(level(reference)/max(1e-10,level(cut)))
            print("Dry change",rate,"manual RMS",level(reference),"planned RMS",level(output),
                  "50 ms early RMS",level(cut),"early loss dB",loss,"max stereo deviation",error)
            guard level(reference)>0.0001,error<0.00001,queue.count==4,
                  queue[1].frame==13230,queue[2].frame==13230 else {
                print("FAIL: two adjacent fingers left a gap")
                exit(1)
            }
            let previous=level(render(old),before:26460)
            let immediate=level(render(instant),before:26460)
            let current=level(render(dry),before:26460)
            print("Dry chord",rate,"previous",previous,"planned",current,"dB",20*log10(current/previous))
            print("Key return",rate,"instant",immediate,"dB",20*log10(current/immediate))
            guard dry.count==8,previous>0.00001,current>previous,current>immediate*1.05 else {
                print("FAIL: dry chord lost its tail")
                exit(1)
            }
            let lifted=planned[0]
            func catchLevel(after seconds:Double)->Double {
                let plan=PedalPlan(events:[PedalEvent(time:lifted.end+seconds*rate,down:true),
                                           PedalEvent(time:1.8,down:false)])
                let steps=Grand.sequence([lifted],plan:plan,from:0.35)
                return level(render(steps),before:30500)
            }
            let caught=catchLevel(after:0.035),cleared=catchLevel(after:0.065)
            let dryTail=level(render(Grand.sequence([lifted],plan:PedalPlan(),from:0.35)),before:30500)
            let lateRatio=cleared/dryTail
            print("Early lift",rate,"35 ms catch",caught,"65 ms change",cleared,"late/dry",lateRatio)
            guard caught>0.0001,cleared<caught*0.8,abs(lateRatio-1)<0.001 else {
                print("FAIL: key return changed the pedal catch window")
                exit(1)
            }
        }
        g.reset()
        ivoryAcoustics(g.piano,1)
    }
    // Compare an isolated string with the same attack, pedal and dynamics
    // held to its written duration. Measure only the last 35 ms before the
    // written release. No audio is saved and no notes are inferred.
    static func checkTails(_ url:URL,_ g:Grand)throws {
        let score=try MIDIReader.read(url)
        let keys=Fingering.arrange(score,tracks:score.initialTracks,version:.playable)
        var motion=Motion(keys,simplify:true,pedalEvents:score.pedalEvents)
        let baseline=motion.apply(keys)
        let notes=Voicing.perform(baseline,score)
        let changed=zip(baseline,notes).filter{$0.velocity != $1.velocity}.count
        precondition(baseline.count==notes.count)
        for (a,b) in zip(baseline,notes) {
            precondition(a.id==b.id && a.pitch==b.pitch && a.start==b.start && a.end==b.end && a.release==b.release)
        }
        print("Phrasing",url.lastPathComponent,changed,"of",notes.count,"attacks voiced")
        let written=Dictionary(uniqueKeysWithValues:score.notes.map{($0.id,$0)})
        var clock=PhraseClock(baseline,score:score)
        var pedal=PedalPlan.performance(notes,score:score,focus:score.initialTracks)
        var nextStrike=[Int:Double](),nextPitch=[Int:Double]()
        for n in notes.reversed() {
            nextStrike[n.id]=nextPitch[n.pitch]
            nextPitch[n.pitch]=n.start
        }
        let window=1544
        var l=[Float](repeating:0,count:4096),r=l
        ivoryAcoustics(g.piano,0)
        func energy(_ n:Note,until end:Double,rate:Double)->Double {
            g.reset()
            ivoryRender(g.piano,&l,&r,4096)
            let steps=Grand.sequence([n],plan:pedal,from:n.start,within:n.start..<end,timing:clock)
            precondition(g.schedule(steps,rate:rate,automatic:true))
            var before=Int(((clock.play(end)-clock.play(n.start))*44100).rounded()/rate)-window
            precondition(before>=0)
            while before>0 {
                let block=min(before,4096)
                ivoryRender(g.piano,&l,&r,Int32(block))
                before-=block
            }
            ivoryRender(g.piano,&l,&r,Int32(window))
            return (0..<window).reduce(0.0){$0+Double(l[$1]*l[$1]+r[$1]*r[$1])}/Double(window*2)
        }
        // Compare time-matched audio with and without the demonstration
        // layer, in memory. This is a regression check, not a listening test.
        func passage(_ input:[Note])->[Float] {
            let start=notes.first!.start
            let steps=Grand.sequence(input,plan:pedal,from:start,within:start..<(start+20),timing:clock)
            g.reset()
            ivoryRender(g.piano,&l,&r,4096)
            precondition(g.schedule(steps,rate:1,automatic:true))
            var samples=[Float]()
            for _ in 0..<215 {
                ivoryRender(g.piano,&l,&r,4096)
                samples.append(contentsOf:l)
                samples.append(contentsOf:r)
            }
            return samples
        }
        let a=passage(baseline),b=passage(notes)
        var delta=0.0,power=0.0
        var peak:Float=0
        for i in a.indices {
            delta+=Double((a[i]-b[i])*(a[i]-b[i]))
            power+=Double(b[i]*b[i]);peak=max(peak,abs(b[i]))
        }
        precondition(power.isFinite && power>0 && delta.isFinite)
        if changed>0 {precondition(delta>0)}
        print("PCM",url.lastPathComponent,"peak",peak,"relative difference",sqrt(delta/power))
        func compare(_ hand:Bool,_ rate:Double,_ take:[Note]) {
            var early=0,carried=0,quiet=0,skipped=0
            var losses=[Double](),instant=[Double]()
            var exposed=0,recaught=0
            // Keep the exact same reference set at all speeds, including
            // keys whose previously shortened duration has been restored.
            for (n,normal) in zip(take,notes) where n.left==hand {
                guard let target=written[n.id],target.end-normal.end>0.040 else {continue}
                early+=1
                // A repeated pitch replaces the string. Don't count the
                // second strike as either decay or recovery of the first.
                let next=pedal.nextIndex(n.end)
                let ringing=pedal.down(n.end)
                if ringing && (next==pedal.events.count || pedal.events[next].time>=target.end) {carried+=1}
                if target.end-n.start>30 || (nextStrike[n.id] ?? .infinity)<target.end-0.00001 {
                    skipped+=1
                    continue
                }
                var held=n
                held.end=target.end
                let ref=energy(held,until:target.end,rate:rate)
                guard ref>1e-10 else {quiet+=1;continue}
                let level=energy(n,until:target.end,rate:rate)
                let loss=10*log10(ref/max(level,1e-15))
                losses.append(loss)
                var old=n
                old.earlyLift=0
                let prior=energy(old,until:target.end,rate:rate)
                instant.append(10*log10(ref/max(prior,1e-15)))
                let stop=ringing && next<pedal.events.count ? pedal.events[next].time:n.end
                if target.end-stop>0.04 {
                    exposed+=1
                    let index=next+(ringing ? 1:0)
                    if index<pedal.events.count && (clock.play(pedal.events[index].time)-clock.play(stop))/rate<0.05 {
                        recaught+=1
                    }
                }
                if loss>3,ProcessInfo.processInfo.environment["IVORY_TAILS"]=="1" {
                    let events=pedal.events[max(0,next-2)..<min(next+2,pedal.events.count)]
                    let nextHand=notes.first{$0.left==n.left && $0.start>n.start+0.025}
                    print("Loss",rate,hand ? "LH":"RH",n.start,"dB",loss,"length",n.end-n.start,
                          "short by",target.end-n.end,"next group after lift",(nextHand?.start ?? .infinity)-n.end,
                          "pedal ms from lift",events.map{($0.down,Int((($0.time-n.end)*1000).rounded()))})
                }
            }
            let worse=zip(losses,instant).filter{$0.0>$0.1+0.1}.count
            losses.sort()
            let p95=losses.isEmpty ? 0:losses[Int(Double(losses.count-1)*0.95)]
            print("Tails",url.lastPathComponent,hand ? "LH":"RH","rate",rate,"early",early,"pedal holds",carried,
                  "exposed",exposed,"catch within 50ms",recaught,
                  "skipped",skipped,"quiet",quiet,"measured",losses.count,"loss dB p95",p95,
                  "over 3/6/12dB",[3.0,6,12].map{limit in losses.filter{$0>limit}.count},"max",losses.last ?? 0)
            print("Paired",url.lastPathComponent,hand ? "LH":"RH",rate,
                  "instant over 3/6/12dB",[3.0,6,12].map{limit in instant.filter{$0>limit}.count},
                  "max",instant.max() ?? 0,"worse by >0.1dB",worse)
            precondition(early==losses.count+skipped+quiet && losses.allSatisfy(\.isFinite) && instant.allSatisfy(\.isFinite))
        }
        for rate in [1.0,0.5] {
            _=motion.pace(rate)
            let take=Voicing.perform(motion.apply(keys),score)
            precondition(zip(take,notes).allSatisfy{$0.id==$1.id && $0.start==$1.start && $0.end>=$1.end})
            clock=PhraseClock(motion.apply(keys),score:score)
            pedal=PedalPlan.performance(take,score:score,focus:score.initialTracks)
            compare(false,rate,take)
            compare(true,rate,take)
        }
        _=motion.pace(1)
        precondition(zip(motion.apply(keys),baseline).allSatisfy{$0.end==$1.end && $0.release==$1.release})
        g.reset()
        ivoryAcoustics(g.piano,1)
    }
    static func checkSeekPhase() {
        // A fractional seek must not round each subsequent event independently.
        // Exercise both sides of a sample boundary, including the pedal and
        // the elapsed age of a string that was already sounding.
        let line=(0..<12).map { j -> Note in
            let t=Double(j)*0.18437+0.010008
            return Note(id:j,track:0,pitch:53+j,velocity:56,start:t,end:t+0.16073,release:t+0.16073)
        }
        let pedal=PedalPlan(events:[PedalEvent(time:0.04839,down:true),PedalEvent(time:2.0817,down:false)])
        let whole=Grand.sequence(line,plan:pedal,from:0)
        for t in [0.07368,0.53551,1.25919] {
            let origin=Int32((t*44100).rounded())
            let part=Grand.sequence(line,plan:pedal,from:t)
            let expected=whole.filter{$0.frame>origin}
            let actual=part.filter{$0.frame>0}
            precondition(!actual.isEmpty && actual.count==expected.count)
            for (a,b) in zip(expected,actual) {
                precondition(a.id==b.id && a.velocity==b.velocity && a.frame==origin+b.frame)
            }
            let held=part.filter{$0.elapsed>0}
            precondition(!held.isEmpty)
            for key in held {
                let first=whole.first{$0.id==key.id && $0.velocity>0}!
                precondition(first.frame+key.elapsed==origin)
            }
        }
        print("Sample-locked attacks, releases, pedal and string ages after seek passed")
    }
    // Isolate one overlapping partial. The fundamental is a separate witness:
    // turning down the old key, the entire bass register or the mixer fails it.
    static func checkSharedPartial() {
        let hz=440*pow(2.0,-9.0/12),start=15435
        func pressure(_ pcm:[Float],_ frequency:Double)->Double {
            var re=0.0,im=0.0
            for i in 24255..<41895 {
                let phase=2 * Double.pi*frequency*Double(i)/44100
                let value=Double(pcm[i])*(1-cos(2 * Double.pi*Double(i-24255)/17640))
                re+=value*cos(phase)
                im+=value*sin(phase)
            }
            return hypot(re,im)/8820
        }
        for polarity in [1.0,-1.0] {
            let piano=ivoryCreate()!
            defer {ivoryDestroy(piano)}
            ivoryAcoustics(piano,0)
            for key:Int32 in [48,60] {
                var pcm=[Int16]()
                for i in 0..<44100 {
                    let phase=2 * Double.pi*hz*Double(key==48 ? i:i+start)/44100
                    let value=key==48 ? sin(phase/2)+sin(phase):polarity*sin(phase)
                    let sample=Int16(4096*value)
                    pcm.append(sample)
                    pcm.append(-sample) // a mono analysis would see silence
                }
                precondition(ivorySample(piano,key,0,1,pcm,44100)==1)
            }
            func render(_ protect:Bool,_ block:Int,seek:Int=0,tail:Int32?=nil)->[Float] {
                var l=[Float](repeating:0,count:44100),r=l
                ivoryReset(piano)
                ivoryRender(piano,&l,&r,4096)
                var queue=[IvoryStep(frame:0,id:-1,pitch:0,velocity:127),
                           IvoryStep(frame:0,id:0,pitch:48,velocity:58),
                           IvoryStep(frame:8820,id:0,pitch:48,velocity:0),
                           IvoryStep(frame:Int32(start),id:1,pitch:60,velocity:58)]
                if protect {queue[1].bassOverlapFrame=Int32(start)}
                if seek>0 {
                    queue.remove(at:2)
                    for j in 1...2 {
                        queue[j].elapsed=Int32(seek)-queue[j].frame
                        queue[j].frame=0
                        queue[j].keyReleased=1
                        queue[j].attackPedal=1
                    }
                }
                if let tail {
                    queue[3].velocity=26
                    var ringing=IvoryStep(frame:0,id:2,pitch:tail,velocity:40)
                    ringing.elapsed=2205
                    ringing.keyReleased=1
                    ringing.attackPedal=1
                    queue.insert(ringing,at:1)
                }
                precondition(ivorySchedule(piano,queue,Int32(queue.count),1,1)==1)
                for i in stride(from:seek,to:44100,by:block) {
                    let n=min(44100-i,block)
                    l.withUnsafeMutableBufferPointer { a in
                        r.withUnsafeMutableBufferPointer { b in
                            ivoryRender(piano,a.baseAddress!+i,b.baseAddress!+i,Int32(n))
                        }
                    }
                }
                precondition(zip(l,r).allSatisfy{$0 == -$1})
                return l
            }
            let ref=render(false,512),out=render(true,127)
            precondition(out==render(true,4096) && ref.prefix(start)==out.prefix(start))
            // After both hands lift, a seek must recover the overlap under
            // the pedal. Allow the new filter to settle before comparing.
            let resumed=render(true,251,seek:start+2205)
            let error=zip(resumed[30870...],out[30870...]).map{abs($0-$1)}.max()!
            precondition(error<0.0001)
            let fundamental=20*log10(pressure(out,hz/2)/pressure(ref,hz/2))
            let partial=20*log10(pressure(out,hz)/pressure(ref,hz))
            print("Stereo partial test",polarity,"fundamental dB",fundamental,"shared dB",partial)
            precondition(abs(fundamental)<0.05)
            if polarity>0 {precondition((-3.6 ... -1.0).contains(partial))}
            else {precondition(ref==out)}
            guard polarity>0 else {continue}
            // Each pair has identical PCM. Only the lower key in each
            // pair is harmonically related to the octave. Its third
            // partial reinforces the octave, or its fourth opposes it.
            for root:Int32 in [41,36] {
                var pcm=[Int16]()
                for i in 0..<46305 {
                    let phase=2 * Double.pi*hz*Double(i-2205)/44100
                    let value=root==41 ? sin(phase/3)+sin(phase):sin(phase/4)-sin(phase)
                    let sample=Int16(4096*value)
                    pcm.append(sample)
                    pcm.append(-sample)
                }
                for key in [root,root+1] {
                    precondition(ivorySample(piano,key,0,1,pcm,46305)==1)
                }
                let control=render(true,512,tail:root+1)
                let three=render(true,512,tail:root)
                precondition(three.prefix(start)==control.prefix(start))
                if root==36 {precondition(three==control);continue}
                let change=20*log10(pressure(three,hz)/pressure(control,hz))
                let body=20*log10(pressure(three,hz/2)/pressure(control,hz/2))
                print("Third string shared dB",change,"fundamental dB",body)
                precondition((-2.5 ... -0.4).contains(change) && abs(body)<0.05)
            }
        }
    }
    // The old partial and the octave start in quadrature. After 420 ms
    // they either reinforce, oppose, or the old partial has faded. Matching
    // only the first few cycles cannot distinguish these three cases.
    static func checkLateOctave() {
        let sr=44100,hit=17640,n=sr*2
        let hz=440*pow(2.0,-9.0/12)
        func pressure(_ x:[Float],_ f:Double)->Double {
            var a=0.0,b=0.0
            for i in hit+22050..<hit+39690 {
                let phase=2 * Double.pi*f*Double(i)/44100
                let v=Double(x[i])*(1-cos(2 * Double.pi*Double(i-hit-22050)/17640))
                a+=v*cos(phase);b+=v*sin(phase)
            }
            return hypot(a,b)
        }
        for sign in [1.0,-1.0,0.0] {
            let p=ivoryCreate()!
            defer {ivoryDestroy(p)}
            ivoryAcoustics(p,0)
            for key:Int32 in [48,60] {
                var pcm=[Int16]()
                for i in 0..<n {
                    let t=Double(i+(key==48 ? 0:hit))/44100
                    let a=2 * Double.pi*t*hz
                    let w=min(1,max(0,(t-0.79)/0.05))
                    let partial=(1-w)*cos(a)+w*sign*sin(a)
                    let value=key==48 ? 0.38*sin(a/2)+partial:sin(a)
                    let sample=Int16(5600*value*exp(-0.45*t))
                    pcm.append(sample);pcm.append(-sample)
                }
                precondition(ivorySample(p,key,0,1,pcm,Int32(n))==1)
                precondition(ivorySample(p,key,3,0,pcm,Int32(n))==1)
            }
            func render(_ guardBass:Bool,_ quantum:Int,seek:Int=0,interrupt:Bool=false)->[Float] {
                var l=[Float](repeating:0,count:n),r=l
                ivoryReset(p);ivoryRender(p,&l,&r,4096)
                var steps=[IvoryStep(frame:0,id:-1,pitch:0,velocity:127),
                           IvoryStep(frame:0,id:0,pitch:48,velocity:55),
                           IvoryStep(frame:8820,id:0,pitch:48,velocity:0),
                           IvoryStep(frame:Int32(hit),id:1,pitch:60,velocity:42)]
                if guardBass {steps[1].bassOverlapFrame=Int32(hit)}
                if interrupt {
                    steps.append(IvoryStep(frame:Int32(hit+8820),id:1,pitch:60,velocity:0))
                    steps.append(IvoryStep(frame:Int32(hit+8820),id:2,pitch:60,velocity:36))
                }
                if seek>0 {
                    steps.remove(at:2)
                    for k in 1...2 {
                        steps[k].elapsed=Int32(seek)-steps[k].frame
                        steps[k].frame=0;steps[k].keyReleased=1;steps[k].attackPedal=1
                    }
                }
                precondition(ivorySchedule(p,steps,Int32(steps.count),1,1)==1)
                for i in stride(from:seek,to:n,by:quantum) {
                    l.withUnsafeMutableBufferPointer { x in
                        r.withUnsafeMutableBufferPointer { y in
                            ivoryRender(p,x.baseAddress!+i,y.baseAddress!+i,Int32(min(quantum,n-i)))
                        }
                    }
                }
                return l
            }
            let raw=render(false,512),out=render(true,127)
            let delta=20*log10(pressure(out,hz)/pressure(raw,hz))
            let body=20*log10(pressure(out,hz/2)/pressure(raw,hz/2))
            print("Late octave",sign,"partial dB",delta,"body dB",body)
            precondition(out==render(true,1024) && raw.prefix(hit+4410)==out.prefix(hit+4410))
            if sign<=0 {precondition(raw==out);continue}
            precondition((-3.5 ... -0.7).contains(delta) && abs(body)<0.05,"Uncontrolled late octave")
            precondition(render(true,257,interrupt:true)==render(false,257,interrupt:true))
            let seek=render(true,257,seek:hit+8820)
            precondition(zip(out[(hit+22050)...],seek[(hit+22050)...]).allSatisfy{abs($0-$1)<0.0001})
        }
    }
    // A four-layer fixture keeps the bright bank test available even
    // on a clean checkout. Only the projected attack should change.
    static func checkHammerColour() {
        let piano=ivoryCreate()!
        defer {ivoryDestroy(piano)}
        ivoryAcoustics(piano,0)
        var pcm=[Int16]()
        for i in 0..<44100 {
            let t=2 * Double.pi*Double(i)/44100
            let s=Int16(3600*(sin(440*t)+sin(4400*t)))
            pcm.append(s);pcm.append(s)
        }
        for layer:Int32 in 0..<4 {
            precondition(ivorySample(piano,69,layer,0,pcm,44100)==1)
        }
        func take(_ automatic:Int32,_ velocity:Int32,_ connection:Float)->[Float] {
            var l=[Float](repeating:0,count:39690),r=l
            ivoryReset(piano)
            ivoryRender(piano,&l,&r,4096)
            var key=IvoryStep(frame:0,id:1,pitch:69,velocity:velocity)
            key.singingFrames=39690
            key.connection=connection
            precondition(ivorySchedule(piano,[key],1,1,automatic)==1)
            ivoryRender(piano,&l,&r,39690)
            return l
        }
        precondition(take(0,85,0)==take(1,85,0))
        precondition(take(0,55,1)==take(1,55,1))
        let original=take(0,85,1),played=take(1,85,1)
        precondition(original.suffix(11025)==played.suffix(11025))
        func db(_ hz:Double)->Double {
            func energy(_ data:[Float])->Double {
                var a=0.0,b=0.0
                for i in 2205..<11025 {
                    let t=2 * Double.pi*Double(i)*hz/44100
                    a+=Double(data[i])*sin(t)
                    b+=Double(data[i])*cos(t)
                }
                return a*a+b*b
            }
            return 10*log10(energy(played)/energy(original))
        }
        let body=db(440),edge=db(4400)
        print("Connected attack dB",body,edge,"unchanged tail")
        precondition(abs(body)<0.1 && (-4 ... -1).contains(edge))
    }
    static func checkPedalRefresh() {
        let track=Track(id:0,name:"Hands",instrument:.piano,count:10,sourceName:"Ivory Score Harmony RH")
        var score=Score(title:"Change",tracks:[track],notes:[],tempos:[Tempo(beat:0,time:0,bpm:90)],
                        duration:6,meter:"4/4",isNight:false,initialTracks:[0],coverMIDI:Data())
        let held=[PedalEvent(time:0,down:true),PedalEvent(time:5,down:false)]
        score.pedalEvents=held
        for (i,p) in [40,47,52,47,52,47,42,49,54,49].enumerated() {
            let t=Double(i)/3
            score.notes.append(Note(id:i,track:0,pitch:p,velocity:48,start:t,end:t+0.25,release:t+0.25,left:true))
        }
        func play(_ song:Score,_ natural:Bool=true)->PedalPlan {
            PedalPlan.performance(song.notes,score:song,focus:[0],natural:natural)
        }
        var unchanged=score
        unchanged.notes[6].pitch=40
        precondition(play(unchanged).events.count==2 && play(score,false).events.count==2)
        var recorded=score
        recorded.pedalEvents.insert(PedalEvent(time:1,level:96),at:1)
        precondition(play(recorded).playback.map(\.level)==[127,96,0])
        var sparse=score
        sparse.notes.removeAll{$0.start>0 && $0.start<2}
        precondition(play(sparse).events.count==2)
        var short=score
        short.notes[6].end=2.14
        precondition(play(short).events.count==2)
        var exposed=score
        exposed.notes.append(Note(id:10,track:0,pitch:72,velocity:64,start:1.5,end:1.9,release:1.9))
        exposed.notes.sort{$0.start<$1.start}
        precondition(play(exposed).events.count==2,"Don't clear an exposed melodic ending")
        let plan=play(score)
        precondition(plan.coordinated && plan.events.count==4,"Stale bass carried across new harmony")
        let up=plan.events[1],catchTime=plan.events[2].time
        precondition(up.level>0 && up.time>=2 && catchTime-up.time>0.065 && catchTime<2.24)
        precondition(!plan.down(up.time) && plan.down(catchTime) && plan.cues.map(\.time)==plan.events.map(\.time))
        let steps=Grand.sequence(score.notes,plan:plan,from:0)
        precondition(steps.filter{$0.id<0}.map{Int($0.velocity)}==plan.events.map(\.level))
        // The same bass entering after the partial change needs the same
        // density protection on playback and when seeking into the chord.
        var chord=score.notes
        chord.append(Note(id:10,track:0,pitch:72,velocity:64,start:2,end:3,release:3,singing:true))
        for p in 44...46 {
            chord.append(Note(id:p,track:0,pitch:p,velocity:38,start:1,end:1.3,release:1.3,left:true))
        }
        chord.sort{$0.start<$1.start}
        for t in [0,2.18] {
            let queue=Grand.sequence(chord,plan:plan,from:t)
            let root=queue.first{$0.id==6 && $0.velocity>0}
            precondition((root?.bassNeighbours ?? 0)>=6)
        }
        print("Damper refresh on changed bass, sparse and recorded controls passed")
    }
    static func checkPedalLanding() {
        let track=Track(id:0,name:"Hands",instrument:.piano,count:6,sourceName:"Ivory Score Harmony RH")
        var song=Score(title:"Landing",tracks:[track],notes:[],tempos:[Tempo(beat:0,time:0,bpm:90)],
                       duration:4,meter:"4/4",isNight:false,initialTracks:[0],coverMIDI:Data())
        song.pedalEvents=[PedalEvent(time:0,down:true),PedalEvent(time:2.6,down:false)]
        for (i,pitch) in [36,43,48,52,64,67].enumerated() {
            let t=[0.02,0.34,0.68,1.32,1.34,1.34][i]
            song.notes.append(Note(id:i,track:0,pitch:pitch,velocity:54,start:t,end:t+0.23,
                                   release:t+0.23,left:i<4))
        }
        func play(_ s:Score)->PedalPlan {
            PedalPlan.performance(s.notes,score:s,focus:s.initialTracks)
        }
        let plan=play(song)
        let actions=plan.cues
        precondition(plan.events.count==2 && actions.count==4 && plan.playback.count==6)
        precondition(actions[1].time>1.34 && actions[2].time<1.55 && actions[2].down)
        let inside=actions[1].time+0.04
        precondition((1..<64).contains(plan.level(inside)) && !plan.down(inside))
        let after=Grand.sequence(song.notes,plan:plan,from:actions[2].time+0.01)
        let old=after.first{$0.id==0}!
        precondition(old.keyReleased==1 && old.release.damping==1 && old.release.gain<1)
        var fast=song
        fast.tempos=[Tempo(beat:0,time:0,bpm:135)]
        let quicker=play(fast).cues
        precondition(quicker.count==4 && quicker[2].time<actions[2].time)
        var native=song
        native.pedalEvents.insert(PedalEvent(time:0.9,level:98),at:1)
        precondition(play(native).playback.map(\.level)==[127,98,0])
        var sparse=song
        sparse.notes.removeSubrange(1...2)
        var short=song
        short.notes[4].end=1.39
        var repeated=song
        for i in 0...2 {repeated.notes[i].pitch=36}
        var dry=song
        dry.pedalEvents[1]=PedalEvent(time:1.2,down:false)
        var interrupted=song
        interrupted.notes[2].end=1.39
        var passing=song
        passing.notes.removeLast()
        for s in [sparse,short,repeated,dry,interrupted,passing] {
            precondition(play(s).playback.count==2,"Unsafe half-pedal landing")
        }
        print("Dense pedal, held landing, switch exercise, automatic depth and seek passed")
    }

    static func checkPedalBrush() {
        // A shallow brush can leave a vibrating string for the return of
        // the foot. The return must neither restore its old gain nor catch
        // a string that was already stopped by an earlier, deeper lift.
        func contact(_ levels:[(Int32,Int32)],pitch:Int32=43)->IvoryRelease {
            var step=IvoryStep(frame:0,id:1,pitch:pitch,velocity:62)
            for (level,frames) in levels {ivoryAdvanceRelease(&step,level,frames)}
            return step.release
        }
        let partial=contact([(52,3969)])
        let caught=contact([(52,3969),(127,11025)])
        let stopped=contact([(0,3969),(127,11025)])
        precondition(caught.damping==1 && caught.gain==partial.gain && caught.gain<0.98,
                     "Light contact must leave a quieter tail at re-pedal")
        precondition(stopped.damping<1 && stopped.gain<caught.gain*0.35)
        let inner=contact([(52,3969)],pitch:52)
        let treble=contact([(52,3969)],pitch:72)
        precondition(partial.gain<inner.gain && inner.gain<treble.gain && treble.gain==1)
        precondition(contact([(32,3969)],pitch:72).gain<0.9)
        precondition(contact([(0,2646),(56,1323),(127,2205)]).damping<1)
        precondition(contact([(52,2205),(46,2205),(37,2205),(127,2205)]).damping<1,
                     "Changing CC64 depth must not reset the contact history")
        print("Half-pedal catch, accumulated contact and seated damper passed")
    }
    // Same stereo take, same pedal and release. Only the recorded pedal
    // flag changes. A mixer EQ or shortening the sample would fail here.
    static func checkPedalResonance() {
        let frames=66150
        var pcm=[Int16]()
        for i in 0...frames {
            let phase=2*Double.pi*110*Double(i)/44100
            let x=sin(phase)+0.6*sin(2*phase)
            pcm.append(Int16(4900*x))
            pcm.append(Int16(4200*x))
        }
        func play(_ wet:Bool,_ velocity:Int32=78,block:Int=256,acoustics:Int32=1,
                  delayed:Bool=false)->[Float] {
            let p=ivoryCreate()!
            defer {ivoryDestroy(p)}
            precondition(ivorySample(p,45,0,0,pcm,Int32(frames+1))==1)
            if wet {precondition(ivorySample(p,45,0,1,pcm,Int32(frames+1))==1)}
            ivoryAcoustics(p,acoustics)
            let note=IvoryStep(frame:0,id:1,pitch:45,velocity:velocity)
            let pedal=IvoryStep(frame:delayed ? 4410:0,id:-1,pitch:0,velocity:127)
            let lift=IvoryStep(frame:11025,id:1,pitch:45,velocity:0)
            let plan=delayed ? [note,pedal,lift]:[pedal,note,lift]
            precondition(ivorySchedule(p,plan,3,1,1)==1)
            var audio=[Float](repeating:0,count:2*frames)
            audio.withUnsafeMutableBufferPointer { buffer in
                let left=buffer.baseAddress!
                for at in stride(from:0,to:frames,by:block) {
                    ivoryRender(p,left+at,left+frames+at,Int32(min(block,frames-at)))
                }
            }
            return audio
        }
        func level(_ data:[Float],_ hz:Double)->Double {
            var sum=0.0
            for channel in 0...1 {
                var re=0.0,im=0.0
                for i in 44100..<frames {
                    let phase=2*Double.pi*hz*Double(i)/44100
                    let x=Double(data[i+channel*frames])
                    re+=x*cos(phase);im+=x*sin(phase)
                }
                sum+=re*re+im*im
            }
            return 10*log10(sum)
        }
        let dry=play(false),wet=play(true),raw=play(true,acoustics:0)
        precondition(raw==play(false,acoustics:0))
        let loud=play(false,127),pedalled=play(true,127)
        for first in [0,frames] {
            let attack=first..<(first+2205)
            precondition(loud[attack]==pedalled[attack],"Changed the initial hammer transient")
        }
        precondition(play(true,12)==play(false,12),"A quiet pedal take lost its resonance")
        precondition(play(true,delayed:true)==play(false,delayed:true),"Late pedal changed a dry take")
        precondition(wet==play(true,block:97) && wet==play(true,block:4096))
        let duplicate=level(dry,110)-level(wet,110)
        let neighbour=level(wet,220)-level(dry,220)
        print("Pedal recording unison reduction dB",duplicate,"octave change",neighbour)
        precondition((0.45...1.7).contains(duplicate),"Excess self-drive on a recorded pedal take")
        precondition(abs(neighbour)<0.05 && level(wet,220)>level(raw,220)+0.3,
                     "Suppressed sympathetic response from a different string")
        precondition(level(wet,110)>level(raw,110),"Lost the original sampled body")
    }

    static func checkFeltContact() {
        func contact(_ pitch:Int32,_ depth:Int32,_ legato:Float)->IvoryRelease {
            var s=IvoryStep(frame:0,id:0,pitch:pitch,velocity:54)
            s.connection=legato
            ivoryAdvanceRelease(&s,depth,1323)
            return s.release
        }
        let low=contact(40,0,0),slow=contact(40,0,1),upper=contact(76,0,0)
        precondition(low.filter<upper.filter && low.gain>upper.gain)
        precondition(slow.filter>low.filter && slow.gain>low.gain)
        precondition(contact(40,32,0).filter>low.filter)
        precondition(contact(90,0,0).filter==1 && contact(40,127,0).gain==1)
    }
    static func checkStringBody() {
        // The same falling treble layer should retain its own decay. No
        // reinforcement of the hammer, a steady recording or a dry tap.
        func take(_ automatic:Int32,_ ratio:Double,_ connection:Float)->[Float] {
            let p=ivoryCreate()!
            defer {ivoryDestroy(p)}
            ivoryAcoustics(p,0)
            var pcm=[Int16]()
            for i in 0..<44100 {
                let v=Int16((i<8000 ? 1:ratio)*7200*sin(2*Double.pi*1046*Double(i)/44100))
                pcm.append(v);pcm.append(v)
            }
            for layer:Int32 in 0..<4 {precondition(ivorySample(p,84,layer,0,pcm,44100)==1)}
            var key=IvoryStep(frame:0,id:1,pitch:84,velocity:54)
            key.connection=connection
            key.singingFrames=22050
            precondition(ivorySchedule(p,[key],1,1,automatic)==1)
            var l=[Float](repeating:0,count:39690),r=l
            ivoryRender(p,&l,&r,39690)
            return l
        }
        precondition(take(0,1,1)==take(1,1,1) && take(0,0.14,0)==take(1,0.14,0))
        let raw=take(0,0.14,1),supported=take(1,0.14,1)
        precondition(raw.prefix(4410)==supported.prefix(4410) && raw.suffix(2205)==supported.suffix(2205))
        func body(_ d:[Float])->Double {d[11025..<17640].reduce(0){$0+Double($1*$1)}}
        let gain=10*log10(body(supported)/body(raw))
        print("Fast-fading GP2 fixture body dB",gain)
        guard (0.45...1.4).contains(gain) else {print("Insufficient or excessive treble support");exit(1)}
    }
    static func main() throws {
        setbuf(stdout,nil)
        #if CORE_TEST
        try Movement.checkRig()
        try Movement.checkTransition()
        Movement.checkHandoffs()
        Movement.checkCamera()
        #endif
        try checkRecordedDamper()
        checkPhrasing()
        checkSeekPhase()
        checkSharedPartial()
        checkLateOctave()
        checkHammerColour()
        checkFeltContact()
        checkPedalResonance()
        checkStringBody()
        checkPedalRefresh()
        checkPedalBrush()
        checkPedalLanding()
        let c5=ProcessInfo.processInfo.environment["IVORY_C5"]=="1"
        let modelB=ProcessInfo.processInfo.environment["IVORY_MODEL_B"]=="1"
        let loadStart=ProcessInfo.processInfo.systemUptime
        guard let g=Grand.select(modelB ? .modelB:c5 ? .salamander:.steinway) else {fatalError("No local piano samples")}
        print("Bank load seconds",ProcessInfo.processInfo.systemUptime-loadStart,g.bank.rawValue)
        if modelB {precondition(g.bank == .modelB && g.pedalSamples==126)}
        print("PCM samples",g.count,"pedal",g.pedalSamples)
        precondition(c5 ? g.bank == .salamander && g.count==480:g.pedalSamples>10)
        let root=URL(fileURLWithPath:CommandLine.arguments[1])
        if modelB {try checkSampleDecay(g)}
        func render(_ duration:Double)->[Float] {
            let frames=Int((44100*duration).rounded())
            var l=[Float](repeating:0,count:frames),r=l
            ivoryRender(g.piano,&l,&r,Int32(frames))
            return l
        }
        func rms(_ data:[Float])->Double {
            sqrt(data.reduce(0){$0+Double($1*$1)}/Double(data.count))
        }
        func stroke(_ strength:Int,_ enabled:Int32?=nil)->[Float] {
            if let enabled {ivoryAcoustics(g.piano,enabled)}
            g.reset();_=render(0.12)
            g.pedal(127);g.play(1,62,strength)
            _=render(0.02)
            return render(0.35)
        }
        let initial=stroke(75),enabled=stroke(75,1),bypassed=stroke(75,0)
        let added=rms(zip(bypassed,enabled).map(-))
        let difference=rms(zip(initial,enabled).map(-))
        print("Acoustic default vs enabled",difference,"body + strings",added,"versus",rms(bypassed))
        precondition(added>0.00001 && added<0.6*rms(bypassed) && difference<added*0.1)
        ivoryAcoustics(g.piano,1)
        func test(_ pedal:Int)->[Double] {
            g.reset();_=render(0.1)
            g.play(1,60,86)
            _=render(0.15)
            g.pedal(pedal)
            var data=[rms(render(0.25))]
            g.play(1,60,0)
            _=render(0.05)
            data.append(rms(render(0.11)))
            _=render(0.14)
            data.append(rms(render(0.20)))
            _=render(0.3)
            data.append(rms(render(0.15)))
            g.pedal(0)
            _=render(0.9)
            data.append(rms(render(0.1)))
            print("CC64",pedal,"RMS",data)
            return data
        }
        let dry=test(0),half=test(40),wet=test(127)
        // The consolidated bank has a common late decay per key. Mixing
        // two neighbouring layers must never null that decay.
        if g.count==198 && g.pedalSamples==78 {
            ivoryAcoustics(g.piano,0)
            func held(_ pitch:Int,_ velocity:Int,_ pedal:Int)->Double {
                g.reset();_=render(0.06)
                g.pedal(pedal);g.play(8,pitch,velocity)
                _=render(3.15)
                return rms(render(0.18))/pow(Double(velocity)/100,1.28)
            }
            for (pitch,pedal,levels) in [(66,0,[86,93,99,113]),(60,127,[33,53,73]),(63,0,[32,45,53,59])] {
                let levelsRMS=levels.map{held(pitch,$0,pedal)}
                let range=20*log10(levelsRMS.max()!/levelsRMS.min()!)
                print("Late decay",pitch,pedal,levels,"gain-normalized spread dB",range)
                precondition(levelsRMS.min()!>1e-6 && range<5)
            }
            ivoryAcoustics(g.piano,1)
        }
        func sequence(_ chunks:[Int],_ scheduled:Bool, singing:Bool=false, detached:Bool=false)->[Float] {
            g.reset();_=render(0.1)
            var steps=[IvoryStep(frame:701,id:1,pitch:60,velocity:87),
                       IvoryStep(frame:1509,id:-1,pitch:0,velocity:127),
                       IvoryStep(frame:7023,id:1,pitch:60,velocity:0),
                       IvoryStep(frame:9821,id:2,pitch:64,velocity:90),
                       IvoryStep(frame:12134,id:-1,pitch:0,velocity:0),
                       IvoryStep(frame:16731,id:2,pitch:64,velocity:0)]
            if singing {
                steps[0].connection=1;steps[0].singingFrames=8100
                steps[3].connection=1;steps[3].singingFrames=6910
                steps[3].velocity=56
            }
            if detached {
                steps[0].singingFrames=6322
                steps[3].singingFrames=6910
            }
            ivoryAcoustics(g.piano,0)
            var out=[Float]()
            if scheduled {
                precondition(ivorySchedule(g.piano,steps,Int32(steps.count),1,1)==1)
                var i=0
                while out.count<22050 {
                    out+=render(Double(min(chunks[i%chunks.count],22050-out.count))/44100)
                    i+=1
                }
            } else {
                for s in steps {
                    out+=render(Double(Int(s.frame)-out.count)/44100)
                    if s.id<0 {g.pedal(Int(s.velocity))} else {g.play(Int(s.id),Int(s.pitch),Int(s.velocity))}
                }
                out+=render(Double(22050-out.count)/44100)
            }
            return out
        }
        let ideal=sequence([],false)
        precondition(ideal==sequence([512],true) && ideal==sequence([127,4096,335,8192],true))
        let shaped=sequence([512],true,singing:true)
        precondition(shaped==sequence([127,4096,335,8192],true,singing:true))
        precondition(ideal==sequence([256],true,detached:true))
        precondition(ideal==sequence([512],true)) // no gain or pedal carry into a student's replay
        print("PASS deterministic sample-aware playback and unmodified player replay")
        // Fingers leave 190 ms before the next chord. Distinguish a held
        // pedal from a pedal lifted in the gap or pressed again too late.
        func pickup(_ foot:Int32,_ lead:Bool)->Double {
            g.reset();_=render(0.12)
            var pattern=[IvoryStep(frame:0,id:1,pitch:48,velocity:35),
                         IvoryStep(frame:0,id:2,pitch:60,velocity:46),
                         IvoryStep(frame:4410,id:-1,pitch:0,velocity:127),
                         IvoryStep(frame:9261,id:1,pitch:48,velocity:0),
                         IvoryStep(frame:9261,id:2,pitch:60,velocity:0),
                         IvoryStep(frame:17640,id:3,pitch:64,velocity:83),
                         IvoryStep(frame:26460,id:3,pitch:64,velocity:0)]
            pattern[1].singingFrames=9261;pattern[1].connection=0.65
            if lead {pattern[5].singingFrames=8820}
            if foot<2 {pattern.insert(IvoryStep(frame:9720,id:-1,pitch:0,velocity:0),at:5)}
            if foot==1 {pattern.insert(IvoryStep(frame:15600,id:-1,pitch:0,velocity:127),at:6)}
            precondition(g.schedule(pattern,rate:1,automatic:true))
            return rms(render(0.09))
        }
        let isolated=pickup(2,false)
        precondition(isolated==pickup(0,true) && isolated==pickup(1,true))
        precondition(pickup(2,true)>isolated*1.03)
        print("PASS continuous pedal carries a released melody, a late pedal does not")
        g.reset();_=render(0.1)
        precondition(ivorySchedule(g.piano,[IvoryStep(frame:4410,id:77,pitch:63,velocity:80)],1,0.5,1)==1)
        precondition(rms(render(0.1))<0.00001)
        ivorySpeed(g.piano,1)
        precondition(rms(render(0.05))<0.00001 && rms(render(0.08))>0.01)
        g.reset();_=render(0.15);ivoryAcoustics(g.piano,1)
        print("Variable audio blocks identical, rate change passed")
        // Change tempo under a sounding note. Compare against the exact
        // same score with the later releases planned from the start.
        func switchSpeed(_ live:Bool)->[Float] {
            g.reset();_=render(0.18)
            let next=[IvoryStep(frame:0,id:11,pitch:53,velocity:73),
                      IvoryStep(frame:9831,id:12,pitch:60,velocity:78),
                      IvoryStep(frame:13000,id:11,pitch:53,velocity:0),
                      IvoryStep(frame:13720,id:12,pitch:60,velocity:0)]
            var earlier=next
            earlier[3].frame=11250
            earlier.swapAt(2,3)
            precondition(g.schedule(live ? earlier:next,rate:1,automatic:true))
            let before=render(0.08)
            if live {precondition(ivoryRetime(g.piano,next,Int32(next.count),0.5)==1)}
            else {ivorySpeed(g.piano,0.5)}
            return before+render(0.8)
        }
        // Key action noise has a fresh random phase on each playback.
        ivoryAcoustics(g.piano,0)
        let edited=switchSpeed(true),reference=switchSpeed(false)
        let liveError=zip(edited,reference).map{abs($0-$1)}.max()!
        print("Live tempo edit with ongoing attacks and revised releases, peak difference",liveError)
        precondition(rms(edited)>0.0001 && liveError<0.00001)
        checkFingerChange(g)
        // Let the render thread run past a practice boundary with no UI tick.
        // Reference: a pianist releases the held key and pedal at the mark,
        // without striking either of the notes belonging to the next phrase.
        func renderQueue(_ steps:[IvoryStep],_ rate:Double,_ duration:Double)->[Float] {
            g.reset();ivoryAcoustics(g.piano,0);_=render(0.18)
            precondition(g.schedule(steps,rate:rate,automatic:true))
            return render(duration)
        }
        let lead=Note(id:1,track:0,pitch:60,velocity:73,start:0.1,end:0.79,release:1)
        // Replay the same physical sample through a short brush, both
        // from the attack and from inside the pedal's return stroke.
        do {
            let gesture=[127,60,54,60,127]
            func tail(_ pitch:Int,_ levels:[Int],held:Bool=false,from:Double=0)->[Float] {
                let key=Note(id:1,track:0,pitch:pitch,velocity:73,start:0.1,end:held ? 0.86:0.2,release:1)
                let points=zip([0.0,0.32,0.34,0.39,0.41],levels).map{PedalEvent(time:$0,level:$1)}
                let foot=PedalPlan.make([key],events:points,focus:[0],duration:1,bpm:80)
                let line=Grand.sequence([key],plan:foot,from:from)
                return Array(renderQueue(line,1,0.8-from).suffix(8820))
            }
            let bass=tail(43,gesture),full=tail(43,[127]),stopped=tail(43,[127,0,0,0,127])
            precondition(rms(stopped)<rms(bass) && rms(bass)<0.98*rms(full))
            precondition(tail(43,gesture,held:true)==tail(43,[127],held:true))
            precondition(tail(72,gesture)==tail(72,[127]))
            for time in [0.36,0.48] {
                let error=rms(zip(bass,tail(43,gesture,from:time)).map(-))/max(1e-8,rms(bass))
                precondition(error<0.01,"Pedal catch differs after seek")
            }
            print("Shallow return, sustained treble, held bass and partial seek passed")
        }
        do {
            var key=lead
            key.end=0.22
            for depths in [[10,60],[60,10],[127,34],[32,127]] {
                let levels=[PedalEvent(time:0.18,level:depths[0]),PedalEvent(time:0.32,level:depths[1])]
                let plan=PedalPlan.make([key],events:levels,focus:[0],duration:1,bpm:80)
                let line=Grand.sequence([key],plan:plan,from:0)
                let seek=Grand.sequence([key],plan:plan,from:0.4)
                let complete=renderQueue(line,1,0.56)
                let partial=renderQueue(seek,1,0.16)
                let a=Array(complete.suffix(4410)),b=Array(partial.suffix(4410))
                let error=rms(zip(a,b).map(-))/max(1e-8,rms(a))
                print("Partial pedal during seek",depths,"relative error",error)
                precondition(rms(a)>1e-7 && error<0.01)
            }
        }
        let boundary=0.5
        let crossing=[lead,Note(id:2,track:0,pitch:67,velocity:93,start:boundary,end:0.82,release:1),
                      Note(id:3,track:0,pitch:76,velocity:80,start:boundary+0.006,end:1,release:1)]
        let wetPlan=PedalPlan(events:[PedalEvent(time:0.1,down:true),PedalEvent(time:1,down:false)])
        do {
            let low=Note(id:41,track:1,pitch:41,velocity:64,start:0.1,end:0.26,release:1,left:true)
            var next=low
            next.id=48;next.pitch=50;next.velocity=1;next.start=0.4;next.end=0.8
            var line=lead
            line.singing=true
            let duet=[low,line,next]
            let steps=Grand.sequence(duet,plan:wetPlan,from:0)
            let layer=steps.filter{$0.id != 1}
            let alone=Grand.sequence([low,next],plan:wetPlan,from:0)
            precondition(layer.first{$0.velocity>0 && $0.id==41}?.bassOverlapFrame==13230)
            precondition(Grand.sequence([low,line],plan:wetPlan,from:0).allSatisfy{$0.bassOverlapFrame==0})
            precondition(Grand.sequence([low,lead,next],plan:wetPlan,from:0).allSatisfy{$0.bassOverlapFrame==0})
            precondition(Grand.sequence(duet,plan:PedalPlan(),from:0).allSatisfy{$0.bassOverlapFrame==0})
            // Six nearly silent keys cannot justify suppressing the whole
            // bass tail. Check a real accumulation separately.
            let background=(0..<6).map { i in
                Note(id:100+i,track:1,pitch:30+i,velocity:1,start:0.12+Double(i)*0.03,
                     end:0.14+Double(i)*0.03,release:1)
            }
            func layers(_ start:Double,_ strength:Int=1)->[IvoryStep] {
                let pad=background.map { n in var n=n;n.velocity=strength;return n }
                return Grand.sequence([low,line]+pad+[next],plan:wetPlan,from:start)
                    .filter{$0.id != 1}
            }
            for rate in [0.5,1.0] {
                let isolated=renderQueue(alone,rate,0.9/rate)
                let sparse=renderQueue(layer,rate,0.9/rate)
                precondition(rms(zip(isolated,sparse).map(-))<0.00001)
                var unmodified=layers(0)
                for i in unmodified.indices {unmodified[i].bassOverlapFrame=0}
                let ref=renderQueue(unmodified,rate,0.9/rate)
                let mix=renderQueue(layers(0),rate,0.9/rate)
                let seek=renderQueue(layers(0.6),rate,0.3/rate)
                let clean=Int(0.4*44100/rate)
                precondition(rms(zip(ref.prefix(clean),mix.prefix(clean)).map(-))<0.00001)
                precondition(ref==mix)
                var dense=layers(0,35)
                let guarded=renderQueue(dense,rate,0.9/rate)
                for i in dense.indices {dense[i].bassOverlapFrame=0}
                let full=renderQueue(dense,rate,0.9/rate)
                precondition(full.prefix(clean)==guarded.prefix(clean))
                precondition(rms(zip(full,guarded).map(-))>0.0001)
                precondition(rms(Array(guarded.suffix(4410)))>0.35*rms(Array(full.suffix(4410))))
                let error=rms(zip(seek.dropFirst(600),mix.suffix(seek.count).dropFirst(600)).map(-))
                precondition(error<0.00001)
            }
            print("Overlapping bass, single pedal tail and seek passed")
        }
        // Hold an isolated note with identical timing and velocity. A
        // register adjustment must not eat into the decay after the hammer.
        for (pitch,velocity) in [(60,90),(89,50),(89,90)] {
            let note=Note(id:0,track:0,pitch:pitch,velocity:velocity,start:0,end:1.1,release:1.1)
            var singing=note
            singing.singing=true
            let raw=renderQueue(Grand.sequence([note],plan:PedalPlan(),from:0),1,1)
            let voiced=renderQueue(Grand.sequence([singing],plan:PedalPlan(),from:0),1,1)
            func ratio(_ range:Range<Int>)->Double {
                let a=rms(Array(raw[range])),b=rms(Array(voiced[range]))
                precondition(a>1e-7 && b>1e-7)
                return 20*log10(b/a)
            }
            let onset=ratio(441..<4410),tail=ratio(17640..<35280)
            if pitch==89 && velocity==90 {
                precondition((-2.1 ... -1.0).contains(onset) && abs(onset-tail)<0.25)
            } else {
                precondition(abs(onset)<0.01 && abs(tail)<0.01)
            }
            print("Treble projection, onset and tail dB",pitch,velocity,onset,tail)
        }
        let expected=[IvoryStep(frame:4410,id:-1,pitch:0,velocity:127),
                      IvoryStep(frame:4410,id:1,pitch:60,velocity:73),
                      IvoryStep(frame:22050,id:-1,pitch:0,velocity:0),
                      IvoryStep(frame:22050,id:1,pitch:60,velocity:0)]
        var valid=true
        for rate in [0.5,1.0] {
            let scheduled=Grand.sequence(crossing,plan:wetPlan,from:0,within:0..<boundary)
            let ref=renderQueue(expected,rate,1.2/rate)
            let heard=renderQueue(scheduled,rate,1.2/rate)
            let end=Int(boundary*44100/rate)
            let tail=rms(Array(heard[end..<(end+1700)]))
            let difference=rms(zip(heard,ref).map(-))
            let fromStart=renderQueue(Grand.sequence([lead],plan:wetPlan,from:0),rate,0.5/rate)
            let resumed=renderQueue(Grand.sequence([lead],plan:wetPlan,from:0.3),rate,0.2/rate)
            let seekError=rms(zip(resumed.dropFirst(600),fromStart.suffix(resumed.count).dropFirst(600)).map(-))
            print("Boundary",rate,"waveform error",difference,"tail",tail,"pedalled seek error",seekError)
            if tail<0.0001 || difference>0.00001 || seekError>0.00001 {valid=false}
            let catchPlan=PedalPlan(events:[PedalEvent(time:0.3,down:true),PedalEvent(time:0.9,down:false)])
            var tone=lead
            tone.end=0.3
            let full=renderQueue(Grand.sequence([tone],plan:catchPlan,from:0),rate,0.75/rate)
            let restart=renderQueue(Grand.sequence([tone],plan:catchPlan,from:0.5),rate,0.25/rate)
            let delta=rms(zip(restart.dropFirst(600),full.suffix(restart.count).dropFirst(600)).map(-))
            print("Pedal catches release",rate,"continuous",rms(Array(full.suffix(restart.count))),"resumed",rms(restart),"error",delta)
            if rms(restart)<0.001 || delta>0.00001 {valid=false}
            tone.end=0.19
            if Grand.sequence([tone],plan:catchPlan,from:0.5).contains(where:{$0.id==1}) {valid=false}
        }
        var prior=lead
        prior.start=0.12
        prior.end=0.300009
        let offsetPlan=PedalPlan(events:[PedalEvent(time:0.300015,down:true),PedalEvent(time:0.9,down:false)])
        let interval=0.10001..<1.0
        let fromLoop=Grand.sequence([prior],plan:offsetPlan,from:interval.lowerBound,within:interval)
        let afterSeek=Grand.sequence([prior],plan:offsetPlan,from:0.5,within:interval)
        let afterUp=Grand.sequence([prior],plan:offsetPlan,from:0.91,within:interval)
        let newer=Note(id:2,track:0,pitch:60,velocity:71,start:0.40,end:0.65,release:0.9)
        let replay=Grand.sequence([prior,newer],plan:offsetPlan,from:0.5,within:interval)
        guard fromLoop.filter({$0.frame==8820}).map(\.id)==[-1,1],
              afterSeek.contains(where:{$0.id==1 && $0.keyReleased==1}),afterUp.isEmpty,
              replay.filter({$0.id>=0 && $0.velocity>0}).map(\.id)==[2] else {
            print("FAIL: loop origin, release or repeated note on seek");exit(1)
        }
        if !valid {print("FAIL: practice boundary or pedalled attack changed");exit(1)}
        let final=[IvoryStep(frame:0,id:1,pitch:60,velocity:73),
                   IvoryStep(frame:4410,id:1,pitch:60,velocity:0)]
        let expectedSeek=renderQueue(final,1,0.25)
        g.reset();_=render(0.18)
        var accepted=0
        for i in 0..<32 {
            ivoryEnd(g.piano)
            let plan=i==31 ? final:[IvoryStep(frame:0,id:2,pitch:66,velocity:72)]
            if g.schedule(plan,rate:1,automatic:true) {accepted+=1}
        }
        let seekDiff=rms(zip(expectedSeek,render(0.25)).map(-))
        print("Rapid selection count",accepted,"final waveform error",seekDiff)
        guard accepted==32 && seekDiff<0.00001 else {exit(1)}
        // Keep a real sample ringing while replacing *future* events.
        // Compare both channels throughout the handoffs and the next
        // attack, without resetting the piano between those two windows.
        let consumer=DispatchQueue(label:"ivory.tests.render")
        final class Capture {
            var l=[Float](),r=[Float]()
            func append(_ piano:OpaquePointer,_ frames:Int) {
                var left=[Float](repeating:0,count:frames),right=left
                ivoryRender(piano,&left,&right,Int32(frames))
                l+=left;r+=right
            }
        }
        func beginHeld() {
            g.reset();_=render(0.18)
            g.play(91,52,84)
        }
        let control=Capture(),captured=Capture()
        beginHeld()
        control.append(g.piano,128*(8*64+44))
        precondition(g.schedule(final,rate:1,automatic:true))
        control.append(g.piano,11025)
        beginHeld()
        let future=[IvoryStep(frame:441000,id:3,pitch:60,velocity:72)]
        var handedOff=0
        for _ in 0..<128 {
            consumer.async {
                for _ in 0..<8 {captured.append(g.piano,64)}
            }
            for _ in 0..<128 where g.schedule(future,rate:1,automatic:true) {handedOff+=1}
            consumer.sync {captured.append(g.piano,44)}
        }
        precondition(g.schedule(final,rate:1,automatic:true))
        captured.append(g.piano,11025)
        precondition(captured.l.count==control.l.count && captured.r.count==control.r.count)
        let gapL=rms(zip(control.l,captured.l).map(-)),gapR=rms(zip(control.r,captured.r).map(-))
        let signal=rms(Array(control.l.prefix(128*(8*64+44))))
        print("Concurrent render and replacement count",handedOff,"held RMS",signal,"stereo error",gapL,gapR)
        guard handedOff==16384 && signal>0.001 && gapL<0.00001 && gapR<0.00001 else {exit(1)}
        // An isolated held key is also a seek regression fixture. Compare
        // rendered samples after the short anti-click ramp, not just events.
        for (pitch,touch) in [(60,Float(0)),(76,Float(0.8))] {
            let held=Note(id:81,track:0,pitch:pitch,velocity:77,start:0,end:0.42,release:0.85,connection:touch)
            let pedal=PedalPlan(events:[PedalEvent(time:0.12,down:true),PedalEvent(time:0.85,down:false)],recorded:true)
            func resume(_ t:Double,automatic:Bool=true)->[Float] {
                g.reset();ivoryAcoustics(g.piano,0);_=render(0.14)
                let queue=Grand.sequence([held],plan:pedal,from:t)
                precondition(g.schedule(queue,rate:1,automatic:automatic))
                return render(0.80-t)
            }
            let continuous=resume(0)
            for t in [0.25,0.60] {
                let part=resume(t)
                let difference=zip(part.dropFirst(600),continuous.suffix(part.count).dropFirst(600)).map(-)
                print("Resume",t,"error RMS",rms(difference),"signal",rms(part))
                precondition(rms(part)>0.001 && rms(difference)<0.00001)
            }
            precondition(rms(resume(0.6,automatic:false))<0.00001)
            precondition(Grand.sequence([held],plan:pedal,from:0.91).isEmpty)
            precondition(Grand.sequence([held],plan:pedal,from:0.25,within:0.21..<0.85).allSatisfy{$0.id<0})
        }
        ivoryAcoustics(g.piano,1)
        func recapture(_ gap:Double,_ depth:Int=127)->Double {
            g.reset();_=render(0.12)
            g.play(19,64,83);g.pedal(127);_=render(0.21)
            g.play(19,64,0);g.pedal(0);_=render(gap)
            g.pedal(depth);_=render(0.36)
            return rms(render(0.13))
        }
        ivoryAcoustics(g.piano,0)
        let settled=recapture(0.086,0),lateHalf=recapture(0.086,40)
        precondition(abs(settled-lateHalf)<max(settled*0.001,1e-8),"Late partial pedal reopened a damped string")
        ivoryAcoustics(g.piano,1)
        let caught=recapture(0.015),cleared=recapture(0.086)
        print("Brief catch versus full pedal change",caught,cleared)
        precondition(caught>0.001 && cleared<caught*0.1)
        precondition(dry[1]>dry[0]*0.05 && dry[2]>dry[3] && dry[3]<dry[1]*0.005)
        precondition(half[2]>dry[2] && wet[2]>half[2] && wet[3]>dry[3]*50 && wet[4]<wet[3]*0.01)
        func overlap(_ a:Bool,_ b:Bool)->[Float] {
            g.reset();_=render(0.12)
            if a {g.play(1,60,76)}
            _=render(0.25);g.play(1,60,0)
            if b {g.play(2,67,76)}
            return render(0.18)
        }
        let a=overlap(true,false),b=overlap(false,true),both=overlap(true,true)
        let residual=rms(a.indices.map{a[$0]+b[$0]-both[$0]})
        precondition(rms(a)>0.0001 && rms(b)>0.0001 && residual<0.1*rms(both))
        print("overlap RMS",rms(a),rms(b),rms(both),"residual",residual)
        // Isolate a held voice in a simultaneous attack, clearing the other
        // string by its id. Check both orders, including a pedal change.
        func independent(_ extra:Bool,_ reverse:Bool,_ pedal:Bool)->[Float] {
            g.reset();_=render(0.18)
            if pedal {g.pedal(127)}
            if extra && reverse {g.play(71,60,83)}
            g.play(72,67,78)
            if extra && !reverse {g.play(71,60,83)}
            _=render(0.19)
            if extra {g.play(71,60,0)}
            _=render(0.26)
            if pedal {g.pedal(0)}
            _=render(0.89)
            return render(0.18)
        }
        for wet in [false,true] {
            let solo=independent(false,false,wet)
            let pair=independent(true,false,wet)
            let swapped=independent(true,true,wet)
            let error=rms(zip(pair,solo).map(-))/rms(solo)
            print("Held voice after adjacent release",wet,"relative RMS error",error)
            precondition(rms(solo)>0.001 && error<0.015 && rms(zip(pair,swapped).map(-))<0.0001)
        }
        // A late lift from the first attack must not damp a restrike.
        g.reset();_=render(0.22)
        g.play(81,64,76);_=render(0.18)
        g.play(82,64,76);_=render(0.04);g.play(81,64,0)
        _=render(0.83)
        let repeated=rms(render(0.12))
        g.play(82,64,0);_=render(0.98)
        precondition(repeated>0.001 && rms(render(0.12))<repeated*0.01)
        // Keep velocity fixed and move only the restrike by one string
        // period. A small change of rubato must not turn into a new accent
        // when two copies of the same recorded key happen to be in phase.
        var spreads=[Double]()
        for key in [52,60,67,72,79] {
            let period=1/(440*exp2(Double(key-69)/12))
            for down in [0,127] {
                var levels=[Double]()
                for step in 0...10 {
                    g.reset();_=render(0.04)
                    g.pedal(down);g.play(81,key,75)
                    _=render(0.29+period*Double(step)/10)
                    g.play(81,key,0);_=render(0.01)
                    g.play(82,key,75);_=render(0.01)
                    let signal=rms(render(0.095))
                    precondition(signal.isFinite && signal>0.001)
                    levels.append(signal)
                }
                spreads.append(20*log10(levels.max()!/levels.min()!))
            }
        }
        print("Repeated key timing sweep, attack spread dB",spreads)
        guard spreads.max()! < 1.5 else {
            print("FAIL: equal-velocity restrikes depend on the phase of the previous sample")
            exit(1)
        }
        for boundary in [53,73,93] {
            let a=stroke(boundary-1,0),b=stroke(boundary,0)
            let step=rms(zip(a,b).map(-))/rms(a)
            print("velocity step",boundary,step)
            precondition(step<0.18)
        }
        ivoryAcoustics(g.piano,1)
        for path in CommandLine.arguments.dropFirst(2) {
            try checkTails(URL(fileURLWithPath:path),g)
        }
        let file=root.appendingPathComponent("line.json")
        guard FileManager.default.fileExists(atPath:file.path) else {return}
        let rows=try JSONDecoder().decode([[Double]].self,from:Data(contentsOf:file))
        let notes=rows.enumerated().map{i,n -> Note in
            var note=Note(id:i,track:0,pitch:Int(n[2]),velocity:Int(n[3]),start:n[0],end:n[1],release:n[1])
            if n.count>5 {
                note.reading=PianoReading(source:.attack,heard:note.pitch,check:false,repeated:false,
                                          bass:n[4]<0 ? nil:Int(n[4]),harmony:n[5]<0 ? nil:Int(n[5]))
            }
            return note
        }
        var score=Score.demo
        score.study=nil;score.notes=notes;score.duration=226.626;score.isAudio=true;score.isolatedPiano=Data()
        let keys=Fingering.arrange(score,tracks:[0],version:.line)
        let performance=Motion(keys,fixed:Set(keys[score.exercise!].map(\.id))).apply(keys)
        let plan=PedalPlan.make(performance,events:[],focus:[0],duration:226.626,bpm:85)
        print("pedal events",plan.events.count,plan.events.filter{43...45 ~= $0.time})
        var stripped=performance
        for i in stripped.indices {stripped[i].reading=nil}
        let old=PedalPlan.make(stripped,events:[],focus:[0],duration:226.626,bpm:85)
        let shifted=plan.events.filter{e in !e.down && !old.events.contains{abs($0.time-e.time)<0.01}}.count
        print("harmonic plan changed lifts",shifted)
        precondition(zip(plan.events,plan.events.dropFirst()).allSatisfy{$0.time<$1.time && $0.down != $1.down})
        let start=43.2,stop=54.4
        let format=Grand.format
        let buffer=AVAudioPCMBuffer(pcmFormat:format,frameCapacity:AVAudioFrameCount((stop-start+1.3)*44100))!
        buffer.frameLength=buffer.frameCapacity
        g.reset();_=render(0.12)
        var events=[(Double,Int,Int,Int)]()
        for n in performance where n.start>=start && n.start<stop {
            events.append((n.start,n.id,n.pitch,n.velocity));events.append((min(n.end,stop),n.id,n.pitch,0))
        }
        for e in plan.events where e.time>=start && e.time<stop {events.append((e.time,-1,0,e.down ? 127:0))}
        events.append((stop,-1,0,0))
        var pos=0
        func fill(_ end:Int) {
            if end<=pos {return}
            ivoryRender(g.piano,buffer.floatChannelData![0]+pos,buffer.floatChannelData![1]+pos,Int32(end-pos))
            pos=end
        }
        for (t,id,key,vel) in events.sorted(by:{$0.0<$1.0}) {
            fill(Int((t-start)*44100))
            if id<0 {g.pedal(vel)} else {g.play(id,key,vel)}
        }
        fill(Int(buffer.frameLength))
        let output=try AVAudioFile(forWriting:root.appendingPathComponent("preview.wav"),settings:AVAudioFormat(commonFormat:.pcmFormatInt16,sampleRate:44100,channels:2,interleaved:true)!.settings)
        try output.write(from:buffer)
    }
}
