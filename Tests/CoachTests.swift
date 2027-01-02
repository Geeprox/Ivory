import Foundation
import QuartzCore
import SwiftUI
import Metal
import AVFoundation
import CoreMIDI

@main enum CoachTests {
    // Exercise the hardware callback's packet layout and host clock without opening a port.
    @MainActor static func deliver(_ packets:[(Double,[UInt8])],to midi:MIDIInput) {
        withUnsafeTemporaryAllocation(of:MIDIPacketList.self,capacity:packets.count+1) { storage in
            let list=storage.baseAddress!
            var tail=MIDIPacketListInit(list)
            for (time,bytes) in packets {
                precondition(bytes.count==3)
                tail=MIDIPacketListAdd(list,storage.count*MemoryLayout<MIDIPacketList>.stride,
                    tail,AVAudioTime.hostTime(forSeconds:time),bytes.count,bytes)
            }
            MIDIInput.forEachPacket(in:UnsafePointer(list)) { bytes,stamp in
                midi.receive(bytes,stamp:stamp)
            }
        }
    }
    @MainActor static func checkMIDIPractice() throws {
        func lesson(_ study:Study,_ mode:Mode,rate:Double=1)->Lesson {
            let app=Lesson(store:nil)
            app.song=study.score;app.focus=[0];app.ready=true;app.rate=rate
            app.studyRun(mode)
            return app
        }
        var failures=[String]()
        func check(_ ok:Bool,_ reason:String) {
            if !ok {failures.append(reason);print("FAIL MIDI",reason)}
        }
        let chord:[UInt8]=[0x90,48,54,60,82]
        for rate in [0.5,1.0] {
            for tickFirst in [false,true] {
                let app=lesson(.together,.wait,rate:rate)
                let due=app.beatClock+0.65/rate
                if tickFirst {app.tick(now:due+0.01)}
                app.midi.receive(chord,stamp:due)
                app.tick(now:due+0.01)
                print("MIDI chord",rate,"tick first",tickFirst,"hits",app.results.hits,"waiting",app.waiting?.pitches.sorted() ?? [])
                check(app.results.hits==2 && app.results.wrong==0 && app.waiting==nil &&
                      app.results.take.map(\.value)==[54,82],"On-time chord depended on a timer")
                app.midi.receive([0x80,48,0,60,0],stamp:due+0.25)
                check(app.pressed.isEmpty,"A released chord stayed down")
                app.midi.receive([0x90,50,58],stamp:due+0.76/rate)
                check(app.waiting?.pitches==[62] && app.results.hits==3,"Split hands lost the next beat")
                app.midi.receive([0x90,62,86],stamp:due+0.76/rate+0.025)
                check(app.waiting==nil && app.results.hits==4,"Second hand failed to finish a chord")
            }
        }
        let early=lesson(.together,.wait)
        let first=early.beatClock+0.65
        early.tick(now:first+0.02)
        early.midi.receive(chord,stamp:first-0.01)
        check(early.results.hits==0 && early.waiting?.pitches==[48,60],"An early packet passed after a late tick")
        early.midi.receive([0x80,48,0,60,0],stamp:first+0.02)
        early.midi.receive(chord,stamp:first+0.20)
        early.midi.receive([0x90,67,63],stamp:first+0.50)
        check(early.results.hits==2 && early.results.wrong==0,"A later try counted against the previous chord")
        let waiting=lesson(.middle,.wait)
        waiting.seek(0.7)
        waiting.midi.receive([0x90,60,90],stamp:waiting.beatClock-0.05)
        check(waiting.pressed.isEmpty && waiting.results.take.isEmpty,"An old packet played after seeking in wait mode")
        for extraFirst in [false,true] {
            let app=lesson(.together,.wait)
            let first=app.beatClock+0.65
            app.tick(now:first+0.01)
            let extra:[UInt8]=[0x90,67,64]
            app.midi.receive(extraFirst ? extra+chord:chord+extra,stamp:first)
            app.openReport()
            print("MIDI extra first",extraFirst,"wrong",app.results.wrong,"review",app.review.focus?.detail ?? "")
            check(app.results.wrong==1 && app.results.hits==2 && app.review.focus?.issue == .pitch &&
                  app.review.focus?.detail.contains("多按了 G4")==true,"Extra note described as a substitution")
        }
        let instead=lesson(.together,.wait)
        instead.midi.receive([0x90,48,54,67,64],stamp:instead.beatClock+0.65)
        instead.openReport()
        check(instead.review.focus?.detail.contains("弹成了 G4")==true,"A wrong key was presented as an extra")
        for mode in [Mode.tempo,.memory] {
            let count=lesson(.middle,mode)
            let zero=count.beatClock-count.mark
            count.tick(now:zero+0.66)
            count.midi.receive([0x90,60,72,60,0],stamp:zero+0.30)
            check(count.results.total==0 && count.results.take.isEmpty,"A queued count-in note was scored")
            let app=lesson(.middle,mode)
            let origin=app.beatClock-app.mark
            app.tick(now:origin+0.85)
            check(app.results.missed==1,"Omission not detected")
            app.midi.receive([0x90,60,88],stamp:origin+0.65)
            print("MIDI delayed",mode.rawValue,"hits",app.results.hits,"missed",app.results.missed,"wrong",app.results.wrong,app.results.last)
            check(app.results.hits==1 && app.results.missed==0 && app.results.wrong==0 &&
                  app.results.touches[0]?.velocity==88 && app.results.meanError==0,"Delivery time overruled the key timestamp")
            app.midi.receive([0x90,60,0,60,74],stamp:origin+0.75)
            check(app.results.hits==1 && app.results.wrong==1,"A repeated key earned a second hit")
            let late=lesson(.middle,mode)
            let later=late.beatClock-late.mark
            late.tick(now:later+0.95)
            late.midi.receive([0x90,60,85],stamp:later+0.95)
            check(late.results.hits==0 && late.results.wrong==1 && late.results.missed==0 &&
                  late.results.miskeys.first?.offsetMS==300,"A real late strike escaped feedback or was scored twice")
            let resumed=lesson(.middle,mode)
            resumed.seek(0.7)
            resumed.midi.receive([0x90,60,84],stamp:resumed.beatClock-0.05)
            check(resumed.playing && resumed.results.total==0 && resumed.results.take.isEmpty,"A stale packet scored after seeking")
        }
        let foot=lesson(.pedal,.tempo)
        foot.changePedal(.auto)
        let origin=foot.beatClock-foot.mark
        foot.midi.receive([0x90,60,82],stamp:origin+0.65)
        for (t,v) in [(0.92,UInt8(110)),(2.75,UInt8(0))] {
            foot.time=t;foot.updateDamper(t,stamp:origin+t)
            foot.midi.receive([0xb0,64,v],stamp:origin+t)
        }
        let pedal=foot.results.take.filter{$0.pitch==nil}.map(\.value)
        print("MIDI takeover hits",foot.pedalHits,"misses",foot.pedalMisses,"pedal",pedal)
        check(foot.pedalHits==2 && foot.pedalMisses==0 && pedal.filter{$0==0}.count==1,"First real pedal introduced a false lift")
        let held=lesson(.pedal,.wait)
        let base=held.beatClock
        held.midi.receive([0x90,60,90],stamp:base+0.65,source:7)
        held.midi.receive([0xb0,64,63],stamp:base+0.8,source:7)
        check(held.pedalLevel==63 && held.pedalHits==0,"Partial depth marked a full press")
        held.midi.receive([0xb0,64,64],stamp:base+0.88,source:7)
        held.midi.receive([0x80,60,0],stamp:base+1.33,source:7)
        held.midi.receive([0xb0,123,0],stamp:base+2.71,source:7)
        check(held.playing && held.pedalLevel==64 && held.pedalHits==1,"All Notes Off replaced the damper")
        held.midi.receive([0xb0,64,0],stamp:base+2.73,source:7)
        check(held.pedalHits==2 && held.pedalMisses==0,"Real pedal release did not resume the lesson")
        for timerFirst in [false,true] {
            let app=lesson(.pedal,.wait)
            let origin=app.beatClock
            app.midi.receive([0x90,60,96],stamp:origin+0.65)
            app.midi.receive([0xb0,64,127],stamp:origin+0.88)
            app.midi.receive([0x80,60,0],stamp:origin+1.33)
            if timerFirst {app.tick(now:origin+2.72)}
            app.midi.receive([0xb0,64,0],stamp:origin+2.68)
            app.tick(now:origin+2.72)
            print("MIDI lift tick first",timerFirst,"hits",app.pedalHits,"level",app.pedalLevel)
            check(app.pedalHits==2 && app.pedalMisses==0 && app.pedalTarget==nil && app.pedalLevel==0,
                  "A valid early lift was lost at the timer boundary")
            let early=lesson(.pedal,.wait)
            let start=early.beatClock
            early.midi.receive([0x90,60,96],stamp:start+0.65)
            early.midi.receive([0xb0,64,127],stamp:start+0.88)
            early.midi.receive([0x80,60,0],stamp:start+1.33)
            if timerFirst {early.tick(now:start+2.72)}
            early.midi.receive([0xb0,64,0],stamp:start+2.60)
            early.tick(now:start+3.26)
            early.midi.receive([0x90,64,87],stamp:start+3.27)
            print("MIDI early lift tick first",timerFirst,"errors",early.pedalMisses,"key hits",early.results.hits)
            check(early.pedalHits==1 && early.pedalMisses==1 && early.pedalTarget==nil && early.results.hits==2 &&
                  early.results.pedalErrors.first?.detail=="抬踏板早了 110 毫秒",
                  "An early lift blocked the next note or counted twice")
        }
        let swap=lesson(.pedal,.wait)
        swap.midi.receive([0x90,60,92,0xb0,64,127],stamp:swap.beatClock+0.65,source:1)
        swap.pause();swap.studyRun(.wait)
        let restarted=swap.beatClock
        swap.midi.receive([0x90,60,80],stamp:restarted+0.65,source:2)
        swap.midi.receive([0xb0,64,127],stamp:restarted+0.88,source:2)
        swap.midi.receive([0x80,60,0],stamp:restarted+1.33,source:2)
        check(swap.pressed.isEmpty && swap.pedalHits==1,"A paused device captured the next keyboard's pedal or release")
        let idle=lesson(.middle,.wait)
        idle.pause()
        idle.midi.receive([0x90,60,78])
        idle.play()
        idle.midi.receive([0x80,60,0],stamp:idle.beatClock+0.15)
        check(idle.pressed.isEmpty && idle.results.total==0,"A key held before play stayed lit after release")
        let carry=lesson(.pedal,.wait)
        carry.pause()
        carry.midi.receive([0x90,60,62,0xb0,64,127],source:1)
        carry.play()
        let began=carry.beatClock
        carry.midi.receive([0x80,60,0,0xb0,64,0],stamp:began-0.001,source:1)
        check(carry.pressed.isEmpty && carry.pedalLevel==0 && carry.pedalMisses==0 && carry.results.total==0,
              "An idle note or pedal leaked into the next take")
        carry.midi.receive([0x90,60,71],stamp:began+0.65,source:2)
        carry.midi.receive([0xb0,64,127],stamp:began+0.88,source:2)
        carry.midi.receive([0x80,60,0,0xb0,64,0],stamp:began-0.001,source:2)
        check(carry.pressed==[60] && carry.pedalLevel==127 && carry.pedalHits==1,"Stale input muted a new strike")
        let link=lesson(.pedal,.wait)
        let start=link.beatClock
        link.midi.receive([0x90,60,78],stamp:start+0.65,source:1)
        link.midi.receive([0xb0,64,127],stamp:start+0.88,source:1)
        link.midi.disconnect(2)
        check(link.playing && link.pressed==[60] && link.pedalLevel==127,"Unrelated device cut off a held note")
        link.midi.disconnect(1)
        print("MIDI unplug playing",link.playing,"held",link.pressed.count,"pedal",link.pedalLevel,"hits",link.pedalHits)
        check(!link.playing && link.pressed.isEmpty && link.pedalLevel==0 && link.results.interrupted &&
              link.pedalHits==1 && link.pedalMisses==0 && link.sessions.isEmpty,"Unplug became an assessed release")
        link.studyRun(.wait)
        link.midi.receive([0x90,60,92],stamp:link.beatClock+0.65,source:3)
        check(link.playing && link.results.hits==1 && !link.results.interrupted && link.sessions.isEmpty,
              "A restarted lesson kept a device failure as a scored attempt")
        for hold in [false,true] {
            let app=lesson(.change,.memory)
            let origin=app.beatClock-app.mark
            app.midi.receive([0x90,60,85],stamp:origin+0.65)
            app.midi.receive([0xb0,64,127],stamp:origin+0.88)
            app.midi.receive([0x80,60,0],stamp:origin+1.33)
            app.midi.receive([0x90,62,78],stamp:origin+2.55)
            if !hold {app.midi.receive([0x80,62,0],stamp:origin+2.57)}
            app.tick(now:origin+3.05)
            app.midi.receive([0xb0,64,0],stamp:origin+2.595)
            app.midi.receive([0xb0,64,127],stamp:origin+2.78)
            print("MIDI delayed pedal held",hold,"hits",app.pedalHits,"misses",app.pedalMisses,
                  "review",app.results.pedalErrors.map(\.detail))
            check(app.pedalHits==(hold ? 3:1) && app.pedalMisses==(hold ? 0:2) &&
                  app.results.pedalErrors.allSatisfy{$0.detail.contains("按住")},"A delayed retake lost its timing or key hold")
        }
        // A quick re-press can hit every CC64 target and still catch the old string.
        let exams:[(UInt8,Int,Int?,Bool)]=[
            (64,230,nil,true),(64,65,nil,false),(64,105,nil,true),(123,230,nil,false),(120,230,nil,false),
            (64,65,55,false),(64,230,200,false),(64,230,240,false),(64,230,55,true),(64,65,45,false)
        ]
        for (controller,press,oldRelease,clean) in exams {
            let app=lesson(.change,.memory)
            let start=app.beatClock-app.mark
            var input=[(Double,[UInt8])]()
            for n in app.targets {
                input.append((n.start,[0x90,UInt8(n.pitch),76]))
                let release=n.id==0 ? oldRelease.map{app.cues[1].time+Double($0)/1000}:nil
                input.append((release ?? n.end,[0x80,UInt8(n.pitch),0]))
            }
            for (i,event) in app.pedalPlan.events.enumerated() {
                let time=i==2 ? app.cues[1].time+Double(press)/1000:event.time
                input.append((time,[0xb0,i==9 ? controller:64,UInt8(event.level)]))
            }
            let packets=input.sorted{$0.0<$1.0}.map{(start+$0.0,$0.1)}
            deliver(packets,to:app.midi)
            print("MIDI native hits",app.results.hits,"velocity",app.results.touches[0]?.velocity ?? -1,"error",app.results.meanError ?? -1)
            check(app.results.hits==5 && app.results.touches[0]?.velocity==76 && app.results.meanError==0,
                  "Native MIDI packet conversion lost notes, timestamps or velocity")
            app.tick(now:start+app.upper+0.01)
            let passed=app.independentStudies.contains(Study.change.id)
            print("MIDI final lift CC",controller,"release ms",press-45,"old key",oldRelease as Any,
                  "pedal hits",app.pedalHits,"independent",passed)
            let recorded=app.profile.history.first(where:{$0.skill == .pedal})?.passed
            check(app.pedalHits==(controller==64 ? 10:9) && passed==clean &&
                  (controller==64 ? recorded==clean:recorded != true) &&
                  app.completed.contains(Study.change.id)==clean && app.review.steady==clean,
                  "Pedal exam credited a recatch or a reset, or missed a clean lift")
            if oldRelease==200 || oldRelease==240 {
                let pair=app.comparison
                check(pair?.finding?.exchange == .oldKey,"Held finger blamed on pedal")
                if case .releaseBeforeLift=pair?.adjustment?.move {} else {check(false,"Lost isolated key correction")}
            }
        }
        let takeover=lesson(.change,.tempo)
        takeover.pause();takeover.pedalMode = .auto;takeover.rebuild();takeover.play()
        let zero=takeover.beatClock-takeover.mark
        takeover.midi.receive([0x90,60,79],stamp:zero+0.65)
        takeover.tick(now:zero+0.89)
        check(takeover.pedalLevel==127 && !takeover.directPedal,"No automatic pedal before MIDI takeover")
        takeover.midi.receive([0xb0,64,127],stamp:zero+0.92)
        var rest=[(Double,[UInt8])]()
        for n in takeover.targets {
            if n.id != 0 {rest.append((zero+n.start,[0x90,UInt8(n.pitch),76]))}
            rest.append((zero+n.end,[0x80,UInt8(n.pitch),0]))
        }
        for (i,e) in takeover.pedalPlan.events.enumerated() where i>0 {
            let time=i==2 ? takeover.cues[1].time+0.065:e.time
            rest.append((zero+time,[0xb0,64,UInt8(e.level)]))
        }
        deliver(rest.sorted{$0.0<$1.0},to:takeover.midi)
        takeover.tick(now:zero+takeover.upper+0.01)
        check(takeover.pedalHits==10 && takeover.review.pedalCorrection?.exchange == .caught(20) && !takeover.studied,
              "Same-depth takeover hid the player's immediate re-press")
        guard failures.isEmpty else {throw ImportError.bad("MIDI practice failed \(failures.count) checks")}
        print("PASS MIDI practice follows the packet clock, extra notes, pedal takeover and the independent exam")
    }
    @MainActor static func checkRecentScores() {
        let suite="Ivory.history."+UUID().uuidString
        let preferences=UserDefaults(suiteName:suite)!
        defer {preferences.removePersistentDomain(forName:suite)}
        let files=["/A/小曲-校订版.mid","/A/小曲-和声版.mid","/A/练习.musicxml","/B/小曲-和声版.mid"]
        preferences.set(files,forKey:"songs")
        let history=Lesson(store:preferences)
        precondition(history.recentSongs.map(\.id)==[files[0],files[2],files[3]])
        var piece=Score.demo
        piece.title="练习曲 · POP909 001 · 双手版"
        history.remember(piece,source:"hands/pop/001")
        precondition(history.currentEntry?.title=="练习曲" && history.recentSongs.first==history.currentEntry)
        history.remember(.demo,source:nil)
        let restored=Lesson(store:preferences)
        precondition(history.currentEntry==nil && restored.recentSongs==history.recentSongs)
        precondition(restored.recentSongs.first?.id=="hands/pop/001" && restored.recent==files)
        restored.remember(piece,source:"pop/001")
        restored.remember(piece,source:"pop/001")
        precondition(restored.recentSongs.map(\.id)==["pop/001",files[0],files[2],files[3]])
        restored.remember(piece,source:"hands/pop/001")
        precondition(Lesson(store:preferences).recentSongs.first?.id=="hands/pop/001")
        print("PASS file history migration, search, current entry and exact edition after restart")
    }
    @MainActor static func checkHandPreferences() throws {
        let suite="Ivory.tests."+UUID().uuidString
        let preferences=UserDefaults(suiteName:suite)!
        defer {preferences.removePersistentDomain(forName:suite)}
        for legacy in ["断奏","连奏","随乐句","unknown"] {
            let data=try JSONSerialization.data(withJSONObject:["reach":"七度","beginner":false,"touch":legacy])
            preferences.set(data,forKey:"technique")
            let lesson=Lesson(store:preferences)
            let expected=Technique(reach:.seventh,beginner:false)
            guard lesson.technique==expected,
                  let clean=preferences.data(forKey:"technique"),
                  let fields=try JSONSerialization.jsonObject(with:clean) as? [String:Any],
                  fields["touch"]==nil,Lesson(store:preferences).technique==expected else {
                throw ImportError.bad("Migrate touch without losing hand settings")
            }
            lesson.song=Study.staccato.score;lesson.focus=[0];lesson.ready=true
            lesson.studyRun(.show)
            lesson.practiceTouch(.detached)
            guard lesson.touchDrill == .detached,preferences.data(forKey:"technique")==clean else {
                throw ImportError.bad("Drill must not write global preferences")
            }
            lesson.exitSegment()
            lesson.song=Study.rightFive.score
            lesson.song.study=nil
            let changed=Technique(reach:.sixth,beginner:true)
            lesson.apply(changed)
            guard let saved=preferences.data(forKey:"technique"),
                  let updated=try JSONSerialization.jsonObject(with:saved) as? [String:Any],
                  Set(updated.keys)==["reach","beginner"],Lesson(store:preferences).technique==changed else {
                throw ImportError.bad("Save only hand settings")
            }
        }
        print("PASS legacy touch removed, reach and beginner preference survive relaunch")
    }
    @MainActor static func checkMIDITrial(_ root:URL) throws {
        let app=Lesson(store:nil)
        app.song=Study.middle.score;app.ready=true;app.focus=[0];app.rebuild()
        app.midi.onChange(["Digital Piano"])
        let probe=MIDIInput.Monitor()
        app.midi.monitor=probe
        let t=CACurrentMediaTime()
        deliver([(t,[0x90,60,84]),(t+0.01,[0xb0,64,42]),(t+0.1,[0x90,60,0])],to:app.midi)
        guard probe.strike?.pitch==60,probe.strike?.velocity==84,probe.pedal?.value==42,
              app.pressed.isEmpty,app.pedalMode == .auto,app.pedalLevel==42 else {
            throw ImportError.bad("A note release erased trial velocity or a trial changed the pedal mode")
        }
        app.midi.receive([0xb0,64,127],stamp:t+0.2)
        app.midi.disconnect(7)
        guard probe.strike?.pitch==60,probe.pedal?.value==127,app.pedalLevel==127 else {
            throw ImportError.bad("A second keyboard erased another piano's held pedal")
        }
        let panel=PanelView(lesson:app,monitor:probe,panel:.keyboard,close:{})
        let view=NSHostingView(rootView:panel.background(Color(white:0.10))
            .environment(\.colorScheme,.dark).environment(\.displayScale,2))
        view.setFrameSize(view.fittingSize)
        view.layoutSubtreeIfNeeded()
        guard view.bounds.width==365,let bitmap=view.bitmapImageRepForCachingDisplay(in:view.bounds) else {
            throw ImportError.bad("MIDI connection panel preview")
        }
        view.cacheDisplay(in:view.bounds,to:bitmap)
        guard let data=bitmap.representation(using:.png,properties:[:]) else {throw ImportError.bad("MIDI preview PNG")}
        try data.write(to:root.appendingPathComponent("midi-trial.png"))
        app.midi.receive([0xb0,64,0],stamp:t+0.3)
        guard probe.pedal?.value==0,app.pedalLevel==0,app.results.total==0,app.results.take.isEmpty else {
            throw ImportError.bad("A paused pedal reached the lesson")
        }
        app.midi.receive([0x90,62,64],stamp:t+0.31,source:7)
        app.midi.receive([0xb0,120,0],stamp:t+0.33,source:7)
        guard probe.strike==nil,probe.pedal?.value==0 else {throw ImportError.bad("Invalid reset across MIDI devices")}
        app.midi.disconnect()
        guard probe.strike==nil,probe.pedal==nil else {throw ImportError.bad("Disconnected piano left trial data")}
        app.midi.receive([0x90,48,45],stamp:t+0.4)
        app.studyRun(.wait)
        guard probe.strike==nil,app.stage.pressed.isEmpty,app.results.total==0 else {
            throw ImportError.bad("Trial notes leaked into the next practice")
        }
        app.pause()
        print("PASS MIDI trial velocity, half pedal, release, disconnect and practice reset")
    }
    final class ListeningFixture:ListeningInput {
        var unavailable=false
        var send:((PitchFollower.Event)->Void)?
        var fail:((String)->Void)?
        func start(polyphonic:Bool,key:@escaping (PitchFollower.Event)->Void,failure:@escaping (String)->Void)throws {
            if unavailable {throw ImportError.bad("输入设备不可用")}
            send=key;fail=failure
        }
        func stop() {send=nil;fail=nil}
    }
    @MainActor static func checkInputBoundaries(_ root:URL) throws {
        let suite="Ivory.input."+UUID().uuidString
        let store=UserDefaults(suiteName:suite)!
        defer {store.removePersistentDomain(forName:suite)}
        func exercise(_ study:Study,_ mode:Mode,unavailable:Bool=false)->(Lesson,ListeningFixture) {
            let source=ListeningFixture()
            source.unavailable=unavailable
            let app=Lesson(store:store,microphone:source)
            app.song=study.score;app.focus=[0];app.ready=true;app.micEnabled=true
            app.studyRun(mode)
            return (app,source)
        }
        var failures=[String]()
        func check(_ ok:Bool,_ reason:String) {
            if !ok {failures.append(reason);print("FAIL input",reason)}
        }
        let (cold,coldSource)=exercise(.together,.wait,unavailable:true)
        cold.ready=false
        cold.begin(Segment(span:0..<2,phrase:nil),mode:.wait,rate:1)
        check(cold.visualPractice && !cold.playing && !cold.hasPracticeRecord,"Missing input started a silent graded wait")
        coldSource.unavailable=false
        cold.play()
        check(cold.micLive && cold.playing && cold.results.acoustic,"Waiting for output bypassed microphone isolation")
        cold.toggle()
        check(!cold.playing && coldSource.send==nil,"Visual practice could not stop a listener")
        let (failed,device)=exercise(.middle,.tempo,unavailable:true)
        failed.tick(now:failed.beatClock+20)
        print("Unavailable input",failed.message ?? "", "report",failed.report,"history",failed.sessions.map(\.score))
        check(!failed.playing && failed.message != nil && !failed.report && failed.results.total==0 &&
              failed.sessions.isEmpty && store.data(forKey:"history")==nil,"Startup failure became a graded take")
        device.unavailable=false
        failed.setActive(false)
        failed.play()
        check(!failed.playing && device.send==nil,"Input started in the background")
        failed.setActive(true)
        check(!failed.playing && device.send==nil,"Returning to Ivory started listening automatically")
        failed.play()
        check(failed.micLive && failed.playing && failed.results.acoustic,"Retry switched silently to direct grading")
        let stale=device.fail
        failed.setActive(false)
        check(!failed.playing && !failed.micLive && device.send==nil,"Inactive application retained input")
        failed.setActive(true)
        failed.play()
        stale?("已停用的设备")
        check(failed.micLive && failed.playing,"A stale failure interrupted a new take")
        device.fail?("输入中断")
        check(!failed.playing && !failed.micLive && device.send==nil && failed.sessions.isEmpty,
              "A failed listening device left practice running")
        failed.useMicrophone(false)
        failed.studyRun(.tempo)
        let origin=failed.beatClock-failed.mark/failed.rate
        for key in failed.targets {
            deliver([(origin+key.start/failed.rate,[0x90,UInt8(key.pitch),73]),
                     (origin+key.end/failed.rate,[0x80,UInt8(key.pitch),0])],to:failed.midi)
        }
        failed.tick(now:origin+failed.upper/failed.rate+0.1)
        check(failed.sessions.map(\.score)==[100] && !failed.results.acoustic,
              "A fresh direct take after switching off the microphone was not graded")
        let (silent,listener)=exercise(.middle,.wait)
        silent.tick(now:silent.beatClock+0.7)
        check(!silent.hasPracticeRecord,"Listening help displaced the first prompt immediately")
        silent.tick(now:silent.beatClock+2)
        check(silent.hasPracticeRecord,"First silent cue has no review action")
        silent.openReport()
        check(listener.send==nil && silent.review.focus?.heard==[] && silent.review.focus?.keysToCheck==[60] &&
              silent.results.total==0,"Silent wait lost its group or generated a miss")
        silent.sessions=failed.sessions
        silent.resumeWaitingGroup()
        silent.tick(now:silent.beatClock+1.7)
        silent.hearWaitingGroup()
        check(silent.listening == .check && listener.send==nil && silent.review.focus?.number==1 &&
              silent.playbackTrack.events.filter{$0.value>0}.compactMap(\.pitch)==[60],
              "Old results or a live listener replaced the current single-key example")
        try reportImage(silent,root,"waiting-single")
        silent.resumeWaitingGroup()
        check(silent.playing && silent.micLive && silent.listening==nil && silent.stage.targets==[60] &&
              silent.listeningHelp==nil && silent.review.points.isEmpty,"Single key did not resume in place")
        listener.send?(.init(key:60,velocity:67,stamp:silent.beatClock+0.1))
        check(silent.waiting==nil && silent.results.hits==1 && silent.results.total==1,"Lost the first live key")
        silent.pause()
        let (both,mic)=exercise(.together,.wait)
        let t=both.beatClock+0.65
        both.tick(now:t+0.01)
        mic.send?(.init(key:48,velocity:72,stamp:t))
        deliver([(t+0.01,[0x90,48,72]),(t+0.02,[0x90,60,85]),(t+0.03,[0xb0,64,127])],to:both.midi)
        both.midi.disconnect()
        both.key(60,85,stamp:t+0.04)
        both.pedalInput(shift:true,stamp:t+0.05)
        print("Listening and MIDI",both.results.hits,"hits",both.results.wrong,"extras",both.pressed.sorted(),"down")
        check(both.playing && both.waiting?.pitches==[60] && both.pressed==[48] && both.results.total==1 &&
              both.results.take.compactMap(\.pitch)==[48] && both.midiPedal==0 && !both.shiftPedal,
              "Direct keys, reset or pedal entered a listening take")
        mic.send?(.init(key:60,velocity:73,stamp:t+0.12))
        both.openReport()
        check(both.review.focus?.heard==[48,60] && both.review.focus?.needsCheck==false,
              "A single chord was counted twice")
        let direct=Lesson(store:nil)
        direct.song=Study.together.score;direct.focus=[0];direct.ready=true;direct.studyRun(.wait)
        let first=direct.beatClock+0.65
        deliver([(first,[0x90,48,76]),(first+0.1,[0x80,48,0])],to:direct.midi)
        direct.pause();direct.play()
        print("Resumed MIDI targets",direct.waiting?.pitches.sorted() ?? [])
        direct.tick(now:direct.beatClock+2.1)
        check(direct.stage.targets==[60] && direct.listeningHelp==nil,"Resume asked for an answered MIDI key")
        direct.midi.receive([0x90,60,80],stamp:direct.beatClock+0.1)
        check(direct.results.hits==2 && direct.results.wrong==0 && direct.waiting==nil,
              "Resumed chord did not accept its remaining key")
        let (partial,source)=exercise(.together,.wait)
        let due=partial.beatClock+0.65
        partial.tick(now:due+0.01)
        try sendPiano([48],to:partial)
        let detected=partial.results.take.filter{$0.value>0}.compactMap(\.pitch).sorted()
        print("Model B bass alone",detected,"waiting",partial.stage.targets.sorted())
        partial.tick(now:due+2)
        check(partial.listeningHelp != nil && source.send != nil && partial.stage.targets==[60] &&
              partial.listening==nil,"Model B partial chord skipped, played itself or lost the right hand")
        partial.hearWaitingGroup()
        check((detected==[48] || detected==[48,67]) && partial.review.focus?.heard==detected &&
              partial.review.focus?.keysToCheck==[60] && partial.review.focus?.issue==nil &&
              partial.listening == .check && source.send==nil &&
              partial.playbackTrack.events.filter{$0.value>0}.compactMap(\.pitch)==[48,60,48,60],
              "A partial chord did not isolate the missing key and play a broken then blocked chord")
        partial.stopReplay()
        partial.report=false
        partial.openReport()
        check(partial.review.pending==0,"Reopening the review lost the pending chord")
        try reportImage(partial,root,"waiting-chord")
        partial.resumeWaitingGroup()
        check(partial.stage.targets==[60] && partial.micLive && partial.listeningHelp==nil,
              "Listening retry asked for both hands")
        try sendPiano([60],to:partial)
        print("Model B after retry",partial.results.take.filter{$0.value>0}.compactMap(\.pitch))
        check(partial.results.hits==2 && partial.results.missed==0 && partial.waiting==nil,
              "Partial retry lost an earlier hit or added a miss")
        partial.openReport()
        check(partial.review.focus?.heard==(detected+[60]).sorted() &&
              partial.review.focus?.needsCheck==(detected != [48]) && partial.review.focus?.issue==nil &&
              partial.review.pending==nil && partial.sessions.isEmpty,"Recheck lost pitch evidence or graded a detection")
        partial.retry(.wait)
        partial.tick(now:partial.beatClock+0.7)
        check(partial.stage.targets==[48,60] && partial.results.total==0,"Full retry retained old answers")
        partial.pause()
        let history=try JSONDecoder().decode([Attempt].self,from:store.data(forKey:"history") ?? Data())
        check(history.map(\.score)==[100],"Listening retry changed the direct MIDI history")
        if !failures.isEmpty {throw ImportError.bad(failures.joined(separator:", "))}
        print("PASS input isolation, missing microphone, silent wait and MIDI overlap")
    }
    @MainActor static func checkListeningReview(_ root:URL) throws {
        let suite="Ivory.listening."+UUID().uuidString
        let store=UserDefaults(suiteName:suite)!
        defer {store.removePersistentDomain(forName:suite)}
        func exercise(_ study:Study,_ mode:Mode,mic:Bool)->Lesson {
            let app=Lesson(store:store)
            app.song=study.score;app.focus=[0];app.ready=true
            app.studyRun(mode)
            app.micLive=mic
            return app
        }
        func perform(_ app:Lesson,extra:Bool) {
            let origin=app.beatClock-app.mark/app.rate
            for (i,n) in app.targets.enumerated() {
                if extra && i==2 {continue}
                let pitch=extra && i==1 ? n.pitch+12:n.pitch
                app.key(pitch,78,stamp:origin+n.start/app.rate,acoustic:app.micLive,midi:!app.micLive)
                app.key(pitch,0,stamp:origin+n.end/app.rate,acoustic:app.micLive,midi:!app.micLive)
            }
            app.mark=app.upper;app.beatClock=CACurrentMediaTime()-0.4;app.tick()
        }
        let mic=exercise(.middle,.tempo,mic:true)
        perform(mic,extra:true)
        let exact=exercise(.middle,.tempo,mic:true)
        perform(exact,extra:false)
        let foot=exercise(.pedal,.wait,mic:true)
        foot.mark=0.65;foot.tick();foot.key(60,80,stamp:CACurrentMediaTime(),acoustic:true)
        foot.mark=0.89;foot.tick()
        func saved() throws ->[Attempt] {
            guard let data=store.data(forKey:"history") else {return []}
            return try JSONDecoder().decode([Attempt].self,from:data)
        }
        let history=try saved()
        print("Acoustic review",mic.review.points.map(\.detail),"scores",mic.sessions.map(\.score),"stored",history.map(\.score),
              "steady",exact.review.steady,"waiting for pedal",foot.pedalTarget != nil)
        guard mic.report,mic.review.points.count==3,mic.results.acoustic,
              mic.review.points.allSatisfy({$0.issue==nil}),mic.coaching==nil,
              history.isEmpty,!exact.review.steady,!exact.studied,
              foot.pedalTarget==nil,foot.pedalMisses==0 else {
            throw ImportError.bad("Microphone guesses became grades or blocked a pedal lesson")
        }
        guard mic.review.points.map(\.heard)==[[60],[72],[]],mic.review.focus?.number==2,
              mic.comparison==nil,mic.review.maxSync==nil,mic.review.maxGap==nil else {
            throw ImportError.bad("Acoustic pitch evidence lost or reported as precise performance")
        }
        try reportImage(mic,root,"hearing-octave")
        try reportImage(exact,root,"hearing-match")
        mic.listen(.check)
        guard mic.listening == .check,mic.playbackTrack.events.filter({$0.value>0}).map(\.pitch)==[60] else {
            throw ImportError.bad("Single-note reference followed the guessed octave")
        }
        mic.listen(.player)
        guard mic.listening == .player,mic.playbackTrack.events.filter({$0.value>0}).map(\.pitch)==[60,72] else {
            throw ImportError.bad("Recognized notes replaced with the reference")
        }
        mic.stopReplay()
        let level=foot.pedalLevel
        foot.pedalInput(midi:127)
        foot.time=2.85;foot.mark=foot.time;foot.tick()
        let lift=PedalStrip(lesson:foot){}.guide(reduced:true)
        let guidesLift=foot.midiPedal==0 && foot.pedalLevel==level && !lift.active && lift.event?.down==true
        foot.mark=3.25;foot.tick()
        guard foot.waiting?.pitches==[64],foot.pedalDue != nil else {
            throw ImportError.bad("Pedal guidance failed to advance to the second note")
        }
        foot.pause()
        let tempo=exercise(.pedal,.tempo,mic:true)
        perform(tempo,extra:false)
        guard tempo.review.finished,tempo.pedalHits+tempo.pedalMisses==0,tempo.results.pedalErrors.isEmpty else {
            throw ImportError.bad("Scored unobservable pedal input")
        }
        let manual=exercise(.pedal,.wait,mic:false)
        manual.mark=0.65;manual.tick();manual.key(60,80)
        manual.mark=0.89;manual.tick()
        guard manual.pedalTarget?.down==true else {throw ImportError.bad("Lost manual pedal exercise")}
        manual.pedalInput(midi:127)
        guard manual.pedalTarget==nil,manual.pedalHits==1,PedalStrip(lesson:manual,open:{}).guide(reduced:true).manual==127 else {
            throw ImportError.bad("Pedal event not credited")
        }
        manual.pause()
        let route=exercise(.middle,.wait,mic:true)
        route.route=LessonRoute(route.cues,pedal:false,title:"听琴")
        for n in route.targets {
            route.mark=n.start;route.tick()
            route.key(n.pitch,72,stamp:CACurrentMediaTime(),acoustic:true)
            route.key(n.pitch,0,stamp:CACurrentMediaTime(),acoustic:true)
        }
        route.mark=route.upper;route.beatClock=CACurrentMediaTime()-0.4;route.tick()
        guard route.review.finished,route.route?.success==false,route.route?.next != nil else {
            throw ImportError.bad("Acoustic route awarded mastery or lost manual navigation")
        }
        try reportImage(route,root,"hearing-detail",width:634)
        let shared=exercise(.middle,.wait,mic:true)
        var voice=shared.cues[0].notes[0]
        voice.id=999;voice.track=1
        shared.cues[0].notes.append(voice)
        shared.mark=voice.start;shared.tick()
        shared.key(voice.pitch,70,stamp:CACurrentMediaTime(),acoustic:true)
        guard shared.waiting==nil else {throw ImportError.bad("One key shared by two voices did not advance")}
        shared.openReport()
        guard let unison=shared.review.focus,!unison.needsCheck,unison.keysToCheck.isEmpty,
              unison.notes=="C4",unison.heard==[60] else {
            throw ImportError.bad("Two voices on one piano key requested another strike")
        }
        let rolled=exercise(.together,.wait,mic:true)
        rolled.mark=rolled.cues[0].time;rolled.tick()
        for pitch in [48,60] {
            rolled.key(pitch,70,stamp:CACurrentMediaTime(),acoustic:true)
            rolled.key(pitch,0,stamp:CACurrentMediaTime(),acoustic:true)
            if pitch==48,rolled.waiting?.pitches != [60] {throw ImportError.bad("Chord lost its remaining key")}
        }
        rolled.openReport()
        guard rolled.review.focus?.heard==[48,60],rolled.review.focus?.needsCheck==false else {
            throw ImportError.bad("Could not play an acoustic chord one note at a time")
        }
        var check=rolled.review.points[0]
        check.heard=[48,60,60]
        guard check.keysToCheck==[60] else {throw ImportError.bad("Duplicate note flagged both hands")}
        check.heard=[48,60,67]
        guard check.keysToCheck==[48,60] else {throw ImportError.bad("Unwritten note blamed one hand")}
        func chord(_ order:[Int])->[Int]? {
            let app=exercise(.together,.wait,mic:true)
            app.mark=app.cues[0].time;app.tick()
            let stamp=CACurrentMediaTime()
            for p in order {app.key(p,70,stamp:stamp,acoustic:true)}
            app.key(76,70,stamp:stamp+0.3,acoustic:true)
            app.openReport()
            return app.review.focus?.heard
        }
        let before=chord([67,48,60]),after=chord([48,60,67])
        print("Acoustic unison and rolled chord passed, same onset",before ?? [],after ?? [],"guides lift",guidesLift)
        guard before==[48,60,67],after==before,guidesLift else {
            throw ImportError.bad("Acoustic chord depends on callback order or pedal guide on hardware position")
        }
        let waiting=exercise(.together,.wait,mic:true)
        waiting.mark=waiting.cues[0].time;waiting.tick()
        guard waiting.waiting?.pitches==[48,60] else {throw ImportError.bad("No chord to wait for")}
        try sendPiano([48,60],to:waiting)
        guard waiting.waiting==nil,waiting.results.hits==2,waiting.results.acoustic else {
            throw ImportError.bad("Piano on input two did not advance the waiting chord")
        }
        waiting.openReport()
        guard waiting.review.focus?.heard==[48,60],waiting.review.focus?.needsCheck==false else {
            throw ImportError.bad("Waiting chord was lost in acoustic review")
        }
        let lead=8192,delay=13700,frames=24576
        func rightChannel(_ name:String)throws->[Float] {
            let file=try AVAudioFile(forReading:PianoBank.b.appendingPathComponent(name+".flac"))
            guard let pcm=AVAudioPCMBuffer(pcmFormat:file.processingFormat,frameCapacity:AVAudioFrameCount(frames)),
                  pcm.format.channelCount==2,pcm.format.sampleRate==44100 else {
                throw ImportError.bad("Expected a stereo Model B recording at 44100 Hz")
            }
            try file.read(into:pcm)
            guard Int(pcm.frameLength)==frames,let channels=pcm.floatChannelData else {
                throw ImportError.bad("Incomplete Model B recording "+name)
            }
            return Array(UnsafeBufferPointer(start:channels[1],count:frames))
        }
        let first=try rightChannel("60-2-1"),second=try rightChannel("66-2-0")
        let onset2=lead+delay,step=Double(delay)/44100
        for (playSecond,tickFirst) in [(true,true),(true,false),(false,true),(false,false)] {
            var signal=[Float](repeating:0,count:onset2+frames+16384)
            for i in first.indices {
                signal[lead+i]+=first[i]
                if playSecond {signal[onset2+i]+=second[i]}
            }
            let app=Lesson(store:store)
            app.song=Study.middle.score;app.song.notes[1].pitch=66
            for i in app.song.notes.indices {
                let t=Double(lead)/44100+Double(i)*step
                app.song.notes[i].start=t
                app.song.notes[i].end=t+step*0.8
                app.song.notes[i].release=t+step*0.8
            }
            app.focus=[0];app.ready=true;app.studyRun(.wait);app.micLive=true
            let ear=try AcousticInput.Stream(44100,polyphonic:false)
            let start=app.beatClock
            var resumed=0
            for offset in stride(from:0,to:signal.count,by:512) {
                let end=min(offset+512,signal.count)
                app.beatClock=CACurrentMediaTime()-Double(end-resumed)/44100
                if tickFirst {app.tick()}
                let wasWaiting=app.waiting != nil
                for hit in ear.feed(Array(signal[offset..<end]),start:start+Double(offset)/44100) {
                    app.key(hit.key,hit.velocity,stamp:hit.stamp,acoustic:true)
                }
                if wasWaiting && app.waiting==nil {resumed=end}
                if !tickFirst {app.tick()}
            }
            let played=playSecond ? [60,66]:[60]
            let heard=app.results.take.filter{$0.value>0}.compactMap(\.pitch)
            guard app.waiting?.pitches==(playSecond ? [60]:[66]),app.results.acoustic,
                  app.results.hits==played.count,heard==played else {
                throw ImportError.bad("Waiting melody played \(played), heard \(heard), waiting for \(app.waiting?.pitches ?? [])")
            }
            app.openReport()
            guard app.review.points.map(\.heard)==played.map({[$0]}),app.review.points.allSatisfy({$0.issue==nil}) else {
                throw ImportError.bad("Waiting melody lost or graded acoustic notes")
            }
        }
        print("PASS acoustic melody waits for the second strike before and after the clock tick")
        try checkSustainedChords(store,root)
        let duo=exercise(.together,.tempo,mic:true)
        try checkListeningChord(duo,root)
        guard try saved().isEmpty else {throw ImportError.bad("Stored microphone grades")}
        let midi=exercise(.middle,.tempo,mic:false)
        perform(midi,extra:true)
        guard midi.review.focus?.issue == .pitch,midi.review.focus?.heard==nil,
              try saved().map(\.score)==[25] else {
            throw ImportError.bad("MIDI feedback or score lost")
        }
        let mixed=exercise(.middle,.tempo,mic:true)
        let onset=mixed.beatClock+(0.65-mixed.mark)/mixed.rate
        mixed.key(60,72,stamp:onset,acoustic:true)
        mixed.micLive=false
        mixed.key(60,0,stamp:onset+0.05,midi:true)
        mixed.key(60,79,stamp:onset+0.09,midi:true)
        mixed.openReport()
        guard mixed.results.interrupted,mixed.review.points.count==1,mixed.review.focus?.heard==[60,60],
              mixed.review.focus?.needsCheck==true,try saved().map(\.score)==[25] else {
            throw ImportError.bad("An interrupted microphone take overwrote existing grades")
        }
        let silent=exercise(.middle,.tempo,mic:true)
        silent.results.acoustic=true
        silent.mark=silent.upper;silent.beatClock=CACurrentMediaTime()-0.4;silent.tick()
        guard silent.review.finished,silent.review.points.count==3,
              silent.review.points.allSatisfy({$0.heard==[]}),try saved().map(\.score)==[25] else {
            throw ImportError.bad("Silence became an acoustic grade")
        }
        try reportImage(silent,root,"hearing-silence")
        print("PASS acoustic review, ungraded history, pedal guidance and MIDI scoring")
    }
    @MainActor static func checkSustainedChords(_ store:UserDefaults,_ root:URL)throws {
        guard let piano=Grand.select(.modelB),piano.bank == .modelB else {
            throw ImportError.bad("Missing Model B for sustained chords")
        }
        let dt=512.0/44100
        func exercise(_ signal:[[Float]],_ first:[Int],_ second:[Int],_ played:[Int],
                      common:Int,deferred:Int?=nil,snapshot:Bool=false)throws {
            let complete=played==second
            for tickFirst in [true,false] {
                let app=Lesson(store:store)
                app.song=Study.together.score
                app.song.notes=(first+second).enumerated().map {i,p in
                    let t=Double(i<3 ? 17:55)*dt
                    return Note(id:i,track:0,pitch:p,velocity:82,start:t,end:t+25*dt,release:t+25*dt,
                                left:i%3==0,finger:[5,1,3][i%3])
                }
                app.focus=[0];app.ready=true;app.studyRun(.wait);app.micLive=true
                let ear=try AcousticInput.Stream(44100,polyphonic:true)
                let start=app.beatClock
                var resumed=0
                for (i,block) in signal.enumerated() {
                    func tick() {app.tick(now:app.beatClock+Double(i+1-resumed)*dt)}
                    if tickFirst {tick()}
                    let pending=app.waiting != nil
                    for hit in ear.feed(block,start:start+Double(i)*dt) {
                        app.key(hit.key,hit.velocity,stamp:hit.stamp,acoustic:true)
                    }
                    if pending && app.waiting==nil {resumed=i+1}
                    if !tickFirst {tick()}
                    if let due=deferred,i<due,app.results.answered.contains(4) {
                        throw ImportError.bad("Inner note accepted before the student's correction")
                    }
                    if let due=deferred,i==due-1,app.waiting?.pitches != [60] {
                        throw ImportError.bad("Did not wait for the inner note")
                    }
                }
                let attacks=app.results.take.filter{$0.value>0}.compactMap(\.pitch)
                guard app.waiting?.pitches==(complete ? nil:[common]),attacks.sorted()==(first+played).sorted(),
                      app.results.hits==(complete ? 6:5),app.results.acoustic else {
                    throw ImportError.bad("Sustained chord \(common), played \(played), heard \(attacks), waiting \(app.waiting?.pitches ?? [])")
                }
                app.openReport()
                let points=app.review.points
                guard points.count==2,points[0].heard==first,points[1].heard==played,
                      points[0].keysToCheck.isEmpty,points[1].keysToCheck==(complete ? []:[common]),
                      points[1].needsCheck != complete,points.allSatisfy({$0.issue==nil}) else {
                    throw ImportError.bad("Sustained chord review \(common), played \(played), heard \(points.map(\.heard))")
                }
                if snapshot && tickFirst {try reportImage(app,root,"ringing-chord",width:634)}
            }
        }
        for bass in [41,60] {
            let first=[bass,bass+4,bass+7],second=[bass,bass+5,bass+9]
            for repeatBass in [false,true] {
                let played=repeatBass ? second:Array(second.dropFirst())
                piano.reset()
                var signal=[[Float]]()
                for block in 0..<138 {
                    if block==17 || block==42 {
                        for (i,key) in first.enumerated() {
                            piano.play(i,key,block==17 ? 82:0)
                            if block==17 && i==0 {piano.pedal(127)}
                        }
                    }
                    if block==72 || block==97 {
                        for (i,key) in played.enumerated() {piano.play(i+3,key,block==72 ? 82:0)}
                    }
                    if block==110 {piano.pedal(0)}
                    var l=[Float](repeating:0,count:512),r=l
                    ivoryRender(piano.piano,&l,&r,512)
                    signal.append(l.indices.map{(l[$0]+r[$0])*0.21})
                }
                try exercise(signal,first,second,played,common:bass,snapshot:!repeatBass && bass==60)
            }
        }
        // The old middle C is still ringing when the new bass supplies
        // its octave. Compare silence, a re-strike, a neighbour and a late C.
        let first=[56,60,63],second=[48,60,64]
        for (inner,at) in [(nil as Int?,62),(60,62),(59,62),(60,86)] {
            piano.reset()
            var signal=[[Float]]()
            for block in 0..<146 {
                if block==17 || block==37 {
                    for (i,key) in first.enumerated() {
                        piano.play(i,key,block==17 ? 82:0)
                        if block==17 && i==0 {piano.pedal(127)}
                    }
                }
                if block==62 || block==107 {
                    for (i,key) in [48,64].enumerated() {piano.play(3+i,key,block==62 ? 84:0)}
                }
                if let inner,block==at || block==at+21 {piano.play(5,inner,block==at ? 82:0)}
                if block==118 {piano.pedal(0)}
                var l=[Float](repeating:0,count:512),r=l
                ivoryRender(piano.piano,&l,&r,512)
                signal.append(l.indices.map{(l[$0]+r[$0])*0.21})
            }
            let played=inner.map{[48,$0,64]} ?? [48,64]
            try exercise(signal,first,second,played,common:60,deferred:at==86 ? at:nil)
        }
        print("PASS Model B sustained chord change waits for the common key, both callback orders, ungraded review")
        print("PASS Model B inner voice, omission, wrong key, re-strike and delayed correction")
    }
    @MainActor static func sendPiano(_ keys:[Int],to app:Lesson)throws {
        guard let piano=Grand.select(.modelB),piano.bank == .modelB,
              let buffer=AVAudioPCMBuffer(pcmFormat:Grand.format,frameCapacity:512) else {
            throw ImportError.bad("Missing listening test instrument")
        }
        let pickup=AcousticInput.Pickup(channels:Int(buffer.format.channelCount))
        let ear=try AcousticInput.Stream(44100,polyphonic:true)
        buffer.frameLength=512
        let input=buffer.floatChannelData!
        let start=app.beatClock+(0.65-app.mark)/app.rate
        for (index,key) in keys.enumerated() {piano.play(index,key,82)}
        for block in 0..<65 {
            if block==30 {
                for (index,key) in keys.enumerated() {piano.play(index,key,0)}
            }
            var left=[Float](repeating:0,count:512),right=left
            ivoryRender(piano.piano,&left,&right,512)
            for j in left.indices {
                input[0][j]=0
                input[1][j]=(left[j]+right[j])*0.21
            }
            for hit in ear.feed(pickup.copy(buffer),start:start+Double(block*512)/44100) {
                app.key(hit.key,hit.velocity,stamp:hit.stamp,acoustic:true)
            }
        }
    }
    @MainActor static func checkListeningChord(_ app:Lesson,_ root:URL) throws {
        try sendPiano([60],to:app)
        app.mark=app.upper;app.beatClock=CACurrentMediaTime()-0.4;app.tick()
        guard let first=app.review.focus,first.number==1,first.needsCheck,first.heard==[60],
              first.issue==nil,app.review.maxSync==nil,app.review.maxGap==nil else {
            throw ImportError.bad("Model B single key did not yield a partial octave to verify")
        }
        try reportImage(app,root,"hearing-chord")
        app.listen(.check,point:first)
        let hits=app.playbackTrack.events.filter{$0.value>0}
        guard hits.count==4,hits[0].pitch==48,hits[1].pitch==60,hits[1].time>hits[0].time,
              hits[2].time>hits[1].time,hits[2].time==hits[3].time,Set(hits.suffix(2).compactMap(\.pitch))==[48,60] else {
            throw ImportError.bad("Expected bass, treble, then the written chord")
        }
        for (i,label) in ["bass","treble","both"].enumerated() {
            app.advanceReview(app.replayStart+hits[i].time+0.1)
            try reportImage(app,root,"hearing-"+label)
        }
        app.listen(.check,point:first)
        guard app.listening==nil else {throw ImportError.bad("Check replay did not stop")}
        app.listen(.check,point:app.review.points[1])
        guard app.playbackTrack.events.first?.pitch==50 else {throw ImportError.bad("Selection replayed a different chord")}
        app.advanceReview(app.replayStart+app.playbackTrack.duration+0.1)
        guard app.listening==nil else {throw ImportError.bad("Check replay did not finish")}
        print("PASS acoustic Model B to chord review and split-then-together reference")
    }
    @MainActor static func checkChordBalance(_ root:URL,_ student:(Study,Mode)->Lesson) throws {
        enum Playing {case heavy,light,fixed,oneAccent,oneFinger,mixed}
        func play(_ app:Lesson,_ style:Playing,withoutVelocity target:Int?=nil,keepingHeavy:Int?=nil) {
            var packets=[(Double,[UInt8])]()
            var computer:(pitch:UInt8,start:Double,end:Double)?
            for i in app.segment?.span ?? app.cues.indices {
                let cue=app.cues[i]
                let bass=cue.notes.filter(\.left).map(\.pitch).sorted()
                for note in cue.notes {
                    let k=bass.firstIndex(of:note.pitch) ?? 0
                    let shift=Double((i%3)-1)*0.013+Double(k)*0.004
                    let start=app.beatClock+(note.start-app.mark)/app.rate+shift
                    let end=app.beatClock+(note.end-app.mark)/app.rate+shift-0.041
                    let heavy=i==keepingHeavy || style == .heavy || (style == .mixed && i != 2) ||
                        (style == .oneAccent && i==2) || (style == .oneFinger && k==0)
                    let left=(heavy ? 88:39)+k*2
                    let v=style == .fixed ? 80:(note.left ? left:61)+i%4
                    if i==target,note.left,k==0 {computer=(UInt8(note.pitch),start,end)}
                    packets.append((start,[0x90,UInt8(note.pitch),UInt8(v)]))
                    packets.append((end,[0x80,UInt8(note.pitch),0]))
                }
            }
            if app.song.study == .chordColor,let start=packets.map(\.0).min() {
                app.results.record(nil,103,at:start+0.09)
                app.results.record(nil,32,at:start+0.45)
                app.results.record(nil,0,at:start+0.62)
            }
            let ordered=packets.sorted{$0.0<$1.0}
            if let computer {
                for (stamp,bytes) in ordered {
                    if bytes[1]==computer.pitch,stamp==computer.start || stamp==computer.end {
                        app.key(Int(bytes[1]),Int(bytes[2]),stamp:stamp)
                    } else {app.midi.receive(bytes,stamp:stamp)}
                }
            } else {deliver(ordered,to:app.midi)}
            app.pause(finishing:true);app.assess(finished:true);app.report=true
        }
        var errors=[String]()
        func check(_ ok:Bool,_ message:String) {
            if !ok {errors.append(message);print("FAIL voicing",message)}
        }
        for study in [Study.chordColor,.waltz,.voicing] {
            let app=student(study,.tempo)
            play(app,.heavy)
            let groups=app.review.points.compactMap(\.dynamics)
            let attacks=app.cues.filter{$0.notes.contains(where:\.left) && $0.notes.contains(where:{!$0.left})}
            print("Voicing",study.title,"pairs",groups.count,"of",attacks.count,"plan",app.coaching?.skill.rawValue ?? "none")
            check(groups.count==attacks.count && app.coaching?.skill == .balance,"Missed a repeated heavy accompaniment in "+study.title)
            if let pair=app.comparison {
                let a=pair.player.steps,b=pair.model.steps
                let left=Set(app.targets.filter(\.left).map(\.pitch))
                let preserved=a.count==b.count && zip(a,b).allSatisfy{x,y in
                    x.frame==y.frame && x.pitch==y.pitch && x.id==y.id &&
                    (x.id>=0 && x.velocity>0 && left.contains(Int(x.pitch)) ?
                        y.velocity>0 && y.velocity<x.velocity:x.velocity==y.velocity)
                }
                print("Voicing same right hand and timing",preserved,"events",a.count,b.count)
                check(preserved,"Comparison changed my performance beyond the left-hand velocity in "+study.title)
            } else {check(false,"Missing comparison in "+study.title)}
            if study == .chordColor,let pair=app.comparison {
                check(pair.model.steps.filter{$0.id<0}.map(\.velocity)==[103,32,0],"Changed the recorded pedal")
                try reportImage(app,root,"chord-balance")
                app.listen(.compare)
                let duration=app.playbackTrack.duration
                app.advanceReview(app.replayStart+duration+0.01)
                check(app.hearingExample && app.playbackTrack.duration==duration,"Balance preview changed the clock")
                try reportImage(app,root,"chord-lighter")
                app.advanceReview(app.replayStart+duration+0.01)
                check(app.listening==nil,"Balance playback did not finish")
                try renderPair(pair,root,"chord")
            }
        }
        for style in [Playing.light,.fixed,.oneAccent,.oneFinger] {
            let app=student(.chordColor,.tempo)
            play(app,style)
            check(app.review.steady && app.coaching==nil && app.review.expressionTip==nil &&
                  app.review.comparedDynamics==(style != .fixed),"False or absent balance evidence for \(style)")
        }
        let mixed=student(.waltz,.tempo)
        play(mixed,.mixed)
        guard let pair=mixed.comparison,pair.span.contains(2),!pair.lighterLeft.isEmpty,
              let bass=mixed.cues[pair.target].notes.first(where:\.left),
              let stamp=mixed.results.touches[bass.id]?.onset,
              let j=mixed.results.take.firstIndex(where:{$0.time==stamp && $0.pitch==bass.pitch && $0.value>0}) else {
            throw ImportError.bad("Missing mixed-dynamics chord preview")
        }
        let quiet=pair.player.steps.indices.filter {
            let step=pair.player.steps[$0]
            return step.id>=0 && step.velocity>0 && step.velocity<50
        }
        check(quiet.count==mixed.cues[2].notes.filter(\.left).count && !quiet.isEmpty &&
              quiet.allSatisfy{pair.player.steps[$0].velocity==pair.model.steps[$0].velocity},
              "The demonstration softened an already quiet chord")
        let event=mixed.results.take[j]
        mixed.results.take[j]=PerformanceEvent(time:event.time,pitch:event.pitch,value:event.value-1)
        mixed.prepareComparison()
        check(mixed.comparison==nil,"A mismatched recording fell back to a different performance")
        for omit in [false,true] {
            let app=student(.waltz,.tempo)
            play(app,.heavy)
            guard let drill=app.coaching else {throw ImportError.bad("No chord drill")}
            app.followCoach();play(app,.light)
            check(app.coaching?.step == .confirm && app.teacher.history.isEmpty,"First try promoted a chord drill")
            app.followCoach();play(app,.light)
            check(app.coaching?.step == .restore && app.teacher.history.isEmpty,"Did not restore the chord lesson")
            app.followCoach()
            check(app.rate==1 && app.segment==nil && app.playing,"Lost the original tempo or passage")
            let observations=app.profile.history.filter{$0.skill == .balance}.count
            play(app,.light,withoutVelocity:omit ? drill.target:nil)
            let added=app.profile.history.filter{$0.skill == .balance}.count-observations
            check(added==(omit ? 0:1),"A partial return changed the balance profile")
            let promoted=app.revisits.first?.passed != nil
            print("Voicing return missing target",omit,"policy count",app.teacher.history.count,"promoted",promoted)
            check(app.review.comparedDynamics && promoted == !omit &&
                  (omit ? app.teacher.history.isEmpty:app.teacher.history.first?.passed==true),
                  "Transfer ignored the target chord's own evidence")
        }
        for returning in [false,true] {
            let app=student(.waltz,.tempo)
            play(app,.heavy)
            guard let target=app.coaching?.target else {throw ImportError.bad("No target chord")}
            if returning {
                app.followCoach();play(app,.light)
                app.followCoach();play(app,.light)
            }
            app.followCoach();play(app,.light,keepingHeavy:target)
            print("Voicing unchanged target",target,"return",returning,"steady",app.review.steady)
            check(!app.review.steady && app.coaching?.target==target && app.coaching?.step == .drill &&
                  app.revisits.first?.passed==nil && app.teacher.history.first?.passed != true,
                  "A loud target was passed by improving other chords")
        }
        let block=student(.bassPattern,.tempo)
        block.hearBar(0,pattern:.block)
        block.studyRun(.tempo)
        play(block,.heavy)
        block.studyRun(.tempo)
        play(block,.light)
        guard var due=block.revisits.first,due.skill == .balance,due.passed != nil else {
            throw ImportError.bad("Missing block-chord review")
        }
        due.passed=Date().addingTimeInterval(-90000)
        let next=student(.bassPattern,.show)
        next.revisits=StudyReview.decode(try JSONEncoder().encode([due]))
        next.startDaily(next.dailyTask())
        let sizes=next.cues.map{$0.notes.filter(\.left).count}.filter{$0>0}
        print("Voicing next day",next.bassStudy?.pattern.rawValue ?? "none","left sizes",sizes)
        check(next.playing && next.mode == .tempo && next.bassStudy?.pattern == .block &&
              sizes==[3,3,3,3],"Daily review changed the left hand pattern")
        play(next,.light)
        check(next.revisits.first?.stage==1,"A valid daily block-chord trial did not advance")
        guard errors.isEmpty else {throw ImportError.bad("Voicing failed \(errors.count) checks")}
        print("PASS voicing: chord evidence and an unchanged melody, timing and release")
    }

