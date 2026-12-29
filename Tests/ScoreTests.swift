import Foundation

/// Use the same event scheduler, pedal, sampler and output routine as the
/// instrument. Render only to memory, without opening a system audio device.
private actor EditionAudio {
    static let shared=EditionAudio()
    private let grand:Grand?
    private let bank:PianoBank
    init(bank:PianoBank = .salamander) {
        self.bank=bank
        grand=Grand.select(bank)
    }
    private var rendered=0
    private var minimum:Float=1
    func verify(_ notes:[Note],_ score:Score)throws {
        guard let grand,grand.bank==bank,let first=notes.first else {
            throw ImportError.bad("unavailable piano: "+bank.title)
        }
        let plan=PedalPlan.performance(notes,score:score,focus:score.initialTracks)
        let events=Grand.sequence(notes,plan:plan,from:first.start,within:first.start..<(first.start+1.5),
                                  timing:PhraseClock(notes,score:score))
        let frames=66150
        var l=[Float](repeating:0,count:frames),r=l
        grand.reset()
        ivoryRender(grand.piano,&l,&r,8192)
        guard grand.schedule(events,rate:1,automatic:true) else {throw ImportError.bad("scheduler refused score")}
        ivoryRender(grand.piano,&l,&r,Int32(frames))
        var peaks=[Float]()
        for channel in [l,r] {
            var peak:Float=0
            for sample in channel {
                guard sample.isFinite else {throw ImportError.bad("nonfinite piano output")}
                peak=max(peak,abs(sample))
            }
            guard peak>0.0001 else {throw ImportError.bad("silent piano channel")}
            peaks.append(peak)
        }
        minimum=min(minimum,peaks[0],peaks[1])
        rendered+=1
    }
    func report() {print("PASS",bank.title,"stereo PCM:",rendered,"openings at 44100 Hz, lowest channel peak",minimum)}
}

