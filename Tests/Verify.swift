import MetalKit

@main enum Verify {
    static func main() throws {
        setbuf(stdout,nil)
        let root=URL(fileURLWithPath:CommandLine.arguments[1])
        let reference=root.appendingPathComponent("comparison.mid")
        let song=try MIDIReader.read(FileManager.default.fileExists(atPath:reference.path) ? reference:PracticeFiles.midi)
        print("Piano roles",song.initialTracks,"opening",song.notes.filter{$0.track==0}.prefix(5).map(\.pitch),"beat 44",song.time(beat:44))
        print(song.title,song.duration,song.meter,song.tempos,song.tracks.map(\.count))
        precondition(song.isNight && song.tracks.count>=8 && song.tracks[6].count>0 && song.tracks[7].count>0)
        precondition(song.notes.filter{$0.track==0}.prefix(5).count==5)
        precondition(abs(song.time(beat:44)-32.068)<0.01)
        let input=MIDIInput()
        var presses=[Int]()
        var pedals=[Int]()
        input.onPedal={pedals.append($0)}
        input.onKey={p,v in presses.append(v>0 ? p:-p)}
        input.receive([0x90,62,88,67,60,0xb0,64,127,0x80,62,0,67,0])
        precondition(presses==[62,67,-62,-67] && pedals==[127])
        input.receive([0xb0,64,0])
        precondition(pedals==[127,0] && presses.count==4 && Set(presses)==Set([62,67,-62,-67]))
        let body:[UInt8]=[0,0x90,60,80,10,0xb0,64,127,15,0x80,60,0,30,0xb0,64,0,0,0xff,47,0]
        let midi=Data([77,84,104,100,0,0,0,6,0,0,0,1,0,100,77,84,114,107,0,0,0,UInt8(body.count)]+body)
        let fixture=try MIDIReader.decode(midi,title:"Pedal")
        precondition(fixture.pedalEvents.map(\.down)==[true,false] && fixture.notes[0].end<fixture.notes[0].release)
        let scale=Study.together.score.notes
        precondition(scale.filter{!$0.left}.map(\.finger)==[1,2,3,1,2,3,4,5,4,3,2,1,3,2,1])
        precondition(scale.filter(\.left).map(\.finger)==[5,4,3,2,1,3,2,1,2,3,1,2,3,4,5])
        var studyPlans=[Study:(notes:[Note],path:Motion)]()
        var scaleFrames=0
        for study in Study.allCases {
            let lesson=study.score
            let coach=Lesson(store:nil)
            coach.song=lesson;coach.focus=[0];coach.version = .playable;coach.rebuild()
            guard let motion=coach.motion else {print("FAIL: missing hand plan",study.title);exit(1)}
            let built=coach.notes
            studyPlans[study]=(built,motion)
            print("Study",study.title,built.count,"limited",motion.limitedNotes.count)
            for n in built {
                let state=Performance(StageInput(time:n.start+0.012,notes:built,motion:motion),size:V2(1280,800))
                if state.uniforms[5][n.left ? 2:3]<0.5 || state.unavailable.contains(n.id) {
                    print("Hidden study",study.title,n.id,n.label)
                }
                precondition(state.uniforms[5][n.left ? 2:3]>=0.5 && !state.unavailable.contains(n.id))
            }
            if study == .rightScale {
                print("C scale wrist",motion.right.map{Int($0.wrist.x*100)})
                precondition(abs(motion.right[3].wrist.x-motion.right[2].wrist.x)<1.8)
            }
            precondition(built.map(\.finger)==lesson.notes.map(\.finger) && motion.limitedNotes.isEmpty)
            if [.rightScale,.leftScale,.together].contains(study) {
                for frame in 0...Int(lesson.duration*60) {
                    let input=StageInput(time:Double(frame)/60,notes:built,motion:motion)
                    let state=Performance(input,size:V2(1440,900))
                    guard !state.limited else {
                        print("FAIL: missing fingering during scale",study.title,frame,state.unavailable)
                        exit(1)
                    }
                    scaleFrames+=1
                }
            }
        }
        print("Scale frames without fallback",scaleFrames)
        let melody=Fingering.arrange(song,tracks:[6,7],version:.line)
        precondition(!melody.isEmpty && zip(melody,melody.dropFirst()).allSatisfy{$0.end<=$1.start})
        let plan=PedalPlan.make(melody,events:[],focus:[6,7],duration:song.duration,bpm:85)
        precondition(plan.events.count>2 && plan.events.count%2==0 && !plan.down(song.duration))
        precondition(zip(plan.events,plan.events.dropFirst()).allSatisfy{$0.time<$1.time && $0.down != $1.down})
        let lineURL=root.appendingPathComponent("line.json")
        do {
            let rows:[[Double]]
            if FileManager.default.fileExists(atPath:lineURL.path) {
                rows=try JSONDecoder().decode([[Double]].self,from:Data(contentsOf:lineURL))
            } else {
                rows=Study.song.score.notes.map{[$0.start,$0.end,Double($0.pitch),Double($0.velocity)]}
            }
            let line=rows.enumerated().map{i,n in Note(id:i,track:0,pitch:Int(n[2]),velocity:Int(n[3]),start:n[0],end:n[1],release:n[1])}
            var score=Score.demo
            score.study=nil;score.isAudio=true;score.isolatedPiano=Data();score.notes=line;score.duration=226.627
            let excerpt=score.exercise!
            let input=Fingering.arrange(score,tracks:[0],version:.line)
            let motion=Motion(input,fixed:Set(input[excerpt].map(\.id)))
            let human=motion.apply(input)
            let short=human[excerpt]
            if FileManager.default.fileExists(atPath:lineURL.path) {Movement.assess(human,motion)}
            let hidden=human.filter {n in
                let frame=Performance(StageInput(time:n.start+0.016,notes:human,motion:motion),size:V2(1280,800))
                return frame.uniforms[5][n.left ? 2:3]<0.4 || frame.unavailable.contains(n.id)
            }
            print("Piano line",human.count,"hidden",hidden.count,human.dropFirst(excerpt.lowerBound).prefix(23).map{($0.left ? "L":"R")+String($0.finger)+" "+$0.label})
            precondition(short.map(\.finger)==[1,3,2,1,5] && hidden.isEmpty)
            let held=Performance(StageInput(time:short.last!.start,notes:human,motion:motion,interval:short.first!.start-0.5..<short.last!.start+0.2),size:V2(1280,800))
            precondition(held.uniforms[5].z==0 && held.uniforms[5].w>0.50)
            let phrase=Lesson(store:nil)
            phrase.song=score;phrase.focus=[0];phrase.ready=true;phrase.rebuild()
            #if !STAGE_ONLY
            phrase.firstPhrase()
            precondition(phrase.loop && phrase.version == .line && phrase.targets.filter{$0.start>=phrase.a && $0.start<phrase.b}.map(\.pitch)==short.map(\.pitch))
            phrase.mark=short.first!.start+0.001;phrase.tick()
            let still=Performance(phrase.stage,size:V2(2080,1300))
            precondition(still.labels.first?.1=="1" && phrase.waiting?.pitches==[62])
            print("Waiting at D4, projected fingertip",still.labels[0].0,"five finger positions", (0..<5).map{still.joints[22+$0*4+3].x})
            phrase.pause()
            #endif
        }
        let piano=PianoAudio()
        var ready=false
        let loadStart=ProcessInfo.processInfo.systemUptime
        piano.configure(song){labels,error,running,actual in
            print("Audio ready seconds",ProcessInfo.processInfo.systemUptime-loadStart)
            print("Live audio graph",labels.count,labels[0] ?? "-",labels[6] ?? "-",error ?? "ok")
            precondition(running && error==nil && labels.count==song.tracks.count && actual != nil && labels[6]==actual?.title)
            ready=true
        }
        while !ready && ProcessInfo.processInfo.systemUptime-loadStart<12 {
            RunLoop.current.run(until:Date().addingTimeInterval(0.02))
        }
        guard ready else {print("FAIL: audio was not ready in 12 seconds");exit(1)}
        piano.silence()
        var a=Fingering.arrange(song,tracks:song.initialTracks,version:.playable)
        precondition(a.allSatisfy{(1...5).contains($0.finger)})
        print(a.prefix(8).map{($0.label,$0.left,$0.finger,$0.start)})
        let path=Motion(a,simplify:true)
        print("inner notes simplified",path.omitted.count)
        a=path.apply(a)
        var reduced=0,missingFinger=0
        Movement.checkCamera()
        let practice=Lesson(store:nil)
        practice.song=Score.demo;practice.focus=[0];practice.part = .left;practice.mode = .wait
        practice.rebuild();practice.ready=true
        let first=practice.targets[0]
        practice.seek(first.start);practice.play()
        precondition(practice.waiting?.pitches==[first.pitch])
        practice.key(first.pitch+1,64);practice.key(first.pitch+1,0)
        precondition(practice.waiting != nil && practice.results.wrong==1)
        practice.key(first.pitch,64);practice.key(first.pitch,0)
        precondition(practice.waiting==nil && practice.results.hits==1)
        practice.pause()
        precondition(Performance(practice.stage,size:V2(1280,800)).uniforms[5].w==0)
        print("Left-hand wait, wrong note, correct note, release passed")
        let clock=Lesson(store:nil)
        clock.song=Study.rightFive.score;clock.focus=[0];clock.ready=true
        clock.studyRun(.tempo)
        precondition(clock.countIn==2)
        clock.mark=clock.nextClick;clock.tick()
        precondition(clock.countIn==1)
        clock.mark=clock.nextClick;clock.tick()
        precondition(clock.countIn==0)
        clock.key(60,77);clock.key(60,0)
        precondition(clock.results.hits==1)
        clock.pause()
        let foot=Lesson(store:nil)
        foot.song=Study.change.score;foot.mode = .wait;foot.focus=[0];foot.pedalMode = .manual
        foot.rebuild();foot.ready=true
        let firstKey=foot.targets[0],firstEvent=foot.pedalPlan.events[0]
        foot.seek(firstKey.start);foot.play()
        precondition(foot.waiting != nil)
        foot.key(firstKey.pitch,76)
        foot.mark=firstEvent.time+0.001;foot.tick()
        precondition(foot.pedalTarget?.down==true)
        foot.pedalInput(shift:true)
        foot.key(firstKey.pitch,0)
        precondition(foot.pressed.isEmpty && foot.pedalLevel==127 && foot.pedalHits==1 && foot.pedalTarget==nil)
        foot.mark=foot.targets[1].start+0.001;foot.tick()
        precondition(foot.waiting != nil)
        foot.key(foot.targets[1].pitch,78)
        foot.mark=foot.pedalPlan.events[1].time+0.001;foot.tick()
        precondition(foot.pedalTarget?.down==false)
        foot.pedalInput(shift:false)
        precondition(foot.pedalHits==2 && foot.pedalLevel==0)
        foot.mark=foot.pedalPlan.events[2].time+0.001;foot.tick()
        foot.pedalInput(midi:101)
        precondition(foot.pedalHits==3 && foot.pedalLevel==101 && foot.pedalMisses==0)
        foot.pause()
        precondition(foot.pedalLevel==0 && foot.pressed.isEmpty)
        print("Pedal wait, independent hand lift, new key, clear, re-pedal, reset passed")
        let changes=PedalPlan(events:[PedalEvent(time:1,down:true),PedalEvent(time:2,down:false),
                                      PedalEvent(time:2.086,down:true),PedalEvent(time:3,down:false)])
        var cue=PedalCue(plan:changes,time:1.5,rate:0.5,limit:3.1)
        precondition(cue.active && cue.travel==1 && cue.subtitle=="1.0 秒后换踏")
        cue.time=2.073
        precondition(!cue.active && cue.travel==0 && cue.subtitle=="现在踩下")
        cue.manual=0;cue.target=changes.events[2];cue.time=2.086
        precondition(!cue.active && cue.subtitle=="现在踩下")
        cue.manual=125;cue.target=nil;cue.limit=2.9
        precondition(cue.active && cue.subtitle=="自己踩")
        let clockSample=StageClock(origin:3,host:0.5,speed:0.5,limit:4)
        precondition(clockSample.score(1.5)==3.5 && clockSample.score(5)==4)
        var failed=[Note](), overlap=0, visible=0, inactive=0
        for n in a {
            let pose=Performance(StageInput(time:n.start+0.013,notes:a,motion:path),size:V2(1440,900))
            let u=pose.lens.project(V3(n.x,0,6.4))/V2(1440,900)
            precondition(u.x>0.01 && u.x<0.99 && u.y<0.84)
            if pose.unavailable.contains(n.id) {failed.append(n)}
            if pose.tips[n.id]==nil {inactive+=1}
            if let p=pose.tips[n.id],(0...1440).contains(pose.lens.project(p).x) {visible+=1}
            if pose.uniforms[5][n.left ? 2:3]<0.2 {reduced+=1}
            if !pose.labels.contains(where: { point,number,left in
                left==n.left && number==String(n.finger) && (0...1440).contains(point.x) && (0...900).contains(point.y)
            }) {missingFinger+=1}
            let j=pose.joints
            let ll=V3(j[3].x,j[3].y,j[3].z),rr=V3(j[25].x,j[25].y,j[25].z)
            if simd_distance(ll,rr)<0.78 && min(pose.uniforms[5].z,pose.uniforms[5].w)>0.1 {overlap+=1}
        }
        for anchor in (path.left+path.right).filter({!$0.safe}).prefix(5) {
            print("REACH",anchor.t,anchor.notes.map{($0.label,$0.finger,$0.x,anchor.pose.activeTips[$0.id] ?? .zero)},anchor.wrist)
        }
        print(Dictionary(grouping:failed,by:{$0.finger}).mapValues{$0.count})
        print("TOTAL",a.count,"failed",failed.count,"inactive",inactive,"overlap",overlap,"visible",visible,"reduced",reduced,"missing digits",missingFinger)
        guard failed.isEmpty && inactive==0 && overlap==0 && visible==a.count && reduced==0 && missingFinger==0 else {
            print("Hand pose verification failed",failed.map{($0.start,$0.label)})
            exit(1)
        }
        precondition(path.omitted.count<=8)
        let model=root.appendingPathComponent("nmp.mlmodelc")
        let audio=try SongReader.read(PracticeFiles.backing,modelURL:model)
        let arranged=Fingering.arrange(audio,tracks:audio.initialTracks,version:.playable)
        let easy=Fingering.arrange(audio,tracks:audio.initialTracks,version:.easy)
        let routed=Motion(arranged,simplify:true)
        let pianoNotes=routed.apply(arranged)
        print("Song exercise",pianoNotes.count,"easy",easy.count,"unavailable",routed.limitedNotes.count)
        print(pianoNotes.prefix(5).map{($0.label,$0.left,$0.finger)})
        precondition(easy.count<pianoNotes.count && easy.allSatisfy{!$0.left})
        precondition(pianoNotes.prefix(5).map(\.pitch)==arranged.prefix(5).map(\.pitch))
        let intro=Performance(StageInput(time:pianoNotes[0].start,notes:pianoNotes,motion:routed,
                                          lead:5,interval:0..<pianoNotes[5].start),size:V2(1280,800))
        precondition(intro.bars.count==10 && intro.labels.first?.1=="5")
        var audioFallback=0
        for n in pianoNotes {
            let f=Performance(StageInput(time:n.start+0.013,notes:pianoNotes,motion:routed),size:V2(1280,800))
            if f.uniforms[5][n.left ? 2:3]<0.2 {audioFallback+=1}
            let key=f.lens.project(V3(n.x,0,6.35))/V2(1280,800)
            precondition(key.x>0.01 && key.x<0.99 && key.y<0.84)
        }
        print("Audio key-only cues",audioFallback)
        guard let device=MTLCreateSystemDefaultDevice() else {throw ImportError.bad("No Metal device")}
        print(device.name)
        let renderer=try Renderer(device,source:URL(fileURLWithPath:"Resources/Ivory.metal"))
        let w=1440,h=900
        let desc=MTLTextureDescriptor.texture2DDescriptor(pixelFormat:.bgra8Unorm,width:w,height:h,mipmapped:false)
        desc.usage=[.renderTarget,.shaderRead]
        let tex=device.makeTexture(descriptor:desc)!
        for (i,t) in [0.0,0.87,43.50,45.13,0.87,44.33,0.32,2.16,2.87,2.95,1.41].enumerated() {
            var input=StageInput(time:t,notes:a,motion:path)
            if i>=7 {
                let lesson=studyPlans[i==10 ? .together:.rightScale]!
                input=StageInput(time:t,notes:lesson.notes,motion:lesson.path)
            }
            if i==4 {input.camera = .film}
            if i==5 {input.camera = .top}
            if i==6 {input.opacity=0}
            let f=Performance(input,size:V2(Float(w),Float(h)))
            if i==6 {precondition(f.keyNameCoverage().isEmpty)}
            if i==2 {precondition(f.keyNameCoverage().values.contains{$0>0.85})}
            let cmd=renderer.encode(f,to:tex)!
            cmd.commit();cmd.waitUntilCompleted()
            if let err=cmd.error {throw err}
            print(t,"GPU (ms)",(cmd.gpuEndTime-cmd.gpuStartTime)*1000, f.labels.count)
            let ctx=CGContext(data:nil,width:w,height:h,bitsPerComponent:8,bytesPerRow:w*4,space:CGColorSpaceCreateDeviceRGB(),bitmapInfo:CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)!
            tex.getBytes(ctx.data!,bytesPerRow:w*4,from:MTLRegionMake2D(0,0,w,h),mipmapLevel:0)
            try NSBitmapImageRep(cgImage:ctx.makeImage()!).representation(using:.png,properties:[:])!.write(to:root.appendingPathComponent("stage\(i).png"))
        }
        #if STAGE_ONLY
        _=NSApplication.shared
        let window=NSWindow(contentRect:NSRect(x:0,y:0,width:1100,height:680),styleMask:[.titled],backing:.buffered,defer:false)
        let view=StageView(frame:window.contentView!.bounds,device:device)
        view.isPaused=true;view.autoResizeDrawable=false;view.enableSetNeedsDisplay=true;view.renderer=renderer
        window.title="Ivory · 演奏帧间隔测试"
        window.contentView=view;window.center();window.orderFrontRegardless()
        var times=[Double]()
        view.onPresentation={if $0>0 {times.append($0)}}
        view.setScene(StageInput(time:43,notes:a,motion:path,clock:StageClock(origin:43,host:CACurrentMediaTime(),speed:1,limit:50)))
        RunLoop.main.run(until:Date(timeIntervalSinceNow:5))
        view.isPaused=true;window.orderOut(nil)
        let gaps=zip(times,times.dropFirst()).dropFirst(10).map{($1-$0)*1000}.sorted()
        guard gaps.count>10 else {throw ImportError.bad("No presented Metal frames")}
        print("Displayed",view.drawableSize,times.count,"frames, ms p50/95/99",[50,95,99].map{gaps[$0*gaps.count/100]},"over 25ms",gaps.filter{$0>25}.count)
        #endif
    }
}