    @MainActor static func checkCoach(_ root:URL,phrasingOnly:Bool=false) throws {
        func student(_ study:Study,_ mode:Mode = .tempo)->Lesson {
            let app=Lesson(store:nil)
            if study.teachesBass {
                var lesson=BassStudy(study)
                if study == .harmonize {lesson.chords=[.tonic,.away,.dominant,.tonic]}
                app.bassStudy=lesson;app.song=lesson.score
            } else {app.song=study.score}
            app.oct=study.splitKeys || study.leftOnly ? 3:4
            app.focus=[0];app.ready=true
            app.studyRun(mode)
            return app
        }
        try checkChordBalance(root,student)
        if phrasingOnly {
            try checkExpression(root,student)
            for path in CommandLine.arguments.dropFirst(3) {
                let file=URL(fileURLWithPath:path)
                try checkSongPractice(file)
                try checkSongContours(file)
            }
            return
        }
        func perform(_ app:Lesson,issue:TrainingSkill?=nil,at index:Int=4,delta:Double=0.05,when:Date=Date()) {
            let bounds=app.segment?.span ?? app.cues.indices
            for i in bounds {
                let cue=app.cues[i]
                if i==index && issue == .pitch {
                    app.results.wrongKey(44,at:cue.time,expected:cue.notes.first,rate:app.rate)
                }
                for n in cue.notes {
                    var d=0.0
                    if i==index {
                        if issue == .sync {d=n.left ? delta:-delta}
                        if issue == .timing {d=delta}
                    }
                    let lift=i==index-1 && issue == .legato ? 0.22:0.0
                    app.results.hit(n,at:n.start+d*app.rate,stamp:n.start/app.rate+d,rate:app.rate,free:app.mode == .wait)
                    app.results.release(n.pitch,at:n.end/app.rate-lift)
                }
            }
            if issue == .pedal {
                app.results.pedalErrors.append(.init(time:app.cues[index].time,detail:"抬踏板的时机不对"));app.pedalMisses=1
            }
            app.pause(finishing:true);app.assess(finished:true,at:when);app.report=true
        }
        // The absolute error at the final note is identical in the first
        // three takes. The exercise and the reason must not be identical.
        func pattern(_ shift:(Int,Bool)->Double)->Lesson {
            let trial=student(.together)
            for (i,cue) in trial.cues.enumerated() {
                for n in cue.notes {
                    let d=shift(i,n.left)
                    trial.results.hit(n,at:n.start+d,stamp:n.start+d,rate:1,free:false)
                    trial.results.release(n.pitch,at:n.end+d)
                }
            }
            trial.pause(finishing:true);trial.assess(finished:true);trial.report=true
            return trial
        }
        let lag=pattern{_,_ in 0.14},late=pattern{i,_ in Double(i)*0.01}
        let lone=pattern{i,_ in i==14 ? 0.14:0}
        let rush=pattern{i,_ in Double(i) * -0.01}
        let splitTrial=pattern{_,left in left ? 0.046:-0.046}
        print("Diagnoses",[lag,late,lone,rush,splitTrial].map{$0.coaching?.trial?.situation.pattern.rawValue ?? "none"})
        guard lag.coaching?.trial?.situation.pattern == .offset,late.coaching?.trial?.situation.pattern == .drift,
              lone.coaching?.trial?.situation.pattern == .isolated,
              splitTrial.coaching?.diagnosis?.contains("左手偏晚")==true,
              rush.coaching?.diagnosis?.contains("越弹越快")==true,
              late.coaching?.diagnosis?.contains("越弹越慢")==true,
              let slowPlan=late.coaching,let trial=slowPlan.trial,trial.method == .pulse,
              slowPlan.rate<1 else {throw ImportError.bad("Diagnosis lost the shape of the error")}
        let layoutTrend=Report(lesson:late).background(Color(white:0.125)).environment(\.colorScheme,.dark)
        let trend=ImageRenderer(content:layoutTrend)
        trend.scale=2
        guard let im=trend.cgImage,let data=NSBitmapImageRep(cgImage:im).representation(using:.png,properties:[:]) else {
            throw ImportError.bad("Missing teaching report")
        }
        try data.write(to:root.appendingPathComponent("teacher-review.png"))
        late.followCoach()
        guard late.subdividing,late.rate==0.65 else {throw ImportError.bad("No split beat")}
        perform(late);late.followCoach()
        guard late.reducingHints,!late.subdividing else {throw ImportError.bad("Hint withdrawal")}
        perform(late);late.followCoach()
        guard late.rate==1,late.teacher.history.isEmpty else {throw ImportError.bad("Self-credited drill")}
        perform(late,issue:.timing,at:14,delta:0.15)
        guard late.teacher.history.count==1,late.teacher.history.first?.passed==false else {throw ImportError.bad("Missed relapse")}
        let situation=trial.situation
        var a=TeachingPolicy(),b=TeachingPolicy()
        for _ in 0..<6 {
            for method in [TeachingPolicy.Method.pulse,.focus,.connect] {
                let attempt=TeachingPolicy.Trial(situation:situation,method:method)
                a.observe(attempt,passed:method == .connect,store:nil)
                b.observe(attempt,passed:method == .focus,store:nil)
            }
        }
        let savedTeacher=TeachingPolicy(try JSONEncoder().encode(a.history))
        guard savedTeacher.choose(situation,repeated:false,canPulse:true).method == .connect,
              b.choose(situation,repeated:false,canPulse:true).method == .focus,
              TeachingPolicy(Data()).history.isEmpty else {throw ImportError.bad("Individual interventions did not diverge")}
        print("PASS teacher: progressive delay/rush, offset, isolated and bilateral lag, faded cues, relapse and two learners")
        // Drive the live input path. The same pitches and timings must not
        // produce a dynamic diagnosis from the onscreen or computer keyboard.
        func playDynamics(_ lesson:Lesson,midi:Bool=true,soft:Bool=false,fixed:Bool=false,accent:Bool=false) {
            for i in lesson.segment?.span ?? lesson.cues.indices {
                for note in lesson.cues[i].notes {
                    let quiet=soft || (accent && i != 4)
                    let velocity=fixed ? 80:(note.left ? (quiet ? 50:87):68)+i%6
                    let time=lesson.beatClock+(note.start-lesson.mark)/lesson.rate
                    lesson.key(note.pitch,velocity,stamp:time,midi:midi)
                    lesson.key(note.pitch,0,stamp:time+0.3,midi:midi)
                }
            }
            lesson.pause(finishing:true);lesson.assess(finished:true);lesson.report=true
        }
        let unequal=student(.voicing)
        playDynamics(unequal)
        guard let emphasis=unequal.coaching,emphasis.skill == .balance,
              emphasis.diagnosis?.contains("左手更重")==true,unequal.profile.history.contains(where:{$0.skill == .balance && !$0.passed}),
              let low=unequal.notes.first(where:\.left),emphasis.example(low).velocity<low.velocity else {
            throw ImportError.bad("Missing MIDI balance diagnosis")
        }
        let blend=ImageRenderer(content:Report(lesson:unequal).background(Color(white:0.125)).environment(\.colorScheme,.dark))
        blend.scale=2
        guard let sample=blend.cgImage,let png=NSBitmapImageRep(cgImage:sample).representation(using:.png,properties:[:]) else {throw ImportError.bad("Balance preview")}
        try png.write(to:root.appendingPathComponent("balance-review.png"))
        for _ in 0..<3 {unequal.followCoach();playDynamics(unequal,soft:true)}
        guard unequal.teacher.history.first?.passed==true else {throw ImportError.bad("Voicing transfer")}
        for item in 0..<3 {
            let test=student(.voicing)
            playDynamics(test,midi:item != 0,fixed:item==1,accent:item==2)
            guard test.coaching==nil,test.review.steady,test.review.comparedDynamics==(item==2) else {throw ImportError.bad("False dynamic diagnosis")}
        }
        print("PASS velocity: MIDI dominance, original-context retest, one accent, fixed velocity and computer keys")
        try checkExpression(root,student)
        var pool=FirstTake(),seen=Set<UInt64>()
        for _ in 0..<40 {
            let fresh=pool.reserve()
            guard seen.insert(fresh.id).inserted else {throw ImportError.bad("Duplicate unseen exercise")}
        }
        let test=Lesson(store:nil)
        test.volume=0
        func nextTest() {
            test.startFirstTake()
            test.ready=true
            test.presentFirstTake(test.auditionID)
        }
        nextTest()
        guard test.freshTest,test.mode == .memory,test.stage.notes.isEmpty,test.stage.opacity==0 else {throw ImportError.bad("First read leaked answer")}
        let staff=Notation(group:test.cues,selected:-1,offset:0,reveal:false,score:test.song,sightReading:true,choose:{_ in})
        let page=ImageRenderer(content:staff.frame(width:400).background(Color.black))
        page.scale=2
        guard let cg=page.cgImage,cg.width==800,cg.height==200,
              let data=NSBitmapImageRep(cgImage:cg).representation(using:.png,properties:[:]) else {throw ImportError.bad("Reading layout")}
        try data.write(to:root.appendingPathComponent("reading-strip.png"))
        perform(test);test.finishStudy()
        guard test.testResult==true,test.firstTake.next == .ear,test.completed.isEmpty,test.independentStudies.isEmpty else {
            throw ImportError.bad("Sight reading cross-credited an existing lesson")
        }
        test.retry(.memory);perform(test)
        guard test.firstTake.reading==1,test.testResult==nil else {throw ImportError.bad("Replay credited twice")}
        nextTest()
        guard test.earPreview,test.stage.notes.isEmpty,test.stage.opacity==0 else {throw ImportError.bad("Ear preview leaked answer")}
        test.mark=test.upper;test.beatClock=CACurrentMediaTime();test.tick()
        guard test.freshTest,test.mode == .memory else {throw ImportError.bad("Echo did not transfer")}
        perform(test);test.finishStudy()
        guard test.firstTake.next == .read,test.testResult==true,test.firstTake.ear==1 else {throw ImportError.bad("Ear first take missing")}
        nextTest();test.pause();test.studyRun(.memory);perform(test)
        guard test.testResult==nil,test.firstTake.reading==1 else {throw ImportError.bad("Interrupted test credited")}
        nextTest();test.results.acoustic=true;perform(test)
        guard test.testResult==nil,test.firstTake.reading==1 else {throw ImportError.bad("Mic guess credited")}
        let snapshot=FirstTake.load(try JSONEncoder().encode(test.firstTake))
        guard snapshot.serial==test.firstTake.serial,snapshot.ear==1 else {throw ImportError.bad("First take progress lost")}
        print("PASS 40 distinct five-finger trials, first sight and ear, no double credit, no interrupted or microphone credit")
        guard Set(Study.path)==Set(Study.allCases),Study.path.count==33,Study.path.filter(\.isCheckpoint).count==7,
              Study.middle.following == .pulse,Study.song.following == .staccato,Study.recital.following==nil
        else {throw ImportError.bad("Missing study or broken stable ID")}
        var blocked=[String]()
        for study in Study.path {
            let app=student(study,.memory)
            app.oct=study.splitKeys || study.leftOnly ? 3:4
            let source=Dictionary(uniqueKeysWithValues:app.song.notes.map{($0.id,$0)})
            guard app.cues.allSatisfy({app.studyKeys($0) != nil}),
                  app.notes.count==source.count,app.notes.allSatisfy({source[$0.id]?.finger==$0.finger && source[$0.id]?.left==$0.left && source[$0.id]?.pitch==$0.pitch}),
                  app.stage.notes.isEmpty,app.stage.opacity==0 else {throw ImportError.bad("Study key mapping "+study.title)}
            if let plan=app.motion,!plan.limitedNotes.isEmpty {blocked.append(study.title+" "+String(describing:plan.limitedNotes))}
            perform(app);app.finishStudy()
            if app.independentStudies.contains(study.id)==study.usesPedal {throw ImportError.bad("Independent performance or missing pedal "+study.title)}
        }
        if !blocked.isEmpty {throw ImportError.bad("Unavailable study fingers "+blocked.joined(separator:", "))}
        for study in [Study.staccato,.heldBass,.broken,.voicing,.bassMap] {
            let app=student(study,.memory)
            perform(app)
            var take=app.results
            for n in app.notes {
                if study == .staccato || n.end-n.start>1.8 {
                    let onset=take.touches[n.id]!.onset
                    take.touches[n.id]?.release=onset+0.1
                }
                if study == .voicing {take.touches[n.id]?.velocity=n.left ? 70+n.id%5:62}
            }
            let advice=Review(take,cues:app.cues,section:0..<app.upper,study:study,finished:true)
            guard advice.steady,advice.expressionTip != nil else {throw ImportError.bad("Expression feedback "+study.title)}
        }
        let articulation=student(.staccato,.show)
        let writtenReleases=articulation.notes.map(\.end)
        for drill in TouchDrill.allCases {
            articulation.practiceTouch(drill)
            let range=articulation.lower..<articulation.upper
            guard articulation.touchDrill==drill,articulation.mode == .tempo,articulation.playing,
                  articulation.cues.indices.filter({range.contains(articulation.cues[$0].time)}).elementsEqual(drill.span)
            else {throw ImportError.bad("Wrong four beats in touch practice")}
            perform(articulation)
            guard articulation.review.steady,articulation.review.expressionTip==nil,
                  !articulation.completed.contains(Study.staccato.id) else {throw ImportError.bad("Grade just one drill")}
            var take=articulation.results
            for n in articulation.notes[drill.span] {
                let onset=take.touches[n.id]!.onset
                take.touches[n.id]?.release=onset+(drill == .joined ? 0.12:0.80)
            }
            let advice=Review(take,cues:articulation.cues,section:range,study:.staccato,finished:true)
            guard advice.expressionTip==drill.guide else {throw ImportError.bad("Drill-specific release feedback")}
            articulation.exitSegment()
            guard articulation.segment==nil,!articulation.loop,articulation.mode == .show,
                  articulation.time==0,articulation.notes.map(\.end)==writtenReleases else {throw ImportError.bad("Restore full contrast")}
        }
        // Compare the same motion-planned performance, including physical
        // finger transfers, before and after changing directly from a drill.
        let fresh=student(.rightFive,.show)
        fresh.pause()
        articulation.practiceTouch(.detached)
        articulation.load(fresh.song)
        articulation.practiceTouch(.joined)
        guard !articulation.offersTouchDrills,articulation.segment==nil,!articulation.loop,
              articulation.notes.map(\.end)==fresh.notes.map(\.end) else {throw ImportError.bad("Drill leaked into another lesson")}
        print("PASS isolated four-beat articulation, feedback, exit and score change")
        let ear=student(.echo,.show)
        ear.listenThenPlay()
        guard ear.earPreview,ear.stage.notes.isEmpty,ear.mode == .show else {throw ImportError.bad("Ear preview")}
        ear.mark=ear.upper;ear.tick()
        guard ear.playing,ear.mode == .memory,!ear.earPreview,ear.stage.notes.isEmpty else {throw ImportError.bad("Ear return")}
        ear.pause()
        for k in 0...2 {
            let trial=student(.leftFive,.memory)
            if k==2 {trial.rate=0.75}
            perform(trial)
            if k==0 {trial.results.interrupted=true}
            if k==1 {trial.results.acoustic=true}
            trial.finishStudy()
            guard trial.independentStudies.isEmpty else {throw ImportError.bad("Unverified graduation")}
        }
        print("PASS 33 studies, 7 checkpoints, assigned fingers, keyboard reach, ear preview and unaided performance")
        for study in [Study.chordColor,.passingTone] {
            let sample=Lesson(store:nil)
            sample.load(study.score)
            guard let exercise=sample.bassStudy,
                  abs(sample.song.beat(at:sample.time)-Double(4*exercise.bar))<0.001 else {
                throw ImportError.bad("Selected measure disagrees with initial stage")
            }
        }
        let bench=Lesson(store:nil)
        bench.load(Study.harmonize.score)
        bench.ready=true;bench.volume=0
        guard !bench.hasTwoHands,bench.bassStudy?.needsChoice==0 else {throw ImportError.bad("Hidden left-hand solution")}
        let melody=bench.notes.map{$0.pitch}
        bench.startActivity(.memory)
        guard !bench.playing,!bench.studied else {throw ImportError.bad("Unguided incomplete harmony")}
        for (i,chord) in [BassStudy.Chord.dominant,.away,.dominant,.away].enumerated() {
            bench.hearBar(i,chord:chord)
            guard let excerpt=bench.barPreview,bench.playing,
                  (excerpt.lowerBound..<excerpt.upperBound).contains(bench.time),
                  bench.notes.filter({!$0.left}).map(\.pitch)==melody else {throw ImportError.bad("Bar audition")}
            bench.mark=excerpt.upperBound;bench.tick()
            guard !bench.playing,bench.barPreview==nil,bench.results.total==0 else {throw ImportError.bad("Leaked bar preview")}
        }
        guard bench.bassStudy?.needsChoice==3 else {throw ImportError.bad("Missing cadence feedback")}
        bench.hearBar(3,chord:.tonic)
        guard bench.bassStudy?.needsChoice==nil else {throw ImportError.bad("Alternate opening chord rejected")}
        bench.hearBar(0,melodyOnly:true)
        guard bench.stage.notes.allSatisfy({!$0.left}) else {throw ImportError.bad("Melody audition included left hand")}
        bench.startActivity(.memory)
        guard !bench.melodyPreview,bench.part == .both,bench.targets.contains(where:{$0.left}) else {throw ImportError.bad("Lost bass after preview")}
        perform(bench);bench.finishStudy()
        guard bench.independentStudies.contains(Study.harmonize.id) else {throw ImportError.bad("Complete harmony not credited")}
        for pattern in BassStudy.Pattern.allCases {
            let demo=student(.bassPattern,.show)
            demo.hearBar(1,pattern:pattern)
            let counts:[BassStudy.Pattern:Int]=[.bass:4,.fifth:8,.block:12,.broken:16]
            guard demo.notes.filter(\.left).count==counts[pattern],demo.motion?.limitedNotes.isEmpty==true,
                  demo.cues.allSatisfy({demo.studyKeys($0) != nil}) else {throw ImportError.bad("Unplayable pattern "+pattern.rawValue)}
            demo.pause()
        }
        for key in 0..<12 {
            for p in 60...71 {
                let options=MelodyHarmony.Key(tonic:key,minor:false,flats:false).chords.filter{$0.contains(p)}
                for option in options {
                    let keys=option.voicing(below:p)
                    guard keys.count==3,keys.last!<p,keys.contains(where:{$0%12==p%12}) else {
                        throw ImportError.bad("Chord spelling or register")
                    }
                }
            }
        }
        let major=MelodyHarmony.Key(tonic:0,minor:false,flats:false).chords
        guard Set(major.filter{$0.contains(64)}.map(\.symbol))==Set(["C","Am","Em"]),
              !major.contains(where:{$0.contains(66)}) else {throw ImportError.bad("Chord choices")}
        print("PASS left-hand workshop: four patterns, unchanged right hand, alternative harmony, cadence and independent test")
        let app=student(.together)
        app.oct=3
        guard app.studyKeys(app.cues[0])=="A + Q",app.studyKeys(app.cues[7])=="K + I" else {throw ImportError.bad("Keyboard hand labels")}
        perform(app,issue:.sync)
        guard let plan=app.coaching,plan.skill == .sync,plan.target==4,plan.span==2..<7,
              plan.prompt.contains("左手"),plan.rate==0.75,app.review.maxSync==100 else {throw ImportError.bad("Sync plan")}
        let slow=student(.together)
        slow.revisits=app.revisits
        slow.rate=0.5;perform(slow,issue:.pitch,at:2)
        guard slow.revisits==app.revisits,slow.coaching?.skill == .pitch else {throw ImportError.bad("Slower miss replaced original goal")}
        slow.studyRun(.tempo);perform(slow)
        guard slow.review.steady,slow.revisits==app.revisits,slow.nextReview()?.speed==1 else {throw ImportError.bad("Slower pass cleared original goal")}
        var chord=[Note](),played=Practice()
        let offsets=[0.17,-0.145,0.16,0.07]
        for (i,pitch) in [48,55,60,64].enumerated() {
            let note=Note(id:i,track:0,pitch:pitch,velocity:72,start:1,end:1.5,release:1.5,left:i<2)
            chord.append(note)
            played.hit(note,at:1+offsets[i],stamp:1+offsets[i],rate:1,free:false)
        }
        let full=Review(played,cues:Cue.group(chord),section:0..<2,study:nil,finished:true)
        guard let split=full.focus,split.issue == .sync,split.measures[.sync] == -305,
              split.offset(left:true,for:.sync) == -145,split.offset(left:false,for:.sync)==160
        else {throw ImportError.bad("Chord graphic uses a different hand pair")}
        var outside=Practice()
        outside.wrongKey(55,at:1.30,expected:chord[1],rate:1)
        for n in chord {outside.omit(n)}
        let outOfTime=Review(outside,cues:Cue.group(chord),section:0..<2,study:nil,finished:true)
        guard let missed=outOfTime.focus,missed.issue == .timing,missed.offset(left:true,for:.timing)==300,
              missed.offset(left:false,for:.timing)==nil,missed.offset(left:true,for:.sync)==nil
        else {throw ImportError.bad("Out-of-window attack displayed as on time")}
        print("Hand split matches the selected pair, +300 ms and missing hand distinguished, slower full takes preserve pending goal")
        let layout=Report(lesson:app).background(Color(white:0.125)).environment(\.colorScheme,.dark)
        let renderer=ImageRenderer(content:layout)
        renderer.scale=2
        guard let output=renderer.cgImage,
              let data=NSBitmapImageRep(cgImage:output).representation(using:.png,properties:[:]) else {throw ImportError.bad("Coach preview missing")}
        print("Coach preview",output.width,output.height)
        try data.write(to:root.appendingPathComponent("coach-review.png"))
        let saved=try JSONEncoder().encode(app.learner.traces)
        app.report=false;app.openReport();app.assess(finished:true)
        guard Learner(saved).traces.first?.mastery==app.learner.traces.first?.mastery,
              Learner(Data([0xff])).traces.isEmpty else {throw ImportError.bad("Repeated review changed history")}
        app.listen(.focus)
        guard app.listening == .focus,app.playbackTrack.events.filter({$0.value>0}).count==10 else {throw ImportError.bad("Focus preview range")}
        app.followCoach()
        guard app.listening==nil,app.mode == .tempo,app.countIn==2,app.segment?.span==2..<7,
              app.playing,app.exercise?.skill == .sync else {throw ImportError.bad("Sync lost timed practice")}
        perform(app,issue:.sync,delta:-0.055)
        guard let repeatPlan=app.coaching,repeatPlan.target==4,repeatPlan.span==3..<6,repeatPlan.rate==0.5,
              repeatPlan.prompt.contains("右手"),!repeatPlan.evidence.contains("→") else {throw ImportError.bad("Repeated hand split")}
        app.followCoach();perform(app)
        guard app.coaching?.step == .confirm,!app.studied,app.steady.isEmpty else {throw ImportError.bad("Short practice marked complete")}
        app.followCoach();perform(app)
        guard app.coaching?.step == .restore,app.coaching?.context.wholeStudy==true else {throw ImportError.bad("Missing transfer")}
        app.followCoach()
        guard !app.loop,app.segment==nil,app.rate==1,app.mode == .tempo,app.countIn==2,
              app.playing,app.completed.isEmpty else {throw ImportError.bad("Transfer left original context")}
        guard app.nextReview()?.group==5 else {throw ImportError.bad("Lost original position in curriculum")}
        perform(app)
        guard app.teacher.history.count==1,app.teacher.history.first?.passed==true else {throw ImportError.bad("Original context pass not learned")}
        guard let passed=app.revisits.first?.passed,app.nextReview(at:passed.addingTimeInterval(86399))==nil,
              let due=app.nextReview(at:passed.addingTimeInterval(86400)),due.group==5,due.speed==1,
              app.reviewNote?.contains("24") == true else {throw ImportError.bad("Retention window")}
        let nextDay=student(.together)
        nextDay.revisits=StudyReview.decode(try JSONEncoder().encode(app.revisits))
        guard nextDay.nextReview(at:passed.addingTimeInterval(86401))==due else {throw ImportError.bad("Next-session exercise lost")}
        nextDay.rate=0.5;perform(nextDay,when:passed.addingTimeInterval(86401))
        print("Retest half speed",nextDay.review.steady,nextDay.review.maxGap ?? -1,nextDay.review.longestTransfer)
        guard nextDay.review.steady,nextDay.revisits==[due] else {throw ImportError.bad("Slower pass changed retest")}
        nextDay.studyRun(.tempo);perform(nextDay,issue:.legato,at:10,when:passed.addingTimeInterval(86401))
        guard !nextDay.review.steady,nextDay.coaching?.skill == .legato,nextDay.revisits==[due] else {throw ImportError.bad("Early release at thumb turn")}
        nextDay.rate=1;nextDay.studyRun(.tempo);perform(nextDay,when:passed.addingTimeInterval(86402))
        print("Retest full speed",nextDay.review.steady,nextDay.review.maxGap ?? -1,nextDay.reviewNote ?? "")
        guard nextDay.revisits.count==1,nextDay.revisits.first?.stage==1,
              nextDay.reviewNote?.contains("3 天")==true else {throw ImportError.bad("Retest did not advance")}
        app.pause()
        let short=student(.rightScale)
        short.begin(Segment(span:3..<8,phrase:nil),mode:.tempo,rate:0.5)
        perform(short,issue:.timing,at:3,delta:-0.125)
        guard short.coaching?.skill == .timing,short.coaching?.span==3..<6,
              short.coaching?.rate==0.5,short.review.focus?.measures[.timing] == -125 else {throw ImportError.bad("Phrase clipping or speed")}
        short.followCoach();perform(short)
        guard short.coaching?.evidence.contains("125 → 0")==true else {throw ImportError.bad("Lost same-speed comparison")}
        short.followCoach();perform(short);short.followCoach()
        guard short.segment?.span==3..<8,short.rate==0.5 else {throw ImportError.bad("Did not restore phrase")}
        short.pause()
        let delayed=student(.rightFive)
        perform(delayed,issue:.timing,delta:0.155)
        guard delayed.coaching?.skill == .timing,delayed.review.focus?.measures[.legato] ?? 0 > 120
        else {throw ImportError.bad("A late note was treated as a premature release")}
        for skill in [TrainingSkill.pitch,.legato,.pedal] {
            let other=student(skill == .pedal ? .change:.rightFive,skill == .legato ? .tempo:.wait)
            perform(other,issue:skill,at:2)
            guard other.coaching?.skill==skill else {throw ImportError.bad("Skill missing "+skill.rawValue)}
            other.followCoach()
            guard other.mode==skill.retryMode else {throw ImportError.bad("Wrong feedback mode")}
            if skill == .pedal {
                guard other.pedalMode == .manual,other.segment?.span==other.cues.indices,
                      other.upper==other.song.duration else {throw ImportError.bad("Damper exercise clipped")}
            }
            other.pause()
        }
        for k in 0...3 {
            let skip=student(.rightFive)
            if k==0 {skip.results.acoustic=true}
            if k==1 {skip.results.interrupted=true}
            if k==2 {skip.assess(finished:false)}
            else if k==3 {skip.mark=skip.upper;skip.tick()}
            else {perform(skip,issue:.pitch)}
            guard skip.learner.traces.isEmpty,skip.coaching==nil else {throw ImportError.bad("Unreliable observation counted")}
            skip.pause()
        }
        print("Adaptive coach: sync 100 ms, repeated miss, 5 to 3 groups, two checks, original lesson and phrase restored. 24h simulated return, speed guard, timing, pitch, legato, pedal, replay and evidence gates passed.")
    }
    @MainActor static func checkSongContours(_ file:URL)throws {
        let app=Lesson(store:nil)
        app.song=try MIDIReader.read(file)
        app.focus=app.song.initialTracks;app.version = .playable;app.mode = .tempo
        app.ready=true;app.rebuild()
        func perform(_ span:Range<Int>,from start:Int,levels:[Int:Int]=[:]) {
            for i in span {
                for n in app.cues[i].notes {
                    let v=levels[n.id] ?? (n.left ? 44:74)+(i-start)%3
                    app.results.hit(n,at:n.start,stamp:n.start,rate:1,free:false,velocity:v)
                    app.results.release(n.pitch,at:n.end)
                    app.results.record(n.pitch,v,at:n.start)
                    app.results.record(n.pitch,0,at:n.end)
                }
            }
            for e in app.pedalPlan.playback where e.time<app.upper {
                app.results.record(nil,e.level,at:e.time)
            }
            app.pause(finishing:true)
            app.assess(finished:true);app.report=true
        }
        var tested=0,long=0,rejected=0
        for first in stride(from:0,to:app.cues.count,by:10) {
            let span=first..<min(app.cues.count,first+30)
            guard span.count>=9 else {continue}
            let section=Segment(span:span,phrase:nil)
            let bounds=section.bounds(app.cues,duration:app.song.duration)
            app.loop=true;app.segment=section;app.a=bounds.lowerBound;app.b=bounds.upperBound
            app.pedalPlan=app.phrasePedal(app.notes.filter{bounds.contains($0.start)},until:app.b)
            app.resetPractice()
            perform(span,from:first)
            guard app.review.steady else {rejected+=1;continue}
            guard let pair=app.comparison,let target=pair.finding,target.kind == .line else {continue}
            guard pair.player.steps.count==pair.model.steps.count,
                  zip(pair.player.steps,pair.model.steps).allSatisfy({a,b in
                      a.frame==b.frame && a.id==b.id && a.pitch==b.pitch &&
                      ((a.velocity>0 && a.id>=0 && b.velocity>0) || a.velocity==b.velocity)
                  }),pair.contour.count>=5 else {throw ImportError.bad("Mismatched phrase A/B")}
            app.polishPhrase()
            guard app.playing,let drill=app.segment,drill.span.clamped(to:pair.span)==pair.span else {
                throw ImportError.bad("Failed to start phrase \(first)")
            }
            let suggestions=Dictionary(uniqueKeysWithValues:zip(target.melodyIDs,pair.contour.map(\.reference)))
            perform(drill.span,from:first,levels:suggestions)
            guard let retry=app.comparison?.finding,retry.reached,retry.melodyIDs==target.melodyIDs,
                  retry.previous==target.measured,retry.span==target.span else {
                throw ImportError.bad("Did not accept the demonstrated phrase \(first), \(pair.span), steady \(app.review.steady)")
            }
            app.polishPhrase()
            guard app.playing,app.segment?.span==span else {throw ImportError.bad("Lost the song passage \(first)")}
            perform(span,from:first,levels:suggestions)
            guard let back=app.comparison?.finding,back.returned,back.reached,back.melodyIDs==target.melodyIDs,
                  app.comparison?.next==nil else {throw ImportError.bad("Lost transfer in passage \(first)")}
            tested+=1
            if pair.contour.count>=9 {long+=1}
        }
        print("Score phrasing windows",file.lastPathComponent,"total",tested,"long",long,"unsteady",rejected)
        guard tested>0 else {throw ImportError.bad("No usable dynamic comparison in selected score")}
    }