@main enum ScoreTests {
    static func main()async {
        setbuf(stdout,nil)
        do {try await verify()} catch {print("FAIL:",error);exit(1)}
    }
    static func check(_ ok:Bool,_ label:String)throws {
        if !ok {throw ImportError.bad(label)}
    }
    static func checkProject(_ root:URL)async throws {
        let band=root.appendingPathComponent("direct/Bridge.band",isDirectory:true)
        let listing=PerformanceLibrary(linked:[band]).search("Bridge",in:.personal)
        guard let item=listing.returnItem else {throw ImportError.bad("Missing direct project")}
        let score=try await item.read()
        try check(score.url==band && score.tracks.count==1 && score.notes.count==2 &&
                  score.notes.map(\.start)==[0,0.5] && score.notes.map(\.end)==[0.25,1.0] &&
                  score.notes.map(\.release)==[0.375,1.25] && score.pedalEvents.count==4,
                  "GarageBand regions, timing or pedal")
        let bytes=try Data(contentsOf:band.appendingPathComponent("Alternatives/000/ProjectData"))
        for prefix in [0,17,39,bytes.count-1] {
            let bad=try? GarageProject.decode(bytes.prefix(prefix),title:"",meter:"4/4",bpm:90)
            try check(bad==nil,"Accepted partial project")
        }
        let file=PracticeFiles.midi.deletingPathExtension().appendingPathExtension("band")
        if ProcessInfo.processInfo.environment["IVORY_BAND_COMPARE"]=="1" {
            let native=try GarageProject.read(file),export=try MIDIReader.read(PracticeFiles.midi)
            try check(native.url==file && native.tracks.count==export.tracks.count &&
                      native.notes.count==export.notes.count && native.tempos.count==export.tempos.count,"project structure")
            var worst=0.0
            for (a,b) in zip(native.notes,export.notes) {
                guard a.track==b.track && a.pitch==b.pitch && a.velocity==b.velocity else {
                    throw ImportError.bad("Unexpected track, pitch or velocity in local project")
                }
                worst=max(worst,abs(a.start-b.start),abs(a.end-b.end),abs(a.release-b.release))
            }
            try check(worst<0.0001,"GarageBand time drift \(worst)")
            let linked=PerformanceLibrary(linked:[file])
            guard let match=linked.search(native.title,in:.personal).returnItem else {throw ImportError.bad("Missing project in finder")}
            let opened=try await match.read()
            try check(opened.url==file && opened.initialTracks==[6,7] && !opened.isAudio,"project opened through MIDI fallback")
            print("PASS direct project",native.tracks.count,"tracks",native.notes.count,"notes",native.tempos.count,"tempos, max seconds",worst)
        }
        print("PASS multiple regions, variable tempo, partial project and pedal")
    }
    static func checkRawClock(_ root:URL)throws {
        let score=try MIDIReader.read(root.appendingPathComponent("clock-probe.mid"))
        try check(score.notes.count==2000 && score.tempos.count==2 && score.pedalEvents.count==4000,
                  "MIDI note, tempo or pedal event loss")
        var worst=0.0
        for (i,note) in score.notes.enumerated() {
            let origin=Double(127*min(i,1000))*0.5/480+Double(127*max(0,i-1000))*0.625/480
            let tick=(i<1000 ? 0.5:0.625)/480
            let down=score.pedalEvents[i*2],up=score.pedalEvents[i*2+1]
            try check(note.velocity==(i%2==0 ? 45:127) && down.down && !up.down,"raw touch or pedal state changed")
            worst=max(worst,abs(note.start-origin),abs(note.end-origin-61*tick),
                      abs(note.release-origin-127*tick),abs(down.time-origin),abs(up.time-origin-127*tick))
        }
        try check(worst<0.000001,"MIDI timing drift across successive events")
        print("PASS 2000 attacks across a tempo change, full velocity and 4000 pedal transitions, max seconds",worst)
    }
    static func lookupTests(_ root:URL,_ one:Data)async throws {
        let encoded=MutopiaSearch.url("巴赫 波兰舞曲",offset:10)?.absoluteString ?? ""
        try check(encoded.contains("searchingfor=Polonaise") && encoded.contains("Composer=BachJS") &&
                  encoded.contains("Instrument=Piano&solo=1") && encoded.hasSuffix("startat=10"),"native keyword lookup")
        try check(MutopiaSearch.url(String(repeating:"A",count:121),offset:0)==nil,"oversize query")
        let row="""
        <table class="table-bordered result-table">
        <tr><td>Polonaise in F major</td><td>by J. S. Bach (1685–1750)</td><td>BWV Anh. 117a</td><td>&nbsp;</td></tr>
        <tr><td>for Piano</td><td></td><td></td><td></td></tr>
        <tr><td>Bach-Gesellschaft Ausgabe 1851-1899 Band 43 (1894)</td>
        <td><a href="../legal.html#publicdomain">Public Domain</a></td>
        <td><a href="piece-info.cgi?id=1013">details</a></td><td></td></tr>
        <tr><td></td><td><a href="https://www.mutopiaproject.org/ftp/BachJS/BWV117a/BWV-117a/BWV-117a.mid">MIDI</a></td></tr>
        </table>
        """
        let next="<a href=\"make-table.cgi?startat=10&searchingfor=Polonaise\">Next 10</a>"
        let page=try MutopiaSearch.parse(Data((row+row+next).utf8),offset:0)
        guard page.results.count==1,page.next==10,let pick=page.results.first,pick.id=="mutopia/1013",pick.isMIDI else {
            throw ImportError.bad("public edition parser")
        }
        for (before,after) in [("Public Domain","CC BY-NC"),("1894","2025"),("1750","2007"),("for Piano","for Piano, Violin"),
                               ("www.mutopiaproject.org","example.invalid"),("/BWV117a/","/../"),("117a.mid","117a.xml"),
                               ("piece-info.cgi?id=1013","piece-info.cgi?id=202")] {
            let rejected=try MutopiaSearch.parse(Data(row.replacingOccurrences(of:before,with:after).utf8),offset:0)
            try check(rejected.results.isEmpty,"unverified remote listing accepted: "+after)
        }
        let shelf=ScoreShelf(directory:root.appendingPathComponent("online-fixture-"+UUID().uuidString))
        let empty=PerformanceLibrary(shelf:shelf)
        let joined=empty.search("波兰舞曲",in:.classic,online:page.results+page.results)
        try check(joined.groups.filter{$0.first.id=="hosted/"+pick.id}.count==1 && joined.returnItem?.needsDownload==true,
                  "new listing missing or duplicated")
        let invalid=try? await pick.fetch(in:shelf){_ in Data("no MIDI here".utf8)}
        try check(invalid==nil && shelf.discovered().isEmpty,"invalid live file listed")
        _=try await pick.fetch(in:shelf){_ in one}
        let fresh=PerformanceLibrary(shelf:shelf)
        let result=fresh.search("巴赫 波兰舞曲",in:.classic,downloadedOnly:true)
        try check(result.groups.count==1 && result.returnItem?.downloaded==shelf.file(pick),"live edition disappeared after rescan")
        let reopened=try await pick.fetch(in:shelf){_ in throw URLError(.notConnectedToInternet)}
        try check(reopened.notes.count==1 && fresh.search("BWV Anh 117a",in:.personal).returnItem?.downloaded != nil,
                  "live edition offline title search")
        try (one+Data([0])).write(to:shelf.file(pick))
        try check(shelf.discovered().isEmpty,"damaged live edition still present")
        print("PASS search: native query, pages, edition and origin checks, merge, offline discovery and corruption")
    }
    static func verifyLiveLookup(_ root:URL)async throws {
        let shelf=ScoreShelf(directory:root.appendingPathComponent("live-editions"))
        let page=try await MutopiaSearch.lookup("波兰舞曲")
        guard let remote=page.results.first(where:{$0.id=="mutopia/1013"}),remote.listing != nil else {
            throw ImportError.bad("missing Bach-Gesellschaft 1894 online listing")
        }
        let current=PerformanceLibrary(shelf:shelf)
        let matches=current.search("波兰舞曲",in:.classic,online:page.results)
        guard let pick=matches.groups.first(where:{$0.first.id=="hosted/"+remote.id}) else {
            throw ImportError.bad("live search did not join local catalog")
        }
        let score=try await pick.first.read()
        let offline=PerformanceLibrary(shelf:shelf).search("巴赫 波兰舞曲",in:.classic,downloadedOnly:true)
        let second=try await remote.fetch(in:shelf){_ in throw URLError(.notConnectedToInternet)}
        let notes=Fingering.arrange(second,tracks:second.initialTracks,version:.playable)
        try check(offline.returnItem?.downloaded==shelf.file(remote) && score.notes.count==second.notes.count &&
                  notes.contains(where:{$0.left}) && notes.contains(where:{!$0.left}),"live public piece could not play offline")
        try await EditionAudio.shared.verify(notes,second)
        print("PASS live lookup",page.results.count,"public listings,",remote.id,"downloaded, indexed and playable offline")
    }
    static func offline(_ root:URL,_ one:Data)async throws {
        let fm=FileManager.default
        let shelf=ScoreShelf(directory:root.appendingPathComponent("offline-"+UUID().uuidString))
        let blocked:(URL)async throws->Data={_ in throw URLError(.notConnectedToInternet)}
        let mock=HostedScore(id:"mutopia/0000",title:"试奏",composer:"测试",searchable:"test",
                             url:URL(string:"https://example.invalid/one.mid")!,checksum:HostedScore.digest(one))
        let file=shelf.file(mock)
        for bytes in [Data(),Data("<html>missing</html>".utf8),Data(repeating:0,count:mock.limit+1)] {
            do {
                _=try await mock.fetch(in:shelf){_ in bytes}
                throw ImportError.bad("invalid online MIDI opened")
            } catch ImportError.bad(let reason) {try check(reason != "invalid online MIDI opened","incorrectly accepted bad bytes")}
            try check(!fm.fileExists(atPath:file.path),"invalid MIDI persisted")
        }
        let cancelled=Task {
            try await mock.fetch(in:shelf){_ in
                withUnsafeCurrentTask{$0?.cancel()}
                return one
            }
        }
        do {
            _=try await cancelled.value
            throw ImportError.bad("download cancelled too late")
        } catch is CancellationError {}
        try check(!fm.fileExists(atPath:file.path),"cancelled download persisted")
        let initial=try await mock.fetch(in:shelf){url in
            try check(url==mock.url,"wrong network target")
            return one
        }
        let reopened=try await mock.fetch(in:shelf,request:blocked)
        try check(initial.notes.count==1 && reopened.notes.count==1 && shelf.stored(mock)==one,"MIDI offline")
        try Data([0,1,2]).write(to:file)
        do {
            _=try await mock.fetch(in:shelf,request:blocked)
            throw ImportError.bad("stale file accepted")
        } catch let e as URLError {try check(e.code == .notConnectedToInternet,"unexpected retry error")}
        _=try await mock.fetch(in:shelf){_ in one}
        try check(shelf.stored(mock)==one,"MIDI repair")
        let xml=HostedScore.all.first!
        let fixture=try Data(contentsOf:root.appendingPathComponent("fixture.musicxml"))
        let before=PerformanceLibrary(shelf:shelf).search("Bach Prelude BWV 846 ASAP",in:.personal)
        try check(before.returnItem?.needsDownload==true && before.returnItem?.estimated==false,"online item missing")
        let invalid=try? await xml.fetch(in:shelf){_ in Data("<html/>".utf8)}
        try check(invalid==nil && !fm.fileExists(atPath:shelf.file(xml).path),"invalid XML persisted")
        _=try await xml.fetch(in:shelf){_ in fixture}
        let loaded=try await xml.fetch(in:shelf,request:blocked)
        let offline=PerformanceLibrary(shelf:shelf).search("",in:.classic,downloadedOnly:true)
        try check(loaded.printed?.catalogPath==xml.id && loaded.notes.count==12,"XML offline")
        try check(offline.groups.count==1 && offline.returnItem?.downloaded==shelf.file(xml) &&
                  offline.returnItem?.needsDownload==false,"offline filter or indicator")
        try (fixture+Data(" ".utf8)).write(to:shelf.file(xml))
        try check(shelf.available().isEmpty && shelf.stored(xml)==nil,"modified XML marked available")
        let link=ScoreShelf(directory:root.appendingPathComponent("link-"+UUID().uuidString))
        try fm.createSymbolicLink(at:link.directory,withDestinationURL:shelf.directory)
        let usable=try await mock.fetch(in:link){_ in one}
        try check(usable.openingNote != nil && usable.notes.count==1 && link.stored(mock)==nil,"unsafe destination")
        print("PASS offline: first retrieval, cancellation, rejection, repair, checksums, XML selection and unsafe path")
    }
    static func verifyEditions(_ items:[HostedScore],in shelf:ScoreShelf)async throws {
        // Keep requests to the public archive small and bounded. No test
        // fixture, score or receipt is written to the user's personal shelf.
        let failures=await withTaskGroup(of:[String].self,returning:[String].self){ group in
            for start in 0..<2 {
                group.addTask {
                    var failed=[String]()
                    for i in stride(from:start,to:items.count,by:2) {
                        let item=items[i]
                        do {
                            let s=try await item.fetch(in:shelf)
                            let warm=try await item.fetch(in:shelf){_ in throw URLError(.notConnectedToInternet)}
                            try check(!s.isAudio && s.openingNote==nil && s.notes.count==warm.notes.count &&
                                      s.duration==warm.duration,"first and offline reads differ")
                            let notes=Fingering.arrange(warm,tracks:warm.initialTracks,version:.playable)
                            try check(notes.contains(where:{$0.left}) && notes.contains(where:{!$0.left}),"two hands")
                            try await EditionAudio.shared.verify(notes,warm)
                            print("Verified",item.id,item.title,notes.count)
                        } catch {
                            failed.append(item.id)
                            print("Rejected",item.id,error.localizedDescription)
                        }
                        try? await Task.sleep(nanoseconds:300_000_000)
                    }
                    return failed
                }
            }
            var result=[String]()
            for await failed in group {result+=failed}
            return result
        }
        try check(failures.isEmpty,"editions: "+failures.sorted().joined(separator:", "))
        let local=PerformanceLibrary(shelf:shelf).search("",in:.classic,downloadedOnly:true)
        let available=local.groups.flatMap{[$0.first]+$0.others}
        try check(available.count==items.count && available.allSatisfy{!$0.needsDownload},"downloads after rescan")
        guard let sample=local.returnItem else {throw ImportError.bad("no cached result")}
        let playback=try await sample.read()
        try check(!playback.isAudio && !playback.notes.isEmpty,"offline search result to player")
        print("PASS editions",items.count,"downloaded, verified, decoded, assigned to both hands and reopened offline")
    }
    static func verify()async throws {
        let bundled=PerformanceLibrary(shelf:.shared).search("",in:.classic,downloadedOnly:true)
        let offlineEditions=bundled.groups.flatMap{[$0.first]+$0.others}.filter(\.bundled)
        try check(offlineEditions.count==168 && offlineEditions.allSatisfy{!$0.needsDownload && $0.practiceEntry},"offline edition count")
        for item in HostedScore.mutopia {
            let score=try await item.fetch(in:.shared){_ in throw ImportError.bad("unexpected network")}
            try check(!score.notes.isEmpty && score.duration>0 && score.initialTracks.count>0,"cannot play "+item.id)
        }
        print("PASS 168 offline editions decoded, network forbidden")
        let root=URL(fileURLWithPath:CommandLine.arguments[1])
        try await checkProject(root)
        let cloud=root.appendingPathComponent("CloudFixture",isDirectory:true)
        try FileManager.default.createDirectory(at:cloud,withIntermediateDirectories:true)
        let drive=cloud.appendingPathComponent("POP909.zip")
        try Data(contentsOf:root.appendingPathComponent("POP909-fixture.zip")).write(to:drive)
        let incoming=LinkedScores.personalCloud(in:cloud)
        let pending=PerformanceLibrary(roots:incoming,isRemote:{_ in true})
        try check(pending.cloudArchives.count==1 && pending.pop.isEmpty,"silent download on search")
        var requests=0
        try await pending.prepareCollection("063"){ url in
            guard url.path==drive.path else {throw ImportError.bad("Wrong personal archive")}
            requests+=1
        }
        let ready=PerformanceLibrary(roots:incoming)
        try check(requests==1 && ready.search("#063",in:.pop).returnItem?.id.hasSuffix("pop/063")==true &&
                  ready.search("#791",in:.pop).returnItem==nil,"wrong practice after cloud sync")
        let exact=PerformanceLibrary(linked:[root.appendingPathComponent("fixture.mxl")])
        try check(exact.local.count==1 && exact.search("fixture",in:.personal).returnItem != nil,"single sheet link")
        print("PASS personal cloud mock, no download on search, exact match after sync, direct file link")
        let archiveLibrary=PerformanceLibrary(linked:[root.appendingPathComponent("library.zip")])
        let stream=archiveLibrary.search("双手试奏",in:.personal)
        let path=archiveLibrary.search("山路",in:.personal)
        try check(archiveLibrary.local.count==3 && stream.groups.count==1 && stream.groups[0].others.count==1 &&
                  path.returnItem?.practiceEntry==true,"named score ZIP or unsafe path")
        let streamNotes=try await stream.returnItem?.read()
        let pathNotes=try await path.returnItem?.read()
        try check(streamNotes?.notes.count==12 && pathNotes?.notes.count==1,"read MIDI/XML directly inside archive")
        let testShelf=ScoreShelf(directory:root.appendingPathComponent("edition-review"))
        try check(PerformanceLibrary.Scope.allCases.filter(\.needsRecordings)==[.all,.songs],"audio scan scope")
        let index=await PerformanceLibrary.initialIndex(pack:nil,lessons:root.appendingPathComponent("empty"))
        try check(index.search("坦诉",in:.personal).returnItem?.id=="hosted/mutopia/202" &&
                  index.recordings.isEmpty,"downloadable catalog available before the audio scan")
        for ext in ["musicxml","mxl"] {
            let s=try MusicXML.read(root.appendingPathComponent("fixture."+ext))
            print(ext,s.title,s.notes.count,s.initialTracks,s.printed!.bars,s.pedalEvents.count)
            try check(s.title=="溪流" && s.notes.count==12 && s.initialTracks==[1,2],"piano only")
            try check(s.printed?.bars==[0,2,3,5] && s.pedalEvents.count==8 && s.meter=="2/4","tempo and pedal")
            try check(s.notes.first{$0.pitch==64}?.end==2.5 && s.printed?.fingers.count==2,"tie and fingering")
            let both=Fingering.arrange(s,tracks:s.initialTracks,version:.original)
            let line=Fingering.arrange(s,tracks:s.initialTracks,version:.line)
            try check(both.count==10 && both.first{$0.pitch==67}?.left==true && both.first{$0.pitch==61}?.finger==2,"printed hands")
            try check(line.map(\.pitch)==[65,64,62,65,64,62],"upper melody without vocals or lower staff")
            let phrases=Phrase.notated(Cue.group(both),bars:s.printed!.bars)
            try check(phrases.map{$0.span.count}==[2,1,2,1],"correct measure boundaries")
        }
        for data in [Data("PK".utf8),Data("<wrong/>".utf8),Data("<!DOCTYPE a [<!ENTITY t 'x'>]><a/>".utf8)] {
            let score=try? MusicXML.decode(data,title:"invalid")
            try check(score==nil,"invalid input")
        }
        let timewise="""
        <score-timewise version="4.0"><part-list><score-part id="P"><part-name>Piano</part-name></score-part></part-list>
        <measure number="1"><part id="P"><attributes><divisions>2</divisions><transpose><chromatic>-2</chromatic></transpose></attributes>
        <barline location="left"><repeat direction="forward"/></barline><sound tempo="60"/>
        <note><pitch><step>D</step><octave>4</octave></pitch><duration>2</duration></note></part></measure>
        <measure number="2"><part id="P"><barline location="left"><ending number="1" type="start"/></barline>
        <note><pitch><step>E</step><octave>4</octave></pitch><duration>2</duration></note>
        <barline><ending number="1" type="stop"/><repeat direction="backward"/></barline></part></measure>
        <measure number="3"><part id="P"><barline location="left"><ending number="2" type="start"/></barline>
        <attributes><divisions>4</divisions></attributes><forward><duration>2</duration></forward>
        <note><pitch><step>G</step><octave>4</octave></pitch><duration>2</duration></note>
        <barline><ending number="2" type="stop"/></barline></part></measure></score-timewise>
        """
        let ending=try MusicXML.decode(Data(timewise.utf8),title:"endings")
        try check(ending.notes.map(\.pitch)==[60,62,60,65] && ending.notes.map(\.start)==[0,1,2,3.5],"timewise and two endings")
        print("Hosted titles",HostedScore.all.count,HostedScore.find("巴赫 846").map(\.title))
        try check(HostedScore.all.count==235 && HostedScore.find("Bach Prelude BWV 846 ASAP").count==1,"index")
        try check(Set(HostedScore.catalog.map{testShelf.file($0).lastPathComponent.lowercased()}).count==HostedScore.catalog.count,
                  "cache filename collision")
        try check(PopScore.all.count==909 && Set(PopScore.all.map(\.id)).count==909,"catalog completeness")
        for (query,id) in [("不能说的秘密","063"),("#63","063"),("194","194"),("周杰倫 最長的電影","194"),
                           ("晴天","516"),("花海 周杰伦","751"),("pu gong ying de yue ding","761"),("pgydyd","761"),
                           ("李健 贝加尔湖畔","791"),("jay chou huahai","751"),
                           ("POP909花海","751"),("pop909 #761","761"),("POP909516","516")] {
            try check(PopScore.find(query).items.first?.id==id,"wrong POP909 match "+query)
        }
        try check(PopScore.find("City of Stars").items.isEmpty && PopScore.find("可惜没如果").items.isEmpty,"unsupported matches")
        try check(HostedScore.query("蒲公英的约定-校订版")=="蒲公英的约定","edition")
        try check(PianoEdition.split("小曲-和声版").title=="小曲" && PianoEdition.split("小曲-和声版-前奏").edition==nil,"strip only known final suffixes")
        var sample=Score.demo
        sample.title="练习 · POP909 123 · 双手版"
        try check(sample.displayTitle=="练习" && sample.practiceDetail.contains("左右手"),"plain title, musical cue")
        sample.title="练习-校订版"
        sample.coverMIDI=Data()
        try check(sample.displayTitle=="练习" && sample.practiceDetail.contains("修订") && sample.title=="练习-校订版","keep saved edition identity")
        let line=sample.notes
        try check(EditionQuality.extraAttack(line,over:Array(line.dropFirst()))==line.first?.start,"identify one extra attack")
        var different=Array(line.dropFirst())
        different[0].start+=0.2
        try check(EditionQuality.extraAttack(line,over:different)==nil,"do not label a different rhythm as one added note")
        let collection=root.appendingPathComponent("catalog-\(UUID().uuidString)")
        let folder=collection.appendingPathComponent("POP909/063")
        let fm=FileManager.default
        try fm.createDirectory(at:folder,withIntermediateDirectories:true)
        for file in ["063.mid","751.mid","063-copy.mid"] {try Data().write(to:folder.appendingPathComponent(file))}
        try Data().write(to:collection.appendingPathComponent("194.MID"))
        try fm.createSymbolicLink(at:collection.appendingPathComponent("791.mid"),withDestinationURL:folder.appendingPathComponent("063.mid"))
        try check(PopScore.files(in:collection).keys.sorted()==["063","194"],"local collection mapping")
        try check(PopScore.files(in:URL(fileURLWithPath:"SheetMusic/POP909")).count>=3 || !fm.fileExists(atPath:"SheetMusic/POP909/751.mid"),"flat collection")
        let one=try Data(contentsOf:root.appendingPathComponent("single.mid"))
        try checkRawClock(root)
        try await offline(root,one)
        try await lookupTests(root,one)
        try one.write(to:folder.appendingPathComponent("063.mid"))
        let active=PerformanceLibrary(roots:[collection])
        try check(active.pop.count==1 && active.search("#063",in:.pop).groups.count==1,"readable numbered file")
        let current=try await active.search("#063",in:.pop).groups[0].first.read()
        try check(current.notes.count==1 && current.title.hasSuffix("063"),"numbered file to score")
        let absent=active.search("最长的电影",in:.all)
        try check(absent.groups.isEmpty && absent.missing?.id=="194","metadata is not a playable score")
        let packURL=root.appendingPathComponent("POP909-fixture.zip")
        let packed=PerformanceLibrary(linked:[packURL])
        try check(packed.pop.count==2 && packed.search("周杰伦",in:.pop).groups.count==2,"zip membership")
        let downloads=root.appendingPathComponent("named-collections-"+UUID().uuidString)
        let nested=downloads.appendingPathComponent("POP909-Dataset-main/POP909/751")
        try fm.createDirectory(at:nested,withIntermediateDirectories:true)
        let direct=nested.appendingPathComponent("751.mid")
        try one.write(to:direct)
        try fm.copyItem(at:packURL,to:downloads.appendingPathComponent("POP909-Dataset-master.zip"))
        try fm.createSymbolicLink(at:downloads.appendingPathComponent("POP909.zip"),withDestinationURL:packURL)
        try one.write(to:downloads.appendingPathComponent("791.mid"))
        let detected=LinkedScores.packages(in:downloads)
        let resolved=PerformanceLibrary(roots:detected)
        try check(detected.count==2 && resolved.pop.count==3 && resolved.search("POP909#791",in:.personal).returnItem==nil,
                  "recognize only named packages in Downloads")
        let parent=PerformanceLibrary(linked:[downloads])
        try check(parent.pop.count==4 && parent.search("POP909 751",in:.all).returnItem?.isPop==true,
                  "linked parent with nested package and loose files")
        try check(PerformanceLibrary(linked:[direct]).search("hh",in:.pop).groups.contains{$0.first.title=="花海"},
                  "link one selected MIDI file")
        let exported=downloads.appendingPathComponent("POP909_001_001.mid")
        try one.write(to:exported)
        try one.write(to:downloads.appendingPathComponent("POP909_063_791.mid"))
        try fm.createSymbolicLink(at:downloads.appendingPathComponent("POP909_791_791.mid"),withDestinationURL:direct)
        let flat=LinkedScores.exportedMIDIs(in:downloads)
        try check(flat==[exported] && PopScore.midiID("POP909_063_791.mid")==nil &&
                  PopScore.midiID("pop909_909_909.MIDI")=="909" && PopScore.midiID("POP909_910_910.mid")==nil &&
                  PopScore.midiID("POP909_001_001-v2.mid")==nil,"ignore ambiguous, unrelated or symlinked exports")
        for source in [PerformanceLibrary(roots:flat),PerformanceLibrary(linked:[exported]),
                       PerformanceLibrary(linked:[downloads]),PerformanceLibrary(linked:[root.appendingPathComponent("exported.zip")]),
                       PerformanceLibrary(personalPack:root.appendingPathComponent("merged.zip"))] {
            guard let hit=source.search("123我爱你",in:.pop).returnItem,
                  hit.id==source.search("#001",in:.pop).returnItem?.id,
                  hit.id==source.search(exported.lastPathComponent,in:.pop).returnItem?.id,
                  hit.id.hasSuffix("pop/001"),try await hit.read().notes.count==1 else {
                throw ImportError.bad("Exported MIDI lookup or decode failed")
            }
        }
        print("PASS individual, linked, downloaded, archived and embedded double-ID MIDI")
        let opened=try await packed.search("最長的電影",in:.all).groups[0].first.read()
        try check(opened.notes.count==1 && opened.title.hasSuffix("194") && opened.url==nil,"archive read without extraction")
        let jay=packed.search("周杰伦",in:.pop)
        try check(jay.catalogOnly.count==21 && !jay.catalogOnly.contains(where:{["063","194"].contains($0.id)}),"separate artist matches without files")
        try check(packed.search("",in:.pop).catalogOnly.count==907 && packed.search("",in:.all).catalogOnly.isEmpty,"catalog scope only")
        try one.write(to:collection.appendingPathComponent("889.mid"))
        let partial=PerformanceLibrary(roots:[collection]).search("默",in:.pop)
        try check(partial.groups.first?.first.title=="黑色幽默" && partial.missing?.id=="890" && partial.returnItem==nil,"never play a substring for a missing title")
        let legacy=LinkedScores.locations(Data(),legacy:collection.path)
        let saved=try LinkedScores.encode(legacy+[packURL,collection,packURL])
        let linked=LinkedScores.locations(saved,legacy:collection.path)
        let joined=PerformanceLibrary(linked:linked)
        try check(linked.map(\.path)==[collection.path,packURL.path] && joined.pop.count==3,"retain legacy link, add ZIP, deduplicate")
        try check(joined.search("#889",in:.pop).returnItem?.title=="黑色幽默" &&
                  joined.search("#194",in:.pop).returnItem?.title=="最长的电影","cross-library lookup")
        let remaining=try LinkedScores.encode(linked.filter{$0.path != packURL.path})
        let single=PerformanceLibrary(linked:LinkedScores.locations(remaining,legacy:collection.path))
        try check(single.pop.count==2 && single.search("#194",in:.pop).returnItem==nil,"unlink only ZIP")
        let cleared=try LinkedScores.encode([])
        try check(LinkedScores.locations(cleared,legacy:collection.path).isEmpty,"cannot restore removed source")
        print("Two linked libraries, legacy folder, duplicate and removal passed")
        let full=PerformanceLibrary(linked:[root.appendingPathComponent("catalog-test.zip")])
        try check(full.pop.count==909 && full.search("",in:.pop).catalogOnly.isEmpty,"full synthetic archive")
        let inside=PerformanceLibrary(personalPack:root.appendingPathComponent("Ivory-Personal-POP909.zip"))
        try check(inside.embeddedCount==909 && inside.pop.count==909 && full.embeddedCount==0,"offline pack count")
        let privateBank=root.appendingPathComponent("Ivory-Personal-POP909.zip")
        let auto=PerformanceLibrary(roots:[exported,packURL,collection],personalPack:privateBank,supportsReduction:false)
        let historyPack=PerformanceLibrary(personalPack:privateBank,supportsReduction:true)
        try check(historyPack.item(withID:"hands/pop/001")?.reduceTracks==true &&
                  auto.item(withID:"hands/pop/001")==nil,"do not substitute another edition")
        guard let saved=historyPack.item(withID:"pop/001"), !saved.reduceTracks,
              try await saved.read().tracks.first?.sourceName=="Piano QA 001" else {
            throw ImportError.bad("Reopen a packed edition by ID")
        }
        for id in ["001","063","194"] {
            guard let choice=auto.search("#"+id,in:.pop).returnItem,
                  try await choice.read().tracks.first?.sourceName=="Piano QA "+id else {
                throw ImportError.bad("An automatic source shadowed the personal bank")
            }
        }
        let preferred=PerformanceLibrary(linked:[exported],personalPack:privateBank,supportsReduction:false)
        guard let manual=preferred.search("#001",in:.pop).returnItem,
              try await manual.read().url?.standardizedFileURL==exported.standardizedFileURL else {
            throw ImportError.bad("An explicit choice should still override the private bank")
        }
        let filtered=PerformanceLibrary(personalPack:root.appendingPathComponent("filtered.zip"))
        try check(filtered.embeddedCount==2 && filtered.search("#791",in:.pop).returnItem==nil,"unsafe paths in pack")
        for item in PopScore.all {
            let byTitle=full.search(item.title,in:.pop)
            let byID=full.search("#"+item.id,in:.pop)
            guard let pick=byTitle.returnItem,pick.id==byID.returnItem?.id,pick.title==item.title,!pick.needsAnalysis else {
                throw ImportError.bad("wrong first result for "+item.id)
            }
            let decoded=try await pick.read()
            try check(decoded.tracks.first?.sourceName=="Piano QA "+item.id && decoded.notes.count==1,"wrong synthetic ZIP member "+item.id)
            guard let offline=inside.search(item.title,in:.pop).returnItem,offline.practiceEntry,
                  offline.id==inside.search("#"+item.id,in:.pop).returnItem?.id,
                  try await offline.read().tracks.first?.sourceName=="Piano QA "+item.id else {
                throw ImportError.bad("Wrong offline selection "+item.id)
            }
        }
        print("PASS 909 synthetic personal pack members opened offline by title and number")
        // For a private build, open only the signed app's bank. No sibling folders or
        // user-linked libraries should be able to mask a missing or unreadable MIDI.
        let personal=URL(fileURLWithPath:"Ivory.app/Contents/Resources/Ivory-Personal-POP909.zip")
        if fm.fileExists(atPath:personal.path) {
            let fast=await PerformanceLibrary.initialIndex(pack:personal,lessons:URL(fileURLWithPath:"Lessons"))
            try check(fast.embeddedCount>0 && fast.search("#"+String(fast.pop[0].id.suffix(3)),in:.pop).returnItem?.practiceEntry==true,
                      "first results usable before external scan")
            print("PASS first results before library scan",fast.embeddedCount,fast.local.count)
            let detached=PerformanceLibrary(personalPack:personal,supportsReduction:false)
            try check(detached.embeddedCount>0 && detached.pop.count==detached.embeddedCount &&
                      detached.local.isEmpty,"private bank without linked libraries")
            var decodedNotes=0
            for piece in detached.pop {
                guard let result=detached.search("#"+String(piece.id.suffix(3)),in:.pop).returnItem,
                      result.id==piece.id,result.id==detached.search(piece.title,in:.pop).returnItem?.id,
                      result.practiceEntry,!result.needsAnalysis else {
                    throw ImportError.bad("Private bank lookup failed for "+piece.id)
                }
                let music=try await result.read()
                try check(!music.notes.isEmpty,"private bank playback for "+piece.id)
                decodedNotes+=music.notes.count
                if detached.embeddedCount<=12 {
                    print("Local MIDI",piece.id,music.notes.count,"notes",music.pedalEvents.count,"pedal changes",
                          music.tempos.count,"tempos",String(format:"%.6f",music.notes.map(\.end).max()!),"last key up")
                }
            }
            print("PASS",detached.embeddedCount,"private app scores opened with no linked folders",decodedNotes,"notes")
        }
        for scope in [PerformanceLibrary.Scope.all,.personal,.pop] {
            try check(full.search("默",in:scope).returnItem?.title=="默","prefer full title to 黑色幽默")
        }
        print("Single-note ZIP test: 909 exact titles, IDs and decoded track identifiers")
        let twoHands=PerformanceLibrary(roots:[root.appendingPathComponent("quality")],supportsReduction:false)
        let independent=PerformanceLibrary(files:HostedScore.nearby(nil,recent:[],lessons:root.appendingPathComponent("quality")))
        try check(independent.search("123我爱你",in:.personal).returnItem?.subtitle.contains("和声版")==true,
                  "reject a short excerpt even without a local reference")
        let builtIn=EditionAudio(bank:.studio)
        for scope in [PerformanceLibrary.Scope.all,.personal,.pop] {
            let result=twoHands.search("123我爱你",in:scope)
            guard result.groups.count==1,let best=result.returnItem,best.quality?.complete==true,
                  best.subtitle.contains("和声版"),best.practiceEntry else {throw ImportError.bad("full edition must outrank excerpt")}
            let played=try await best.read()
            try check(played.notes.count==32 && played.initialTracks.count==2,"selected edition is playable")
            if scope == .pop {
                try await builtIn.verify(played.notes,played)
                await builtIn.report()
            }
            if scope != .pop {
                try check(result.groups[0].others.last?.subtitle.contains("校订版")==true,"truncated edition remains available")
            }
        }
        let offlineClassics=ScoreShelf(includesRecital:true,directory:testShelf.directory)
        let classics=PerformanceLibrary(shelf:offlineClassics)
        let preludes=classics.search("肖邦 28 4",in:.classic).groups.filter{$0.first.subtitle.contains("Op. 28 No. 4")}
        try check(preludes.count==1 && preludes.first?.others.count==1,"collapse different printings of one prelude")
        let bach=classics.search("巴赫 848",in:.classic).groups
        try check(bach.count==2 && bach.contains{$0.others.count>0},"keep fugues separate from preludes")
        let sonatas=classics.search("悲怆奏鸣曲",in:.classic).groups
        try check(sonatas.count==3 && sonatas.allSatisfy{$0.first.bundled && $0.others.contains{$0.id.contains("Sonatas/8-")}},
                  "find alternate names without combining movements")
        let homeMovement=root.appendingPathComponent("贝多芬 - 悲怆奏鸣曲 · 第二乐章.mid")
        try one.write(to:homeMovement)
        let catalog=PerformanceLibrary(files:[homeMovement],shelf:offlineClassics)
        let second=catalog.search("悲怆 第二乐章",in:.personal).groups
        try check(second.count==1 && second.first?.first.id=="hosted/mutopia/295" &&
                  second.first?.others.contains(where:{$0.id==homeMovement.path})==true,
                  "local exercise fragment replaced the full offline second movement")
        try check(HostedScore.localWork("即兴曲 · 第 1 首")==nil && HostedScore.localWork("悲怆奏鸣曲")==nil,
                  "incomplete classical title assigned to a movement")
        let editions=["花海-和声版.mid","花海-校订版.mid","花海-演奏版.mid"].map{root.appendingPathComponent($0)}
        for url in editions {try one.write(to:url)}
        let lookup=PerformanceLibrary(files:editions+[editions[0]])
        let combined=PerformanceLibrary(files:editions,linked:[direct],supportsReduction:false)
        for term in ["花海","huahai","周杰伦 花海","751","#751","POP909花海","POP909 #751"] {
            let result=combined.search(term,in:.personal)
            try check(result.returnItem?.isPop==true && result.returnItem?.title=="花海" &&
                      result.returnItem?.needsAnalysis==false,"direct practice from score search: "+term)
        }
        try check(combined.search("花海",in:.personal).groups.first?.others.contains(where:{$0.subtitle.contains("校订版")})==true &&
                  combined.search("花海",in:.all).returnItem?.id==combined.search("花海",in:.personal).returnItem?.id,
                  "keep alternate editions without trusting the filename")
        try check(lookup.search("POP909 751",in:.personal).returnItem==nil &&
                  lookup.search("#751",in:.personal).otherScore != nil,"explicit catalog ID cannot pick a different source")
        let alternate=lookup.search("#751",in:.pop)
        try check(alternate.groups.isEmpty && alternate.returnItem==nil && alternate.otherScore?.subtitle.contains("校订版")==true,"explicit local edition for missing POP909")
        try check(lookup.search("晴天",in:.pop).otherScore==nil,"no unrelated replacement")
        let guess=root.appendingPathComponent("晴天-演奏版.mid")
        try Data(contentsOf:root.appendingPathComponent("single-cover.mid")).write(to:guess)
        try check(PerformanceLibrary(files:[guess]).search("晴天",in:.pop).otherScore==nil,"never substitute estimated notes for a score")
        for query in ["花海","751","huahai","周杰倫"] {
            let list=lookup.search(query,in:.all).groups
            try check(list.count==1 && list[0].first.subtitle.contains("校订版") && list[0].others.count==2,"deduplication and edition rank "+query)
        }
        try check(lookup.search("肖邦",in:.classic).groups.count>0 && lookup.search("五指",in:.study).groups.count==3,"other playable sources")
        let xml=PerformanceLibrary(files:[root.appendingPathComponent("fixture.mxl")])
        let sheet=try await xml.search("fixture",in:.personal).groups[0].first.read()
        try check(sheet.notes.count==12,"local MusicXML")
        let practice=root.appendingPathComponent("practice-\(UUID().uuidString)")
        let jobs=root.appendingPathComponent("personal-jobs")
        let ktv=SongRecording.household(in:jobs,store:practice)
        try check(ktv.count==1 && ktv.first?.title=="山路" && ktv.first?.artist=="歌手","only complete original, no link, traversal, failed or simulated job")
        let localSongs=root.appendingPathComponent("local-music")
        let local=SongRecording.collect(folders:[localSongs],linked:[packURL,localSongs],includeHousehold:false,store:practice)
        try check(local.count==1 && local[0].title=="松林" && local[0].artist=="歌手","deduplicate local files and reject undecodable inputs")
        let cold=PerformanceLibrary(recordings:ktv+local)
        try check(cold.songCount==2 && cold.search("歌手",in:.songs).groups.count==2 && cold.search("山路",in:.pop).groups.isEmpty,"recording scope vs POP909")
        try check(cold.search("geshou songlin",in:.all).groups.first?.first.needsAnalysis==true,"artist plus pinyin")
        try check(PerformanceLibrary(recordings:ktv,canAnalyze:false).recordings.isEmpty,"no model or practice score")
        let stopped=Progress(totalUnitCount:100)
        stopped.cancel()
        do {
            _=try ktv[0].arrange(worker:nil,job:stopped){_ in true}
            throw ImportError.bad("cancelled work was accepted")
        } catch is CancellationError {}
        try fm.createDirectory(at:practice,withIntermediateDirectories:true)
        try Data("invalid".utf8).write(to:ktv[0].sheet)
        try check(!ktv[0].prepared,"invalid saved practice must not show as ready")
        try Data(contentsOf:root.appendingPathComponent("single-cover.mid")).write(to:ktv[0].sheet)
        let warm=PerformanceLibrary(recordings:local+ktv,canAnalyze:false)
        try check(ktv[0].prepared,"fresh MIDI after replacing invalid entry")
        try check(warm.songCount==1,"prepared song without model")
        try check(warm.search("shanlu",in:.all).groups.first?.first.needsAnalysis==false,"cached song pinyin lookup")
        guard let direct=warm.search("sl",in:.songs).groups.first?.first else {throw ImportError.bad("missing recording")}
        let result=try await direct.read()
        try check(result.title.hasPrefix("山路") && result.isAudio && result.fromSongLibrary && result.isCover && result.url==ktv[0].url && result.duration==5,"saved score to piano with source")
        let altered=local[0].url
        try Data("invalid".utf8).write(to:altered,options:.atomic)
        do {
            _=try local[0].arrange(worker:nil,job:Progress()){_ in true}
            throw ImportError.bad("changed recording accepted")
        } catch ImportError.bad(let reason) {try check(reason.contains("刷新"),"wrong stale file error")}
        print("Local recording scope, opt-in library, metadata, cancellation, file changes and offline reopen passed")
        let estimate=PerformanceLibrary(files:[root.appendingPathComponent("single-cover.mid")],recordings:ktv)
        try check(estimate.search("singlecover",in:.personal).groups.isEmpty && estimate.search("山路",in:.personal).groups.isEmpty,"no audio estimates in the sheet filter")
        let verified=HostedScore.mutopia
        try check(verified.count==168 && Set(verified.compactMap(\.checksum)).count==168 &&
                  HostedScore.find("枫叶拉格").first?.id=="mutopia/23" && HostedScore.find("the entertainer").first?.id=="mutopia/263","verified online editions")
        for (term,id) in [("致爱丽丝","931"),("Fur Elise","931"),("tansu","202"),("布格穆勒 100 2","203"),
                          ("Burgmüller Op. 100 No. 15","227"),("车尔尼 821 3","2062"),("德彪西 月光","1778"),
                          ("巴赫 前奏曲 BWV 847","550"),("梦幻曲","504"),("贝多芬 悲怆 第二乐章","295")] {
            try check(HostedScore.find(term).first?.id=="mutopia/"+id,"missing title "+term)
        }
        try check(HostedScore.find("车尔尼 821 3").count==1 && HostedScore.find("布格缪勒").count==18 &&
                  HostedScore.find("#202").isEmpty && HostedScore.find("POP909 751").isEmpty,"edition and pop number isolation")
        try check((try? verified.first?.decode(one))==nil,"wrong online MIDI must not be substituted")
        if CommandLine.arguments.last=="--editions" {
            try await verifyLiveLookup(root)
            try await verifyEditions(verified,in:testShelf)
            await EditionAudio.shared.report()
        }
        let tree=root.appendingPathComponent("linked-\(UUID().uuidString)")
        let album=tree.appendingPathComponent("Piano/第一册")
        try fm.createDirectory(at:album,withIntermediateDirectories:true)
        try fm.copyItem(at:root.appendingPathComponent("fixture.mxl"),to:album.appendingPathComponent("练习 - 松林.mxl"))
        try fm.createSymbolicLink(at:tree.appendingPathComponent("unrelated"),withDestinationURL:collection)
        let folderScores=PerformanceLibrary(linked:[tree])
        try check(folderScores.local.count==1 && folderScores.search("songlin",in:.personal).groups.count==1,"nested score directory, pinyin and excluded links")
        let real=PerformanceLibrary(roots:[URL(fileURLWithPath:"SheetMusic/POP909")])
        for item in real.pop {
            let score=try await item.read()
            try check(!score.notes.isEmpty,"existing file lookup")
            print("Playable",score.title,score.notes.count,"notes",score.initialTracks.count,"tracks")
            if ScoreHands.available {
                let group=real.search(item.title,in:.pop).groups[0]
                let hands=try await group.first.read()
                try check(!hands.isAudio && hands.referenceName != nil && hands.initialTracks.count==2 && hands.isCover && group.others.last?.id==item.id,"local score directly to hands")
                print("Score-only",item.title,hands.initialTracks.count,"hands, tempo marks",hands.tempos.count)
            }
        }
        let found=HostedScore.nearby(root.appendingPathComponent("artist - fixture.flac"),recent:[root.appendingPathComponent("fixture.mxl").path])
        try check(found.map(\.lastPathComponent)==["fixture.musicxml","fixture.mxl"],"matching local files")
        let lessons=HostedScore.nearby(nil,recent:[],lessons:URL(fileURLWithPath:"Lessons"))
        let ranked=PerformanceLibrary(files:lessons,roots:[URL(fileURLWithPath:"SheetMusic/POP909")])
        for item in ranked.local {
            if let q=item.quality {
                print("QUALITY",item.title,item.subtitle,String(format:"melody %.3f lagError %.4f accompaniment %.3f coverage %.3f stretches %.4f",q.melody,q.timingError,q.accompaniment,q.coverage,q.unplayable),q.bothHands,q.pedal,q.complete)
            }
        }
        for item in ranked.pop {
            guard let result=ranked.search(item.title,in:.pop).returnItem else {throw ImportError.bad("No practice choice")}
            if ranked.local.contains(where:{$0.groupKey==item.groupKey && $0.quality?.complete==true}) {
                try check(result.quality?.complete==true && result.practiceEntry,"verified edition before raw tracks")
                for scope in [PerformanceLibrary.Scope.all,.personal,.pop] {
                    for term in [item.title,"#"+String(item.id.suffix(3)),PopScore.roman(item.title).0] {
                        let choice=ranked.search(term,in:scope)
                        try check(choice.groups.count==1 && choice.returnItem?.id==result.id,"inconsistent default for "+item.title)
                    }
                }
                let decoded=try await result.read()
                try check(!decoded.isAudio && !decoded.notes.isEmpty,"selected score opened without audio estimation")
            }
            try check(!["校订版","和声版","双手编配"].contains(where:{result.displaySubtitle.contains($0)}),"plain result for "+item.title)
            print("PICK",item.title,result.displaySubtitle,"expanded",result.subtitle(comparing:true))
        }
        for url in lessons where MusicXML.formats.contains(url.pathExtension.lowercased()) {
            let example=try MusicXML.read(url)
            let keys=Fingering.arrange(example,tracks:example.initialTracks,version:.original)
            print("Local exercise",keys.count,"notes")
            try check(!keys.isEmpty && keys.count==example.notes.count && keys.allSatisfy{(1...5).contains($0.finger)},"local lesson")
        }
        if FileManager.default.fileExists(atPath:PracticeFiles.midi.path) {
            let song=try MIDIReader.read(PracticeFiles.midi)
            print("GarageBand",song.isNight,song.tracks.count)
            let piano=try MIDIReader.pianoExcerpt(PracticeFiles.midi)
            let line=Fingering.arrange(piano,tracks:piano.initialTracks,version:.line)
            print("MIDI piano",line.count,"notes")
            let opening=line.filter{(43.3...44.1).contains($0.start)}
            try check(piano.initialTracks==[6,7] && Score.fivePosition(opening)==0..<5 && Set(opening.map(\.start)).count==5,"preserve separate attacks")
            try check(opening.map(\.finger)==[1,3,2,1,5],"five-key position")
        }
        if CommandLine.arguments.last=="--hosted" {
            let example=HostedScore.all.first!
            print("Reading",example.url)
            let score=try await example.fetch(in:testShelf)
            print(score.title,score.printed!.bars.count,score.notes.count,score.tracks.map(\.name))
            try check(score.printed!.bars.count==35 && score.notes.count==549 && score.notes.first?.pitch==60,"real Bach MusicXML")
        }
        print("PASS")
    }
}