    @MainActor static func reportImage(_ app:Lesson,_ root:URL,_ name:String,width:Int=488)throws {
        let view=ImageRenderer(content:Report(lesson:app).background(Color(white:0.10)).environment(\.colorScheme,.dark))
        view.scale=2
        guard let image=view.cgImage,image.width==2*width,
              let data=NSBitmapImageRep(cgImage:image).representation(using:.png,properties:[:]) else {throw ImportError.bad("Practice preview")}
        try data.write(to:root.appendingPathComponent(name+".png"))
    }
    @MainActor static func checkExpression(_ root:URL,_ student:(Study,Mode)->Lesson) throws {
        func play(_ app:Lesson,midi:Bool=true,shaped:Bool=false,short:Int?=nil,late:Int?=nil,
                  hold:Int?=nil,pedal:Bool=false,extra:Bool=false,fixed:Bool=false,
                  melody:[Int]?=nil,sway:Bool=false,manual:Bool=false,bass:Int=50,
                  change:(lift:Double,press:Double)?=nil,changeNumber:Int=1,holdLast:Bool=false) {
            var events=[PerformanceEvent]()
            func stamp(_ t:Double)->Double {app.beatClock+(t-app.mark)/app.rate}
            for i in app.segment?.span ?? app.cues.indices {
                for key in app.cues[i].notes {
                    let velocity=shaped ? key.velocity:(key.left ? bass:72)+(fixed ? 0:i%3)
                    let v=key.left ? velocity:melody?[i] ?? velocity
                    let shift=sway ? Double((i%5)-2)*0.008:0
                    let end=hold==i ? app.cues[i+1].time-0.01:key.end-(i==short ? 0.29:0)
                    events.append(PerformanceEvent(time:stamp(key.start)+shift+(i==late ? 0.125:0),pitch:key.pitch,value:v))
                    if !holdLast || i != app.cues.count-1 {
                        events.append(PerformanceEvent(time:stamp(end)+shift,pitch:key.pitch,value:0))
                    }
                }
            }
            if extra {
                let t=stamp(app.cues[2].time)-0.064
                events.append(PerformanceEvent(time:t,pitch:55,value:84))
                events.append(PerformanceEvent(time:t+0.08,pitch:55,value:0))
            }
            if pedal {
                events.append(PerformanceEvent(time:stamp(app.cues[0].time+0.1),pitch:nil,value:108))
                events.append(PerformanceEvent(time:stamp(app.cues[2].time+0.03),pitch:nil,value:0))
            }
            if manual {
                for (i,e) in app.pedalPlan.events.enumerated() where i>=app.pedalCursor && e.time<app.upper {
                    var at=stamp(e.time)
                    let down=changeNumber*2
                    if let change,i==down-1 || i==down {
                        let cue=changeNumber*(app.song.study == .recital ? 4:1)
                        at=stamp(app.cues[cue].time)+(i==down-1 ? change.lift:change.press)
                    }
                    events.append(PerformanceEvent(time:at,pitch:nil,value:e.down ? 127:0))
                }
            }
            for e in events.sorted(by:{$0.time<$1.time}) {
                if let key=e.pitch {app.key(key,e.value,stamp:e.time,midi:midi)}
                else if manual {app.pedalInput(midi:e.value,stamp:e.time)}
                else {app.results.record(nil,e.value,at:e.time)}
            }
            app.pause(finishing:true);app.assess(finished:true);app.report=true
        }
        func picture(_ app:Lesson,_ name:String)throws {
            try reportImage(app,root,name)
        }
        let arc=student(.voicing,.tempo)
        play(arc)
        guard let pair=arc.comparison,let finding=pair.finding,finding.kind == .line,
              !finding.reached,arc.review.steady,arc.coaching==nil,
              pair.player.strokes.count==pair.model.strokes.count else {throw ImportError.bad("No melodic contrast")}
        try picture(arc,"expression")
        arc.listen(.compare)
        let split=arc.replayStart+arc.playbackTrack.duration
        arc.advanceReview(split-0.02)
        guard !arc.hearingExample,arc.replayProgress>0.9 else {throw ImportError.bad("Early A/B cut")}
        arc.advanceReview(split+0.01)
        guard arc.hearingExample,arc.listening == .compare,arc.replayCursor==0 else {throw ImportError.bad("No B pass")}
        arc.advanceReview(arc.replayStart+arc.playbackTrack.duration+0.01)
        guard arc.listening==nil,!arc.hearingExample,arc.replayProgress==0 else {throw ImportError.bad("Comparison did not stop")}
        arc.listen(.modelClip)
        guard arc.hearingExample else {throw ImportError.bad("Missing direct B")}
        arc.listen(.takeClip)
        guard !arc.hearingExample,arc.listening == .takeClip else {throw ImportError.bad("Missing direct A")}
        arc.report=false;arc.advanceReview(arc.replayStart+100)
        guard arc.listening==nil else {throw ImportError.bad("Sheet closed but B started")}
        arc.report=true;arc.listen(.compare);arc.polishPhrase()
        guard arc.playing,arc.listening==nil,arc.comparison==nil,arc.segment?.span==pair.span,
              arc.expressionRetry?.finding.target==finding.target,arc.results.take.isEmpty else {throw ImportError.bad("Lost expression exercise")}
        play(arc,shaped:true)
        guard let report=arc.comparison?.finding,report.previous==finding.measured,report.reached,
              report.target==finding.target else {throw ImportError.bad("Did not recognize same-phrase improvement")}
        try picture(arc,"expression-result")
        arc.polishPhrase()
        guard arc.segment==nil,arc.playing,arc.expressionRetry==nil else {throw ImportError.bad("Lost whole study after polishing")}
        guard arc.phraseTeacher.history.isEmpty,arc.pendingExpression?.trial?.method == .focus else {
            throw ImportError.bad("The teacher learned from a prompted retry")
        }
        play(arc,shaped:true)
        guard arc.comparison?.finding?.returned==true,arc.comparison?.next==nil,
              arc.phraseTeacher.history.count==1,arc.phraseTeacher.history.first?.passed==true,
              arc.teacher.history.isEmpty else {throw ImportError.bad("Missed a clean return or leaked into technique history")}
        arc.polishPhrase();arc.assess(finished:true);arc.report=false;arc.openReport()
        guard !arc.playing,arc.phraseTeacher.history.count==1 else {throw ImportError.bad("Double reward or endless retry")}
        try picture(arc,"carried")
        arc.pause()
        let relapse=student(.voicing,.tempo)
        play(relapse)
        for attempt in 1...2 {
            relapse.polishPhrase();play(relapse,shaped:true)
            relapse.polishPhrase();play(relapse)
            guard let back=relapse.comparison?.finding,back.returned,!back.reached,back.target==finding.target,
                  relapse.phraseTeacher.history.count==attempt,relapse.phraseTeacher.history.first?.passed==false else {
                throw ImportError.bad("Lost the flat return or switched peaks")
            }
        }
        guard let plan=relapse.comparison?.next,plan.trial?.method == .connect,
              plan.span.count>finding.span.count,plan.span.count<relapse.cues.count,
              plan.span.clamped(to:finding.span)==finding.span else {throw ImportError.bad("Never changed the practice method")}
        try picture(relapse,"relapse")
        let history=try JSONEncoder().encode(relapse.phraseTeacher.history)
        let resumed=student(.voicing,.tempo)
        resumed.phraseTeacher=TeachingPolicy(history,phrases:true)
        play(resumed)
        guard TeachingPolicy(history).history.isEmpty,resumed.comparison?.next?.span==plan.span else {
            throw ImportError.bad("Strategy lost on reload or counted as technique")
        }
        resumed.polishPhrase()
        guard resumed.segment?.span==plan.span else {throw ImportError.bad("Did not start the connected drill")}
        play(resumed,shaped:true)
        guard resumed.comparison?.finding?.reached==true,resumed.comparison?.span==finding.span,
              resumed.phraseTeacher.history.count==2 else {throw ImportError.bad("Extra cue changed the measurement")}
        resumed.polishPhrase();play(resumed,shaped:true)
        guard resumed.phraseTeacher.history.first?.trial.method == .connect,
              resumed.phraseTeacher.history.first?.passed==true,resumed.phraseTeacher.history.count==3 else {
            throw ImportError.bad("Wrong method learned on return")
        }
        for reason in ["fixed","rate","interrupted","microphone","hints","other hand","seek","pedal","missed"] {
            let test=student(.voicing,.tempo)
            play(test);test.polishPhrase();play(test,shaped:true);test.polishPhrase()
            guard test.pendingExpression?.returning==true else {throw ImportError.bad("Return did not start")}
            switch reason {
            case "rate":test.changeRate(0.75)
            case "interrupted":test.results.interrupted=true
            case "microphone":test.results.acoustic=true
            case "hints":test.hints.toggle()
            case "other hand":test.changePart(.right)
            case "seek":test.resetPractice()
            case "pedal":test.changePedal(.manual)
            case "missed":test.results.missed+=1
            default:break
            }
            play(test,shaped:reason != "fixed",fixed:reason == "fixed")
            guard test.phraseTeacher.history.isEmpty,test.comparison?.finding?.returned != true,
                  test.pendingExpression==nil else {throw ImportError.bad("Unreliable return counted: "+reason)}
        }
        let changed=student(.voicing,.tempo)
        play(changed);changed.polishPhrase();changed.changeRate(0.9)
        play(changed)
        guard changed.comparison?.finding?.previous==nil else {throw ImportError.bad("Graded a tempo change")}
        changed.polishPhrase();play(changed,shaped:true);changed.polishPhrase()
        guard changed.playing,changed.segment==nil,changed.rate==0.9,
              changed.phraseTeacher.history.isEmpty else {throw ImportError.bad("A tempo change trapped the learner in a short drill")}
        changed.pause()
        let toggled=student(.voicing,.tempo)
        play(toggled);toggled.polishPhrase();play(toggled,shaped:true);toggled.polishPhrase()
        toggled.hints.toggle();toggled.hints.toggle();play(toggled,shaped:true)
        guard toggled.phraseTeacher.history.isEmpty,toggled.comparison?.finding?.returned != true else {
            throw ImportError.bad("Restoring a hint switch credited an assisted return")
        }
        print("PASS independent phrase return, harder context, relapse, strategy reload and abstentions")
        let accent=student(.voicing,.tempo)
        play(accent)
        guard let peak=accent.comparison?.finding?.target else {throw ImportError.bad("No original summit")}
        accent.polishPhrase()
        var punched=Array(repeating:72,count:accent.cues.count)
        punched[peak]=87
        play(accent,melody:punched)
        guard accent.comparison?.finding?.reached==false else {
            throw ImportError.bad("An isolated accent earned credit for a crescendo")
        }
        for steps in [[70,90,86,66,86,66,86,72],[70,80,80,80,80,80,80,70]] {
            accent.polishPhrase()
            play(accent,melody:steps)
            guard accent.comparison?.finding?.reached==false else {throw ImportError.bad("Unshaped short phrase")}
        }
        let curve=[61,64,66,70,71,74,77,80,77,74,72,69,66,62,59]
        func phrase()->Lesson {
            let app=Lesson(store:nil)
            var score=Study.voicing.score
            let ids=score.notes.indices.filter{!score.notes[$0].left}
            for (i,id) in ids.enumerated() {score.notes[id].velocity=curve[i]}
            app.song=score;app.focus=[0];app.ready=true;app.studyRun(.tempo)
            return app
        }
        let long=phrase()
        play(long,pedal:true,sway:true)
        guard let reading=long.comparison,let target=reading.finding,!target.reached,
              target.kind == .line,reading.contour.count==15,reading.target==7,
              reading.contour.filter(\.focus).count==1 else {throw ImportError.bad("Lost the complete dynamic phrase")}
        let take=reading.player.steps,model=reading.model.steps
        guard take.count==model.count,take.contains(where:{$0.id<0}),zip(take,model).allSatisfy({a,b in
            a.frame==b.frame && a.pitch==b.pitch && a.id==b.id &&
            ((a.pitch>=60 && a.velocity>0 && b.velocity>0) || a.velocity==b.velocity)
        }),reading.contour.allSatisfy({p in take.contains{Int($0.velocity)==p.level && abs(Double($0.frame)/44100-p.time)<0.00003}}),
            reading.contour[7].reference>reading.contour[0].reference+10 else {
            throw ImportError.bad("Dynamics comparison replaced the player's rhythm, accompaniment or pedal")
        }
        try picture(long,"long-line")
        long.polishPhrase()
        play(long,melody:punched.indices.map{$0==7 ? 91:72})
        guard long.comparison?.finding?.reached==false,long.comparison?.finding?.previous != nil else {
            throw ImportError.bad("Long phrase passed on one loud note")
        }
        try picture(long,"long-accent")
        long.polishPhrase()
        play(long,melody:curve.map{$0+6})
        guard let result=long.comparison?.finding,result.reached,result.span==target.span,
              result.target==target.target else {throw ImportError.bad("Consistent arc at a different gain was rejected")}
        try picture(long,"long-return")
        long.polishPhrase()
        guard long.segment==nil,long.playing else {throw ImportError.bad("Lost original phrase after shaping")}
        long.pause()
        let held=phrase()
        held.changeRate(0.96)
        play(held)
        guard let line=held.comparison,line.contour.count==15,line.span.upperBound<held.cues.count,
              held.cues[line.span.upperBound].notes.allSatisfy(\.left) else {throw ImportError.bad("Missing the final sustained melody note")}
        held.polishPhrase()
        play(held,melody:line.contour.map(\.reference))
        guard held.comparison?.finding?.reached==true,held.comparison?.span==line.span else {
            throw ImportError.bad("A sustain across the next bass note changed the phrase on retry")
        }
        let close=phrase()
        play(close,bass:65)
        guard let voiced=close.comparison,voiced.contour.count==15 else {throw ImportError.bad("No balanced phrase example")}
        close.polishPhrase()
        play(close,melody:voiced.contour.map(\.reference),bass:65)
        guard close.review.steady,close.comparison?.finding?.reached==true else {
            throw ImportError.bad("Following the example caused \(String(describing:close.review.focus?.issue))")
        }
        let independent=phrase()
        play(independent,melody:curve)
        guard independent.comparison?.finding==nil else {throw ImportError.bad("Criticised an already shaped phrase")}
        let ordinary=phrase()
        ordinary.changePart(.right)
        play(ordinary,melody:curve)
        ordinary.retry(.tempo)
        play(ordinary)
        guard ordinary.segment?.drill==true,ordinary.comparison?.finding?.kind == .line,
              ordinary.comparison?.next?.trial==nil else {throw ImportError.bad("Normal single-hand retry lost its phrasing advice")}
        ordinary.polishPhrase();play(ordinary,melody:curve)
        guard ordinary.comparison?.finding?.reached==true,ordinary.comparison?.next==nil,
              ordinary.phraseTeacher.history.isEmpty else {throw ImportError.bad("Single-hand drill mislabelled as an intervention")}
        let exact=phrase()
        play(exact,melody:reading.contour.map(\.reference))
        guard exact.review.steady,exact.comparison?.finding==nil else {throw ImportError.bad("Criticised the model's own interpretation")}
        for levels in [[62,62,62,62,62,62,78,79,78,62,62,62,62,62,62],
                       [61,64,66,70,71,74,77,80,80,80,80,81,82,82,81]] {
            let retry=phrase()
            play(retry);retry.polishPhrase();play(retry,melody:levels)
            guard retry.comparison?.finding?.reached==false else {throw ImportError.bad("Plateau or unfinished release passed")}
        }
        for level in [24,112] {
            let solo=phrase()
            solo.pause();solo.part = .right;solo.rebuild();solo.play()
            play(solo,melody:curve.indices.map{level+$0%3})
            guard let contrast=solo.comparison,contrast.contour.count==curve.count else {
                throw ImportError.bad("Lost range at \(level), steady \(solo.review.steady), contour \(solo.comparison?.contour.count ?? -1)")
            }
            func energy(_ v:[Int])->Double {v.reduce(0.0){$0+pow(Double($1),2.56)}}
            let ratio=energy(contrast.contour.map(\.reference))/energy(contrast.contour.map(\.level))
            guard abs(10*log10(ratio))<0.25 else {throw ImportError.bad("Changed the learner's dynamic scale")}
            solo.polishPhrase();play(solo,melody:contrast.contour.map(\.reference))
            guard solo.comparison?.finding?.reached==true else {throw ImportError.bad("Model outside the playable range")}
        }
        let piece=phrase()
        piece.pause();piece.song.study=nil;piece.song.pedalEvents=[]
        piece.rebuild();piece.play()
        play(piece)
        guard piece.phrases.count>1,let passage=piece.comparison,passage.contour.count==15 else {
            throw ImportError.bad("No contour across practice groups")
        }
        piece.polishPhrase();play(piece,melody:passage.contour.map(\.reference));piece.polishPhrase()
        guard let returned=piece.segment,!returned.drill,returned.phrase==nil,
              passage.span.clamped(to:returned.span)==passage.span else {throw ImportError.bad("Lost half the original phrase")}
        piece.pause()
        let recital=student(.recital,.tempo)
        play(recital,manual:true)
        guard let ending=recital.comparison,ending.finding?.kind == .line,ending.span==16..<32,
              ending.contour.count==15,recital.pedalHits==16 else {
            throw ImportError.bad("Missed the second four bars of the recital")
        }
        try picture(recital,"recital")
        recital.polishPhrase()
        play(recital,shaped:true,manual:true)
        guard recital.review.steady,recital.pedalHits==8,recital.pedalMisses==0,
              recital.comparison?.finding?.reached==true else {throw ImportError.bad("Graded a four-bar retry against the full pedal track")}
        recital.polishPhrase()
        guard recital.segment==nil,recital.playing,recital.mode == .tempo else {throw ImportError.bad("Recital did not resume")}
        play(recital,shaped:true,manual:true)
        guard let restored=recital.comparison?.finding,restored.reached,restored.span==ending.span,
              restored.target==ending.target,restored.returned,recital.comparison?.next==nil,
              recital.pedalHits==16 else {throw ImportError.bad("Lost the target on return to the complete recital")}
        recital.pause()
        print("PASS long melody, isolated accent rejected, timing and pedal preserved, regular dynamics restored")
        for midi in [true,false] {
            let gated=student(.voicing,.tempo)
            play(gated,midi:midi,fixed:midi)
            guard gated.comparison != nil,gated.comparison?.finding==nil else {throw ImportError.bad("Fixed velocity called flat phrasing")}
        }
        let dry=student(.steps,.tempo)
        play(dry,short:1)
        guard let linked=dry.comparison,linked.finding?.kind == .link else {throw ImportError.bad("Gap not heard")}
        try picture(dry,"touch-link")
        dry.polishPhrase()
        play(dry,short:1,pedal:true)
        guard let covered=dry.comparison?.finding,covered.kind == .link,
              covered.previous==covered.measured,!covered.reached,dry.comparison?.next?.returning==false else {
            throw ImportError.bad("Sustain hid the same short finger release on retry")
        }
        let wet=student(.steps,.tempo)
        play(wet,short:1,pedal:true)
        guard wet.comparison?.finding==nil else {throw ImportError.bad("Finger lift through sustain described as silence")}
        // Imported melody with a written pedal release. Send both attempts
        // through CoreMIDI instead of injecting a damper into a dry lesson.
        let manualLine=student(.steps,.tempo)
        manualLine.pause()
        let arrival=manualLine.cues[2].time
        let press=manualLine.cues[1].time+0.10
        manualLine.song.study=nil
        manualLine.song.pedalEvents=[PedalEvent(time:press,down:true),PedalEvent(time:arrival-0.22,down:false)]
        manualLine.pedalMode = .manual
        manualLine.rebuild();manualLine.play()
        for offset in [0.22,0.06] {
            let origin=manualLine.beatClock-manualLine.mark
            var packets:[(Double,[UInt8])]=[(origin+press,[0xb0,64,127]),(origin+arrival-offset,[0xb0,64,0])]
            for i in manualLine.segment?.span ?? manualLine.cues.indices {
                for n in manualLine.cues[i].notes {
                    packets.append((origin+n.start,[0x90,UInt8(n.pitch),71]))
                    packets.append((origin+n.end-(i==1 ? 0.29:0),[0x80,UInt8(n.pitch),0]))
                }
            }
            deliver(packets.sorted{$0.0<$1.0},to:manualLine.midi)
            manualLine.tick(now:origin+manualLine.upper+0.01)
            guard manualLine.pedalHits==2,manualLine.pedalMisses==0,
                  let target=manualLine.comparison?.finding,target.kind == .link,!target.reached else {
                throw ImportError.bad("Pedal hid a real MIDI key gap at \(offset), hits \(manualLine.pedalHits), misses \(manualLine.pedalMisses)")
            }
            if offset==0.22 {manualLine.polishPhrase()}
            else {
                guard target.measured==target.previous,target.title.contains("踏板接住"),
                      manualLine.comparison?.adjustment==nil else {
                    throw ImportError.bad("Repeated gap treated as corrected by delayed CC64")
                }
            }
        }
        print("PASS MIDI recorded legato retry separates the key release from the pedal release")
        let breath=student(.rest,.tempo)
        play(breath,hold:1)
        guard let rest=breath.comparison,rest.finding?.kind == .breath else {throw ImportError.bad("Lost the written rest")}
        func keys(_ clip:PerformancePair.Clip)->[[Int32]] {
            clip.steps.filter{$0.id>=0}.map{[$0.frame,$0.pitch,$0.velocity]}
        }
        func foot(_ clip:PerformancePair.Clip)->[[Int32]] {
            clip.steps.filter{$0.id<0}.map{[$0.frame,$0.velocity]}
        }
        for pair in [linked,rest] {
            var a=keys(pair.player),b=keys(pair.model)
            let common=Set(a).intersection(b)
            a.removeAll(where:common.contains);b.removeAll(where:common.contains)
            guard case .release=pair.adjustment?.move,pair.landmark != nil,
                  a.count==1,b.count==1,a[0][1]==b[0][1],a[0][2]==0,b[0][2]==0,
                  (a[0][0]<b[0][0])==(pair.finding?.kind == .link),
                  foot(pair.player)==foot(pair.model) else {throw ImportError.bad("Changed more than one key release")}
        }
        let change=student(.change,.tempo)
        play(change,manual:true,change:(0.21,0.31))
        guard let late=change.comparison,let detected=late.finding,detected.kind == .pedal,detected.target==1,
              !detected.reached,late.next != nil else {throw ImportError.bad("Old pedal went through a harmony change")}
        change.polishPhrase()
        play(change,manual:true,change:(0.045,0.065))
        let tooFast=change.comparison?.finding
        print("Pedal lesson, key stream unchanged",keys(late.player)==keys(late.model),
              "20 ms caught old note, accepted",tooFast?.reached as Any)
        guard let quick=change.comparison,tooFast?.exchange == .caught(20),tooFast?.reached==false,
              change.comparison?.next?.returning==false else {throw ImportError.bad("Cleared old harmony after only 20 ms")}
        try picture(change,"pedal-catch")
        for pair in [late,quick] {
            let a=foot(pair.player),b=foot(pair.model)
            guard case .pedal=pair.adjustment?.move,let at=pair.landmark,
                  keys(pair.player)==keys(pair.model),a.count==b.count,a.count>2,
                  a[0]==b[0],a.dropFirst(3)==b.dropFirst(3),a.map({$0[1]})==b.map({$0[1]}),
                  abs(Double(b[1][0])/44100-at-0.045)<0.00003,
                  abs(Double(b[2][0])/44100-at-(pair.finding?.exchange == .caught(20) ? 0.23:0.31))<0.00003 else {
                throw ImportError.bad("Pedal example changed the player's notes or another controller")
            }
        }
        try renderPair(quick,root,"pedal")
        change.polishPhrase()
        play(change,manual:true)
        guard change.comparison?.finding?.reached==true,change.comparison?.next?.returning==true else {
            throw ImportError.bad("Clean pedal change rejected")
        }
        change.polishPhrase()
        play(change,manual:true,change:(0.21,0.31))
        guard let again=change.comparison?.finding,again.returned,!again.reached,again.exchange == .late(210),
              !change.review.steady,change.comparison?.next?.returning==false else {
            throw ImportError.bad("Missed relapse on the return to the whole pedal lesson")
        }
        let early=student(.change,.tempo)
        play(early,manual:true,change:(-0.26,0.23))
        guard let lifted=early.comparison,lifted.finding?.kind == .pedal,lifted.finding?.reached==false,
              keys(lifted.player)==keys(lifted.model) else {throw ImportError.bad("Gap before the new key lost")}
        change.pedalMode = .auto;change.prepareComparison()
        guard change.comparison?.finding==nil else {throw ImportError.bad("Blamed player for automatic pedal")}
        let distract=student(.change,.tempo)
        play(distract,late:4,manual:true,change:(0.045,0.065))
        guard distract.review.pedalCorrection?.exchange == .caught(20),!distract.studied,
              distract.profile.history.first(where:{$0.skill == .pedal})?.passed==false else {
            throw ImportError.bad("A late note elsewhere hid a failed pedal change")
        }
        let last=student(.change,.memory)
        play(last,manual:true,change:(0.045,0.065),changeNumber:4,holdLast:true)
        guard last.review.pedalCorrection?.exchange == .caught(20),!last.studied else {
            throw ImportError.bad("Holding the last key hid a pedal catch")
        }
        let moved=student(.change,.memory)
        play(moved,manual:true,change:(0.045,0.065))
        moved.polishPhrase()
        play(moved,manual:true)
        moved.polishPhrase()
        play(moved,manual:true,change:(0.15,0.23))
        guard !moved.studied,moved.comparison?.finding?.exchange == .late(150) else {
            throw ImportError.bad("Return to the lesson disagreed with completion")
        }
        moved.polishPhrase()
        play(moved,manual:true)
        moved.polishPhrase()
        play(moved,manual:true,change:(0.045,0.065),changeNumber:2)
        guard !moved.studied,moved.comparison?.finding?.target==2,moved.comparison?.next?.finding.target==2,
              moved.comparison?.next?.returning==false else {throw ImportError.bad("Clean lift hid a new catch")}
        for bar in [1,5] {
            let exchange=student(.recital,.tempo)
            play(exchange,shaped:true,manual:true,change:(0.046,0.066),changeNumber:bar)
            guard exchange.comparison?.finding?.target==bar*4 else {throw ImportError.bad("Lost the bass change")}
            exchange.polishPhrase()
            guard let drill=exchange.segment,drill.span.contains((bar-1)*4),
                  exchange.pedalCursor<=2*(bar-1) else {throw ImportError.bad("Retry lost the preceding pedal")}
            play(exchange,shaped:true,manual:true)
            guard exchange.pedalMisses==0,exchange.comparison?.finding?.reached==true,
                  exchange.comparison?.next?.returning==true else {throw ImportError.bad("Cannot finish the bass change retry")}
            exchange.polishPhrase()
            play(exchange,shaped:true,manual:true)
            guard exchange.segment==nil,exchange.comparison?.finding?.returned==true,
                  exchange.comparison?.finding?.reached==true,exchange.comparison?.next==nil else {
                throw ImportError.bad("Lost the same pedal change in the whole piece")
            }
        }
        print("PASS pedal overlap, late key elsewhere, held ending, new target and full recital returns")
        let offset=student(.steps,.tempo)
        offset.begin(Segment(span:1..<6,phrase:nil),mode:.tempo,rate:0.5)
        play(offset,late:3,extra:true)
        guard let shifted=offset.comparison,shifted.speed==0.5,
              shifted.player.strokes.contains(where:{$0.pitch==55 && $0.level==84}),
              !shifted.model.strokes.contains(where:{$0.pitch==55}),
              let actual=shifted.player.strokes.first(where:{$0.pitch==65}),
              let reference=shifted.model.strokes.first(where:{$0.pitch==65}),
              abs(actual.start-reference.start-0.125)<0.00005 else {throw ImportError.bad("Changed an onset or erased an extra key")}
        offset.results.acoustic=true;offset.prepareComparison()
        guard offset.comparison==nil else {throw ImportError.bad("Microphone data presented as a performance")}
        offset.results.acoustic=false;offset.results.interrupted=true;offset.prepareComparison()
        guard offset.comparison==nil else {throw ImportError.bad("Timed a paused take")}
        let guided=student(.middle,.wait)
        for (i,cue) in guided.cues.enumerated() {
            let t=guided.beatClock+Double(i)*2+0.1
            guided.time=cue.time;guided.waiting=cue
            guided.key(60,80,stamp:t);guided.key(60,0,stamp:t+0.52)
        }
        guided.pause(finishing:true);guided.assess(finished:true);guided.report=true
        guard let guidedPair=guided.comparison,guidedPair.finding==nil,
              guidedPair.player.length>guidedPair.model.length else {throw ImportError.bad("Free time quantized or judged")}
        let slower=student(.voicing,.tempo)
        play(slower);slower.polishPhrase();slower.changeRate(0.5);play(slower,shaped:true)
        guard slower.comparison?.finding?.previous==nil else {throw ImportError.bad("Retest compared unequal speeds")}
        slower.selectStudy(.middle)
        guard slower.comparison==nil,slower.expressionRetry==nil else {throw ImportError.bad("Expression leaked across songs")}
        var sustain=Practice()
        sustain.record(nil,93,at:3);sustain.record(52,69,at:4.1);sustain.record(nil,34,at:4.5)
        sustain.record(52,0,at:6)
        guard let cut=PerformancePair.performance(sustain,window:4..<5),cut.steps.map(\.velocity)==[93,69,34,0,0],
              cut.steps.last?.frame==44100 else {throw ImportError.bad("Damper carry or clip end")}
        try renderPair(pair,root,"contour")
        try renderPair(ending,root,"recital")
        try renderPair(linked,root,"legato")
        print("PASS paired review: contour, repeat and return, pedal carry and bleed, release, rest, half-speed extra key, interruption, microphone, stop and direct A/B")
    }

    // Keep the actual room unit running between A and B. This graph has
    // no hardware input or output, even on a Mac with a duplex device.
    static func checkRoomComparison(_ pair:PerformancePair,_ grand:Grand,until firstEdit:Int,output:URL)throws {
        let engine=AVAudioEngine(),room=AVAudioUnitReverb(),music=AVAudioMixerNode()
        try engine.enableManualRenderingMode(.offline,format:Grand.format,maximumFrameCount:512)
        PianoAudio.connectRoom(engine,music:music,room:room,mix:Room.night.mix)
        engine.mainMixerNode.outputVolume=0.76
        var format=Grand.format.settings
        format[AVLinearPCMIsNonInterleaved]=false
        let file=try AVAudioFile(forWriting:output,settings:format)
        let source=grand.source()
        engine.attach(source);engine.connect(source,to:music,format:Grand.format)
        try engine.start()
        defer {engine.stop()}
        guard let buffer=AVAudioPCMBuffer(pcmFormat:Grand.format,frameCapacity:256),
              let pcm=buffer.floatChannelData else {throw ImportError.bad("Missing room output")}
        let lead=Int(IvoryComparisonLead)
        var first=[Float](),power=0.0,error=0.0,quiet=0.0
        var queued=[Float](repeating:0,count:2*256)
        for (pass,clip) in [pair.player,pair.model].enumerated() {
            guard PianoAudio.beginComparison(clip.steps,on:grand,room:room) else {throw ImportError.bad("Room replay schedule")}
            let frames=Int((clip.length+0.78)*44100)+lead
            for at in stride(from:0,to:frames,by:256) {
                let size=min(frames-at,256)
                guard try engine.renderOffline(AVAudioFrameCount(size),to:buffer) == .success,
                      buffer.frameLength==size else {throw ImportError.bad("Incomplete room replay")}
                PianoAudio.interleave(pcm[0],pcm[1],into:&queued,frames:size)
                for i in 0..<size {
                    guard queued[2*i].bitPattern==pcm[0][i].bitPattern,
                          queued[2*i+1].bitPattern==pcm[1][i].bitPattern else {
                        throw ImportError.bad("Playback altered the post-reverb stereo samples")
                    }
                }
                try file.write(from:buffer)
                for i in 0..<size where (lead..<(lead+firstEdit)).contains(at+i) {
                    for channel in 0..<2 {
                        let value=pcm[channel][i]
                        if pass==0 {first.append(value);power+=Double(value*value)}
                        else {
                            let diff=value-first[2*(at+i-lead)+channel]
                            error+=Double(diff*diff)
                            if at+i-lead<2205 {quiet+=Double(value*value)}
                        }
                    }
                }
            }
        }
        let residual=10*log10(max(1e-18,error)/power)
        let carry=10*log10(max(1e-18,quiet)/4410)
        print("Room A/B",output.lastPathComponent,"bit-exact stereo output, prefix residual dB",residual,"mix",room.wetDryMix,"opening rms dBFS",carry)
        guard first.count==firstEdit*2,power>1,room.wetDryMix==Room.night.mix,residual < -70,carry < -85 else {
            throw ImportError.bad("Reverberation carried into the next example")
        }
    }

    static func renderPair(_ pair:PerformancePair,_ root:URL,_ name:String)throws {
        guard let grand=Grand.select(.modelB),grand.bank == .modelB else {throw ImportError.bad("Missing Model B")}
        var format=Grand.format.settings
        format[AVLinearPCMIsNonInterleaved]=false
        let file=try AVAudioFile(forWriting:root.appendingPathComponent(name+".wav"),settings:format)
        var levels=[Double](),contrasts=[Double]()
        // Keep the established chord and phrase renders as independent
        // regression fixtures for ordinary playback. For single edits,
        // test the actual A/B path, across irregular callback sizes.
        let isolated=pair.adjustment != nil
        let difference=zip(pair.player.steps,pair.model.steps).first {a,b in
            a.frame != b.frame || a.id != b.id || a.velocity != b.velocity
        }.map{Int(min($0.frame,$1.frame))}
        var original=[Float]()
        for clip in [pair.player,pair.model] {
            let count=Int((clip.length+0.78)*44100)
            guard let pcm=AVAudioPCMBuffer(pcmFormat:Grand.format,frameCapacity:AVAudioFrameCount(count)),
                  let samples=pcm.floatChannelData else {throw ImportError.bad("Offline comparison")}
            pcm.frameLength=pcm.frameCapacity
            if isolated {
                guard let difference,difference>0,difference<count,
                      grand.scheduleComparison(clip.steps) else {throw ImportError.bad("Missing isolated edit")}
                let lead=Int(IvoryComparisonLead),first=min(512,count)
                let track=ReviewTrack(clip:clip.steps,scheduled:true)
                guard abs(track.contentTime(1)*44100-Double(count))<1,
                      abs(track.contentTime(0.03/track.duration))<1e-9,
                      abs(track.contentTime(0.53/track.duration)-0.5)<1e-9 else {throw ImportError.bad("Comparison clock drift")}
                var left=[Float](repeating:0,count:lead+first),right=left
                ivoryRender(grand.piano,&left,&right,Int32(lead+first))
                for i in 0..<first {samples[0][i]=left[lead+i];samples[1][i]=right[lead+i]}
                var at=first
                while at<count {
                    let size=min(count-at,original.isEmpty ? 256:511)
                    ivoryRender(grand.piano,samples[0]+at,samples[1]+at,Int32(size));at+=size
                }
                let prefix=(0..<2).flatMap{Array(UnsafeBufferPointer(start:samples[$0],count:difference))}
                if original.isEmpty {original=prefix}
                else {
                    let delta=zip(original,prefix).reduce(Float(0)){max($0,abs($1.0-$1.1))}
                    print("Listening prefix",name,difference,"frames, peak delta",delta)
                    guard delta<1e-7 else {throw ImportError.bad("Another sound leaked into the A/B prefix")}
                }
            } else {
                ivoryReset(grand.piano)
                guard grand.schedule(clip.steps,rate:1,automatic:true) else {throw ImportError.bad("Offline schedule")}
                ivoryRender(grand.piano,samples[0],samples[1],Int32(count))
            }
            var energy=0.0,peak:Float=0
            for i in 0..<count {
                for c in 0..<2 {
                    let x=samples[c][i]
                    energy+=Double(x*x);peak=max(peak,abs(x))
                }
            }
            guard energy.isFinite,energy>0.01,peak<=1 else {throw ImportError.bad("Silent or clipped A/B")}
            levels.append(sqrt(energy/Double(count*2)))
            func power(_ start:Double,_ length:Double)->Double {
                let lo=Int((start*44100).rounded()),hi=lo+Int(length*44100)
                var sum=0.0
                for i in lo..<hi {
                    let x=Double(samples[0][i])+Double(samples[1][i])
                    sum+=x*x
                }
                return max(1e-16,sum/Double(hi-lo))
            }
            if case .pedal=pair.adjustment?.move,let at=pair.landmark {
                // C4 should decay under the next D4. Project the first
                // three C4 partials rather than comparing overall volume.
                let lo=Int(((at+0.30)*44100).rounded()),n=Int(0.34*44100)
                guard lo+n<=count else {throw ImportError.bad("Truncated pedal exchange")}
                var partials=0.0
                for h in 1...3 {
                    let omega=2*Double.pi*261.6256*Double(h)/44100
                    for c in 0..<2 {
                        var re=0.0,im=0.0
                        for i in 0..<n {
                            let window=0.5-0.5*cos(2*Double.pi*Double(i)/Double(n-1))
                            let x=Double(samples[c][lo+i])*window/Double(n)
                            re+=x*cos(omega*Double(i));im+=x*sin(omega*Double(i))
                        }
                        partials+=re*re+im*im
                    }
                }
                contrasts.append(10*log10(max(1e-16,partials)))
            } else if !pair.lighterLeft.isEmpty {
                guard let opening=clip.strokes.first(where:{$0.pitch==48}) else {throw ImportError.bad("Missing chord bass")}
                contrasts.append(10*log10(power(opening.start,0.22)))
            } else if !pair.contour.isEmpty {
                guard let peak=pair.contour.first(where:\.focus) else {throw ImportError.bad("Missing peak")}
                contrasts.append(10*log10(power(peak.time,0.22)/power(pair.lead,0.22)))
            } else {
                guard let next=clip.strokes.first(where:{$0.pitch==64}) else {throw ImportError.bad("Missing legato transition")}
                contrasts.append(10*log10(power(next.start-0.15,0.12)))
            }
            try file.write(from:pcm)
        }
        print("Model B A/B",name,levels,"local contrast dB",contrasts)
        if isolated,let difference {
            try checkRoomComparison(pair,grand,until:difference,output:root.appendingPathComponent(name+"-room.wav"))
        }
        if case .pedal=pair.adjustment?.move {
            guard contrasts[0]-contrasts[1]>3,abs(20*log10(levels[0]/levels[1]))<1 else {
                throw ImportError.bad("Old pedal partials survived the change, or total volume shifted")
            }
            return
        }
        if !pair.lighterLeft.isEmpty {
            guard contrasts[0]-contrasts[1]>1 else {throw ImportError.bad("Chord comparison did not soften the opening")}
            return
        }
        guard abs(20*log10(levels[0]/levels[1]))<1.0,
              contrasts[1]-contrasts[0]>(pair.contour.isEmpty ? 6:1.5) else {throw ImportError.bad("Contrast lost or dominated by volume")}
    }

    static func checkThumbTurns() throws {
        let app=Lesson(store:nil)
        app.song=Study.together.score;app.focus=[0];app.ready=true;app.rebuild()
        let cues=app.cues
        func require(_ ok:Bool,_ issue:String)throws {
            if !ok {throw ImportError.bad("Thumb turn: "+issue)}
        }
        let expected=[3:(false,true),5:(true,false),10:(true,true),12:(false,false)]
        for i in cues.indices.dropFirst() {
            let turns=app.turns(from:cues[i-1],to:cues[i])
            if let (left,under)=expected[i] {
                try require(turns.count==1 && turns[0].to.left==left && turns[0].under==under,"wrong hand or motion at group \(i+1)")
                let early=app.turnTip(cues[i-1]),now=app.turnTip(cues[i])
                try require(early != nil && now != nil && early != now,"no preparation or arrival cue")
                let partial=Cue(time:cues[i].time,notes:cues[i].notes.filter{$0.left != left})
                try require(app.turnTip(partial)==nil,"already answered hand")
            } else {
                try require(turns.isEmpty,"extra turn at group \(i+1)")
            }
        }
        var position=0
        for destination in [3,5,10,12,3] {
            let jump=app.nextTurn(in:cues,after:position)
            try require(jump?.index==destination,"jump or wrap across lines")
            position=destination
        }
        let firstTurn=app.transition(cues,at:3)
        app.openDesk()
        app.hearPhrase(firstTurn)
        try require(app.previewTurnTip==app.turnTip(cues[2]) && app.exampleIndex==2,"missing preparation in preview")
        RunLoop.main.run(until:Date().addingTimeInterval(0.94))
        try require(app.previewTurnTip==app.turnTip(cues[3]) && app.exampleIndex==3,"missing arrival in preview")
        app.hearPhrase(cues[3...4])
        try require(app.exampleIndex==3 && app.previewTurnTip==nil,"hint from the previous pair leaked into preview")
        RunLoop.main.run(until:Date().addingTimeInterval(0.94))
        try require(app.exampleIndex==4 && app.previewTurnTip==nil,"hint from the next pair leaked into preview")
        app.stopExample()
        try require(app.exampleIndex==nil && app.previewTurnTip==nil,"preview hint did not clear")
        app.rehearseTransition(firstTurn)
        try require(app.playing && app.rate==0.5 && app.mode == .wait,"two-group drill did not start")
        for i in 2...3 {
            app.mark=cues[i].time;app.tick()
            guard let current=app.waiting,let right=current.notes.first(where:{!$0.left}),
                  let left=current.notes.first(where:{$0.left}),let tip=app.turnTip(current)
            else {throw ImportError.bad("Missing turn in two-hand drill")}
            try require(tip.contains("准备") == (i==2) && tip.contains("右手拇指"),"turn on wrong stroke")
            app.key(right.pitch,80)
            try require(app.waiting?.notes.map(\.id)==[left.id] && app.waiting.flatMap(app.turnTip)==nil,
                        "still coaching a hand that already played")
            app.key(left.pitch,80);app.key(left.pitch,0);app.key(right.pitch,0)
            try require(app.waiting==nil,"two-hand drill stuck")
        }
        app.pause()
        app.hints=false
        try require(app.turnTip(cues[2])==nil,"hints disabled")
        app.hints=true
        app.mode = .memory
        try require(app.turnTip(cues[2])==nil,"memory exercise")
        app.mode = .wait
        app.range(cues[3].time-0.05,cues[4].time+0.05)
        try require(app.turnTip(cues[3])==nil && app.turnTip(cues[4])==nil,"leaked across practice boundary")
        app.cancelLoop()
        var a=cues[2].notes.first{!$0.left}!,b=cues[3].notes.first{!$0.left}!
        a.pitch+=12;b.pitch+=12
        a.start+=3;a.end+=3;b.start+=3;b.end+=3
        let start=Cue(time:a.start,notes:[a]),finish=Cue(time:b.start,notes:[b])
        try require(app.turns(from:start,to:finish).first?.under==true,"transposition")
        try require(app.turns(from:Cue(time:a.start,notes:[a,b]),to:finish).isEmpty,"ambiguous chord")
        a.end-=0.40
        try require(app.turns(from:Cue(time:a.start,notes:[a]),to:finish).isEmpty,"explicit rest")
        app.song=Study.leftFive.score;app.focus=[0];app.rebuild()
        try require(app.cues.allSatisfy{app.turnTip($0)==nil},"ordinary five finger change")
        try require(app.nextTurn(in:app.cues,after:0)==nil,"spurious shortcut")
        print("Thumb turns: both hands, preparation, arrival, loop, memory, transposition and exclusions passed")
    }
    @MainActor static func checkReading(_ root:URL)throws {
        _=NSApplication.shared
        try checkThumbTurns()
        let lesson=Lesson(store:nil)
        let score=Study.together.score
        let scale=Array(Cue.group(score.notes).prefix(8))
        let middle=scale.flatMap(\.notes).filter{$0.pitch==60}
        precondition(middle.count==2 && middle.allSatisfy{Notation.treble($0) != $0.left})
        let right=Study.rightFive.score.notes,left=Study.leftFive.score.notes
        let chord=Cue(time:scale[0].time,notes:[0,2,4].flatMap{ i -> [Note] in
            var pair=[right[i],left[i]]
            for j in pair.indices {
                pair[j].id=i+j
                pair[j].start=scale[0].time
                pair[j].end=scale[1].time
                pair[j].release=pair[j].end
            }
            return pair
        })
        let desk=ScoreDesk(lesson:lesson)
        var stack=chord.notes.filter(\.left)
        precondition(Notation.sharedStem(stack))
        stack[0].end-=0.2
        precondition(!Notation.sharedStem(stack))
        for (label,first) in [("both",scale[0]),("chord",chord)] {
            let group=[first]+Array(scale.dropFirst())
            let reading=VStack(alignment:.leading,spacing:8) {
                Notation(group:group,selected:0,offset:0,reveal:true,score:score,choose:{_ in})
                desk.placement(first,left:false)
                desk.placement(first,left:true)
            }.frame(width:634).padding(24).background(Color(white:0.13)).environment(\.colorScheme,.dark)
            let image=ImageRenderer(content:reading)
            image.scale=2
            guard let output=image.cgImage,output.width==1364,output.height<760,
                  let data=NSBitmapImageRep(cgImage:output).representation(using:.png,properties:[:])
            else {throw ImportError.bad("Unexpected reading layout")}
            try data.write(to:root.appendingPathComponent("reading-"+label+".png"))
            print("Reading preview",label,output.width,output.height)
        }
    }
    static func checkImportedOverlap()throws {
        let events:[UInt8]=[0x83,0x10,0x90,60,82,0x82,0x2c,0x90,72,88,
                            12,0x80,60,0,0x82,0x3e,0x80,72,0,0,0xff,0x2f,0]
        let file=Data([77,84,104,100,0,0,0,6,0,0,0,1,1,244,77,84,114,107,0,0,0,UInt8(events.count)]+events)
        let score=try MIDIReader.decode(file,title:"Overlap")
        let edits=Dictionary(uniqueKeysWithValues:score.notes.map{($0.id,Assignment(left:false,finger:$0.pitch==60 ? 1:5))})
        for version in [Arrangement.original,.playable] {
            let keys=Fingering.arrange(score,tracks:[0],version:version,edits:edits)
            let motion=Motion(keys,fixed:Set(edits.keys),simplify:version == .playable)
            let played=motion.apply(keys)
            let queue=Grand.sequence(played,plan:PedalPlan(),from:0)
            let t=played[1].start+0.005
            let frame=Performance(StageInput(time:t,notes:played,motion:motion),size:V2(1280,800))
            let sounding=Set(queue.filter{Double($0.frame)<=44100*t && $0.velocity>0}.map(\.id))
                .subtracting(queue.filter{Double($0.frame)<=44100*t && $0.velocity==0}.map(\.id))
            guard Set(frame.tips.keys)==Set(sounding.map(Int.init)),
                  version != .original || (sounding.count==2 && abs(played[0].end-played[1].start-0.012)<1e-6) else {
                throw ImportError.bad("Imported note-off differed from finger contact")
            }
            print("Imported 12ms",version,"loaded tips",frame.tips.count,"scheduled keys",sounding.count)
        }
    }
    static func checkLibraryDrop(_ root:URL)throws {
        let app=Lesson(store:nil)
        let folder=root.appendingPathComponent("local-music")
        let archive=root.appendingPathComponent("catalog-test.zip")
        let file=root.appendingPathComponent("single.mid")
        let partial=root.appendingPathComponent("POP909-fixture.zip")
        app.scoreQuery="old"
        guard !app.dropScores([]),!app.dropScores([partial,file]),app.scoreLinks.isEmpty,
              !app.findingScore,!app.loading else {throw ImportError.bad("Mixed drop changed the library")}
        app.loading=true
        guard !app.dropScores([partial]),app.scoreLinks.isEmpty else {throw ImportError.bad("Interrupted import")}
        app.loading=false
        guard app.dropScores([partial]),app.findingScore,app.scoreScope == .pop,app.scoreQuery.isEmpty,
              app.scoreLinks.count==1,!app.loading else {throw ImportError.bad("Stage treated ZIP as one song")}
        app.scoreQuery="#909"
        let before=PerformanceLibrary(linked:app.scoreLinks)
        guard before.pop.count==2,before.search(app.scoreQuery,in:.pop).returnItem==nil else {
            throw ImportError.bad("Partial library returned the missing score")
        }
        guard app.dropScores([folder,archive,partial]),app.scoreLinks.count==3,
              app.scoreQuery=="#909",app.scoreScope == .pop else {throw ImportError.bad("Lost query during library drop")}
        // A named MIDI can now join the personal collection while the finder
        // is open. It must never take over the pending numbered selection.
        guard app.dropScores([file]),app.scoreLinks.count==4,app.scoreQuery=="#909",app.scoreScope == .pop,
              app.findingScore,!app.loading,!app.dropScores([folder.appendingPathComponent("invalid.mp3")]),
              app.scoreLinks.count==4 else {throw ImportError.bad("Named score drop changed the active request")}
        let full=PerformanceLibrary(linked:app.scoreLinks)
        guard full.search("single",in:.personal).returnItem?.title=="single" else {
            throw ImportError.bad("Dropped MIDI missing from personal scores")
        }
        guard full.pop.count==909,full.search(app.scoreQuery,in:app.scoreScope).returnItem?.title==PopScore.all.last?.title,
              app.setScoreLinks([partial]),PerformanceLibrary(linked:app.scoreLinks).pop.count==2,
              app.setScoreLinks([]),app.scoreLinks.isEmpty else {throw ImportError.bad("Full catalog search or unlink")}
        app.findingScore=false
        guard app.dropScores([folder]),app.scoreScope == .all,app.scoreQuery.isEmpty,
              Lesson(store:nil).scoreLinks.isEmpty else {throw ImportError.bad("Library state leaked between lessons")}
        let loose=root.appendingPathComponent("751.mid")
        try Data(contentsOf:file).write(to:loose)
        app.scoreQuery="花海"
        guard app.dropScores([loose]),app.scoreScope == .pop,app.scoreQuery=="花海",
              PerformanceLibrary(linked:app.scoreLinks).search(app.scoreQuery,in:.pop).returnItem?.title=="花海"
        else {throw ImportError.bad("Single numbered drop failed to link the requested score")}
        print("Stage and finder drops: 2 to 909 synthetic scores, query retained, unlink, mixed drop and import checks passed")
    }
    @MainActor static func checkEmbeddedPractice() async throws {
        let url=URL(fileURLWithPath:"Ivory.app/Contents/Resources/Ivory-Personal-POP909.zip")
        guard FileManager.default.fileExists(atPath:url.path) else {return}
        let library=PerformanceLibrary(personalPack:url)
        guard library.embeddedCount>0 else {throw ImportError.bad("No private scores indexed")}
        // The score suite checks every file. Exercise a bounded sample here
        // through the recommended edition, real reduction and input handler.
        let examples=["pop/210","pop/063","pop/194","pop/791","pop/516","pop/751","pop/761"]
        let sample=library.pop.sorted {
            (examples.firstIndex(of:$0.id) ?? examples.count,$0.id) <
            (examples.firstIndex(of:$1.id) ?? examples.count,$1.id)
        }.prefix(examples.count)
        for piece in sample {
            let app=Lesson(store:nil)
            app.volume=0
            app.findScore(in:.pop)
            app.scoreQuery="#"+String(piece.id.suffix(3))
            guard let choice=library.search(app.scoreQuery,in:app.scoreScope).returnItem,
                  choice.title==piece.title,choice.practiceEntry,!choice.needsAnalysis else {
                throw ImportError.bad("Cannot practice embedded "+piece.id)
            }
            let score=try await choice.read()
            app.load(score,start:.practice,from:choice.id)
            guard app.mode == .wait,app.playing,app.segment?.phrase != nil,!app.findingScore,
                  let first=app.waiting,!first.pitches.isEmpty,app.stage.targets==first.pitches else {
                throw ImportError.bad("No playable first cue in "+piece.id)
            }
            for key in first.pitches.sorted() {app.key(key,72);app.key(key,0)}
            guard app.results.answered.isSuperset(of:first.notes.map(\.id)),app.waiting==nil else {
                throw ImportError.bad("First input did not advance "+piece.id)
            }
            app.pause()
            print("PASS embedded practice",piece.id,score.initialTracks.count,"tracks",app.phrases.count,"phrases")
            if examples.suffix(3).contains(piece.id),app.hasTwoHands {
                let previous=app.notes
                app.learnBacking()
                if app.accompaniment==nil,let id=app.phrases.first(where:{p in
                    let phrase=app.cues[p.span].flatMap(\.notes)
                    return phrase.contains(where:\.left) && phrase.contains(where:{!$0.left})
                })?.id {
                    app.choosePhrase(id)
                    app.learnBacking()
                }
                guard let practice=app.accompaniment else {throw ImportError.bad("No accompaniment exercise for "+piece.id)}
                for pattern in practice.available {
                    app.setBacking(pattern,hand:.left,activity:.wait)
                    let right=app.notes.filter{!$0.left}
                    let melody=previous.filter{!$0.left && practice.interval.contains($0.start)}
                    guard right.map(\.pitch)==melody.map(\.pitch),right.map(\.start)==melody.map(\.start),
                          app.playing,!app.targets.isEmpty,app.targets.allSatisfy({$0.left && (1...5).contains($0.finger)}) else {
                        throw ImportError.bad("Left exercise changed melody or lost its targets: "+piece.id)
                    }
                }
                app.finishBacking()
                guard app.notes.map(\.pitch)==previous.map(\.pitch),!app.playing else {throw ImportError.bad("Lost source score")}
                print("PASS song accompaniment",piece.id,practice.available.map(\.rawValue),practice.melody.count)
            }
            if piece.id=="pop/210" {
                app.exitSegment()
                guard app.mode == .show,!app.loop,app.rate==1 else {throw ImportError.bad("Finder exit left a practice mode active")}
                app.seek(14)
                guard let id=app.phraseAtPlayhead,id>0,app.phrases[id].time<=14,
                      !app.phrases.contains(where:{$0.time>app.phrases[id].time && $0.time<=14}) else {
                    throw ImportError.bad("Wrong phrase at the playhead")
                }
                app.choosePhrase(id)
                guard app.segment?.phrase==id,app.mode == .wait else {throw ImportError.bad("Did not enter current phrase")}
                app.exitSegment()
                print("PASS pop/210 at 14s enters phrase",id+1,"and exits")
            }
        }
    }
    @MainActor static func checkDirectPractice(_ root:URL)throws {
        let app=Lesson(store:nil)
        app.volume=0
        let xml=try MusicXML.read(root.appendingPathComponent("fixture.mxl"))
        app.findScore(in:.pop)
        guard app.findingScore,app.scoreScope == .pop,app.scoreQuery.isEmpty else {throw ImportError.bad("POP909 shortcut")}
        app.load(xml,start:.practice)
        guard !app.findingScore,app.mode == .wait,app.part == .both,app.playing,app.loop,
              app.segment?.phrase==0,app.rate==0.5,let first=app.waiting,first.pitches.count>1,
              app.stage.targets==first.pitches,!app.sequenced else {
            throw ImportError.bad("Practice did not wait for the first chord")
        }
        let keys=first.pitches.sorted()
        let firstHint=app.keyboardHint(first)
        guard firstHint?.components(separatedBy:" + ").count==keys.count else {
            throw ImportError.bad("Keyboard prompt omitted notes in a chord")
        }
        app.key(23,80);app.key(23,0)
        guard app.waiting?.pitches==first.pitches,app.mistake==23 else {throw ImportError.bad("Wrong key advanced the music")}
        app.key(keys[0],78);app.key(keys[0],0)
        guard let rest=app.waiting,rest.pitches==Set(keys.dropFirst()) else {throw ImportError.bad("First key was missed while sound was starting")}
        guard app.keyboardHint(rest)==firstHint?.components(separatedBy:" + ").dropFirst().joined(separator:" + ") else {
            throw ImportError.bad("Partial answer left stale or remapped keys")
        }
        for key in keys.dropFirst() {app.key(key,75);app.key(key,0)}
        guard app.waiting==nil,app.results.answered.isSuperset(of:first.notes.map(\.id)),app.playing else {
            throw ImportError.bad("Correct chord did not advance the practice")
        }
        app.pause()
        app.bookmark=2
        app.rebuild(startPractice:true)
        guard app.segment?.phrase==2,app.time==app.phrases[2].time else {throw ImportError.bad("Practice bookmark not restored")}
        app.bookmark=999
        app.rebuild(startPractice:true)
        guard app.segment?.phrase==0 else {throw ImportError.bad("Stale bookmark did not fall back to start")}
        app.load(try MIDIReader.read(root.appendingPathComponent("751.mid")),start:.practice)
        guard app.waiting?.pitches==[60],app.bookmark==nil,app.segment?.phrase==0,app.results.total==0 else {
            throw ImportError.bad("Song switch retained a different exercise")
        }
        app.findScore(in:.pop)
        guard !app.playing,app.waiting==nil else {throw ImportError.bad("Opening search left practice active")}
        func chord(_ pitches:[Int])->Cue {
            Cue(time:0,notes:pitches.enumerated().map {i,p in
                Note(id:i,track:0,pitch:p,velocity:70,start:0,end:0.5,release:0.5)
            })
        }
        let test=Lesson(store:nil)
        test.oct=4
        guard test.keyboardHint(chord([64,55,55]))=="Z → G + ;",
              test.keyboardHint(chord([60,64,67]))=="A + D + G",
              test.keyboardHint(chord([60,84]))=="A …" else {throw ImportError.bad("Chord position and octave hints")}
        test.oct=3
        guard test.keyboardHint(chord([55,64]))=="G + ;" else {throw ImportError.bad("Missing second hand")}
        print("PASS keyboard hints: simultaneous keys, partial answer, octave shift, unison and wide chords")
        print("PASS direct practice: open, first chord, wrong key, partial chord, advance, resume, stale bookmark and song change")
    }
    @MainActor static func checkSourceStage(_ root:URL)throws {
        // Shared rig, semantic lesson data and a direct search-to-practice path.
        let shelf=PerformanceLibrary()
        let lessonName="听一句，回一句"
        guard let hit=shelf.search("坦诉",in:.personal).returnItem,hit.bundled,!hit.needsDownload,
              shelf.search(lessonName,in:.personal).returnItem?.title==lessonName,
              CourseLevel.allCases.flatMap(\.repertoire).count==9 else {throw ImportError.bad("Course search and repertoire")}
        let selection=CourseLevel.harmony.repertoire[0]
        let score=try selection.decode(ScoreShelf.shared.bundled(selection)!)
        let piece=Lesson(store:nil)
        piece.song=score;piece.focus=score.initialTracks;piece.version = .playable;piece.ready=true
        piece.rebuild(startPractice:true)
        guard piece.segment != nil,!piece.cues.isEmpty,piece.mode == .wait else {throw ImportError.bad("Open first phrase from a lesson")}
        guard piece.rate==0.5,piece.motion?.practiceSpeed==0.5 else {throw ImportError.bad("First phrase not paced at practice speed")}
        piece.pause();piece.loop=false;piece.mode = .show;piece.changeRate(1);piece.rebuild()
        let changed=piece.notes.filter{piece.voiced[$0.id]?.velocity != $0.velocity}
        guard !changed.isEmpty,piece.voiced.count==piece.notes.count else {throw ImportError.bad("No phrase shape for offline piano")}
        let originalEnds=piece.notes.map(\.end)
        piece.changeRate(0.5);piece.play()
        let slowEnds=Dictionary(uniqueKeysWithValues:piece.notes.map{($0.id,$0.end)})
        guard piece.playing,piece.notes.map(\.end) != originalEnds,zip(piece.notes,originalEnds).allSatisfy({$0.end>=$1}),
              piece.stream.allSatisfy({slowEnds[$0.id]==$0.end}),
              piece.cues.flatMap(\.notes).allSatisfy({slowEnds[$0.id]==$0.end}),
              piece.voiced.values.allSatisfy({slowEnds[$0.id]==$0.end}) else {
            throw ImportError.bad("Slow motion and piano releases disagree")
        }
        for rate in [1.0,0.75,0.5,1.0] {
            piece.changeRate(rate);piece.pause();piece.play()
            if rate==1 && piece.notes.map(\.end) != originalEnds {throw ImportError.bad("Speed changes accumulated release drift")}
            if rate==0.5 && !piece.notes.allSatisfy({slowEnds[$0.id]==$0.end}) {throw ImportError.bad("Half speed drift")}
        }
        piece.pause()
        let clock=piece.demonstrationClock
        for t in stride(from:0.0,to:score.duration,by:0.01) {
            guard abs(clock.score(clock.play(t))-t)<1e-5,abs(clock.play(t)-t)<0.01001,clock.play(t+0.01)>clock.play(t)
            else {throw ImportError.bad("Playback clock failed to invert")}
        }
        piece.practiceTouch(.detached)
        guard !piece.offersTouchDrills,piece.voicesEnabled,!piece.voiced.isEmpty else {throw ImportError.bad("Exercise applied to a song")}
        piece.selectVersion(.original)
        guard !piece.voicesEnabled,piece.voiced.isEmpty else {throw ImportError.bad("Preserve written dynamics")}
        piece.selectVersion(.playable)
        guard piece.voicesEnabled,!piece.voiced.isEmpty else {throw ImportError.bad("Automatic phrasing")}
        print("PASS lesson to 9 repertoire choices, offline search, practice, phrasing and clock",changed.count)
        // No personal scores in this directory.
        let shader=root.appendingPathComponent("Ivory.metal")
        try Data(contentsOf:URL(fileURLWithPath:"Resources/Ivory.metal")).write(to:shader)
        guard let device=MTLCreateSystemDefaultDevice() else {throw ImportError.bad("Metal unavailable")}
        let renderer=try Renderer(device,source:shader)
        let lesson=Lesson(store:nil)
        lesson.song=Study.together.score;lesson.focus=lesson.song.initialTracks
        lesson.rebuild()
        lesson.time=lesson.cues[2].time+0.08
        let w=1200,h=750
        let desc=MTLTextureDescriptor.texture2DDescriptor(pixelFormat:.bgra8Unorm,width:w,height:h,mipmapped:false)
        desc.usage=[.renderTarget,.shaderRead]
        let frame=Performance(lesson.stage,size:V2(Float(w),Float(h)))
        guard let texture=device.makeTexture(descriptor:desc),let cmd=renderer.encode(frame,to:texture),
              frame.labels.count>=2 else {throw ImportError.bad("Missing hand or label")}
        cmd.commit();cmd.waitUntilCompleted()
        if let err=cmd.error {throw err}
        let bitmap=CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
        guard let ctx=CGContext(data:nil,width:w,height:h,bitsPerComponent:8,bytesPerRow:w*4,
                                space:CGColorSpaceCreateDeviceRGB(),bitmapInfo:bitmap),let dst=ctx.data
        else {throw ImportError.bad("Missing bitmap")}
        texture.getBytes(dst,bytesPerRow:w*4,from:MTLRegionMake2D(0,0,w,h),mipmapLevel:0)
        guard let image=ctx.makeImage(),let data=NSBitmapImageRep(cgImage:image).representation(using:.png,properties:[:])
        else {throw ImportError.bad("Missing Metal image")}
        try data.write(to:root.appendingPathComponent("source-stage.png"))
        print("PASS Metal source-only mesh and labels",frame.labels.count)
    }
    @MainActor static func checkWaitingDemo(_ root:URL)throws {
        let lesson=Lesson(store:nil)
        lesson.song=try MusicXML.read(root.appendingPathComponent("fixture.mxl"))
        lesson.focus=lesson.song.initialTracks
        lesson.mode = .show
        lesson.version = .original
        lesson.rebuild()
        lesson.audioOutputDelayed(demo:nil)
        guard !lesson.playing else {throw ImportError.bad("unrequested silent autoplay")}
        let request=lesson.auditionID
        lesson.audioOutputDelayed(demo:request)
        guard lesson.playing,lesson.visualDemo,!lesson.sequenced,!lesson.stage.notes.isEmpty else {
            throw ImportError.bad("silent rehearsal did not open on a stalled output")
        }
        lesson.pause()
        lesson.audioOutputDelayed(demo:request)
        guard !lesson.playing else {throw ImportError.bad("pause restarted a delayed demo")}
        lesson.findScore()
        lesson.audioOutputDelayed(demo:lesson.auditionID)
        guard !lesson.playing,lesson.findingScore,lesson.scoreScope == .personal else {
            throw ImportError.bad("background demo or wrong default search")
        }
        lesson.findingScore=false
        let old=lesson.auditionID
        lesson.seek(1)
        lesson.audioOutputDelayed(demo:old)
        guard !lesson.playing else {throw ImportError.bad("seek restarted a delayed demo")}
        print("PASS search playback: default scores, pending demo, silent stage, pause, finder and seek")
    }
    static func testSearchPlayback(_ root:URL)throws {
        let lesson=Lesson(store:nil)
        // Keep the test instance silent. Do not change system volume.
        lesson.volume=0
        func untilReady() {
            let end=Date().addingTimeInterval(20)
            while !lesson.ready && !lesson.audioFailed && Date()<end {
                RunLoop.main.run(until:Date().addingTimeInterval(0.015))
            }
            precondition(lesson.ready,"Test engine unavailable")
        }
        let xml=try MusicXML.read(root.appendingPathComponent("fixture.mxl"))
        lesson.findingScore=true
        lesson.load(xml,start:.demonstration)
        untilReady()
        precondition(!lesson.findingScore && lesson.playing && lesson.mode == .show && lesson.part == .both)
        let time=lesson.time
        RunLoop.main.run(until:Date().addingTimeInterval(0.12))
        lesson.tick()
        precondition(lesson.time>time && !lesson.stage.notes.isEmpty)
        lesson.pause()
        lesson.findScore()
        precondition(lesson.findingScore && lesson.scoreQuery.isEmpty && lesson.scoreScope == .personal,
                     "open unfiltered scores without transcription results")
        lesson.findingScore=false
        lesson.load(xml,start:.demonstration)
        lesson.pause()
        untilReady()
        precondition(!lesson.playing,"Delayed play after cancellation")
        lesson.load(xml,start:.demonstration)
        lesson.load(Study.leftFive.score)
        untilReady()
        precondition(!lesson.playing && lesson.song.study == .leftFive,"Stale load started another lesson")
        lesson.studyRun(.show)
        guard lesson.sequenced else {throw ImportError.bad("Piano study lost render clock")}
        lesson.range(0.6,0.95)
        guard lesson.sequenced && lesson.loop else {throw ImportError.bad("Loop start lost render clock")}
        lesson.cancelLoop()
        guard lesson.sequenced && lesson.playing && !lesson.loop else {throw ImportError.bad("Loop cancellation lost render clock")}
        lesson.openDesk()
        lesson.changeRate(0.5)
        precondition(lesson.deskCues.count==9)
        precondition(lesson.deskLine(count:9,index:4)==0..<5 && lesson.deskLine(count:9,index:5)==5..<9)
        lesson.hearPhrase(lesson.deskCues[...])
        guard lesson.exampleIndex==0 else {throw ImportError.bad("Desk failed to start preview")}
        lesson.stopExample()
        RunLoop.main.run(until:Date().addingTimeInterval(0.10))
        precondition(lesson.exampleIndex==nil && !lesson.playing)
        lesson.changeRate(1)
        let pair=lesson.transition(lesson.deskCues,at:5)
        lesson.hearPhrase(pair)
        precondition(lesson.exampleIndex==4)
        RunLoop.main.run(until:Date().addingTimeInterval(0.92))
        precondition(lesson.exampleIndex==5)
        RunLoop.main.run(until:Date().addingTimeInterval(0.88))
        precondition(lesson.exampleIndex==nil && !lesson.playing)
        lesson.hearPhrase(lesson.transition(lesson.deskCues,at:0))
        precondition(lesson.exampleIndex==0)
        lesson.stopExample()
        lesson.hearPhrase(lesson.transition(lesson.deskCues,at:8))
        precondition(lesson.exampleIndex==7)
        lesson.stopExample()
        let both=Cue.group(Study.together.score.notes)[0]
        precondition(Notation.hint(both,left:true)=="C3 · 5" && Notation.hint(both,left:false)=="C4 · 1")
        let chord=Cue(time:0,notes:[4,0,2].map {Study.rightFive.score.notes[$0]})
        precondition(Notation.hint(chord,left:false)=="1 3 5" && Notation.hint(chord,left:true).isEmpty)
        lesson.rehearseTransition(pair)
        precondition(lesson.segment?.span==4..<6 && lesson.rate==0.5 && lesson.mode == .wait)
        precondition(lesson.deskCues.map(\.time)==pair.map(\.time) && !lesson.desk)
        lesson.pause()
        guard !lesson.canComparePedal(pair) else {throw ImportError.bad("Dry scale advertised a pedal contrast")}
        lesson.load(Study.change.score);untilReady()
        lesson.openDesk();lesson.changeRate(1);lesson.changePedal(.off)
        let change=lesson.transition(lesson.deskCues,at:1)
        guard let clip=lesson.pedalComparison(change),let g=Grand.select(.modelB),g.bank == .modelB else {throw ImportError.bad("Damper A/B missing")}
        let dry=clip.steps.filter{$0.frame<clip.second}
        let wet=clip.steps.filter{$0.frame>=clip.second && $0.id>=0}
        guard dry.count==4,wet.count==4,zip(dry,wet).allSatisfy({a,b in
            a.id==b.id && a.pitch==b.pitch && a.velocity==b.velocity && b.frame-a.frame==clip.second
        }) else {throw ImportError.bad("Damper A/B changed a key")}
        let count=Int(clip.second)+80000
        ivoryAcoustics(g.piano,0)
        var l=[Float](repeating:0,count:count),r=l
        guard g.schedule(clip.steps,rate:1,automatic:true) else {throw ImportError.bad("Damper A/B failed to render")}
        ivoryRender(g.piano,&l,&r,Int32(count))
        func rms(_ start:Int)->Double {
            var sum=0.0
            for i in start+68355..<start+75852 {sum+=Double(l[i]*l[i]+r[i]*r[i])}
            return sqrt(sum/14994)
        }
        print("Model B first note 1.55–1.72 s dry / pedal RMS",rms(0),rms(Int(clip.second)))
        guard rms(Int(clip.second))>max(1e-6,2*rms(0)) else {throw ImportError.bad("Inaudible damper contrast")}
        lesson.hearPedalComparison(change)
        guard lesson.phrasePreview?.pass == .dry else {throw ImportError.bad("Missing dry pass")}
        RunLoop.main.run(until:Date().addingTimeInterval(Double(clip.second)/44100+0.12))
        guard lesson.phrasePreview?.pass == .pedal else {throw ImportError.bad("Missing sustained pass")}
        lesson.stopExample()
        RunLoop.main.run(until:Date().addingTimeInterval(0.32))
        guard lesson.phrasePreview==nil,lesson.pedalMode == .off else {throw ImportError.bad("Preview changed practice")}
        lesson.load(Study.middle.score);untilReady()
        lesson.studyRun(.tempo)
        for n in lesson.targets {
            let onset=lesson.beatClock-lesson.mark+n.start+(n.id==1 ? 0.13:0)
            lesson.key(n.pitch,80,stamp:onset);lesson.key(n.pitch,0,stamp:onset+0.40)
        }
        lesson.mark=lesson.upper;lesson.tick()
        guard lesson.coaching?.skill == .timing else {throw ImportError.bad("Live timing advice")}
        lesson.listen(.compare)
        guard lesson.listening == .compare,!lesson.hearingExample,lesson.playbackTrack.events.isEmpty else {
            throw ImportError.bad("Actual performance missed audio scheduler")
        }
        RunLoop.main.run(until:Date().addingTimeInterval(lesson.playbackTrack.duration+0.13))
        lesson.tick()
        guard lesson.hearingExample,lesson.playbackTrack.events.isEmpty else {throw ImportError.bad("Missing paired demonstration on render clock")}
        lesson.listen(.compare)
        guard lesson.listening==nil,!lesson.hearingExample else {throw ImportError.bad("Live pair did not cancel")}
        lesson.listen(.focus)
        guard lesson.listening == .focus,lesson.playbackTrack.events.isEmpty else {throw ImportError.bad("Focus example not scheduled on audio engine")}
        RunLoop.main.run(until:Date().addingTimeInterval(0.18));lesson.tick()
        guard lesson.replayProgress>0 else {throw ImportError.bad("Preview clock stopped")}
        lesson.followCoach()
        guard lesson.playing,lesson.listening==nil,lesson.mode == .tempo,lesson.countIn==2 else {throw ImportError.bad("Focus example interrupted count-in")}
        lesson.pause()
        print("Both hands, chord order, first and last pair, and cross-line two-cue preview and practice passed")
        print("Finder selection started demonstration and advanced the piano roll. Pause and replacement suppressed stale autoplay.")
    }
    static func testPhraseTiming() {
        let lesson=Lesson(store:nil)
        var score=Study.rightFive.score
        score.study=nil;score.meter="3/4"
        score.tempos=[Tempo(beat:0,time:0,bpm:120),Tempo(beat:3,time:1.5,bpm:60)]
        score.notes[0].start=0.25;score.notes[0].end=0.92
        score.notes[1].start=0.37;score.notes[1].end=0.46
        lesson.song=score;lesson.focus=[0]
        lesson.notes=score.notes;lesson.cues=Cue.group(score.notes)
        lesson.fullPedalPlan=PedalPlan(events:[PedalEvent(time:0.25,down:true),PedalEvent(time:1.21,down:false)],recorded:true)
        lesson.rate=0.5
        let phrase=lesson.phraseSteps(lesson.cues)
        let strikes=phrase.filter{$0.id>=0 && $0.velocity>0}
        precondition(strikes.count==9 && strikes[1].frame==5292)
        precondition(phrase[0].id<0 && phrase[0].velocity==127)
        precondition(phrase.first{$0.id==0 && $0.velocity==0}?.frame==29547)
        precondition(phrase.first{$0.id<0 && $0.velocity==0}?.frame==42336)
        lesson.clicks=false
        lesson.preparePulse()
        precondition(lesson.countIn==2 && lesson.mark == -0.5)
        lesson.advancePulse(-0.5);lesson.advancePulse(0)
        precondition(lesson.countIn==1 && lesson.nextClick==0.5)
        lesson.advancePulse(0.25)
        precondition(lesson.countIn==0 && lesson.nextClick==0.5)
        lesson.advancePulse(1.59)
        precondition(lesson.meter.pulses==3 && lesson.beatNumber==4 && lesson.nextClick==2.5)
        lesson.time=1.82;lesson.preparePulse()
        precondition(lesson.nextClick==2.5 && lesson.countIn==0)
        lesson.song.meter="6/8";lesson.preparePulse()
        precondition(lesson.meter.pulses==2 && lesson.nextClick==3)
        print("Nine-group desk preview, held voices, pickup, tempo change, delayed frame and 6/8 resume passed")
    }
    static func testPedalEntry() {
        let p=Lesson(store:nil)
        p.song=Study.change.score;p.focus=[0];p.ready=true
        p.studyRun(.wait)
        let next=p.cues[1].time
        p.seek(next)
        p.mark=next;p.tick()
        precondition(p.waiting != nil && p.pedalDue?.down==true)
        let cue=PedalCue(plan:p.pedalPlan,time:next+0.215,rate:1,limit:p.upper,manual:0,due:p.pedalDue,holdForKey:true)
        precondition(cue.subtitle=="落键后踩下")
        p.key(p.cues[1].notes[0].pitch,78)
        p.mark=next+0.24;p.tick()
        precondition(p.pedalTarget?.down==true && p.pedalMisses==0)
        p.pedalInput(shift:true)
        precondition(p.pedalHits==1 && p.pedalMisses==0 && p.pedalDue?.down==false)
        p.pause()
        print("Mid-pedal entry skipped only the previous lift and required the next real press")
    }
    @MainActor static func playPhrase(_ app:Lesson,_ keys:[Note],pedal:[PedalEvent]=[])throws {
        guard app.playing,app.mode != .show else {throw ImportError.bad("Inactive practice")}
        if app.mode == .wait {
            let start=app.beatClock
            for group in Cue.group(keys) {
                app.mark=group.time;app.beatClock=CACurrentMediaTime();app.tick()
                guard app.waiting?.pitches==group.pitches else {throw ImportError.bad("Unexpected waiting chord")}
                for note in group.notes {
                    app.key(note.pitch,70,stamp:start+note.start/app.rate)
                    app.key(note.pitch,0,stamp:start+note.end/app.rate)
                }
            }
        } else {
            func stamp(_ t:Double)->Double {app.beatClock+(t-app.mark)/app.rate}
            var events=keys.flatMap{n in [
                (stamp(n.start),n.pitch,n.left ? 44:72),(stamp(n.end),n.pitch,0)
            ]}
            events+=pedal.map{(stamp($0.time),-1,$0.level)}
            for (time,pitch,level) in events.sorted(by:{($0.0,$0.2)<($1.0,$1.2)}) {
                if pitch<0 {
                    app.time=app.mark+(time-app.beatClock)*app.rate
                    app.updateDamper(app.time,stamp:time)
                    app.pedalInput(midi:level,stamp:time)
                } else {app.key(pitch,level,stamp:time,midi:true)}
            }
        }
        app.mark=app.upper;app.beatClock=CACurrentMediaTime();app.tick()
        guard app.report,app.review.finished else {throw ImportError.bad("Phrase did not reach its report")}
    }

    static func sameNotes(_ a:[Note],_ b:[Note])->Bool {
        a.sorted{$0.id<$1.id}.elementsEqual(b.sorted{$0.id<$1.id}) {x,y in
            (x.id,x.track,x.pitch,x.left,x.start)==(y.id,y.track,y.pitch,y.left,y.start) &&
            (x.end,x.release,x.velocity,x.finger)==(y.end,y.release,y.velocity,y.finger)
        }
    }

    @MainActor static func checkSongPractice(_ file:URL)throws {
        let app=Lesson(store:nil)
        app.song=try MIDIReader.read(file)
        app.volume=0;app.focus=app.song.initialTracks;app.version = .playable;app.ready=true
        app.rebuild()
        guard app.allowsPhraseBass else {return}
        let source=app.notes,identity=app.practiceKey
        if app.canRecite {
            app.startActivity(.memory)
            guard app.isRecital,app.stream.isEmpty,app.stage.notes.isEmpty,sameNotes(app.targets,source) else {
                throw ImportError.bad("The whole-song challenge changed the score or supplied accompaniment")
            }
            try playPhrase(app,source)
            print("Whole take",file.lastPathComponent,"notes",source.count,"hits",app.results.hits,
                  "misses",app.results.missed,"wrong",app.results.wrong,"groups",app.review.points.count,
                  "steady",app.review.steady,"issues",app.review.points.filter{$0.issue != nil}.count)
            guard app.eligibleTake,app.results.hits==source.count,app.review.points.count==app.cues.count,
                  app.book.songs.first?.journey?.completed != nil else {
                throw ImportError.bad("Full score could not pass its own recall test: "+file.lastPathComponent)
            }
            app.exitSegment()
        }
        var split=0,reduced=0,first:Int?
        for phrase in app.phrases {
            guard app.guidedPhrase(phrase,rate:1).position.hand == .right else {continue}
            split+=1
            let segment=Segment(span:phrase.span,phrase:phrase.id)
            let range=segment.bounds(app.cues,duration:app.song.duration)
            let origin=Accompaniment.Origin(part:.right,mode:.memory,rate:1,time:range.lowerBound,segment:segment,
                                            returnTo:nil,pedal:.auto,octave:4,start:range.lowerBound,end:range.upperBound,loop:true)
            let line=app.cues[phrase.span].flatMap(\.notes)
            guard let practice=Accompaniment(song:app.song,phrase:line,origin:origin) else {continue}
            let ids=Set(practice.scoreNotes.map(\.id))
            guard ids.count<line.count,practice.interval==range,
                  sameNotes(practice.scoreNotes,line.filter{!$0.left || ids.contains($0.id)}),
                  practice.scoreNotes.contains(where:\.left) else {throw ImportError.bad("Rewritten bass or lost melody")}
            reduced+=1
            if first==nil {first=phrase.id}
        }
        print("Graded phrases",file.lastPathComponent,"total",app.phrases.count,"hand splits",split,
              "with bass reduction",reduced,"first",first.map{$0+1} ?? 0)
        guard let id=first else {return}
        app.changePart(.right)
        app.practicePhrase(id,mode:.memory,rate:1)
        let range=app.lower..<app.upper
        let line=source.filter{range.contains($0.start)}
        try playPhrase(app,line.filter{!$0.left})
        guard app.songStep == .bass,app.comparison?.next==nil else {throw ImportError.bad("Unreachable bass prompt")}
        app.followSongStep()
        guard let practice=app.accompaniment,let bass=practice.patterns[.bass],!bass.isEmpty,
              sameNotes(app.targets,bass) else {throw ImportError.bad("Wrong bass in lesson")}
        try playPhrase(app,bass)
        app.followBackingStep()
        try playPhrase(app,practice.scoreNotes)
        app.followBackingStep()
        try playPhrase(app,practice.scoreNotes)
        app.followBackingStep()
        guard app.part == .both,app.segment?.phrase==id,app.practiceKey==identity,app.accompaniment==nil,
              sameNotes(app.notes,source),range==app.lower..<app.upper else {throw ImportError.bad("Score restoration")}
        app.pause()
        print("PASS same phrase back to both hands",line.count,practice.scoreNotes.count,line.count)
    }

    @MainActor static func checkRecital(_ root:URL) throws {
        func check(_ ok:Bool,_ reason:String)throws {
            if !ok {throw ImportError.bad("Recital: "+reason)}
        }
        var score=Study.together.score
        score.study=nil;score.title="双手练习"
        score.notes=[]
        score.initialTracks=[0,1]
        score.tracks=[0,1].map{Track(id:$0,name:"Piano",instrument:.piano,count:24,sourceName:"Piano")}
        score.tempos=[Tempo(beat:0,time:0.4,bpm:90),Tempo(beat:12,time:8.4,bpm:110)]
        score.duration=score.time(beat:24)+0.25
        score.printed=PrintedScore(left:[0:false,1:true],order:[0,1],bars:(0..<6).map{score.time(beat:Double(4*$0))})
        for i in 0..<24 {
            let t=score.time(beat:Double(i))
            for pitch in [65+i%3,44+i%2] {
                score.notes.append(Note(id:score.notes.count,track:pitch>60 ? 0:1,pitch:pitch,velocity:62,
                                        start:t,end:t+0.39,release:t+0.39))
            }
        }
        score.tracks.append(Track(id:2,name:"Backing",instrument:.piano,count:1,sourceName:"Backing"))
        score.notes.append(Note(id:48,track:2,pitch:77,velocity:55,start:1,end:2,release:2))
        score.notes.sort{$0.start<$1.start}
        func open(_ book:PracticeBook?=nil,source:Score?=nil,delay:Double=0)throws->Lesson {
            let app=Lesson(store:nil)
            app.song=source ?? score;app.volume=0;app.focus=app.song.initialTracks;app.version = .playable
            if let book {app.book=PracticeBook(try JSONEncoder().encode(book.songs))}
            app.prepareSongSelection(restore:book != nil)
            app.rebuild(startPractice:book != nil,resumeAt:book==nil ? nil:Date().addingTimeInterval(delay))
            app.ready=true
            return app
        }
        func play(_ app:Lesson)throws {
            let range=app.lower..<app.upper
            try playPhrase(app,app.targets.filter{range.contains($0.start)})
        }
        let app=try open()
        let original=app.notes
        app.time=4
        app.startActivity(.memory)
        try check(app.segment?.span==app.cues.indices && app.lower==0 && app.upper==app.song.duration &&
                  app.countIn==2 && app.phrases.count==6 && app.isRecital,"whole range and count-in")
        try check(app.stream.isEmpty && app.stage.notes.isEmpty && app.stage.opacity==0 &&
                  app.pedalDue==nil && sameNotes(app.targets,original),"no visual hints, no playback")
        app.advancePulse(app.countTarget)
        let next=app.nextClick
        app.advancePulse(next+0.1)
        try check(app.countIn==0 && app.nextClick==next,"metronome continued beyond count-in")
        try playPhrase(app,original)
        try check(app.eligibleTake && app.review.steady && app.book.songs.first?.journey?.completed != nil,
                  "one uninterrupted original-speed run should complete")
        try reportImage(app,root,"recital")
        let reopened=try open(app.book)
        try check(reopened.segment?.recital == .whole && reopened.mode == .memory &&
                  reopened.book.songs.first?.journey?.completed != nil,"whole-song resume")
        var other=score;other.notes[0].pitch+=1
        let replaced=try open(app.book,source:other)
        try check(replaced.practiceKey != app.practiceKey && replaced.segment?.recital==nil,"replacement score inherited completion")
        app.exitSegment()
        try check(app.mode == .show && app.stream.contains{$0.track==2} && app.clicks,"exit lost previous backing or clicks")
        let switched=try open()
        switched.startActivity(.memory)
        switched.changePart(.right)
        try check(!switched.isRecital && switched.segment?.recital == .whole && switched.segmentName != "五音练习",
                  "hand projection lost the scope")
        switched.changePart(.both)
        try check(switched.isRecital && switched.stream.isEmpty && switched.countIn==2 && switched.lower==0,
                  "return to two hands retained the backing or lacked a fresh start")
        try play(switched)
        try check(switched.book.songs.first?.journey?.completed != nil,"return to both hands could not finish")
        var pedaled=score
        pedaled.pedalEvents=[PedalEvent(time:0.46,level:103),PedalEvent(time:2.64,level:0)]
        let foot=try open(source:pedaled)
        let events=foot.pedalPlan.events
        foot.startActivity(.memory)
        try check(events.count==2 && foot.pedalPlan.events.elementsEqual(events,by:{$0.time==$1.time && $0.level==$1.level}),
                  "whole score changed the pedal")
        try playPhrase(foot,foot.targets,pedal:events.map{PedalEvent(time:$0.time+0.04,level:$0.level)})
        try check(foot.pedalMode == .manual && foot.pedalHits==2 && foot.book.songs.first?.journey?.completed != nil,
                  "first real pedal input invalidated the whole run")
        let lifts=foot.results.take.filter{$0.pitch==nil && $0.value==0}
        try check(lifts.count==1,"taking over an active damper inserted a false lift")
        let missedFoot=try open(source:pedaled)
        missedFoot.changePedal(.manual)
        missedFoot.startActivity(.memory)
        try play(missedFoot)
        try check(missedFoot.pedalMisses==2 && missedFoot.book.songs.first?.journey?.completed==nil,"missed footwork passed")
        let late=try open(source:pedaled)
        late.startActivity(.memory)
        try playPhrase(late,late.targets,pedal:events.map{PedalEvent(time:$0.time+0.21,level:$0.level)})
        try check(late.pedalMisses>0 && late.book.songs.first?.journey?.completed==nil,"late pedal was accepted")
        for reason in ["pause","seek","tempo","pedal","acoustic","last note"] {
            let a=try open()
            a.startActivity(.memory)
            switch reason {
            case "pause":a.pause();a.play()
            case "seek":a.seek(0.1)
            case "tempo":a.changeRate(0.75);a.changeRate(1)
            case "pedal":a.changePedal(.manual);a.changePedal(.auto)
            case "acoustic":a.results.acoustic=true
            default:break
            }
            try playPhrase(a,reason=="last note" ? Array(original.dropLast()):original)
            try check(a.book.songs.first?.journey?.wholeRate==nil && a.songStep==nil,"unearned pass from "+reason)
        }
        let slow=try open()
        slow.changeRate(0.75);slow.startActivity(.memory)
        try play(slow)
        try check(slow.book.songs.first?.journey?.wholeRate==0.75 && slow.book.songs.first?.journey?.completed==nil &&
                  slow.songStep == .recital(.whole,1),"slow rehearsal should offer a new take")
        try reportImage(slow,root,"recital-slow")
        slow.followSongStep()
        try check(slow.countIn==2 && slow.isRecital && slow.rate==1,"speed promotion lost recall")
        try playPhrase(slow,original)
        try check(slow.book.songs.first?.journey?.completed != nil,"promotion not credited")
        let skip=try open()
        skip.practicePhrase(5,mode:.memory,rate:1)
        try play(skip)
        try check(skip.songStep == .next(0) && skip.book.songs.first?.journey?.completed==nil,"jump to end")
        let chain=try open()
        for id in 0..<6 {
            chain.practicePhrase(id,mode:.memory,rate:0.75)
            try play(chain)
            if id==3 || id==5 {
                let ids=id==3 ? 0..<4:4..<6
                try check(chain.songStep == .recital(.section(ids),0.75),"no section after phrase \(id)")
                if id==3 {
                    try reportImage(chain,root,"recital-join")
                    let pending=try open(chain.book)
                    try check(pending.segment?.recital == .section(ids) && pending.rate==0.75,"section resume")
                    let due=try open(chain.book,delay:86401)
                    try check(due.segment?.retest==true && due.segment?.recital==nil,"due recall displaced by section")
                    due.play();try play(due)
                    try check(due.songStep == .recital(.section(ids),0.75),"lost pending section after recall")
                    var book=chain.book
                    guard var entry=book.songs.first else {throw ImportError.bad("Missing song progress")}
                    let right=SongProgress.Position(phrase:2,hand:.right,rate:0.75)
                    entry.goals=[.init(position:right,recall:Date().addingTimeInterval(-86401))]
                    book.save(entry,to:nil)
                    let hand=try open(book)
                    try check(hand.part == .right && hand.segment?.retest==true,"due right-hand test skipped")
                    hand.play();try play(hand)
                    hand.followSongStep()
                    try check(hand.part == .both && hand.isRecital && hand.segment?.recital == .section(ids) &&
                              hand.targets.count==original.count && hand.stream.isEmpty,"hand retest lost the pending section")
                    try play(hand)
                    try check(hand.review.steady && hand.results.hits==32 && hand.songStep == .next(4),
                              "reprojected test didn't score both hands")
                }
                chain.followSongStep()
                try check(chain.segment?.recital == .section(ids) && chain.countIn==2 && chain.stream.isEmpty,"bad section start")
                try play(chain)
                if id==3 {try check(chain.songStep == .next(4),"second section not offered")}
            }
        }
        let progress=chain.book.songs.first?.journey
        try check(progress?.sections.count==2 && progress?.wholeRate==nil && chain.songStep == .recital(.whole,0.75),
                  "stitched sections should only unlock a full rehearsal")
        chain.followSongStep()
        try check(chain.segment?.recital == .whole && chain.rate==0.75 && chain.lower==0,"section to full")
        chain.pause()
        let failed=try open()
        failed.startActivity(.memory)
        let missed=failed.cues[10].notes[0].id
        try playPhrase(failed,original.filter{$0.id != missed})
        try check(failed.coaching?.context.section.recital == .repair(1..<4) && failed.coaching?.step == .drill,
                  "miss should lead to neighboring phrases")
        try reportImage(failed,root,"recital-miss")
        for _ in 0..<5 where failed.coaching != nil {
            failed.followCoach()
            try play(failed)
        }
        try check(failed.segment?.recital == .repair(1..<4) && failed.rate==1 &&
                  failed.book.songs.first?.journey?.completed==nil && failed.songStep == .recital(.whole,1),
                  "local repair should return to the beginning")
        try reportImage(failed,root,"recital-repair")
        failed.followSongStep()
        try playPhrase(failed,original)
        try check(failed.book.songs.first?.journey?.completed != nil,"recovery never returned to original")
        var long=SongProgress(key:123,last:.init(phrase:96,hand:.both,rate:0.75))
        long.journey = .init()
        for id in 0..<97 {
            let item=SongProgress.Position(phrase:id,hand:.both,rate:0.75)
            _=long.record(item,issue:nil,group:nil,recalled:true,at:Date())
            long.journey?.phrases[id]=item.rate
        }
        var book=PracticeBook()
        book.save(long,to:nil)
        let decoded=PracticeBook(try JSONEncoder().encode(book.songs)).songs.first
        try check(decoded?.goals.count==64 && decoded?.journey?.phrases.count==97 &&
                  SongProgress.Journey.block(96,count:97)==92..<97,"long song progress lost with expiring goals")
        print("PASS whole recall, count-in, no assistance, interruptions, restart, slow rehearsal, sections and local correction")
    }

    @MainActor static func checkProgression(_ root:URL) throws {
        func check(_ ok:Bool,_ reason:String)throws {
            if !ok {throw ImportError.bad("Graded practice: "+reason)}
        }
        var score=Study.together.score
        score.study=nil;score.title="双手练习";score.notes=[]
        score.initialTracks=[0,1]
        score.tracks=[0,1].map{Track(id:$0,name:"Piano",instrument:.piano,count:8,sourceName:"Piano")}
        score.tempos=[Tempo(beat:0,time:0.4,bpm:90),Tempo(beat:4,time:0.4+4*60.0/90,bpm:110)]
        score.duration=score.time(beat:8)+0.25
        score.printed=PrintedScore(left:[0:false,1:true],order:[0,1],bars:[score.time(beat:0),score.time(beat:4)])
        for i in 0..<8 {
            let t=score.time(beat:Double(i))
            for pitch in [66+i%3,52,i==0 ? 40:48] {
                let onset=t+(pitch==40 ? 0.14:0)
                score.notes.append(Note(id:score.notes.count,track:pitch>60 ? 0:1,pitch:pitch,velocity:62,
                                        start:onset,end:t+0.39,release:t+0.39))
            }
        }
        score.pedalEvents=[PedalEvent(time:0.46,level:103),PedalEvent(time:2.64,level:0)]
        func start(_ book:PracticeBook=PracticeBook(),beginner:Bool=true,source:Score?=nil)throws->Lesson {
            let app=Lesson(store:nil)
            app.book=PracticeBook(try JSONEncoder().encode(book.songs))
            app.song=source ?? score;app.volume=0;app.focus=app.song.initialTracks;app.version = .playable
            if !beginner {app.apply(Technique(beginner:false))}
            app.prepareSongSelection(restore:true)
            app.rebuild(startPractice:true,resumeAt:Date())
            app.ready=true
            return app
        }
        let app=try start()
        guard app.part == .right,app.segment?.phrase==0,app.targets.allSatisfy({!$0.left}) else {
            throw ImportError.bad("A first practice started with all inner notes instead of the right hand")
        }
        let direct=try start(beginner:false)
        try check(direct.part == .both && direct.accompaniment==nil,"explicit practice style overridden")
        let fresh=try start()
        fresh.exitSegment()
        try check(fresh.part == .both && fresh.mode == .show && fresh.stream.count==fresh.notes.count,"full demo on exit")
        let manual=try start()
        manual.changePart(.left);manual.exitSegment()
        try check(manual.part == .left && manual.stream.allSatisfy(\.left),"manual choice lost")
        let range=app.lower..<app.upper
        let source=app.notes.filter{range.contains($0.start)}
        let right=source.filter{!$0.left},bass=source.filter{$0.pitch<52}
        let duet=source.filter{$0.pitch != 52}
        try check(right.count==4 && bass.count==4 && source.count==12 && bass[0].start==score.notes[2].start,
                  "fixture must include delayed bass, four inner notes and no borrowed notes")
        let key=app.practiceKey
        var pickup=score
        pickup.notes.removeAll{$0.track==1 && range.contains($0.start)}
        let solo=try start(source:pickup)
        try check(solo.part == .both && solo.phraseBass()==nil,"single hand borrowed bass from the next bar")
        solo.startActivity(.memory)
        try playPhrase(solo,right)
        solo.followSongStep()
        try playPhrase(solo,solo.notes.filter{(solo.lower..<solo.upper).contains($0.start)})
        solo.followSongStep()
        try check(solo.segment?.phrase==1 && solo.part == .right && solo.phraseBass() != nil,"missed first two-hand phrase after the pickup")
        solo.pause()
        var sparse=score
        sparse.notes.removeAll{$0.pitch==52}
        let base=try start(source:sparse)
        base.startActivity(.memory)
        try playPhrase(base,right)
        try check(base.songStep == .together,"identical bass repeated")
        app.startActivity(.tempo)
        try playPhrase(app,right)
        try check(app.songStep == .fade,"reduce hints first")
        app.followSongStep()
        try playPhrase(app,right)
        try check(app.songStep == .recall,"right-hand recall")
        app.followSongStep()
        try playPhrase(app,right)
        try check(app.songStep == .bass && app.comparison?.next==nil,"offer bass from right-hand recall")
        try reportImage(app,root,"right-to-bass")
        let originalPedal=app.pedalMode
        app.followSongStep()
        try check(app.accompaniment?.isPhraseBass==true && app.part == .left && app.mode == .wait &&
                  app.lower==range.lowerBound && app.upper==range.upperBound && sameNotes(app.targets,bass) &&
                  sameNotes(app.stream,right) && app.pedalPlan.playback.isEmpty,"isolated bass or melody changed")
        let exit=try start(app.book)
        try check(exit.part == .left && exit.accompaniment?.isPhraseBass==true,"resume bass")
        exit.finishBacking()
        try check(exit.part == .right && exit.segment?.phrase==0 && exit.pedalMode==originalPedal &&
                  exit.book.songs.first?.bass==nil && exit.lower==range.lowerBound && exit.upper==range.upperBound,"exit to source")
        try playPhrase(app,bass)
        try check(app.backingStep=="双手合起来","bass did not offer duet")
        try reportImage(app,root,"bass-to-duet")
        app.followBackingStep()
        app.changeRate(0.75)
        let resumed=try start(app.book)
        try check(resumed.accompaniment?.isPhraseBass==true && resumed.part == .both && resumed.rate==0.75 &&
                  resumed.mode == .wait && resumed.stream.isEmpty && sameNotes(resumed.targets,duet),"resume simplified duet")
        let missed=try start(app.book)
        missed.startActivity(.tempo)
        try playPhrase(missed,Array(duet.dropFirst()))
        try check(missed.results.missed==1 && missed.backingStep==nil && missed.book.songs.first?.bass?.hand == .both &&
                  missed.book.songs.first?.goals.count==1,"mistake was credited to full score")
        resumed.play()
        try playPhrase(resumed,duet)
        try check(resumed.backingStep=="跟节拍弹","free playing cannot certify timing")
        resumed.followBackingStep()
        try playPhrase(resumed,duet)
        try check(resumed.backingStep=="双手弹原谱" && resumed.notebook.pages.cards.isEmpty &&
                  resumed.book.songs.first?.last.hand == .right && resumed.book.songs.first?.goals.map{$0.position.hand} == [.right],
                  "reduced attempt created a full goal or an unrelated backing review")
        try reportImage(resumed,root,"duet-to-full")
        var overnight=resumed.book
        var tomorrow=overnight.songs[0]
        tomorrow.goals[0].recall=Date(timeIntervalSince1970:1)
        overnight.save(tomorrow,to:nil)
        let short=try start(overnight)
        short.play()
        let attack=short.beatClock+(right[0].start-short.mark)/short.rate
        short.key(right[0].pitch,74,stamp:attack);short.key(right[0].pitch,0,stamp:attack+0.2)
        short.pause();short.save()
        try check(short.results.hits==1 && short.book.songs.first?.bass==tomorrow.bass,"interrupted review erased duet")
        let retest=try start(short.book)
        retest.play()
        try playPhrase(retest,right)
        try check(retest.songStep == .duet && retest.book.songs.first?.goals.first?.stage==1,"retest lost the current lesson")
        retest.followSongStep()
        try check(retest.part == .both && retest.accompaniment?.isPhraseBass==true && retest.rate==0.75,"resume after retest")
        retest.pause()
        tomorrow.goals[0] = .init(position:.init(phrase:1,hand:.right,rate:0.5),recall:Date(timeIntervalSince1970:1))
        overnight.save(tomorrow,to:nil)
        let other=try start(overnight)
        other.play()
        try playPhrase(other,other.targets.filter{(other.lower..<other.upper).contains($0.start)})
        try check(other.songStep == .bass,"reused a different phrase's duet")
        other.followSongStep()
        let continued=try start(other.book)
        try check(continued.accompaniment?.origin.segment?.phrase==1 && continued.part == .left &&
                  continued.rate==0.5 && continued.lower==other.lower,"mixed bookmarks across phrases")
        other.pause()
        var pending=resumed.book
        var entry=pending.songs[0]
        entry.goals.insert(.init(position:.init(phrase:0,hand:.both,rate:0.75),recall:Date(timeIntervalSince1970:1)),at:0)
        pending.save(entry,to:nil)
        let due=try start(pending)
        try check(due.memory && due.segment?.retest==true && due.part == .both && due.accompaniment==nil,"full review must win")
        let slow=try start(pending)
        slow.changeRate(0.5);slow.play()
        try playPhrase(slow,duet)
        let unchanged=try start(slow.book)
        try check(unchanged.memory && unchanged.rate==0.75 && unchanged.book.songs.first?.bass==entry.bass,"slow review erased progress")
        due.play()
        try playPhrase(due,duet)
        try check(due.results.missed==4 && !due.review.steady && due.songStep==nil,"same reduced input passed full score")
        let correction=try start(due.book)
        try check(correction.part == .both && correction.segment?.recovering==true && correction.accompaniment==nil,
                  "failed full review reopened a reduced score")
        resumed.followBackingStep()
        try check(resumed.accompaniment==nil && resumed.part == .both && resumed.mode == .wait &&
                  resumed.segment?.phrase==0 && resumed.practiceKey==key && resumed.pedalMode==originalPedal &&
                  resumed.book.songs.first?.bass==nil && resumed.book.songs.first?.last.hand == .both &&
                  resumed.lower==range.lowerBound && resumed.upper==range.upperBound,"original phrase not restored")
        let control=try start()
        control.changePart(.both);control.changeRate(resumed.rate)
        control.startActivity(.show);resumed.startActivity(.show)
        try check(sameNotes(resumed.notes,control.notes) && sameNotes(resumed.stream,control.stream) &&
                  !control.pedalPlan.playback.isEmpty &&
                  resumed.pedalPlan.playback.elementsEqual(control.pedalPlan.playback,by:{$0.time==$1.time && $0.level==$1.level}),
                  "pitch, fingering, duration, voicing or pedal changed after practice")
        control.pause();resumed.pause()
        resumed.startActivity(.memory)
        try playPhrase(resumed,source)
        try check(resumed.songStep == .join(1),"join after full recall")
        resumed.followSongStep()
        try playPhrase(resumed,resumed.notes.filter{(resumed.lower..<resumed.upper).contains($0.start)})
        try check(resumed.songStep == .next(1),"advance after the join")
        resumed.followSongStep()
        try check(resumed.part == .right && resumed.segment?.phrase==1 && resumed.rate==0.75 && resumed.mode == .wait,
                  "second phrase did not return to guided practice")
        resumed.pause()
        print("PASS right hand, delayed bass, timed duet, resume, four full-score misses, restored demo and pedal")
    }
    @MainActor static func checkRepertoire() throws {
        func check(_ ok:Bool,_ label:String)throws {
            if !ok {throw ImportError.bad("Song practice: "+label)}
        }
        var score=Study.together.score
        score.study=nil;score.title="Phrase test";score.notes=[]
        score.tempos=[Tempo(beat:0,time:0.4,bpm:90),Tempo(beat:8,time:0.4+8*60.0/90,bpm:110)]
        score.initialTracks=[0,1];score.duration=score.time(beat:16)+0.25
        score.tracks=[0,1].map{Track(id:$0,name:"Piano",instrument:.piano,count:16,sourceName:"Piano")}
        score.printed=PrintedScore(left:[0:false,1:true],order:[0,1],bars:(0..<4).map{score.time(beat:Double($0*4))})
        for i in 0..<16 {
            for track in 0...1 {
                let t=score.time(beat:Double(i))
                let pitch=track==0 ? [64,65,67,64][i%4]:[48,52,55,52][i%4]
                score.notes.append(Note(id:score.notes.count,track:track,pitch:pitch,velocity:62,start:t,end:t+0.4,release:t+0.4))
            }
        }
        let now=Date(timeIntervalSince1970:1_700_000_000)
        func session(_ book:PracticeBook,at date:Date,source:Score?=nil)throws->Lesson {
            let app=Lesson(store:nil)
            app.book=PracticeBook(try JSONEncoder().encode(book.songs))
            app.volume=0;app.song=source ?? score;app.focus=app.song.initialTracks;app.version = .original
            app.finderSource=PracticeBook.id("test-song")
            app.prepareSongSelection(restore:true)
            app.rebuild(startPractice:true,resumeAt:date)
            app.ready=true
            return app
        }
        func play(_ app:Lesson,at date:Date,miss:Int?=nil,interrupted:Bool=false,mic:Bool=false) {
            app.results.interrupted=interrupted;app.results.acoustic=mic
            for i in app.segment!.span {
                for n in app.cues[i].notes {
                    if i==miss {app.results.omit(n);continue}
                    app.results.hit(n,at:n.start,stamp:n.start/app.rate,rate:app.rate,free:app.mode == .wait)
                    app.results.release(n.pitch,at:n.end/app.rate)
                }
            }
            app.pause(finishing:true);app.assess(finished:true,at:date);app.report=true
        }
        let first=try session(PracticeBook(),at:now)
        first.choosePhrase(1);first.changePart(.right);first.changeRate(0.75)
        let resumed=try session(first.book,at:now)
        try check(resumed.segment?.phrase==1 && resumed.part == .right && resumed.rate==0.75,"hand and rate")
        try check(resumed.targets.allSatisfy{!$0.left} && resumed.cues.count==16,"projected hand")
        var changed=score;changed.notes[3].pitch+=1
        let other=try session(first.book,at:now,source:changed)
        try check(other.part == .both && other.segment?.phrase==0 && other.rate==0.5,"different score reused progress")
        resumed.startActivity(.tempo)
        play(resumed,at:now,miss:5)
        let weak=try session(resumed.book,at:now)
        try check(weak.segment?.recovering==true && weak.segment?.span==4..<7 && weak.atDifficultSpot != nil,"restore weak group")
        let moved=try session(resumed.book,at:now)
        moved.choosePhrase(2)
        guard let spot=moved.reviewChoices(at:now)[1] else {throw ImportError.bad("Lost previous error")}
        moved.reviewPhrase(spot)
        try check(moved.segment?.recovering==true && moved.segment?.span==4..<7,"select previous error from phrase list")
        moved.changePart(.both)
        try check(moved.reviewChoices(at:now).isEmpty,"wrong-hand weakness")
        moved.selectVersion(.line);moved.choosePhrase(2);moved.changeRate(0.6)
        let alternative=try session(moved.book,at:now)
        try check(alternative.version == .line && alternative.rate==0.6 && alternative.segment?.phrase==2 &&
            alternative.book.songs.contains{$0.key==weak.practiceKey && !$0.goals.isEmpty},"separate progress for the same source")
        let changedSource=try session(moved.book,at:now,source:changed)
        try check(changedSource.version == .original && changedSource.rate==0.5,"stale source applied its previous arrangement")
        play(weak,at:now)
        try check(weak.songStep == .whole,"return to original phrase")
        weak.followSongStep()
        try check(weak.segment?.span==4..<8 && weak.mode == .tempo && weak.rate==0.75,"restore full context")
        play(weak,at:now)
        try check(weak.songStep == .fade && weak.book.songs.first?.goals.isEmpty==true,"timed correction")
        weak.followSongStep()
        try check(!weak.stage.numbers && !weak.stage.labelsOn && weak.stage.rolls && !weak.stage.names,"reduce labels")
        play(weak,at:now)
        try check(weak.songStep == .recall,"recall prompt")
        weak.followSongStep()
        try check(weak.memory && weak.stage.notes.isEmpty && weak.countIn==2,"independent take")
        play(weak,at:now)
        try check(weak.songStep == .together,"hands together")
        let day=now.addingTimeInterval(86400)
        let early=try session(weak.book,at:day.addingTimeInterval(-1))
        try check(!early.memory && early.reviewChoices(at:day.addingTimeInterval(-1)).isEmpty &&
            early.reviewChoices(at:day)[1]?.retest==true,"early recall")
        for i in 0..<3 {
            let held=try session(weak.book,at:day)
            try check(held.memory && held.part == .right && held.rate==0.75 && !held.playing,"delayed recall")
            if i==0 {held.changeRate(0.5)}
            play(held,at:day,interrupted:i==1,mic:i==2)
            try check(held.book.songs.first?.goals.count==1,"weak evidence erased goal")
        }
        let due=try session(weak.book,at:day)
        play(due,at:day)
        try check(due.reviewNote?.contains("3 天")==true && due.book.songs.first?.goals.first?.stage==1 &&
            due.reviewChoices(at:day.addingTimeInterval(3*86400-1)).isEmpty &&
            due.reviewChoices(at:day.addingTimeInterval(3*86400))[1]?.retest==true,"review credit")
        due.followSongStep()
        try check(due.part == .both && due.segment?.phrase==1,"combine at the same phrase")
        due.startActivity(.memory);play(due,at:day)
        try check(due.songStep == .join(2),"join prompt")
        due.followSongStep()
        try check(due.segment?.span==6..<10 && due.cues[6..<10].allSatisfy{$0.notes.count==2},"two beats each side across tempo change")
        play(due,at:day)
        due.followSongStep()
        try check(due.segment?.phrase==2 && due.segment?.joining==nil && due.rate==0.75,"next full phrase")
        print("PASS song coach: stored hand, speed, score change, missed group, recovery, fading, delayed recall and seamless joins")

        due.oct=5
        let old=due.notes,oldTime=due.time,previous=due.segment
        let original=due.song.notes.map(\.pitch)
        due.learnBacking()
        guard let backing=due.accompaniment else {throw ImportError.bad("Missing accompaniment")}
        try check(backing.available == [.bass,.block,.broken,.written] && due.part == .left,"left-hand patterns")
        let melody=old.filter{!$0.left && backing.interval.contains($0.start)}
        for pattern in backing.available {
            due.setBacking(pattern,hand:.left,activity:.wait)
            let right=due.notes.filter{!$0.left}
            try check(right.map(\.pitch)==melody.map(\.pitch) && right.map(\.start)==melody.map(\.start),"melody changed")
            try check(due.targets.allSatisfy(\.left) && due.targets.allSatisfy{(1...5).contains($0.finger)},"left targets")
            try check(Set(due.notes.map(\.id)).count==due.notes.count && due.notes.allSatisfy{$0.end>$0.start},"valid notes")
            if pattern == .block {try check(due.cues.first?.notes.count==3,"simultaneous triad")}
            if pattern == .broken {try check(due.cues.count==3 && due.cues.allSatisfy{$0.notes.count==1},"broken chord")}
        }
        due.setBacking(.bass,hand:.left,activity:.wait);play(due,at:day)
        try check(due.backingStep=="双手合起来","left practice to both")
        due.followBackingStep()
        try check(!due.report && due.playing && due.part == .both && due.targets.count==melody.count+1,"left plus right")
        play(due,at:day);due.followBackingStep();play(due,at:day);due.followBackingStep()
        try check(due.accompaniment?.pattern == .block && due.part == .left,"next texture")
        guard let card=due.notebook.due(due.practiceKey,at:day.addingTimeInterval(86401)) else {
            throw ImportError.bad("Backing recall was not registered")
        }
        let retest=try session(due.book,at:day.addingTimeInterval(86401))
        retest.notebook=HarmonyNotebook(try JSONEncoder().encode(due.notebook.pages))
        try check(retest.memory && !retest.canLearnBacking,"keep song recall first")
        retest.startActivity(.wait)
        retest.choosePhrase(0)
        try check(retest.canLearnBacking && retest.backingDue==card.task,"offer due backing when leaving song recall")
        retest.resumeBacking(card.task)
        try check(retest.mode == .memory && retest.accompaniment?.pattern == .bass && retest.part == .both &&
            retest.accompaniment?.interval==due.accompaniment?.interval,"same backing on a different day, \(card.task), \(String(describing:retest.accompaniment?.interval))")
        play(retest,at:day.addingTimeInterval(86401))
        try check(retest.notebook.pages.cards.first?.stage==1,"hidden backing passed")
        retest.finishBacking()
        due.exitSegment()
        try check(due.accompaniment==nil && due.song.notes.map(\.pitch)==original && due.time==oldTime && due.segment?.span==previous?.span && due.rate==0.75 && due.oct==5 && !due.playing,"return to source")
        var single=score
        single.notes.removeAll{$0.track==1};single.initialTracks=[0]
        let solo=try session(PracticeBook(),at:now,source:single)
        solo.accompanyMelody()
        try check(solo.accompaniment?.available == [.bass,.block,.broken,.concert] && solo.accompaniment?.guide != nil,"automatic voicing")
        solo.finishBacking()
        try check(solo.notes.allSatisfy{!$0.left} && solo.accompaniment==nil,"restore solo")
        single.notes[1].pitch=53
        let descending=try session(PracticeBook(),at:now,source:single)
        descending.accompanyMelody()
        let pitches=descending.accompaniment?.shapes.first?.pitches ?? []
        try check(pitches.count==3 && pitches.allSatisfy{$0<53},"preserve intervals below descending melody")
        descending.finishBacking()
        var entryOnly=score
        entryOnly.notes.removeAll{$0.track==1 && $0.start<score.time(beat:4)}
        let intro=try session(PracticeBook(),at:now,source:entryOnly)
        intro.changePart(.right);intro.startActivity(.memory);play(intro,at:now)
        try check(intro.songStep == .join(1),"do not ask for an absent hand")
        print("PASS live accompaniment: bass, block, broken, written, single melody, same right hand and exact return")
    }
    @MainActor static func checkRetention() throws {
        let now=Date(timeIntervalSince1970:1_700_000_000)
        func expect(_ ok:Bool,_ title:String)throws {
            if !ok {throw ImportError.bad("Retention: "+title)}
        }
        var profile=PracticeProfile()
        for _ in 0..<2 {profile.observe(.coordination,pass:false,source:1,at:now,error:85)}
        try expect(profile.recurring(.coordination,at:now)==nil,"same score")
        profile.observe(.coordination,pass:false,source:2,at:now,error:-85)
        try expect(profile.recurring(.coordination,at:now)==nil,"opposite hand")
        profile.observe(.coordination,pass:false,source:2,at:now,error:84)
        let app=Lesson(store:nil)
        app.profile=PracticeProfile(try JSONEncoder().encode(profile.history))
        try expect(app.profile.recurring(.coordination,at:now)?.contains("左手偏晚")==true,"direction across scores")
        try expect(app.dailyTask(at:now).study == .middle,"do not skip prerequisites")
        let next=now.addingTimeInterval(86400)
        app.completed=[Study.together.id]
        try expect(app.dailyTask(at:next).study == .together,"targeted practice")
        app.profile.observe(.coordination,pass:true,source:2,at:next,independent:true)
        try expect(app.profile.focus(at:next)==nil,"move on after independent pass")
        app.harmonyRecall=["a","b","c"]
        try expect(app.dailyTask(at:next).transfer,"new melody after supported practice")
        var patterns=Set<[Int]>()
        for i in 0..<24 {
            let song=HarmonyTransfer.study(i)
            guard let guide=MelodyHarmony(score:song,line:song.notes) else {throw ImportError.bad("Transfer guide")}
            try expect(guide.decisions.count>=4 && guide.decisions.first?.pitches.count==3,"playable transfer task")
            patterns.insert(song.notes.map(\.pitch))
        }
        try expect(patterns.count==24,"varied transfer")
        let trial=Lesson(store:nil)
        trial.song=HarmonyTransfer.study(trial.notebook.beginStudy(at:next))
        trial.volume=0;trial.focus=[0];trial.ready=true
        trial.prepareSongSelection(restore:false)
        trial.rebuild()
        trial.transferTest=true;trial.accompanyMelody(quiz:0)
        guard let guide=trial.accompaniment?.guide else {throw ImportError.bad("No unseen exercise")}
        for i in guide.decisions.indices {
            try expect(!trial.transferComplete && trial.notebook.pages.transferWins==0,"one answer does not pass a melody")
            let pick=guide.suggested[i]
            trial.rememberHarmony(i,changed:guide.preceding(i).map{$0 != pick},pick:pick,free:true,at:next)
        }
        try expect(trial.transferComplete && trial.notebook.pages.transferWins==1,"first-attempt transfer")
        trial.playTransfer()
        try expect(trial.playing && !trial.guessingChord && trial.mode == .show,"compare personal arrangement")
        trial.finishBacking()
        trial.transferTest=true;trial.accompanyMelody(quiz:0)
        trial.exposedChords.insert(0)
        trial.rememberHarmony(0,changed:nil,pick:guide.suggested[0],free:true,at:next)
        try expect(trial.transferPicks.isEmpty && trial.notebook.pages.transferWins==1,"no credit for a revealed answer")
        trial.finishBacking()
        let position=SongProgress.Position(phrase:0,hand:.left,rate:1)
        let dominant=MelodyHarmony.Key(tonic:0,minor:false,flats:false).chords.first{$0.dominant}!
        func tone(_ pitch:Int,_ duration:Double=1.5)->MelodyHarmony.Tone {
            MelodyHarmony.Tone(pitch:pitch,weight:1,strong:true,duration:duration)
        }
        let tonic=MelodyHarmony.Key(tonic:0,minor:false,flats:false).chords.first{$0.tonic}!
        try expect(ConcertBacking.color(dominant,tones:[tone(65)])=="7" &&
                   ConcertBacking.color(tonic,tones:[tone(65),tone(64)])=="sus4" &&
                   ConcertBacking.color(tonic,tones:[tone(62)])=="add9" &&
                   ConcertBacking.color(tonic,tones:[tone(62,0.25)])=="","harmonic color and passing tones")
        var song=SongProgress(key:1,last:position)
        var book=HarmonyNotebook()
        let slow=HarmonyNotebook.Task.play(start:4,end:6,pattern:"低音",hand:.left,rate:0.5,generated:true)
        let test=HarmonyNotebook.Task.play(start:4,end:6,pattern:"低音",hand:.left,rate:1,generated:true)
        _=song.record(position,issue:nil,group:nil,recalled:true,at:now)
        book.pass(test,source:1,at:now)
        var date=now
        for (index,days) in [1,3,7,21].enumerated() {
            let due=date.addingTimeInterval(Double(days*86400))
            let early=due.addingTimeInterval(-1)
            book=HarmonyNotebook(try JSONEncoder().encode(book.pages))
            try expect(book.due(1,at:early)==nil && book.due(1,at:due)?.stage==index,"exact due boundary")
            try expect(book.due(2,at:due)==nil && book.pass(slow,source:1,at:due)==nil,"speed and source isolation")
            try expect(song.next(at:early).goal==nil && song.next(at:due).goal?.recall==date,"song due")
            _=song.record(position,issue:nil,group:nil,recalled:true,at:due)
            book.pass(test,source:1,at:due)
            date=due
        }
        try expect(song.goals.isEmpty && book.pages.cards.isEmpty,"graduate after last test")
        print("PASS practice profile, cross-score transfer, unseen exercises and four recall intervals")
    }
    @MainActor static func checkMelodyHarmony(_ root:URL) throws {
        func check(_ ok:Bool,_ message:String)throws {
            if !ok {throw ImportError.bad("Melody harmony: "+message)}
        }
        // Short teaching exercise with a passing note, sustained notes,
        // a tempo change and a cadence. No repertoire files required.
        var xml="<score-partwise><part-list><score-part id=\"P\"><part-name>Piano</part-name></score-part></part-list><part id=\"P\">"
        let bars:[[(String,Int,Int)]]=[
            [("C",4,6),("D",4,1),("E",4,1),("E",4,8)],
            [("F",4,8),("A",4,8)],[("G",4,4),("B",4,4),("D",5,8)],[("C",5,16)]]
        for (i,measure) in bars.enumerated() {
            xml+="<measure number=\"\(i+1)\">"
            if i==0 {
                xml+="<attributes><divisions>4</divisions><key><fifths>0</fifths><mode>major</mode></key><time><beats>4</beats><beat-type>4</beat-type></time></attributes><sound tempo=\"80\"/>"
            }
            if i==2 {xml+="<sound tempo=\"104\"/>"}
            for (step,octave,duration) in measure {
                xml+="<note><pitch><step>\(step)</step><octave>\(octave)</octave></pitch><duration>\(duration)</duration></note>"
            }
            xml+="</measure>"
        }
        xml+="</part></score-partwise>"
        let file=root.appendingPathComponent("HarmonyStudy.musicxml")
        try Data(xml.utf8).write(to:file)
        let song=try MusicXML.read(file)
        let app=Lesson(store:nil)
        app.volume=0;app.song=song;app.version = .original;app.focus=song.initialTracks
        app.rebuild(startPractice:true);app.ready=true
        try check(app.offersHarmony && app.segment?.phrase==0,"no direct action on an imported phrase")
        let source=app.notes,old=app.segment
        app.accompanyMelody()
        guard let practice=app.accompaniment,let guide=practice.guide else {throw ImportError.bad("Missing automatic accompaniment")}
        let path=guide.decisions.map{$0.chord.symbol}
        print("Harmony exercise",path)
        try check(app.playing && app.part == .both && app.mode == .show && app.upper==song.duration,"full demonstration")
        try check(path==["C","C","F","F","G","G","C","C"] && !guide.inferred,"avoid reharmonizing the passing note")
        try check(guide.why(0).contains("D") && guide.timing(1).contains("继续") && guide.upcoming(1).contains("换 F"),"evidence and upcoming beat")
        try check(guide.decisions[4].window.start==song.time(beat:8) && guide.index(at:song.time(beat:12))==6,"map tempo change")
        try check(practice.shapes.count==4 && practice.available == [.bass,.block,.broken,.concert],"hold within each measure")
        guard let concert=practice.concert else {throw ImportError.bad("Expected connected texture")}
        let bass=concert.positions.map{$0.notes[0]}
        let roots=practice.shapes.map{$0.pitches[0]}
        func travel(_ row:[Int])->Int {zip(row,row.dropFirst()).reduce(0){$0+abs($1.0-$1.1)}}
        try check(travel(bass)<=travel(roots) && concert.positions.contains{$0.symbol.contains("/")},"connected inversions")
        try check(concert.positions.allSatisfy{!$0.notes.isEmpty &&
            Keys.x($0.notes.last!)-Keys.x($0.notes[0])<=app.technique.reach.width+0.01},"span")
        try check(concert.left.allSatisfy{n in !source.contains{r in
            r.start<n.end && n.start<r.end && n.pitch>=r.pitch-1
        }},"melody clearance")
        var suspension=source
        suspension[0].pitch=65
        suspension[1].pitch=64
        guard let testGuide=MelodyHarmony(score:song,line:suspension),
              let resolved=Accompaniment(song:song,melody:suspension,guide:testGuide.replacing([0:guide.decisions[0].chord,1:guide.decisions[0].chord]),
                                         origin:practice.origin,technique:app.technique)?.concert else {
            throw ImportError.bad("Missing suspension")
        }
        let landing=suspension[1].start
        try check(resolved.position(at:0)?.symbol.contains("sus4")==true &&
                  resolved.position(at:landing)?.symbol.contains("sus4")==false &&
                  resolved.left.contains{$0.pitch%12==4 && abs($0.start-landing)<0.001} &&
                  !resolved.left.contains{$0.pitch%12==5 && $0.start<landing && $0.end>landing},
                  "left suspension resolves with the melody")
        for pattern in practice.available {
            app.setBacking(pattern,hand:.both,activity:.show,fromStart:true)
            let right=app.stream.filter{!$0.left}
            try check(right.map(\.pitch)==source.map(\.pitch) && right.map(\.start)==source.map(\.start),"changed melody")
            let left=app.stream.filter(\.left)
            try check(!left.isEmpty && left.allSatisfy{$0.end>$0.start && $0.pitch>=21 && (1...5).contains($0.finger)},"left-hand assignment")
            try check(Set(app.notes.map(\.id)).count==app.notes.count && left.last!.start>=song.time(beat:12),"whole score coverage")
        }
        app.pause()
        let example=guide.preview(7,melody:practice.melody,chord:guide.decisions[7].alternative)
        var excerpt=practice
        excerpt.studyRange=song.time(beat:14)..<song.time(beat:16)
        try check(excerpt.scoreNotes.last(where:{!$0.left})?.start==song.time(beat:14) &&
            abs((excerpt.melody.last?.start ?? -1)-song.time(beat:12))<0.00001,"carry a sustained note into a standalone excerpt")
        try check(example.contains{!$0.left && abs($0.start-song.time(beat:14))<0.00001 && $0.pitch==72} &&
            example.contains(where:\.left),"tied note comparison \(example.map(\.start)) vs \(song.time(beat:14))")
        app.guessingChord=true
        try check(app.stage.notes.isEmpty && app.stage.opacity==0,"blind quiz leaks answer")
        app.guessingChord=false
        let c=guide.decisions[2].chord
        guard let dm=guide.choices.first(where:{$0.symbol=="Dm"}) else {throw ImportError.bad("Missing diatonic chord")}
        let why=guide.why(2,comparing:dm)
        try check(why.contains("Dm") && why.contains("F、A") && why.contains("低音 F 和 D") &&
            guide.timing(2).contains("第 1 拍换到 F") && guide.plausible(dm,at:2),"explain the two chords actually heard")
        let prior=guide.decisions[1].chord
        try check(!guide.replacing(2,with:prior).plausible(prior,at:2),"a manual override is not evidence of mastery")
        app.rememberHarmony(2,changed:false,pick:c)
        try check(app.harmonyRecall.isEmpty,"inconsistent change")
        for _ in 0..<2 {app.rememberHarmony(2,changed:true,pick:c)}
        try check(app.harmonyRecall.count==1 && guide.options(2,mastery:0).count==2 &&
            guide.options(2,mastery:7).count==5 && !guide.options(2,mastery:7).contains(guide.decisions[1].chord),
            "unique recall, fading and no duplicate hold option")
        let other=guide.decisions[2].alternative
        app.harmonyBar(2,using:other)
        try check(app.part == .left && app.mode == .wait && app.accompaniment?.guide?.decisions[2].chord==other &&
            app.accompaniment?.guide?.suggested[2]==c && app.accompaniment?.studyRange != nil,"try my chord")
        try check(app.lower>0 && app.upper<song.duration && app.stream.allSatisfy{!$0.left},"bar with melody accompaniment")
        app.startActivity(.tempo)
        try check(app.countIn==2 && app.segment?.span.count==2,"bar practice count-in")
        app.playWholeHarmony()
        try check(app.lower==0 && app.upper==song.duration && app.mode == .show && app.part == .both,"rejoin full song")
        app.finishBacking()
        try check(app.segment?.span==old?.span && app.notes.map(\.start)==source.map(\.start) && !app.playing,"restore unmodified source")
        let persisted=try JSONEncoder().encode(app.notebook.pages)
        app.notebook=HarmonyNotebook(persisted)
        app.accompanyMelody(quiz:2)
        try check(app.accompaniment?.guide?.decisions[2].chord==other && app.guessingChord && !app.playing &&
                  app.stage.notes.isEmpty,"personal chord recovered, quiz before playback")
        app.key(60,80);app.key(65,74)
        try check(app.harmonyAnswer==nil,"missing chord third")
        app.key(69,69)
        try check(app.harmonyAnswer==c && app.results.total==0,"inverted triad without answer hints")
        app.releaseChord();app.guessingChord=false
        app.harmonyBar(2,using:c)
        try check(app.notebook.pages.edits.isEmpty,"restore original suggestion")
        app.finishBacking()
        var bare=song
        bare.openingKey=nil
        let detected=MelodyHarmony(score:bare,line:bare.notes)
        try check(detected?.key.tonic==0 && detected?.key.minor==false && detected?.inferred==true,"infer missing key")
        for offset in 0..<12 {
            var transposed=bare.notes
            for j in transposed.indices {transposed[j].pitch+=offset}
            let moved=MelodyHarmony(score:bare,line:transposed)
            try check(moved?.key.tonic==offset && moved?.decisions.map{$0.chord.degree}==guide.decisions.map{$0.chord.degree},
                      "key-independent decisions \(offset)")
        }
        var late=bare.notes[0]
        late.start=bare.time(beat:1);late.end=bare.time(beat:1.75)
        let pickup=MelodyHarmony(score:bare,line:[late])
        try check(pickup?.decisions.first?.window.beatLabel=="第 2 拍","do not invent an attack on beat one")
        var minor=bare
        minor.openingKey=ScoreKey(fifths:0,minor:true)
        try check(MelodyHarmony(score:minor,line:minor.notes)?.key.title=="A 小调","explicit minor")
        let track:[UInt8]=[0,255,89,2,254,1,0,144,62,72,96,128,62,0,0,255,47,0]
        let midi=try MIDIReader.decode(Data([77,84,104,100,0,0,0,6,0,0,0,1,0,96,77,84,114,107,0,0,0,UInt8(track.count)]+track),title:"Key")
        try check(midi.openingKey?.fifths == -2 && midi.openingKey?.minor==true,"signed MIDI key")
        var sparse=bare;sparse.printed=nil;sparse.meter="6/8"
        var last=bare.notes[0];last.id=55;last.start=sparse.time(beat:6);last.end=sparse.time(beat:9)
        let compound=MelodyHarmony(score:sparse,line:[bare.notes[0],last])
        try check(compound?.decisions.map{$0.window.bar} == [0,2,2] &&
            compound?.decisions.last?.window.start==sparse.time(beat:7.5),"6/8 pulse and silent bar")
        try check(MelodyHarmony(score:song,line:[source[0],source[0]])==nil,"polyphony must not be overwritten")
        print("PASS full melody, MusicXML and MIDI signatures, inference, pulse, rests, why, blind quiz, personal choice and bar practice")
    }
    @MainActor static func checkPracticeFlow() throws {
        let app=Lesson(store:nil)
        app.song=Study.together.score;app.focus=app.song.initialTracks;app.rebuild()
        guard !app.hasPracticeRecord,app.comparisonSources == [.piano],app.cues.count>10 else {
            throw ImportError.bad("Empty history or unavailable audio should not offer a control")
        }
        app.time=app.cues[10].time
        app.openDesk()
        let group=app.deskCues
        guard !app.ready,app.desk,app.readingPosition(in:group)==10,app.deskLine(count:group.count,index:10).lowerBound>0 else {
            throw ImportError.bad("Open notation on the current row while audio is still preparing")
        }
        app.desk=false
        app.curriculum=true;app.selectStudy(.together)
        guard !app.curriculum,app.time==app.cues[10].time else {throw ImportError.bad("Reopening the current lesson rewound it")}
        app.range(0,0.16);app.openDesk()
        guard !app.desk else {throw ImportError.bad("A rest should not open a blank sheet")}
        app.cancelLoop();app.time=0;app.loopButton()
        let first=app.a,eight=app.b
        let firstAttack=app.cues[0].time
        guard app.loop,first<=firstAttack,firstAttack-first<0.05,eight<app.song.duration,
              abs((eight-first)-(app.cues[8].time-firstAttack))<0.0001 else {throw ImportError.bad("One click to loop")}
        app.time=eight*0.8;app.section(16)
        guard app.a==first,app.b>eight else {throw ImportError.bad("Changing length moved the first bar")}
        app.loopButton()
        guard !app.loop,!app.choosingEnd else {throw ImportError.bad("Second click should end the loop")}
        app.time=0.4;app.markLoopStart();app.time=0.45;app.markLoopEnd()
        guard app.choosingEnd,!app.loop else {throw ImportError.bad("Rejected too short an interval")}
        app.seek(1.2);app.markLoopEnd()
        guard app.loop,app.a==0.4,app.b==1.2,!app.choosingEnd,
              LoopDrag.target(at:101,start:100,end:109) == .start,
              LoopDrag.target(at:108,start:100,end:109) == .end,
              LoopDrag.target(at:40,start:100,end:109) == .selection,
              LoopDrag.start.bounds(from:0.4,to:0.7,lesson:app)==0.7..<1.2,
              LoopDrag.end.bounds(from:1.2,to:0.9,lesson:app)==0.4..<0.9,
              LoopDrag.selection.bounds(from:1.3,to:0.1,lesson:app)==0.1..<1.3 else {
            throw ImportError.bad("Loop marks, fine trim or reverse drag")
        }
        app.seek(1.6,leaveLoop:true)
        guard !app.loop,app.time==1.6 else {throw ImportError.bad("Outside selection seek")}
        app.song=Study.middle.score;app.rebuild();app.loopButton()
        guard app.lower==0,app.upper==app.song.duration,app.beatRange(8)==app.beatRange(16) else {
            throw ImportError.bad("Only one useful loop length for a short lesson")
        }
        app.cancelLoop();app.mode = .wait;app.ready=true
        app.time=app.cues[1].time;app.play()
        let position=app.time
        app.results.hits=1
        app.startActivity(.wait)
        guard app.playing,app.time==position,app.results.hits==1 else {throw ImportError.bad("Reselect erased the active attempt")}
        app.pause();app.startActivity(.wait)
        guard app.playing,app.time==position,app.results.hits==1 else {throw ImportError.bad("Reselect rewound the paused attempt")}
        app.pause();app.save();app.resetPractice();app.openReport()
        guard app.hasPracticeRecord,!app.sessions.isEmpty,app.review.points.isEmpty else {
            throw ImportError.bad("Opening history invented a new attempt")
        }
        print("PASS practice flow: current staff, lesson resume, one-click loops, trimming, mode and history")
    }
    @MainActor static func checkStageControls() throws {
        let foot=Lesson(store:nil)
        foot.song=Study.pedal.score
        foot.changePedal(.auto)
        let changes=[(0.2,32),(0.4,100),(0.6,40),(0.8,0),(1.0,95)]
        foot.pedalPlan=PedalPlan.make([],events:changes.map{PedalEvent(time:$0.0,level:$0.1)},
                                      focus:[0],duration:2,bpm:60)
        for (time,level) in changes {
            foot.time=time-0.05
            precondition(foot.pedalDue?.level==level)
        }
        let cue=PedalCue(plan:foot.pedalPlan,time:0.7,rate:1,limit:2)
        precondition(cue.half && cue.title.contains("半踏") && cue.event?.level==0)
        precondition(abs(cue.travel-40.0/127)<0.001)
        print("PASS partial pedal display before, during and after deep travel")
        let lesson=Lesson(store:nil)
        lesson.song=Study.together.score;lesson.focus=lesson.song.initialTracks;lesson.rebuild()
        guard !lesson.canMixBacking,!lesson.canSolo,lesson.stage.names,lesson.stage.follow,
              lesson.stage.rolls,lesson.stage.labelsOn,lesson.stage.numbers else {throw ImportError.bad("Course defaults")}
        let startTime=lesson.time
        for camera in [CameraMode.top,.film,.overview,.player] {
            lesson.cycleCamera()
            guard lesson.camera==camera,lesson.stage.camera==camera,lesson.stage.follow,lesson.time==startTime,
                  NSImage(systemSymbolName:camera.icon,accessibilityDescription:nil) != nil
            else {throw ImportError.bad("One-click camera cycle")}
        }
        for camera in [CameraMode.top,.player,.film] {
            lesson.selectCamera(camera)
            let lens=Lens(size:V2(1280,800),mid:6,input:lesson.stage)
            lesson.adjustCamera(lens,pan:0.1,scale:1.2)
            let moved=lesson.stage
            guard !moved.follow,abs(moved.pan-(6-lens.width*0.1))<0.001,moved.zoom==1.2 else {throw ImportError.bad("Manual crop")}
            lesson.toggleOverview()
            lesson.adjustCamera(lens,pan:1,scale:0.5)
            guard lesson.stage.camera == .overview,lesson.stage.follow,lesson.stage.zoom==1 else {throw ImportError.bad("Panorama must always fit")}
            lesson.toggleOverview()
            guard lesson.camera==camera,lesson.stage.pan==moved.pan,lesson.stage.zoom==moved.zoom,lesson.time==startTime else {
                throw ImportError.bad("Restore prior view after panorama")
            }
        }
        lesson.cycleCamera()
        lesson.cycleCamera()
        guard lesson.camera == .player,lesson.stage.follow,lesson.framing==nil else {
            throw ImportError.bad("Film crop must not leak into player view")
        }
        lesson.falling = .syllable;lesson.hands = .hands
        guard lesson.stage.solfege,lesson.stage.labelsOn,!lesson.stage.numbers,lesson.stage.opacity>0 else {throw ImportError.bad("Syllables and hands")}
        lesson.falling = .bars;lesson.hands = .hidden
        guard lesson.stage.rolls,!lesson.stage.labelsOn,!lesson.stage.numbers,lesson.stage.opacity==0 else {throw ImportError.bad("Bars only")}
        lesson.falling = .hidden;lesson.hands = .numbered
        guard !lesson.stage.rolls,!lesson.stage.labelsOn,lesson.stage.numbers else {throw ImportError.bad("Finger numbers without bars")}
        lesson.mode = .memory
        guard !lesson.stage.names,!lesson.stage.numbers,!lesson.stage.hints,lesson.stage.opacity==0 else {throw ImportError.bad("Recall hides assistance")}
        lesson.mode = .show
        guard lesson.stage.names,lesson.stage.numbers,!lesson.stage.rolls else {throw ImportError.bad("Restore aids after recall")}
        print("PASS camera cycle, crop, panorama, practice aids, recall and single-instrument mixer")
    }
    static func testPrintedMusic(_ root:URL)throws {
        func check(_ test:Bool,_ name:String) {
            if !test {print("FAIL",name);exit(1)}
        }
        let lesson=Lesson(store:nil)
        lesson.load(try MusicXML.read(root.appendingPathComponent("fixture.mxl")))
        check(lesson.targets.count==10 && lesson.muted==[0] && lesson.phrases.count==4,"piano staves only")
        check(lesson.pedalPlan.recorded && lesson.pedalPlan.events.count==4,"written pedal")
        check(!lesson.canMixBacking && lesson.canSolo && lesson.pianoOnly && !lesson.canRestoreTracks,"muted accompaniment")
        lesson.togglePiano()
        check(lesson.canMixBacking && !lesson.pianoOnly && lesson.canRestoreTracks,"audible accompaniment")
        lesson.original=true
        check(!lesson.canMixBacking,"original recording bypasses accompaniment")
        lesson.original=false;lesson.micLive=true
        check(!lesson.canMixBacking,"no accompaniment while listening")
        lesson.micLive=false;lesson.toggleBacking(0)
        check(lesson.pianoOnly && !lesson.canMixBacking && !lesson.canRestoreTracks,"muting last track matches solo")
        lesson.unmuteAll()
        lesson.changePart(.right)
        check(!lesson.canMixBacking && !lesson.canSolo,"single-hand demonstration has no backing")
        lesson.changePart(.both)
        lesson.selectVersion(.line)
        check(!lesson.canMixBacking && !lesson.canSolo && !lesson.canUnmuteAll,"melody-only mixer")
        check(lesson.notes.map(\.pitch)==[65,64,62,65,64,62] && lesson.canHarmonize,"upper staff melody")
        lesson.toggleFocus(2,solo:true)
        check(lesson.notes.map(\.pitch)==[67,67],"solo lower staff")
        lesson.defaultTracks()
        lesson.selectVersion(.original)
        lesson.changePart(.left)
        check(lesson.targets.map(\.pitch)==[67,67],"restore and isolate left hand")
        lesson.ready=true
        lesson.firstPhrase()
        check(lesson.segment?.span.count==1 && lesson.pedalPlan.recorded,"practice a measure")
        let start=lesson.lower,end=lesson.upper,number=lesson.segmentName
        check(number=="第 1 句 / 4" && lesson.practiceList.map(\.id)==[0,2] && lesson.adjacentPhrase(0,forward:true)==2,
              "stable phrase numbers, skip silent left measures")
        lesson.changePart(.both)
        check(lesson.segmentName==number && lesson.lower==start && lesson.upper==end && lesson.playing,"switch hands inside one bar")
        lesson.changePart(.right)
        check(lesson.segment != nil && lesson.targets.allSatisfy{!$0.left} && !lesson.canHarmonize,"right staff chord is not a single melody")
        lesson.startActivity(.tempo)
        check(lesson.playing && lesson.mode == .tempo && lesson.part == .right && lesson.segmentName==number,"one click follow")
        lesson.changePart(.left)
        check(lesson.segmentName==number && lesson.lower==start && lesson.upper==end && lesson.targets.allSatisfy{$0.left},"return to left hand")
        lesson.pause()
        lesson.exitSegment()
        lesson.changePart(.both)
        lesson.changeMode(.show)
        lesson.changeRate(0.85)
        lesson.seek(lesson.phrases[2].time)
        check(lesson.phraseAtPlayhead==2 && !lesson.loop,"neutral phrase action targets the playhead")
        lesson.choosePhrase(2)
        check(lesson.segment?.phrase==2 && lesson.mode == .wait && lesson.loop,"direct entry at the playhead")
        lesson.changeRate(0.7)
        lesson.startActivity(.tempo)
        lesson.choosePhrase(3)
        check(lesson.mode == .tempo && lesson.rate==0.7 && lesson.segment?.phrase==3,"navigation preserves speed and mode")
        check(lesson.adjacentPhrase(3,forward:true)==nil && lesson.adjacentPhrase(0,forward:false)==nil,"navigation stops at boundaries")
        let leave=lesson.time
        lesson.exitSegment()
        check(!lesson.playing && !lesson.loop && lesson.segment==nil && lesson.time==leave &&
              lesson.rate==0.85 && lesson.mode == .show,"restore previous activity on exit")
        lesson.choosePhrase(2)
        lesson.loopButton()
        check(lesson.segment?.phrase==2 && !lesson.canSetLoop,"guided phrase and custom loop cannot overlap")
        check(lesson.playing && lesson.mode == .wait,"waiting on a key before exiting")
        lesson.seek(0,leaveLoop:true)
        check(!lesson.playing && lesson.segment==nil && !lesson.loop && lesson.mode == .show && lesson.rate==0.85 && lesson.time==0,
              "timeline exit restores mode and speed without starting a demonstration")
        lesson.choosePhrase(2)
        lesson.range(0,0.45)
        check(!lesson.playing && lesson.segment==nil && lesson.loop && lesson.mode == .show && lesson.rate==0.85,
              "dragging a new loop while waiting should also stay silent")
        lesson.seek(lesson.song.duration,leaveLoop:true)
        check(lesson.deskCues.last?.time==lesson.cues.last?.time,"notation at the end should stay on the final phrase")
        print("PASS direct phrase, navigation, range limits and exit")
        print("Printed melody, pedal, solo, restore, hands and phrase practice passed")
        if FileManager.default.fileExists(atPath:PracticeFiles.midi.path) {
            let p=Lesson(store:nil)
            p.load(try MIDIReader.pianoExcerpt(PracticeFiles.midi))
            p.ready=true
            p.firstPhrase()
            let phrase=p.cues[p.segment?.span ?? 0..<0].flatMap(\.notes)
            print("GarageBand exercise",phrase.map{($0.label,$0.finger)})
            check(p.focus==[6,7] && p.muted.count+2==p.song.tracks.count,"only piano tracks")
            check(Score.fivePosition(phrase)==0..<5 && phrase.map(\.finger)==[1,3,2,1,5],"recommended opening")
            p.pause()
        }
    }
    static func checkOutputChanges() {
        let queue=DispatchQueue(label:"Ivory.route-test")
        let settled=DispatchSemaphore(value:0)
        let changes=PlaybackRoute.Changes()
        queue.sync {
            changes.notify(on:queue){preconditionFailure("Reopened an intermediate device")}
            changes.notify(on:queue){preconditionFailure("Reopened a withdrawn device")}
            changes.notify(on:queue){settled.signal()}
            precondition(settled.wait(timeout:.now()) == .timedOut)
        }
        precondition(settled.wait(timeout:.now()+3) == .success)
        precondition(!changes.needsRestart(bound:12,current:12,running:true))
        precondition(changes.needsRestart(bound:12,current:12,running:false))
        precondition(changes.needsRestart(bound:12,current:34,running:true))
        print("PASS coalesced audio route changes and inactive output recovery")
    }
    @MainActor static func main() throws {
        setbuf(stdout,nil)
        checkOutputChanges()
        let root=URL(fileURLWithPath:CommandLine.arguments[1])
        do {try checkMIDIPractice();try checkMIDITrial(root);try checkInputBoundaries(root);try checkListeningReview(root)}
        catch {print("FAIL:",error);exit(1)}
        if CommandLine.arguments.dropFirst(2).first=="--phrasing" {
            do {try checkRecital(root);try checkProgression(root);try checkCoach(root,phrasingOnly:true)}
            catch {print("FAIL:",error);exit(1)}
            return
        }
        checkRecentScores()
        do {
            try checkHandPreferences()
            try checkStageControls()
            try checkRetention()
            try checkMelodyHarmony(root)
            try checkRecital(root)
            try checkProgression(root)
            try checkRepertoire()
            try checkPracticeFlow()
            try checkCoach(root)
            if ProcessInfo.processInfo.environment["IVORY_TUTOR_ONLY"]=="1" {return}
            try checkLibraryDrop(root)
            try checkWaitingDemo(root)
            try checkDirectPractice(root)
            try checkSourceStage(root)
            // Keep the synchronous main run loop available for the timed
            // preview assertions below, including after asynchronous reads.
            var result:Result<Void,Error>?
            Task { @MainActor in
                do {try await checkEmbeddedPractice();result = .success(())}
                catch {result = .failure(error)}
            }
            while result==nil {RunLoop.main.run(until:Date().addingTimeInterval(0.015))}
            try result!.get()
            try testPrintedMusic(root)
            if ProcessInfo.processInfo.environment["IVORY_COACH_DEBUG"]=="1" {return}
            try checkReading(root)
            try checkImportedOverlap()
        } catch {print("FAIL:",error);exit(1)}
        testPhraseTiming()
        testPedalEntry()
        do {try testSearchPlayback(root)} catch {print("FAIL:",error);exit(1)}
        func exercise(_ study:Study,_ offsets:[Double],speed:Double=1,free:Bool=false,disconnect:Int?=nil)->(Practice,Review) {
            let score=study.score
            var take=Practice()
            for n in score.notes {
                let delta=offsets[n.id%offsets.count]
                let onset=n.start/speed+delta
                take.hit(n,at:n.start+delta*speed,stamp:onset,rate:speed,free:free)
                take.release(n.pitch,at:n.id==disconnect ? onset+0.1:n.end/speed+delta)
            }
            return (take,Review(take,cues:Cue.group(score.notes),section:0..<score.duration,study:study,finished:true))
        }
        let (take,irregular)=exercise(.middle,[-0.12,0.12],speed:0.5)
        precondition(take.meanError==120 && !irregular.steady && irregular.points[1].detail.contains("晚 120"))
        let (_,apart)=exercise(.together,[0.05,-0.05])
        precondition(apart.maxSync==100 && !apart.steady && apart.focus!.detail.contains("左手比右手晚 100"))
        let (_,legato)=exercise(.rightScale,[0],disconnect:2)
        precondition(legato.focus!.detail.contains("E4 → F4") && !legato.steady)
        let (wait,free)=exercise(.together,[0.25,-0.25],free:true)
        precondition(wait.meanError==nil && free.maxSync==nil && !free.steady && free.focus!.priority==0)
        for study in Study.allCases {
            let (_,review)=exercise(study,[0.012],speed:0.5)
            precondition(review.steady)
        }
        print("Timing MAE, 100 ms hand split, thumb transition, free play and all timed studies passed")
        let middle=Study.middle.score
        let bad=Lesson(store:nil)
        bad.song=middle;bad.focus=[0];bad.ready=true;bad.studyRun(.tempo)
        let first=bad.targets[0]
        bad.results.omit(first)
        bad.key(60,90,stamp:bad.beatClock-bad.mark+first.start+0.30)
        bad.key(60,0,stamp:bad.beatClock-bad.mark+first.start+0.5)
        bad.mark=bad.upper;bad.tick()
        precondition(bad.results.total==3 && bad.results.wrong==1 && bad.results.missed==2)
        precondition(bad.review.focus!.detail.contains("晚 300 ms") && !bad.review.focus!.detail.contains("弹成了"))
        print("Out-of-window key has one timing error, no duplicate omission")
        let midi=MIDIInput()
        var timestamp:Double?
        midi.onKey={_,_ in timestamp=midi.timestamp}
        midi.receive([0x90,60,64],stamp:20)
        precondition(timestamp==20 && midi.timestamp==nil)
        let clock=Lesson(store:nil)
        clock.song=Study.together.score;clock.focus=[0];clock.ready=true
        clock.studyRun(.tempo)
        let start=clock.beatClock-clock.mark
        for n in clock.targets {
            clock.key(n.pitch,80,stamp:start+n.start)
            clock.key(n.pitch,0,stamp:start+n.end)
        }
        clock.mark=clock.upper;clock.tick()
        precondition(clock.report && clock.studied && clock.review.steady && clock.steady["5"]==1)
        let point=clock.review.points[3]
        clock.listen(.player)
        precondition(clock.listening == .player && clock.replayCursor==2 && clock.playbackTrack.events.count==60)
        clock.advanceReview(clock.replayStart+100)
        precondition(clock.listening==nil)
        clock.listen(.example)
        precondition(clock.playbackTrack.events.count==60)
        clock.practiceAround(point)
        precondition(clock.listening==nil && clock.segment?.span==1..<6 && clock.mode == .wait)
        clock.retry(.tempo)
        precondition(clock.countIn==2 && clock.time==clock.lower)
        clock.mark=clock.upper;clock.tick()
        precondition(clock.report && clock.results.missed==10 && clock.review.points.count==5)
        print("CoreMIDI timestamps, graded performance, A/B replay, scoped retry and omissions passed")
        let foot=Lesson(store:nil)
        foot.song=Study.pedal.score;foot.focus=[0];foot.ready=true
        foot.studyRun(.wait)
        foot.mark=0.65;foot.tick();foot.key(60,64);foot.key(60,0)
        foot.mark=0.89;foot.tick();foot.pedalInput(shift:true)
        precondition(foot.pedalMisses==1 && foot.results.pedalErrors.first?.detail.contains("按住")==true)
        foot.openReport()
        precondition(foot.review.focus!.priority>0 && !foot.studied)
        let recorded=ReviewTrack(foot.results.take)
        precondition(recorded.events.map(\.value)==[64,0,127,0])
        let t=foot.review.firstTime
        let footMotion=[PedalEvent(time:t-0.1,level:31),PedalEvent(time:t+0.01,level:89),
                        PedalEvent(time:t+0.02,level:42)]
        let depth=PedalPlan.make([],events:footMotion,focus:[0],duration:t+5,bpm:60)
        let example=ReviewTrack(foot.review,pedal:depth,rate:1)
        precondition(example.events.filter{$0.pitch==nil}.map(\.value)==[31,89,42,0])
        print("Early hand lift caught, pedal capture and pause cleanup passed")
        let reference=root.appendingPathComponent("comparison.mid")
        let midiSong=try MIDIReader.read(FileManager.default.fileExists(atPath:reference.path) ? reference:PracticeFiles.midi)
        let chords=Fingering.arrange(midiSong,tracks:midiSong.initialTracks,version:.playable)
        let motion=Motion(chords,simplify:true)
        print("Reassigned",motion.reassigned.count,"dropped",motion.omitted.count)
        let hard=[49,52,61].enumerated().map { i,p in
            Note(id:i,track:0,pitch:p,velocity:76,start:0.25,end:1,release:1,left:true,finger:[5,4,1][i])
        }
        let shared=Motion(hard,simplify:true)
        precondition(shared.omitted.isEmpty && shared.limitedNotes.isEmpty && !shared.reassigned.isEmpty)
        precondition(shared.apply(hard).map(\.pitch)==hard.map(\.pitch))
        let fixed=Motion(hard,fixed:Set(hard.map(\.id)),simplify:true)
        precondition(fixed.omitted.isEmpty && fixed.reassigned.isEmpty && fixed.apply(hard).map(\.finger)==[5,4,1])
        print("Shared chord and fixed-finger protection passed")
        let covers=HostedScore.nearby(nil,recent:[],lessons:URL(fileURLWithPath:"Lessons"))
            .filter{$0.lastPathComponent.hasSuffix("-钢琴改编.mid") || $0.lastPathComponent.hasSuffix("-旋律版.mid") || $0.lastPathComponent.hasSuffix("-曲谱版.mid") || $0.lastPathComponent.hasSuffix("-演奏版.mid") || $0.lastPathComponent.hasSuffix("-和声版.mid") || $0.lastPathComponent.hasSuffix("-校订版.mid")}
        precondition(HarmonyGuide.symbol([52,55,60])=="C/E")
        precondition(HarmonyGuide.symbol([48,55,60])==nil)
        precondition(HarmonyGuide.symbol([48,52,55,59])=="Cmaj7")
        for file in covers {
            let lesson=Lesson(store:nil)
            let score=try MIDIReader.read(file)
            lesson.load(score)
            let all=lesson.notes.map(\.id)
            guard lesson.version == .playable,score.isCover,
                  !lesson.pedalPlan.events.isEmpty,!lesson.phrases.isEmpty else {print("Missing lesson controls");exit(1)}
            if score.hasHarmony {
                let marks=lesson.harmony.marks
                precondition(all.count==score.notes.count && lesson.pedalPlan.recorded && !marks.isEmpty)
                let raw=PedalPlan.make(lesson.notes,events:score.pedalEvents,focus:score.initialTracks,duration:score.duration,bpm:score.tempos[0].bpm)
                let unshaped=PedalPlan.performance(lesson.notes,score:score,focus:score.initialTracks,natural:false)
                precondition(unshaped.events.map(\.time)==raw.events.map(\.time))
                let plan=lesson.pedalPlan
                let extra=plan.events.count-raw.events.count
                precondition(extra==0 || extra==2)
                precondition(plan.events.dropFirst(extra).map(\.down)==raw.events.map(\.down))
                if extra==2 {
                    let bass=lesson.notes.first(where:{$0.left})!.start
                    let opening=lesson.notes.prefix(while:{$0.start<bass})
                    precondition(plan.events.prefix(3).map(\.down)==[true,false,true])
                    precondition(opening.count>=3 && opening.allSatisfy{plan.down($0.end)})
                    precondition(plan.down(bass) && !plan.down(bass+0.04) && plan.down(bass+0.12))
                }
                if file.lastPathComponent=="蒲公英的约定-校订版.mid" {
                    let line=lesson.notes.filter{!$0.left}
                    precondition(lesson.demonstrationContour != nil)
                    precondition(lesson.voicesEnabled && lesson.voiced.count==lesson.notes.count)
                    precondition(line.prefix(4).allSatisfy{$0.end-$0.start>0.30} && line[4].end-line[4].start>1.1)
                    precondition(plan.down(line[0].end))
                    let switched=Lesson(store:nil)
                    switched.song=Study.staccato.score;switched.focus=[0];switched.ready=true
                    switched.studyRun(.show);switched.practiceTouch(.detached)
                    precondition(switched.touchDrill == .detached)
                    switched.load(score)
                    precondition(switched.mode == .show && !switched.loop && switched.touchDrill==nil)
                    precondition(switched.stream.map(\.end)==lesson.stream.map(\.end))
                    precondition(switched.stream.map(\.release)==lesson.stream.map(\.release))
                    precondition(switched.stream.map(\.velocity)==lesson.stream.map(\.velocity))
                    precondition(switched.stream.map(\.connection)==lesson.stream.map(\.connection))
                    precondition(switched.pedalPlan.events.map(\.time)==plan.events.map(\.time))
                    let clock=switched.demonstrationClock
                    let clean=PhraseClock(lesson.notes,score:score)
                    precondition(lesson.notes.allSatisfy{abs(clock.play($0.start)-clean.play($0.start))<1e-9})
                    switched.selectVersion(.original)
                    precondition(switched.demonstrationContour==nil && switched.voiced.isEmpty)
                    print("PASS phrased pickup (held ms)",line.prefix(5).map{Int((($0.end-$0.start)*1000).rounded())})
                    precondition(line[3].pitch==line[4].pitch && line[3].end<line[4].start)
                    precondition(extra==2 && !raw.down(line[1].end) && plan.down(line[4].start))
                    precondition(abs(line[3].start-1.82)<0.01 && abs(line[4].start-2.26)<0.01)
                }
                if file.lastPathComponent=="蒲公英的约定-和声版.mid",
                   let bass=lesson.notes.first(where:{$0.left}),
                   let pickup=lesson.notes.last(where:{$0.start<bass.start}) {
                    precondition(!raw.down(pickup.end) && lesson.pedalPlan.down(pickup.end))
                    precondition(lesson.pedalPlan.down(bass.start))
                }
                for (a,b) in zip(lesson.pedalPlan.events,lesson.pedalPlan.events.dropFirst()) {
                    precondition(a.time<b.time)
                }
                precondition(zip(marks,marks.dropFirst()).allSatisfy{$0.end<=$1.start})
                for m in marks {
                    precondition(lesson.harmony.at(m.start)?.symbol==m.symbol)
                    precondition(lesson.harmony.at(m.end)?.start != m.start)
                }
                print(file.lastPathComponent,marks.count,"accompaniment cues")
                if file.lastPathComponent=="花海-和声版.mid" {
                    let stamp=76.57+29.0/60
                    lesson.seek(stamp)
                    let first=Performance(lesson.stage,size:V2(1600,1000))
                    let active=lesson.targets.filter{!$0.left && $0.start<=stamp && $0.end>stamp}.sorted{$0.x<$1.x}
                    let next=lesson.targets.filter{!$0.left && $0.start>stamp}.prefix(3)
                    guard active.map(\.finger)==[1,3,5],first.labels.filter({!$0.2}).map({$0.1}).sorted()==["1","3","5"],
                          Set(next.map(\.finger)).count==3,
                          !first.limited,active.allSatisfy({abs((first.tips[$0.id]?.x ?? 100)-$0.x)<0.13})
                    else {print("Unexpected chord in lesson view",active.map(\.finger));exit(1)}
                    lesson.seek(stamp+0.55)
                    _=Performance(lesson.stage,size:V2(1600,1000))
                    lesson.seek(stamp)
                    let replay=Performance(lesson.stage,size:V2(1600,1000))
                    guard first.joints==replay.joints else {print("Seek changed hand pose");exit(1)}
                    print("Flower Sea chord 1-3-5, label, contact and seek passed")
                }
            }
            lesson.selectVersion(.line)
            precondition(lesson.harmony.marks.isEmpty)
            guard lesson.notes.allSatisfy({$0.track==score.melodyTrack}),lesson.cues.count==lesson.notes.count else {exit(1)}
            lesson.selectVersion(.playable)
            guard lesson.notes.map(\.id)==all else {print("Failed to restore hands");exit(1)}
            lesson.ready=true
            lesson.firstPhrase()
            guard lesson.segment != nil,lesson.mode == .wait,lesson.rate==0.5 else {print("Cannot practice opening");exit(1)}
            lesson.pause()
            print(file.lastPathComponent,"hands, melody, pedal and practice passed")
        }
        let file=root.appendingPathComponent("line.json")
        precondition(Notation.step(60)==35 && Notation.step(61)==36 && Notation.step(43)==25 && Notation.step(64)==37)
        let duo=Lesson(store:nil)
        duo.song=Study.together.score;duo.focus=[0];duo.ready=true;duo.rebuild()
        precondition(duo.proposed!.steps == [.left,.right,.together,.fewer,.memory])
        for step in [LessonRoute.Step.left,.right,.together,.fewer,.memory] {
            duo.rehearse(step)
            precondition(duo.route!.current==step && duo.part==step.part && duo.segment!.span.count==8)
            precondition(duo.targets.allSatisfy{step.part.accepts($0)})
            if step == .memory {precondition(duo.stage.opacity==0 && !duo.stage.hints && !duo.stage.rolls)}
            if step == .fewer {precondition(duo.stage.opacity==0 && !duo.stage.rolls && !duo.stage.numbers)}
        }
        duo.leaveRoute()
        precondition(duo.route==nil && !duo.loop && duo.part == .both)
        let descending=duo.practicePlan(duo.deskCues,at:8)!
        duo.rehearse(.right,using:descending)
        precondition(duo.segment?.span==8..<15 && duo.part == .right)
        duo.leaveRoute()
        print("Hands, guided reduction, independent recall and staff placement passed")
        // Same fingering after octave adaptation must not corroborate
        // two different recorded phrases. Neither may a rhythm mismatch.
        func repeats(_ pitches:[Int],octave:Int=0,delay:Double=0)->[Bool] {
            let notes=(pitches+pitches).enumerated().map{i,p -> Note in
                let time=0.3*Double(i)+(i==7 ? delay:0)
                let heard=p+(i<5 ? 0:octave)
                let evidence=PianoReading(source:.motif,heard:heard,check:false,repeated:true)
                return Note(id:i,track:0,pitch:p,velocity:70,start:time,end:time+0.11,release:time+0.11,reading:evidence)
            }
            var phrases=[Phrase(id:0,span:0..<5,time:0,preview:"",recommended:true),
                         Phrase(id:1,span:5..<10,time:1.5,preview:"",recommended:false)]
            Phrase.reinforce(&phrases,cues:Cue.group(notes))
            return phrases.map(\.reinforced)
        }
        let figure=[71,70,63,65,69]
        precondition(repeats(figure)==[true,true])
        precondition(repeats(figure,octave:12)==[false,false])
        precondition(repeats(figure,delay:0.11)==[false,false])
        precondition(repeats([60,62,60,62,60])==[false,false])
        print("Phrase checks reject octave folding, mismatched rhythms and trills")
        if FileManager.default.fileExists(atPath:file.path) {
            let rows=try JSONDecoder().decode([[Double]].self,from:Data(contentsOf:file))
            var score=Score.demo
            score.study=nil;score.isAudio=true;score.isolatedPiano=Data();score.duration=226.627
            score.tempos=[Tempo(beat:0,time:0,bpm:84.998)]
            score.notes=rows.enumerated().map{i,n in Note(id:i,track:0,pitch:Int(n[2]),velocity:Int(n[3]),start:n[0],end:n[1],release:n[1])}
            if (rows.first?.count ?? 0)>=9 {
                let test=Lesson(store:nil)
                var recorded=score
                recorded.skippedAttacks=0
                for i in rows.indices {
                    let pitch=Int(rows[i][7])
                    let source:PianoReading.Source=pitch != score.notes[i].pitch ? .compact:rows[i][8]==1 ? .agreement:.motif
                    recorded.notes[i].reading=PianoReading(source:source,heard:pitch,check:false,repeated:false)
                }
                test.load(recorded)
                precondition(test.version == .line && test.offersSelection && test.practiceList.first?.recommended==true)
                let picks=test.practiceList
                for (x,y) in zip(picks,picks.dropFirst()) {
                    precondition(test.adjacentPhrase(x.id,forward:true)==y.id && test.adjacentPhrase(y.id,forward:false)==x.id)
                }
                precondition(test.adjacentPhrase(picks.last!.id,forward:true)==nil)
                let selectedIDs=picks.flatMap{Array($0.span)}
                try JSONEncoder().encode(selectedIDs).write(to:root.appendingPathComponent("selected.json"))
                print("Repeated",picks.count,"phrases",selectedIDs.count,"notes")
                test.preferRepeated=false
                precondition(test.practiceList.count==test.phrases.count && test.practiceList.count>picks.count)
                precondition(test.compactCount>0)
                test.setRecordedRegister(true)
                precondition(test.notes.map(\.pitch)==rows.map{Int($0[7])})
                test.setRecordedRegister(false)
                precondition(test.notes.map(\.pitch)==score.notes.map(\.pitch))
                precondition(test.targets.count==rows.count && test.tuning.isEmpty)
                print("Register and back",test.compactCount,"shifts",test.phrases.count,"phrases")
            }
            let app=Lesson(store:nil)
            app.song=score;app.ready=true;app.focus=[0];app.firstPhrase()
            let index=app.segment!.phrase!
            precondition(app.keyboardHint(app.cues[app.segment!.span.lowerBound])=="S")
            let cue=app.cues[app.segment!.span].flatMap(\.notes)
            precondition(Score.fivePosition(cue)==0..<5 && cue.map(\.finger)==[1,3,2,1,5])
            precondition(app.phrases.flatMap{Array($0.span)}==Array(app.cues.indices))
            var ids=[Int]()
            for p in app.phrases {
                let span=Segment(span:p.span,phrase:p.id).bounds(app.cues,duration:score.duration)
                let ns=app.targets.filter{span.contains($0.start)}
                precondition(ns.count==p.span.count && ns.count<=8)
                ids+=ns.map(\.id)
            }
            precondition(ids==score.notes.map(\.id))
            for i in 0...(app.cues.count-5) {
                let fragment=app.cues[i..<(i+5)]
                if zip(fragment,cue).allSatisfy({c,n in c.pitches==[n.pitch] && abs((c.time-app.cues[i].time)-(n.start-cue[0].start))<0.11}) {
                    precondition(app.phrases.contains{$0.span.contains(i) && $0.span.contains(i+4)})
                }
            }
            for n in cue {
                app.mark=n.start;app.tick()
                precondition(app.waiting?.time==n.start)
                if n.id==cue[2].id {app.key(70,64);app.key(70,0)}
                app.key(n.pitch,80);app.key(n.pitch,0)
            }
            app.mark=app.upper;app.tick()
            precondition(app.report && app.results.wrong==1 && app.review.focus!.notes=="E4" && app.results.hits==5)
            precondition(app.review.points.map(\.number)==[1,2,3,4,5])
            app.practicePhrase(index+1,mode:.show)
            app.mark=app.upper;app.tick()
            precondition(app.mode == .wait && app.segment!.phrase==index+1 && app.time<app.cues[app.segment!.span.lowerBound].time)
            let high=app.cues[app.segment!.span.lowerBound]
            precondition(high.notes.first?.pitch==77 && app.oct==5 && app.keyboardHint(high)=="F")
            app.oct=4
            precondition(app.keyboardHint(high)=="X → F")
            app.oct+=1;precondition(app.keyboardHint(high)=="F")
            app.retry(.tempo)
            precondition(app.countIn==2)
            app.seek(58,leaveLoop:true)
            precondition(app.segment==nil && app.pedalPlan.events.count>200)
            app.exitSegment()
            precondition(app.segment==nil && !app.loop && !app.playing)
            app.firstPhrase();app.openDesk()
            precondition(app.proposed?.steps == [.slow,.pedal,.fewer,.memory])
            app.rehearse(.slow)
            for n in cue {app.mark=n.start;app.tick();app.key(n.pitch,80);app.key(n.pitch,0)}
            app.mark=app.upper;app.tick()
            precondition(app.report && app.route?.success==true && app.route?.next == .pedal)
            app.rehearse(.pedal)
            precondition(app.pedalMode == .manual && app.pedalPlan.events.count>=2)
            let steps=app.pedalPlan.events
            var footIndex=0
            func footEvents(_ stop:Double) {
                while footIndex<steps.count && steps[footIndex].time<stop {
                    let event=steps[footIndex]
                    app.mark=event.time;app.tick()
                    precondition(app.pedalTarget?.down==event.down)
                    app.pedalInput(shift:event.down)
                    footIndex+=1
                }
            }
            for n in cue {
                footEvents(n.start)
                app.mark=n.start;app.tick();app.key(n.pitch,80)
                footEvents(n.end);app.key(n.pitch,0)
            }
            footEvents(app.upper)
            app.mark=app.upper;app.tick()
            precondition(app.route?.success==true && app.pedalHits==steps.count && app.pedalMisses==0)
            app.rehearse(.pedal)
            app.mark=cue[0].start;app.tick();app.key(62,82);app.key(62,0)
            app.mark=steps[0].time;app.tick();app.pedalInput(shift:true)
            precondition(app.pedalMisses==1)
            app.leaveRoute()
            print("Real FLAC",rows.count,"notes,",app.phrases.count,"phrases, no omissions or duplicates. Anchor",index+1,"wrong key correction, next phrase, demo, count-in passed")
        }
    }
}
