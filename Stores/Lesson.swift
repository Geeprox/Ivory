import SwiftUI
import Observation
import AVFoundation
import UniformTypeIdentifiers

enum FallingNotes:String,CaseIterable {
    case pitch="音名",syllable="唱名",bars="仅色条",hidden="隐藏"
}
enum HandDisplay:String,CaseIterable {
    case numbered="带指号",hands="仅手型",hidden="隐藏"
}
enum ComparisonSource:String,CaseIterable {
    case recording="原曲",stem="分离钢琴",piano="教学钢琴"
}

struct RecentScore:Codable,Identifiable,Equatable {
    static let key="recent.scores.v2"
    let id:String
    let title:String
    let file:URL?
    init(file url:URL) {
        id=url.standardizedFileURL.path
        title=PianoEdition.recentTitle(url)
        file=url
    }
    init?(_ score:Score,source:String?) {
        if let url=score.url,!score.fromSongLibrary,source==nil || source==url.standardizedFileURL.path {
            self.init(file:url)
        } else if let source {
            self.init(id:source,title:score.displayTitle)
        } else {return nil}
    }
    private init(id:String,title:String) {
        self.id=id;self.title=title;file=nil
    }
    var group:String {
        if let file {return PianoEdition.recentKey(file)}
        return id.hasPrefix("hands/pop/") ? String(id.dropFirst(6)):id
    }
}

@Observable final class Lesson {
    var song=Score.demo
    var focus=Set<Int>()
    var muted=Set<Int>()
    @ObservationIgnored let microphone:any ListeningInput
    var desk=false
    var findingScore=false
    var scoreQuery=""
    var scoreSource:URL?
    var scoreScope=PerformanceLibrary.Scope.all
    var scoreHousehold=false
    private(set) var scoreLinks=[URL]()
    var pendingAudio:URL?
    var failedAudio:URL?
    func findScore(for source:URL?=nil,in scope:PerformanceLibrary.Scope = .personal) {
        guard !loading else {return}
        pause();releaseComputer()
        scoreScope=scope
        scoreSource=source ?? (song.isAudio ? song.url:nil)
        // Opening the finder is a new search. Only a targeted lookup for
        // a failed import should start filtered to the previous recording.
        scoreQuery=source.map{HostedScore.query($0.deletingPathExtension().lastPathComponent)} ?? ""
        findingScore=true
    }
    func setScoreLinks(_ urls:[URL])->Bool {
        guard urls.allSatisfy(\.isFileURL),let data=try? LinkedScores.encode(urls) else {return false}
        store?.set(data,forKey:"score.collections.v1")
        store?.removeObject(forKey:"score.pop.folder")
        scoreLinks=LinkedScores.locations(data,legacy:"")
        return true
    }
    func dropScores(_ urls:[URL])->Bool {
        guard !loading,!urls.isEmpty else {return false}
        var pop=false
        for url in urls {
            guard url.isFileURL,["","localhost"].contains(url.host?.lowercased() ?? ""),
                  let info=try? url.resourceValues(forKeys:[.isDirectoryKey,.isRegularFileKey,.isPackageKey,.isSymbolicLinkKey]),
                  info.isSymbolicLink != true else {return false}
            if info.isDirectory==true {
                if url.pathExtension.lowercased()=="band" {
                    if findingScore {continue}
                    guard urls.count==1 else {return false}
                    open(url)
                    return true
                }
                guard info.isPackage != true else {return false}
                if url.lastPathComponent.lowercased().hasPrefix("pop909") {pop=true}
            } else if info.isRegularFile==true {
                if url.pathExtension.lowercased()=="zip" {
                    pop=pop || url.lastPathComponent.lowercased().hasPrefix("pop909")
                }
                else if findingScore,(["mid","midi"]+MusicXML.formats).contains(url.pathExtension.lowercased()) {
                    if LinkedScores.numberedMIDI(url) != nil {pop=true}
                }
                else {
                    guard urls.count==1,!findingScore else {return false}
                    open(url)
                    return true
                }
            } else {return false}
        }
        guard setScoreLinks(scoreLinks+urls) else {return false}
        if !findingScore {findScore();scoreScope = .all}
        if pop {scoreScope = .pop}
        return true
    }
    func preferScore() {
        let url=pendingAudio ?? failedAudio
        if loading {cancelImport()}
        failedAudio=nil;message=nil
        findScore(for:url)
    }
    var route:LessonRoute?
    var mastered=Set<String>()
    var exampleID=0
    var examples=Set<Int>()
    var phrasePreview:PhrasePreview?
    var exampleIndex:Int? {phrasePreview?.index}
    @ObservationIgnored var micRequest:UUID?
    @ObservationIgnored var activeWindow=true
    var micEnabled=false
    var micLive=false
    var version=Arrangement.playable
    private(set) var technique=Technique()
    private var scoreIdentity=""
    func apply(_ value:Technique) {
        guard song.study==nil,value != technique else {return}
        pause();technique=value
        store?.set(try? JSONEncoder().encode(value),forKey:"technique")
        rebuild()
    }
    var part=Part.both
    var mode=Mode.show
    var notes=[Note]()
    var motion:Motion?
    var targets=[Note]()
    var cues=[Cue]()
    var time=0.0
    var rate=1.0 {didSet {if oldValue != rate {pendingExpression?.comparable=false;interruptTake()}}}
    var playing=false
    @ObservationIgnored var sequenced=false
    @ObservationIgnored private var sequenceStart=0.0
    @ObservationIgnored private var sequenceStartRate=1.0
    @ObservationIgnored private var phraseClock=PhraseClock()
    var ready=false
    private(set) var audioFailed=false
    private(set) var audioWaiting=false
    var visualDemo:Bool {audioWaiting && !ready && mode == .show && !original}
    var visualPractice:Bool {!ready && mode == .wait && segment != nil && !original}
    var loop=false {
        didSet {
            choosingEnd=false
            if !loop {segment=nil;phraseReturn=nil;accompaniment=nil}
        }
    }
    @ObservationIgnored var phraseReturn:PhraseReturn?
    var segment:Segment? {
        didSet {if segment==nil && oldValue != nil {pedalPlan=fullPedalPlan}}
    }
    @ObservationIgnored var fullPedalPlan=PedalPlan()
    var phrases=[Phrase]()
    var preferRepeated=true
    var bookmark:Int?
    var steady=[String:Double]()
    var review=Review()
    var coaching:Coaching?
    var exercise:Coaching?
    @ObservationIgnored var teacher:TeachingPolicy
    @ObservationIgnored var phraseTeacher:TeachingPolicy
    @ObservationIgnored var transferAttempt:Coaching?
    @ObservationIgnored var halfBeat:Double?
    var revisits:[StudyReview]
    var profile:PracticeProfile
    @ObservationIgnored var pendingDaily:(Int,Mode)?
    var firstTake:FirstTake
    var testItem:FirstTake.Item?
    var testResult:Bool?
    var pendingTest:Int?
    var freshTest=false
    @ObservationIgnored var pendingBacking:(Int,HarmonyNotebook.Task)?
    var book:PracticeBook
    var practiceKey:UInt64?
    var finderSource:UInt64?
    var practiceSource:UInt64?
    var songStep:SongStep?
    private enum TakeState {case ready,playing,interrupted,finished}
    private var takeState=TakeState.ready
    var isRecital:Bool {mode == .memory && part == .both && segment?.recital != nil}
    var eligibleTake:Bool {
        guard takeState == .finished,isRecital,!original,!results.interrupted,!results.acoustic,
              stream.isEmpty,let segment,let recital=segment.recital,let expected=recitalSegment(recital),
              segment.span==expected.span,!segment.drill,
              recital != .whole || (lower==0 && upper==song.duration) else {return false}
        return pedalMode != .manual || pedalHits==max(0,pedalPlan.nextIndex(upper.nextDown)-firstPedalAction(lower))
    }
    private func interruptTake() {
        if takeState == .playing {takeState = .interrupted}
    }
    var accompaniment:Accompaniment?
    private(set) var canHarmonize=false
    var harmonyRecall=[String]()
    var notebook:HarmonyNotebook
    var harmonyQuestion:Int?
    var harmonyAnswer:MelodyHarmony.Chord?
    var chordPrompt:String?
    var transferTest=false
    var transferPicks=[Int:MelodyHarmony.Chord]()
    var exposedChords=Set<Int>()
    var guessingChord=false
    @ObservationIgnored var harmonyAudition=false
    var reviewNote:String?
    @ObservationIgnored var learner:Learner
    var listening:Listen?
    var comparison:PerformancePair?
    var hearingExample=false
    @ObservationIgnored var pendingExpression:ExpressionRetry?
    var expressionRetry:ExpressionRetry? {pendingExpression?.returning==false ? pendingExpression:nil}
    var replayProgress=0.0
    @ObservationIgnored var playbackTrack=ReviewTrack([])
    @ObservationIgnored var replayStart=0.0
    @ObservationIgnored var replayCursor=0
    @ObservationIgnored var countTarget=0.0
    @ObservationIgnored let store:UserDefaults?
    init(store:UserDefaults?=ProcessInfo.processInfo.arguments.contains("--no-save") ? nil:.standard,
         microphone:any ListeningInput=AcousticInput()) {
        self.store=store
        self.microphone=microphone
        let files=store?.stringArray(forKey:"songs") ?? []
        recent=files
        opened=store?.data(forKey:RecentScore.key).flatMap{try? JSONDecoder().decode([RecentScore].self,from:$0)}
            ?? files.map{RecentScore(file:URL(fileURLWithPath:$0))}
        firstTake=FirstTake.load(store?.data(forKey:FirstTake.key))
        teacher=TeachingPolicy(store?.data(forKey:TeachingPolicy.key))
        phraseTeacher=TeachingPolicy(store?.data(forKey:TeachingPolicy.phraseKey),phrases:true)
        harmonyRecall=Array((store?.stringArray(forKey:"practice.harmony.v1") ?? []).prefix(32))
        book=PracticeBook(store?.data(forKey:PracticeBook.key))
        profile=PracticeProfile(store?.data(forKey:PracticeProfile.key))
        notebook=HarmonyNotebook(store?.data(forKey:HarmonyNotebook.key))
        learner=Learner(store?.data(forKey:Learner.key))
        revisits=StudyReview.decode(store?.data(forKey:StudyReview.key))
        scoreHousehold=store?.bool(forKey:"score.household") ?? false
        scoreLinks=LinkedScores.locations(store?.data(forKey:"score.collections.v1") ?? Data(),
                                          legacy:store?.string(forKey:"score.pop.folder") ?? "")
        if let raw=store?.string(forKey:"piano.bank"),let saved=PianoBank(rawValue:raw),saved.available {pianoBank=saved}
        if let data=store?.data(forKey:"technique"),let saved=try? JSONDecoder().decode(Technique.self,from:data) {
            technique=saved
            // Retire the former global override, keeping the player's hand preferences.
            if var fields=try? JSONSerialization.jsonObject(with:data) as? [String:Any],
               fields.removeValue(forKey:"touch") != nil,
               let cleaned=try? JSONSerialization.data(withJSONObject:fields) {
                store?.set(cleaned,forKey:"technique")
            }
        }
        midi.onChange={ [weak self] names in self?.devices=names }
        midi.onKey={ [weak self] p,v in self?.key(p,v,stamp:self?.midi.timestamp ?? CACurrentMediaTime(),midi:true) }
        midi.onPedal={ [weak self] value in self?.pedalInput(midi:value,stamp:self?.midi.timestamp ?? CACurrentMediaTime()) }
        midi.onReset={ [weak self] keys,pedal in self?.resetMIDI(keys:keys,pedal:pedal) }
    }
    private func resetMIDI(keys:Set<Int>,pedal:Bool) {
        guard !micLive else {return}
        let release=keys.intersection(pressed)
        let lifted=pedal && midiPedal>0
        guard !release.isEmpty || lifted else {return}
        if playing && mode != .show {
            pause()
            results.interrupted=true
            results.inputLost=true
            flash("MIDI 输入中断，已暂停")
            return
        }
        for pitch in release {key(pitch,0)}
        if lifted {midiPedal=0;updateDamper(time)}
    }
    var a=0.0
    var b=0.0
    var choosingEnd=false
    var waiting:Cue? {didSet {listeningHelp=nil}}
    private(set) var listeningHelp:Int?
    var pressed=Set<Int>()
    var mistake:Int?
    var results=Practice()
    var sessions=[Attempt]()
    private(set) var pianoBank=PianoBank.automatic
    private(set) var activeBank:PianoBank?
    func selectBank(_ selection:PianoBank) {
        guard selection != pianoBank,!loading else {return}
        pause()
        pianoBank=selection
        store?.set(selection.rawValue,forKey:"piano.bank")
        prepareAudio()
    }
    var volume:Float=0.76
    var backing=0.65
    // The accompaniment fader only affects non-focus attacks sent to PianoAudio.advance.
    var canMixBacking:Bool {
        !original && !micLive && !melodyPreview && listening == nil &&
            stream.contains{!focus.contains($0.track) && $0.start>=lower && $0.start<upper}
    }
    private var defaultMuted:Set<Int> {
        (song.printed != nil || song.pianoExcerpt) ? Set(song.tracks.map(\.id)).subtracting(song.initialTracks):[]
    }
    var pianoOnly:Bool {
        song.tracks.count>focus.count && song.tracks.allSatisfy{focus.contains($0.id) || muted.contains($0.id)}
    }
    var canSolo:Bool {
        song.study==nil && !song.isAudio && version != .line && (mode != .show || part == .both) &&
            !micLive && song.tracks.count>focus.count
    }
    var canRestoreTracks:Bool {focus != song.initialTracks || muted != defaultMuted}
    var canUnmuteAll:Bool {
        version != .line && !muted.isEmpty && (focus != song.initialTracks || !defaultMuted.isEmpty)
    }
    private(set) var camera=CameraMode.player
    private var cameraBeforeOverview=CameraMode.player
    var room=Room.night
    var framing:ManualFraming?
    func selectCamera(_ mode:CameraMode) {
        guard camera != mode else {return}
        if mode == .overview {
            cameraBeforeOverview=camera
        } else if camera != .overview || mode != cameraBeforeOverview {
            framing=nil
        }
        camera=mode
    }
    func cycleCamera() {selectCamera(camera.next)}
    func toggleOverview() {selectCamera(camera == .overview ? cameraBeforeOverview:.overview)}
    func adjustCamera(_ lens:Lens,pan:Float,scale:Float) {
        guard camera != .overview,(pan != 0 || scale != 1) else {return}
        // Start at the displayed shot, including any zoom needed to fit both hands.
        var crop=framing ?? ManualFraming(center:lens.center,zoom:lens.zoom)
        crop.center=min(Keys.x(108),max(Keys.x(21),crop.center-pan*lens.width))
        crop.zoom=min(1.35,max(0.35,crop.zoom*scale))
        framing=crop
    }
    var falling=FallingNotes.pitch {didSet {if oldValue != falling {pendingExpression?.comparable=false}}}
    var hands=HandDisplay.numbered {didSet {if oldValue != hands {pendingExpression?.comparable=false}}}
    var hints=true {didSet {if oldValue != hints {pendingExpression?.comparable=false}}}
    private var keyLabelPreference:Bool?
    var names:Bool {
        get {keyLabelPreference ?? (song.study != nil)}
        set {
            if newValue != names {pendingExpression?.comparable=false}
            keyLabelPreference=newValue
        }
    }
    var showsVisualAids:Bool {!memory && route?.current != .fewer}
    var reducingHints:Bool {(segment?.fewerHints==true || exercise?.step == .confirm) && mode == .tempo}
    var showsFingerNumbers:Bool {showsVisualAids && !reducingHints && hands == .numbered}
    var devices=[String]()
    var voices=[Int:String]()
    private(set) var recent=[String]()
    private var opened=[RecentScore]()
    private(set) var currentEntry:RecentScore?
    @ObservationIgnored private var reopening:Task<Void,Never>?
    var message:String?
    var notice:String?
    var loading=false
    var analysis:Double?
    var waitingFile:URL?
    // Keep actual file paths separate for indexing. Packed scores have no
    // file URL, and their identifiers must never be passed to the filesystem.
    var recentSongs:[RecentScore] {
        var seen=Set<String>()
        return opened.filter{seen.insert($0.group).inserted}
    }
    func remember(_ score:Score,source:String?) {
        currentEntry=RecentScore(score,source:source)
        guard let entry=currentEntry else {return}
        opened=Array(([entry]+opened.filter{$0.group != entry.group}).prefix(9))
        if let data=try? JSONEncoder().encode(opened) {store?.set(data,forKey:RecentScore.key)}
        if let url=entry.file {
            recent=Array(([url.path]+recent.filter{$0 != url.path}).prefix(9))
            store?.set(recent,forKey:"songs")
        }
    }
    func reopen(_ entry:RecentScore) {
        guard !loading else {return}
        if let file=entry.file {open(file);return}
        pause();findingScore=false;loading=true
        revision+=1
        let token=revision
        reopening=Task { @MainActor [weak self,recent,scoreLinks,scoreHousehold] in
            do {
                let score=try await PerformanceLibrary.reopen(entry.id,recent:recent,linked:scoreLinks,household:scoreHousehold)
                guard let self,!Task.isCancelled,revision==token else {return}
                reopening=nil
                load(score,from:entry.id)
            } catch {
                guard let self,!Task.isCancelled,revision==token else {return}
                reopening=nil;loading=false
                message=error.localizedDescription
            }
        }
    }
    var recordedRegister=false
    var compactCount:Int {song.notes.lazy.filter{$0.reading?.source == .compact}.count}
    var original=false
    var listeningStem=false
    var curriculum=false
    var bassStudy:BassStudy?
    var barPreview:Range<Double>?
    var melodyPreview=false
    private(set) var hasTwoHands=false
    var completed=Set<Int>()
    var independentStudies=Set<Int>()
    var earPreview=false
    var recommendedStudy:Study {dailyTask().study}
    var pedalMode=PedalMode.auto {
        didSet {
            guard oldValue != pedalMode else {return}
            pendingExpression?.comparable=false
            if oldValue != .auto || pedalMode != .manual {interruptTake()}
        }
    }
    var directPedal:Bool {pedalMode == .manual && !micLive}
    var pedalPlan=PedalPlan()
    var harmony=HarmonyGuide()
    var pedalLevel=0
    var pedalTarget:PedalEvent?
    var clicks=true {didSet {if oldValue != clicks {pendingExpression?.comparable=false}}}
    var countIn=0
    var beatNumber=0
    @ObservationIgnored var nextClick=0.0
    @ObservationIgnored var meter=PracticeMeter("4/4")
    var pedalCursor=0
    var pedalHits=0
    var pedalMisses=0
    var midiPedal=0
    var shiftPedal=false
    var mousePedal=false
    @ObservationIgnored var isolatedPlayer:AVAudioPlayer?
    var playback:AVAudioPlayer? {listeningStem ? isolatedPlayer:source}
    var comparisonSource:ComparisonSource {original ? (listeningStem ? .stem:.recording):.piano}
    var comparisonSources:[ComparisonSource] {
        ComparisonSource.allCases.filter {item in
            switch item {
            case .recording:return source != nil
            case .stem:return isolatedPlayer != nil
            case .piano:return true
            }
        }
    }
    @ObservationIgnored private var source:AVAudioPlayer?
    @ObservationIgnored private var job:Progress?
    @ObservationIgnored private var audioRevision=0
    var immersive=false
    var report=false
    var oct=4
    var usedComputer=false
    static let keyNames=["a","w","s","e","d","f","t","g","y","h","u","j","k","o","l","p",";","\u{27}"]
    static let highKeys=["q","w","e","r","t","y","u","i"]
    static let highPitches=[60,62,64,65,67,69,71,72]
    func studyKeys(_ cue:Cue)->String? {
        guard let study=song.study else {return nil}
        let result=cue.notes.compactMap {n->String? in
            if study.splitKeys && !n.left,let index=Self.highPitches.firstIndex(of:n.pitch) {
                return Self.highKeys[index].uppercased()
            }
            let index=n.pitch-12*(oct+1)
            return Self.keyNames.indices.contains(index) ? Self.keyNames[index].uppercased():nil
        }
        return result.count==cue.notes.count ? result.joined(separator:" + "):nil
    }
    @ObservationIgnored var audio=PianoAudio()
    @ObservationIgnored var midi=MIDIInput()
    @ObservationIgnored private var timer:Timer?
    @ObservationIgnored var voiced=[Int:Note]()
    @ObservationIgnored var demonstrationContour:PopContour?
    private(set) var stream=[Note]()
    @ObservationIgnored private var cursor=0
    @ObservationIgnored private var cueCursor=0
    @ObservationIgnored private var missCursor=0
    @ObservationIgnored var beatClock=0.0
    @ObservationIgnored var mark=0.0
    @ObservationIgnored private var startTime=0.0
    @ObservationIgnored private var lastDraw=0.0
    @ObservationIgnored private var sounding=[Int:Double]()
    @ObservationIgnored private var savedCount=0
    @ObservationIgnored private var revision=0
    @ObservationIgnored private var edits=[Int:Assignment]()
    private(set) var tuning=[Int:Int]()
    var checked=[Int:Int]()
    var auditionID=0
    @ObservationIgnored private var detected=[Int:Int]()
    @ObservationIgnored private var restore=Set<Int>()
    @ObservationIgnored private var heldKeys=[UInt16:Int]()
    @ObservationIgnored private var monitor:Any?
    @ObservationIgnored private var nonce=0

    var lower:Double {barPreview?.lowerBound ?? (loop ? a:0)}
    var upper:Double {barPreview?.upperBound ?? (loop ? b:song.duration)}
    var memory:Bool {mode == .memory || earPreview || pendingTest != nil}
    var handTitle:String {
        if part != .both {return part.rawValue}
        if let s=song.study {return s.splitKeys ? "双手":s.leftOnly ? "左手":"右手"}
        if loop && song.canPhrase {
            let inside=targets[targets.lowerBound(a)..<targets.lowerBound(b)]
            if !inside.isEmpty && inside.allSatisfy({!$0.left}) {return "右手"}
            if !inside.isEmpty && inside.allSatisfy({$0.left}) {return "左手"}
        }
        return part.rawValue
    }
    var stage:StageInput {
        let aids=showsVisualAids
        let crop=camera == .overview ? nil:framing
        let running=playing && !original && mode != .wait && countIn==0 && listening==nil
        let clock=running ? StageClock(origin:mark,host:beatClock,speed:rate,limit:upper,timing:phraseClock):nil
        return StageInput(time:time,notes:memory || guessingChord ? []:melodyPreview ? targets.filter{!$0.left}:targets,motion:motion,pressed:pressed,
                          targets:waiting?.pitches ?? [],camera:camera,room:room,
                          opacity:aids && !guessingChord && hands != .hidden ? 0.91:0,zoom:crop?.zoom ?? 1,lead:song.study == nil ? 3.6:3.4,
                          rolls:aids && falling != .hidden,numbers:showsFingerNumbers,
                          hints:hints && !memory && !reducingHints,names:aids && !reducingHints && names,pan:crop?.center ?? 0,solfege:falling == .syllable,
                          labelsOn:aids && !reducingHints && (falling == .pitch || falling == .syllable),follow:crop==nil,
                          part:melodyPreview ? .right:part,interval:barPreview ?? (loop ? a..<b:nil),
                          numberAll:song.study != nil && (!playing || waiting != nil),clock:clock)
    }
    var next:Cue? { waiting ?? cues.first(where:{$0.time>=time-0.073 && $0.time<upper}) }
    var editKey:String { (song.isPianoLine ? "line.fingers.":"fingers.")+(song.url?.path ?? song.title)+".\(song.notes.count)." + String(Int(song.duration*1000))+scoreIdentity }
    func start() {
        guard timer==nil else {return}
        audio.outputLost={ [weak self] in
            DispatchQueue.main.async {
                guard let self else {return}
                self.pause();self.prepareAudio()
            }
        }
        if revision==0 && !loading {audio.warm(pianoBank)}
        midi.start()
        if LaunchCheck.nonce != nil {checkWindow()}
        mastered=Set(store?.stringArray(forKey:"masteredPhrases") ?? [])
        independentStudies=Set(store?.array(forKey:"independentStudies") as? [Int] ?? [])
        completed=Set(store?.array(forKey:"completedStudies") as? [Int] ?? [])
        steady=store?.dictionary(forKey:"steadyStudies") as? [String:Double] ?? [:]
        let t=Timer(timeInterval:0.005,repeats:true){[weak self] _ in self?.tick()}
        RunLoop.main.add(t,forMode:.common)
        timer=t
        if let data=store?.data(forKey:"history"),let list=try? JSONDecoder().decode([Attempt].self,from:data) {sessions=list}
        monitor=NSEvent.addLocalMonitorForEvents(matching:[.keyDown,.keyUp,.flagsChanged]) { [weak self] e in
            guard let self,self.guessingChord || NSApp.keyWindow?.identifier?.rawValue.hasPrefix("ivory") == true,
                  !e.modifierFlags.contains(.command),!e.modifierFlags.contains(.control),!e.modifierFlags.contains(.option) else {return e}
            return self.handle(e) ? nil:e
        }
        guard !loading && revision==0 else {return}
        let next=recommendedStudy
        load(next.score)
    }
    private func checkWindow() {
        if NSApp?.windows.contains(where:{$0.isVisible && $0.identifier?.rawValue.hasPrefix("ivory")==true})==true {
            LaunchCheck.post("window")
            if ready {LaunchCheck.post("ready")}
        } else {
            DispatchQueue.main.asyncAfter(deadline:.now()+0.02){[weak self] in self?.checkWindow()}
        }
    }
    func handle(_ event:NSEvent) -> Bool {
        if report || curriculum || desk || findingScore {return false}
        if event.type == .flagsChanged {
            let shift=event.modifierFlags.contains(.shift)
            if shift != shiftPedal {pedalInput(shift:shift,stamp:event.timestamp)}
            return false
        }
        if event.type == .keyUp,let key=heldKeys.removeValue(forKey:event.keyCode) {self.key(key,0,stamp:event.timestamp);return true}
        if event.type != .keyDown {return false}
        if guessingChord && [49,123,124].contains(event.keyCode) {return false}
        if event.keyCode==49 {if !event.isARepeat {toggle()};return true}
        if event.keyCode==123 || event.keyCode==124 {step(event.keyCode==123 ? -1:1);return true}
        if event.keyCode==53 && immersive {immersive=false;return true}
        guard !micLive else {return false}
        guard let str=event.charactersIgnoringModifiers?.lowercased() else {return false}
        if song.study?.splitKeys==true && (str=="z" || str=="x") {return true}
        if str=="z" || str=="x" {
            oct=max(song.canPhrase ? 0:1,min(7,oct+(str=="z" ? -1:1)))
            usedComputer=true
            if song.isPianoLine && mode == .wait {notice=nil}
            else {flash("电脑键盘从 C\(oct) 开始")}
            return true
        }
        if song.study?.splitKeys==true, let idx=Self.highKeys.firstIndex(of:str) {
            let pitch=Self.highPitches[idx]
            if !event.isARepeat {heldKeys[event.keyCode]=pitch;key(pitch,80,stamp:event.timestamp)}
            return true
        }
        guard let v=Self.keyNames.firstIndex(of:str) else {return false}
        if !event.isARepeat {
            usedComputer=true
            let p=12*(oct+1)+v
            if p<=108 {heldKeys[event.keyCode]=p;key(p,80,stamp:event.timestamp)}
        }
        return true
    }
    func releaseComputer() {
        for p in heldKeys.values {key(p,0)}
        heldKeys.removeAll()
        pedalInput(shift:false,mouse:false)
    }
    func flash(_ text:String) {
        nonce+=1;let n=nonce
        notice=text
        DispatchQueue.main.asyncAfter(deadline:.now()+3.6){[weak self] in if self?.nonce==n {self?.notice=nil}}
    }
    func browse(suggested:URL?=nil) {
        if loading {cancelImport()}
        waitingFile=nil
        let panel=NSOpenPanel()
        panel.title="导入乐谱、歌曲或 GarageBand 工程"
        var allowed=(["mid","midi","band"]+MusicXML.formats+SongReader.formats).compactMap{UTType(filenameExtension:$0)}
        if let garageBand=UTType("com.apple.garageband.project") {allowed.append(garageBand)}
        panel.allowedContentTypes=allowed
        panel.canChooseDirectories=false;panel.treatsFilePackagesAsDirectories=false
        panel.directoryURL=suggested?.deletingLastPathComponent()
        if let suggested {panel.message="请选择「\(suggested.lastPathComponent)」或其他可读取的乐曲。"}
        if panel.runModal() == .OK,let url=panel.url {
            open(url)
        }
    }
    func exportCover() {
        guard let midi=song.coverMIDI else {return}
        pause()
        let save=NSSavePanel()
        save.title="导出双轨钢琴改编"
        save.nameFieldStringValue=song.title+".mid"
        if let type=UTType(filenameExtension:"mid") {save.allowedContentTypes=[type]}
        guard save.runModal() == .OK,let url=save.url else {return}
        do {
            try midi.write(to:url,options:.atomic)
            flash("已保存 "+url.lastPathComponent)
        } catch {message=error.localizedDescription}
    }
    func cancelImport() {
        reopening?.cancel();reopening=nil
        pendingAudio=nil
        job?.cancel();job=nil;revision+=1;analysis=nil;loading=false;waitingFile=nil
        if notes.isEmpty {load(.demo)}
    }
    func open(_ url:URL,automatic:Bool=false) {
        guard url.isFileURL else {message="请先下载乐谱，再把本地文件拖进 Ivory。";return}
        reopening?.cancel();reopening=nil
        findingScore=false
        pause();job?.cancel();waitingFile=nil
        let analysisJob=Progress(totalUnitCount:100)
        job=analysisJob
        let audioFile=SongReader.audio(url)
        pendingAudio=audioFile ? url:nil;failedAudio=nil
        analysis=audioFile ? 0:nil
        loading=true;revision+=1
        let current=revision
        // A filesystem open can remain pending even though the UI thread
        // runs normally. Never let an old read replace a newer selection.
        DispatchQueue.main.asyncAfter(deadline:.now()+4){ [weak self] in
            guard let self,self.loading,self.revision==current,(self.analysis ?? 0)==0 else {return}
            if automatic {
                self.cancelImport()
                self.flash("乐曲暂时无法读取，已打开音阶。可按 ⌘O 重新选取。")
            } else {
                self.waitingFile=url
            }
        }
        DispatchQueue.global(qos:.userInitiated).async { [weak self] in
            let scope=url.startAccessingSecurityScopedResource()
            defer {if scope {url.stopAccessingSecurityScopedResource()}}
            let res=Result<Score,Error> {
                if MusicXML.formats.contains(url.pathExtension.lowercased()) {return try MusicXML.read(url)}
                if ["pdf","png","jpg","jpeg","mscz","mscx"].contains(url.pathExtension.lowercased()) {
                    throw ImportError.bad("请从制谱软件导出 MusicXML、MXL 或 MIDI。图片和 PDF 无法直接生成教学音符。")
                }
                if !audioFile {
                    return try MIDIReader.read(url)
                }
                let progress:(Double)->Bool = { [weak self] portion in
                    if analysisJob.isCancelled {return false}
                    DispatchQueue.main.async { [weak self] in
                        guard let self,self.revision==current,self.loading else {return}
                        self.analysis=portion
                        if portion>0 {self.waitingFile=nil}
                    }
                    return true
                }
                return try CoverReader.read(url,job:analysisJob,progress:progress)
            }
            DispatchQueue.main.async { [weak self] in
                guard let self,self.revision==current else {return}
                self.loading=false;self.analysis=nil;self.job=nil;self.waitingFile=nil
                self.pendingAudio=nil
                switch res {
                case .success(let score):self.load(score)
                case .failure(let err):
                    if self.notes.isEmpty {self.load(.demo)}
                    self.failedAudio=audioFile ? url:nil
                    self.message=err.localizedDescription
                }
            }
        }
    }
    enum Opening {case paused,demonstration,practice}
    func load(_ score:Score,start:Opening = .paused,from itemID:String?=nil) {
        reopening?.cancel();reopening=nil
        testItem=nil;pendingTest=nil;freshTest=false
        guessingChord=false
        clearHarmonyQuestion()
        pendingDaily=nil
        pendingBacking=nil
        pendingAudio=nil;failedAudio=nil
        stopExample();desk=false;route=nil;findingScore=false
        pause();save()
        resetPractice()
        finderSource=(itemID ?? score.url?.standardizedFileURL.path).map(PracticeBook.id)
        practiceSource=nil
        practiceKey=nil
        revision+=1
        job?.cancel();job=nil;analysis=nil;original=false;waitingFile=nil
        source=nil;isolatedPlayer=nil;listeningStem=false
        notice=nil;report=false;curriculum=false
        micRequest=nil
        if let data=score.isolatedPiano {
            isolatedPlayer=try? AVAudioPlayer(data:data)
            isolatedPlayer?.enableRate=true
            isolatedPlayer?.prepareToPlay()
        }
        if score.isAudio,let url=score.url {
            source=try? AVAudioPlayer(contentsOf:url)
            source?.enableRate=true
            source?.prepareToPlay()
        }
        bassStudy=score.study.flatMap{$0.teachesBass ? BassStudy($0):nil}
        song=score;ready=false;loading=false;focus=score.initialTracks;recordedRegister=false;preferRepeated=true
        remember(score,source:itemID)
        scoreIdentity=""
        if score.isPianoLine || score.isCover || score.printed != nil {
            // Identify the *unmodified* sequence. Re-extraction may keep
            // the length while changing the notes indexed by a saved edit.
            var id:UInt64=14695981039346656037
            for n in score.notes {
                id=(id ^ UInt64(n.pitch)) &* 1099511628211
                id=(id ^ UInt64(max(0,(n.start*1000).rounded()))) &* 1099511628211
            }
            scoreIdentity="."+String(id,radix:16)
        }
        bookmark=store?.object(forKey:"phrase."+editKey) as? Int
        edits=[:];tuning=[:];detected=[:];checked=[:]
        if score.isPianoLine,let data=store?.data(forKey:"checked."+editKey) {
            checked=(try? JSONDecoder().decode([Int:Int].self,from:data)) ?? [:]
        }
        if score.isAudio {
            detected=Dictionary(uniqueKeysWithValues:score.notes.map{($0.id,$0.pitch)})
            if let data=store?.data(forKey:"tuning."+editKey),
               let pitches=try? JSONDecoder().decode([Int:Int].self,from:data) {
                tuning=pitches.filter{(21...108).contains($0.value) && detected[$0.key] != nil}
                for i in song.notes.indices {
                    if let pitch=tuning[song.notes[i].id] {song.notes[i].pitch=pitch}
                }
            }
        }
        if let data=store?.data(forKey:editKey),let list=try? JSONDecoder().decode([Int:Assignment].self,from:data) {
            edits=list.filter{(1...5).contains($0.value.finger)}
        }
        muted=defaultMuted
        restore=[];version=score.isPianoLine || score.pianoExcerpt ? .line:score.printed != nil ? .original:.playable
        prepareSongSelection(restore:start != .demonstration)
        mode = .show;part = .both
        let entry=score.notes.first{score.initialTracks.contains($0.track)}?.start ?? 0
        time=score.isPianoLine ? max(0,score.exerciseTime-0.55):score.printed != nil || score.pianoExcerpt || score.isCover ? max(0,entry-0.55):0
        pedalMode=score.study?.usesPedal == false ? .off:.auto
        rate=1;loop=false;a=0;b=score.duration;framing=nil
        if let study=score.study {
            oct=study.leftOnly || study.splitKeys ? 3:4
            if let bassStudy {time=score.time(beat:Double(bassStudy.bar*4))}
        }
        voices=[:]
        rebuild(startPractice:start == .practice,resumeAt:start == .demonstration ? nil:Date())
        if start == .demonstration,let first=targets.first {
            time=max(0,first.start-0.55)
            resetPractice()
        }
        prepareAudio(demonstrate:start == .demonstration)
        if start == .practice,mode == .wait,segment != nil {
            if let task=backingDue,offersHarmony || canLearnBacking,
               book.songs.first(where:{$0.key==practiceKey})?.next(at:Date()).goal==nil {
                pendingBacking=(auditionID,task)
            } else {play()}
        }
    }
    private func canStartDemo(_ request:Int)->Bool {
        auditionID==request && mode == .show && !original && !playing && !findingScore &&
            !loading && !curriculum && !desk && !report
    }
    func audioOutputDelayed(demo:Int?) {
        guard !ready,!audioFailed else {return}
        audioWaiting=true
        if let demo,canStartDemo(demo),!targets.isEmpty {
            // The user already asked for a demonstration. A blocked output
            // device should not strand the hands at the first frame. play()
            // consumes this request, so late audio cannot start it again.
            play()
            flash("音频准备中，先看静音示范。")
        } else if visualPractice {
            flash("音频准备中，可先跟着琴键练习。")
        } else if demo==nil {
            flash("正在等待系统音频输出，可先看静音示范。")
        }
    }
    func prepareAudio(demonstrate:Bool=false) {
        audioRevision+=1
        ready=false
        activeBank=nil
        voices=[:]
        let current=audioRevision,score=song
        // A later pause, seek, sheet open or song change invalidates this
        // request even if its sound bank finishes preparing afterwards.
        let request=auditionID
        audioFailed=false
        audioWaiting=false
        soundLevels()
        DispatchQueue.main.asyncAfter(deadline:.now()+5) { [weak self] in
            guard let self,self.audioRevision==current else {return}
            self.audioOutputDelayed(demo:demonstrate ? request:nil)
        }
        audio.configure(score,bank:pianoBank){[weak self] labels,error,running,actual in
            guard let self, self.audioRevision==current else {return}
            let wasSilent=self.visualDemo && self.playing
            if wasSilent {self.pause()}
            self.audioWaiting=false
            self.voices=labels;self.ready=running;self.audioFailed = !running
            self.activeBank=actual
            if let token=self.pendingTest {self.presentFirstTake(token)}
            if let (token,target)=self.pendingDaily {
                self.pendingDaily=nil
                if running && self.canStartDemo(token) {self.studyRun(target)}
            }
            if let (token,task)=self.pendingBacking {
                self.pendingBacking=nil
                if running && self.auditionID==token && !self.playing && !self.findingScore &&
                    !self.report && !self.curriculum && !self.desk {self.resumeBacking(task)}
            }
            if wasSilent && running {self.flash("音频已就绪，按空格继续有声示范。")}
            // Uniquely named, one-shot verification. No device or song
            // details leave the process and normal launches do not post.
            if running,LaunchCheck.nonce != nil {self.checkWindow()}
            if let text=error ?? score.openingNote {self.flash(text)}
            if demonstrate && self.canStartDemo(request) {
                if running && !self.targets.isEmpty {self.play()}
                else if self.targets.isEmpty {self.flash("没有适合示范的琴键。")}
                else {self.flash("声音未就绪，按空格重试。")}
            }
        }
    }
    func soundLevels(){source?.volume=volume;isolatedPlayer?.volume=volume;audio.set(volume:volume,ambience:room.mix)}
    func compare(_ selection:ComparisonSource,fromPhrase:Bool=false) {
        guard comparisonSources.contains(selection) else {flash("这条录音无法播放");return}
        pause()
        if mode != .show {changeMode(.show)}
        original=selection != .piano;listeningStem=selection == .stem
        if original && rate<0.5 {changeRate(0.5)}
        if fromPhrase {
            if loop {time=a;resetPractice()}
            else {
                let t=song.exerciseTime
                range(max(0,t-0.35),min(song.duration,t+5.65))
            }
        }
        flash("试听 · "+comparisonSource.rawValue)
        play()
    }
    func prepareAccompaniment(_ practice:Accompaniment) {
        let line=practice.scoreNotes
        let fixed=practice.isPhraseBass ? line:practice.melody
        var plan=Motion(line,fixed:Set(fixed.map(\.id)),simplify:false,maxSpan:technique.reach.width)
        _=plan.pace(rate)
        motion=plan;notes=practice.isPhraseBass ? line:plan.apply(line)
        hasTwoHands=true;canHarmonize=false
        targets=notes.filter(part.accepts)
        cues=Cue.group(targets)
        phrases=[];harmony=HarmonyGuide()
        pedalPlan=PedalPlan();voiced=[:];demonstrationContour=nil
        // No original left track or full-song backing may leak into this
        // exercise. In single-hand practice the other hand plays along.
        stream=mode == .show ? targets:notes.filter{!part.accepts($0)}
        if segment==nil {
            let range=practice.studyRange ?? practice.interval
            a=range.lowerBound;b=range.upperBound
            let first=cues.firstIndex{$0.time>=a-0.0001} ?? cues.count
            let last=cues.firstIndex{$0.time>=b-0.0001} ?? cues.count
            segment=Segment(span:first..<last,phrase:nil,preservedRange:range)
            loop=true;time=a
            if practice.isPhraseBass,mode == .wait,let first=line.first {time=first.start}
        }
        if let pitch=targets.first(where:{$0.start>=a-0.0001})?.pitch {oct=max(0,min(7,pitch/12-1))}
        resetPractice()
        if practice.isPhraseBass {rememberPosition()}
    }
    func rebuild(keepTail:Bool=false,startPractice:Bool=false,resumeAt:Date?=nil,advancing:SongResume?=nil) {
        let running=playing;pause(finishing:keepTail)
        save()
        if let accompaniment {
            prepareAccompaniment(accompaniment)
            if running {play()}
            return
        }
        notes=Fingering.arrange(song,tracks:focus,version:version,edits:edits,technique:technique)
        for i in notes.indices where checked[notes[i].id]==notes[i].pitch {
            notes[i].reading?.check=false
        }
        targets=notes.filter(part.accepts)
        if targets.isEmpty && !notes.isEmpty {
            part = .both; targets=notes; flash("这个编排只有一只手，已显示全部音符")
        }
        var fixed=Set(edits.keys)
        if let sheet=song.printed,version != .line {fixed.formUnion(sheet.fingers.keys)}
        if !song.isAudio && !song.isCover && song.printed==nil && version == .line && technique.beginner,
           let position=Score.fivePosition(notes) {fixed.formUnion(notes[position].map(\.id))}
        if song.study != nil {fixed=Set(notes.map(\.id))}
        if let range=song.exercise {fixed.formUnion(song.notes[range].map(\.id))}
        var plan=Motion(notes,fixed:fixed,simplify:version == .playable && song.study==nil,maxSpan:song.study==nil ? technique.reach.width:7.05,
                        pedalEvents:song.pedalEvents)
        // A slower wrist transfer may lengthen the hold. It still belongs
        // to the same arrangement when the learner opens the score again.
        let fullSpeed=version == .playable && rate<1 && song.canPhrase ? plan.apply(notes):nil
        if version != .original {_=plan.pace(rate)}
        notes=plan.apply(notes)
        hasTwoHands=notes.contains{$0.left} && notes.contains{!$0.left}
        targets=song.canPhrase ? notes:notes.filter(part.accepts)
        cues=Cue.group(targets)
        canHarmonize=song.canPhrase && !cues.isEmpty && cues.allSatisfy{$0.notes.count==1} &&
            (version == .line || version == .easy || !hasTwoHands || Set(notes.map(\.track)).count==1)
        if let printed=song.printed {phrases=Phrase.notated(cues,bars:printed.bars)}
        else if !song.isAudio && !song.isCover && version == .line,let position=Score.fivePosition(notes) {
            phrases=Phrase.make(cues,start:notes[position.lowerBound].start)
        }
        else {phrases=song.canPhrase ? Phrase.make(cues,start:song.exerciseTime):[]}
        if song.skippedAttacks != nil && version == .line {
            Phrase.reinforce(&phrases,cues:cues)
        }
        let resume=restorePosition(at:resumeAt,starting:startPractice,fullSpeed:fullSpeed) ?? advancing
        if let resume {part=resume.position.hand}
        if song.canPhrase && part != .both {
            (cues,phrases)=Phrase.select(part,from:cues,phrases:phrases,duration:song.duration)
            targets=notes.filter(part.accepts)
        }
        let previous=phraseReturn
        if startPractice || resume != nil {positionForPractice(resume)}
        if advancing != nil {phraseReturn=previous}
        if let segment,segment.span.upperBound>cues.count || segment.span.isEmpty ||
            segment.span.lowerBound<0 || !((a..<b).contains(cues[segment.span.lowerBound].time)) ||
            !((a..<b).contains(cues[segment.span.upperBound-1].time)) {
            loop=false
        }
        pedalPlan=song.study?.usesPedal == false ? PedalPlan():PedalPlan.performance(notes,score:song,focus:focus,
            natural:version == .playable)
        fullPedalPlan=pedalPlan
        if song.hasHarmony,version == .playable,let melody=song.melodyTrack,focus==song.initialTracks {
            harmony=HarmonyGuide(notes:notes,melodyTrack:melody,plan:pedalPlan)
        } else {harmony=HarmonyGuide()}
        if segment != nil && segment?.recital != .whole {
            pedalPlan=phrasePedal(notes.filter{(a..<b).contains($0.start)},until:b)
        }
        var sound=version == .line ? []:song.notes.filter{!focus.contains($0.track) && !muted.contains($0.track)}
        voiced=[:];demonstrationContour=nil
        if voicesEnabled && sound.isEmpty {
            let take=Voicing.plan(notes,song,pedal:fullPedalPlan)
            demonstrationContour=take.contour
            for note in take.notes {voiced[note.id]=note}
            if mode == .show {plan.voice(voiced)}
        }
        motion=plan
        if mode == .show && part != .both {
            // Demonstration must match the visible hand. During practice the
            // omitted hand still plays along with the learner.
            sound=targets.map{voiced[$0.id] ?? $0}
        } else if version == .original && mode == .show {
            sound+=song.notes.filter{focus.contains($0.track)}
        } else {
            sound+=notes.filter{mode == .show || !part.accepts($0)}.map{mode == .show ? voiced[$0.id] ?? $0:$0}
        }
        stream=isRecital ? []:sound.sorted{$0.start<$1.start}
        // Opening or resuming a phrase chooses a speed after the initial
        // fingering pass. Show the correct holds even before the first key.
        if startPractice || resume != nil {paceHands(live:false)}
        if let saved=resume?.bass,let practice=phraseBass() {
            installPhraseBass(practice,hand:saved.hand,speed:saved.rate)
            if running {play()}
            return
        }
        if targets.isEmpty && mode != .show {mode = .show;flash("请先选择琴键范围内的音轨")}
        resetPractice()
        if running {play()}
    }
    func toggleFocus(_ id:Int,solo:Bool=false) {
        if focus.count==1 && focus.contains(id) && !solo {flash("至少保留一条教学音轨");return}
        route=nil;loop=false
        restore=[]
        if solo {focus=[id];muted=Set(song.tracks.map(\.id)).subtracting([id])}
        else if focus.contains(id) {focus.remove(id)}
        else {focus.insert(id);muted.remove(id)}
        rebuild()
        if version == .line,let n=notes.first,time<n.start-0.55 {seek(max(0,n.start-0.45),leaveLoop:true)}
        if solo,let n=notes.first {seek(max(0,n.start-0.45),leaveLoop:true)}
    }
    func selectVersion(_ new:Arrangement) {
        guard version != new else {return}
        pause();save();route=nil;loop=false;version=new;part = .both
        rebuild()
        if let first=notes.first,time<first.start-0.55 || time>(notes.last?.end ?? 0) {
            seek(max(0,first.start-0.45),leaveLoop:true)
        }
    }
    func defaultTracks() {
        pause();save();route=nil;loop=false;part = .both;focus=song.initialTracks
        muted=defaultMuted
        restore=[];rebuild()
        if let first=notes.first {seek(max(0,first.start-0.45),leaveLoop:true)}
    }
    func togglePiano() {
        if pianoOnly {muted=restore.subtracting(focus)} else {restore=muted;muted=Set(song.tracks.map(\.id)).subtracting(focus)}
        rebuild()
    }
    func unmuteAll() {
        muted=[];restore=[];rebuild()
    }
    func toggleBacking(_ id:Int) {
        guard !focus.contains(id),version != .line else {return}
        if !muted.insert(id).inserted {muted.remove(id)}
        restore=[]
        rebuild()
    }
    func checkReading(_ n:Note) {
        pause()
        checked[n.id]=checked[n.id]==n.pitch ? nil:n.pitch
        store?.set(try? JSONEncoder().encode(checked),forKey:"checked."+editKey)
        rebuild()
    }
    func hearAttack(_ n:Note) {
        guard let player=isolatedPlayer else {return}
        pause()
        let start=max(0,n.start-0.092)
        let end=min(song.duration,n.start+0.52,cues.first{$0.time>n.start+0.05}?.time ?? song.duration)
        let id=auditionID
        player.currentTime=start;player.rate=0.6
        guard player.play() else {return}
        DispatchQueue.main.asyncAfter(deadline:.now()+(end-start)/0.6) {[weak self] in
            guard self?.auditionID==id else {return}
            player.pause()
        }
    }
    // The register switch is a presentation of the same extraction. Never
    // persist octave adaptations as hand-edited notes or change their IDs.
    private func baseKey(_ n:Note)->Int? {
        if recordedRegister,n.reading?.source == .compact {return n.reading?.heard}
        return detected[n.id]
    }
    func setRecordedRegister(_ enabled:Bool) {
        guard enabled != recordedRegister,compactCount>0 else {return}
        let resume=playing
        if route != nil {leaveRoute()}
        pause();original=false;report=false
        recordedRegister=enabled
        var revised=song.notes
        for i in revised.indices where revised[i].reading?.source == .compact {
            let n=revised[i]
            revised[i].pitch=tuning[n.id] ?? baseKey(n) ?? n.pitch
        }
        song.notes=revised
        rebuild()
        if let n=next?.notes.first {oct=max(0,min(7,n.pitch/12-1))}
        if resume {play()}
    }
    func tune(_ n:Note,by step:Int) {
        guard song.isAudio,let originalPitch=baseKey(n),
              let index=song.notes.firstIndex(where:{$0.id==n.id}) else {return}
        pause()
        let pitch=step==0 ? originalPitch:n.pitch+step
        guard (21...108).contains(pitch) else {flash("这个音超出了 88 键的范围");return}
        if step != 0 && song.notes.contains(where:{$0.id != n.id && abs($0.start-n.start)<0.043 && $0.pitch==pitch}) {
            flash("同一拍已经有这个音了");return
        }
        original=false
        song.notes[index].pitch=pitch
        tuning[n.id]=pitch==originalPitch ? nil:pitch
        store?.set(try? JSONEncoder().encode(tuning),forKey:"tuning."+editKey)
        rebuild()
        guard ready else {return}
        audio.play(pitch,velocity:n.velocity)
        DispatchQueue.main.asyncAfter(deadline:.now()+0.42){[weak self] in
            guard let self,!self.pressed.contains(pitch) else {return}
            self.audio.play(pitch,velocity:0)
        }
    }
    func hasFingeringEdit(_ n:Note)->Bool {edits[n.id] != nil}
    func edit(_ n:Note,left:Bool,finger:Int) {
        guard song.study==nil,accompaniment==nil else {return}
        if finger==0 {edits.removeValue(forKey:n.id)} else {edits[n.id]=Assignment(left:left,finger:finger)}
        store?.set(try? JSONEncoder().encode(edits),forKey:editKey)
        rebuild()
    }
    func save() {
        guard results.total>0,results.total != savedCount else {return}
        rememberPosition()
        savedCount=results.total
        guard !results.acoustic,!results.inputLost else {return}
        let record=Attempt(title:song.title,mark:startTime,end:time,mode:mode.rawValue,count:results.total,score:results.percent,
                           rate:rate,timingMS:results.meanError,focus:segmentName)
        sessions=Array(([record]+sessions).prefix(60))
        store?.set(try? JSONEncoder().encode(sessions),forKey:"history")
    }
    func resetPractice() {
        takeState = .ready
        stopReplay();comparison=nil;pendingExpression=nil
        freshTest=false;testResult=nil
        transferAttempt=nil;halfBeat=nil
        coaching=nil;exercise=nil;reviewNote=nil;review=Review()
        songStep=nil
        pedalTarget=nil;pedalHits=0;pedalMisses=0
        results=Practice();savedCount=0;startTime=time;waiting=nil;mistake=nil
    }
    func changeMode(_ new:Mode) {
        if new != .show && needsHarmony() {return}
        route=nil
        guard !targets.isEmpty || new == .show else {return}
        if let study=song.study,study.usesPedal {changePedal(new == .show ? .auto:.manual)}
        pause();save();original=false;mode=new;rebuild()
        if time>=upper-0.033 {time=lower}
        if new == .wait {play()}
    }
    // Timing changes keep cue IDs, learner progress and existing voices.
    // Never re-attack a sustained note to modify a later hand transfer.
    @discardableResult private func paceHands(live:Bool)->Bool {
        guard !original,version != .original || accompaniment != nil,var plan=motion else {return false}
        let changed=plan.pace(rate,after:live ? max(time,mark)+0.55:nil)
        if accompaniment?.isPhraseBass==true {motion=plan;return false}
        guard !changed.isEmpty else {
            if !live {motion=plan}
            return false
        }
        func apply(_ n:Note)->Note {
            guard let timing=changed[n.id] else {return n}
            var v=n
            v.end=timing.end;v.release=timing.release;v.earlyLift=timing.earlyLift
            return v
        }
        let adjusted=stream.map(apply)
        if live && sequenced {
            let audible=melodyPreview ? adjusted.filter{!$0.left}:adjusted
            let steps=Grand.sequence(audible,plan:pedalPlan,from:sequenceStart,within:lower..<upper,timing:phraseClock,rate:sequenceStartRate)
            guard audio.retime(steps,rate:rate) else {return false}
        }
        motion=plan;stream=adjusted;notes=notes.map(apply);targets=targets.map(apply)
        cues=cues.map {cue in
            guard cue.notes.contains(where:{changed[$0.id] != nil}) else {return cue}
            return Cue(time:cue.time,notes:cue.notes.map(apply))
        }
        voiced=voiced.mapValues(apply)
        return true
    }
    func changeRate(_ value:Double) {
        if value != rate {freshTest=false}
        if mode != .wait && results.total>0 && rate != value {results.interrupted=true}
        let now=CACurrentMediaTime()
        mark=sequenced || (playing && visualDemo) || countIn>0 ? phraseClock.score(phraseClock.play(mark)+(now-beatClock)*rate):time
        beatClock=now;rate=original ? max(0.5,value):value
        rememberPosition()
        if original {playback?.rate=Float(rate)}
        if playing && !original {
            if !paceHands(live:true) && sequenced {audio.speed(rate)}
        }
    }
    private func pauseForTimelineChange(leavingLoop:Bool)->Bool {
        let wasPlaying=playing
        if leavingLoop && segment != nil {
            // A phrase waiting for a key is also "playing". Moving out of
            // that phrase must not start an audible full-song demonstration.
            let demonstrating=wasPlaying && mode == .show
            if accompaniment != nil {finishBacking(restore:false);return false}
            exitSegment()
            return demonstrating && mode == .show
        }
        pause();save()
        return wasPlaying
    }
    func range(_ start:Double,_ end:Double) {
        let was=pauseForTimelineChange(leavingLoop:true)
        let span=loopBounds(start,end)
        a=span.lowerBound;b=span.upperBound;loop=true
        time=a;resetPractice()
        if was {play()}
    }
    func cancelLoop() {
        if segment != nil {exitSegment();return}
        let resume=loop && sequenced && playing
        if resume {pause()}
        loop=false
        if resume {play()}
    }
    func toggle(){
        if playing {pause();save()}
        else if audioFailed && !loading {prepareAudio()}
        else {play()}
    }
    func pause(finishing:Bool=false) {
        interruptTake()
        if !finishing {freshTest=false;pendingTest=nil}
        if harmonyAudition {stopExample()}
        barPreview=nil;melodyPreview=false
        earPreview=false
        auditionID+=1
        stopListening()
        stopReplay()
        if playing && mode != .show {results.stop(at:CACurrentMediaTime(),keys:pressed,finished:finishing)}
        sequenced=false;phraseClock=PhraseClock();countIn=0;beatNumber=0
        source?.pause();isolatedPlayer?.pause();playing=false;audio.silence(tail:finishing);sounding=[:];waiting=nil
        pedalLevel=0;pedalTarget=nil;shiftPedal=false;mousePedal=false;midiPedal=0
        pressed=[];heldKeys=[:];mistake=nil
        midi.clear(at:CACurrentMediaTime())
    }
    func play(keepTail:Bool=false) {
        guard (ready || visualDemo || visualPractice) && !loading && !report && !desk else {return}
        paceHands(live:false)
        if time<lower || time>=upper-0.001 {time=lower;resetPractice()}
        if mode != .show && !targets.contains(where:{$0.start>=lower-0.002 && $0.start<upper}) {
            flash("这一段没有要练的音符，请更换片段或音轨")
            return
        }
        if mode != .show && !original && (micRequest != nil || (micEnabled && !activeWindow)) {return}
        if ready && !keepTail {audio.silence()}
        sounding=[:]
        if original,let source=playback {
            source.currentTime=time
            source.rate=Float(rate)
            if !source.play() {original=false;flash("原曲无法播放，已切换至钢琴改编")}
        }
        if !original {
            auditionID+=1;isolatedPlayer?.pause()
            if mode != .show && micEnabled && !startListening() {return}
        }
        if results.total==0 {startTime=time}
        if isRecital && takeState == .ready {
            takeState=time==lower && !original && results.total==0 ? .playing:.interrupted
        }
        mark=time;beatClock=CACurrentMediaTime();lastDraw=0
        cursor=stream.lowerBound(time-0.002)
        cueCursor=cues.firstIndex(where:{$0.time>=time-0.005 && !$0.notes.allSatisfy{results.answered.contains($0.id)}}) ?? cues.count
        missCursor=targets.lowerBound(time-0.002)
        countTarget=time
        if (song.study != nil || segment != nil) && (mode == .tempo || mode == .memory) {preparePulse()}
        let pianoTracks=version == .original && accompaniment==nil ? Set(song.tracks.filter{$0.instrument == .piano}.map(\.id)):focus
        let solo = !original && mode == .show && !micLive && stream.allSatisfy{focus.contains($0.track) && pianoTracks.contains($0.track)}
        phraseClock=solo ? demonstrationClock:PhraseClock()
        sequenceStart=time
        sequenceStartRate=rate
        let audible=melodyPreview ? stream.filter{!$0.left}:stream
        sequenced = ready && solo && audio.sequence(audible,plan:pedalPlan,start:time,rate:rate,automatic:pedalMode == .auto,within:lower..<upper,timing:phraseClock)
        if !sequenced && !visualDemo {phraseClock=PhraseClock()}
        if sequenced {beatClock=CACurrentMediaTime()}
        // The previous audition was silenced. Its queued releases belong to that take.
        midi.clear(at:beatClock)
        pressed.removeAll()
        if micLive {heldKeys.removeAll();shiftPedal=false;mousePedal=false}
        midiPedal=0
        if review.pending != nil {review=Review()}
        playing=true
        pedalCursor=firstPedalAction(time)
        pedalLevel=0
        updateDamper(time)
        tick()
    }
    func seek(_ newTime:Double,leaveLoop:Bool=false) {
        let was=pauseForTimelineChange(leavingLoop:leaveLoop)
        if leaveLoop {loop=false;route=nil}
        time=max(lower,min(upper,newTime));resetPractice()
        if was {play()}
    }
    func step(_ dir:Int) {
        pause();save()
        original=false;listeningStem=false
        let target = dir>0 ? cues.first(where:{$0.time>time+0.009 && $0.time<upper}):cues.last(where:{$0.time<time-0.009 && $0.time>=lower})
        guard let cue=target else {time=dir>0 ? upper:lower;resetPractice();return}
        time=cue.time;resetPractice()
        guard ready else {return}
        audio.advance(cue.notes,stop:[],focus:focus,backing:backing,pianoFocus:true)
        let ids=cue.notes.map(\.id)
        DispatchQueue.main.asyncAfter(deadline:.now()+0.52){ [weak self] in
            guard let self,!self.playing,self.time==cue.time else {return}
            self.audio.advance([],stop:ids,focus:self.focus,backing:self.backing)
        }
    }
    var nextWaitPedal:PedalEvent? {
        guard directPedal,pedalPlan.events.indices.contains(pedalCursor) else {return nil}
        let next=pedalPlan.events[pedalCursor]
        guard next.time<upper,cueCursor>=cues.count || next.time<cues[cueCursor].time else {return nil}
        return next
    }
    func advanceWait(to stamp:Double) {
        guard playing,mode == .wait,!original,waiting==nil,pedalTarget==nil,stamp>=beatClock.nextDown else {return}
        let cueTime=cueCursor<cues.count ? cues[cueCursor].time:upper
        while true {
            let pedal=nextWaitPedal
            let target=pedal?.time ?? cueTime
            // Preserve the scheduled host time even if the timer got here first.
            let due=beatClock+max(0,target-mark)/rate
            guard target<upper,stamp>=due.nextDown else {return}
            if let pedal {
                if pedal.down == (pedalLevel>=64) {
                    missPedal(pedal);pedalCursor+=1
                    continue
                }
                pedalTarget=pedal
            } else {
                let cue=cues[cueCursor]
                waiting=Cue(time:cue.time,notes:cue.notes.filter{!results.answered.contains($0.id)})
            }
            time=target;mark=target;beatClock=due;lastDraw=stamp
            updateDamper(target,stamp:due)
            advanceStream(to:target)
            return
        }
    }
    private func advanceStream(to t:Double) {
        let stopped=sounding.compactMap{$0.value<=t ? $0.key:nil}
        for id in stopped {sounding.removeValue(forKey:id)}
        var attacks=[Note]()
        while cursor<stream.count && stream[cursor].start<=t && stream[cursor].start<upper {
            let n=stream[cursor];cursor+=1
            if melodyPreview && n.left {continue}
            let isPiano=focus.contains(n.track) && (accompaniment != nil || version != .original || song.tracks[n.track].instrument == .piano)
            let lift=isPiano ? n.end:n.release
            if lift>t {attacks.append(n);sounding[n.id]=lift}
        }
        if ready && !micLive && !sequenced {audio.advance(attacks,stop:stopped,focus:focus,backing:backing,pianoFocus:accompaniment != nil || version != .original)}
    }
    func tick(now:Double=CACurrentMediaTime()) {
        if listening != nil {advanceReview(now);return}
        guard playing else {return}
        if mode == .wait && !original {
            guard now>=beatClock else {return}
            advanceWait(to:now)
        }
        if waiting != nil || pedalTarget != nil {
            let cutoff=now-1.5
            if micLive,ready,waiting != nil,listeningHelp==nil,beatClock<=cutoff,
               !cues[cueCursor].notes.contains(where:{(results.touches[$0.id]?.onset ?? beatClock)>cutoff}) {
                listeningHelp=cueCursor
            }
            if now-beatClock>0.7 && !sounding.isEmpty {
                audio.advance([],stop:Array(sounding.keys),focus:focus,backing:backing);sounding=[:]
            }
            return
        }
        var t=min(upper,phraseClock.score(phraseClock.play(mark)+(now-beatClock)*rate))
        if original,let source=playback {
            t=source.isPlaying ? min(upper,source.currentTime):upper
            if now-lastDraw>=1.0/90 || t>=upper {time=t;lastDraw=now}
            if t>=upper {
                pause()
                if let segment {begin(segment,mode:.wait,rate:rate)}
                else if loop {time=a;play()}
            }
            return
        }
        if (song.study != nil || segment != nil) && (mode == .tempo || mode == .memory) {
            advancePulse(t)
            if t<lower {return}
        }
        if now-lastDraw>=1.0/90 || t>=upper {time=t;lastDraw=now}
        updateDamper(t)
        if directPedal && (mode == .tempo || mode == .memory) {
            while pedalCursor<pedalPlan.events.count && pedalPlan.events[pedalCursor].time<upper &&
                    (pedalPlan.events[pedalCursor].time<t-0.18*rate || t>=upper) {
                missPedal(pedalPlan.events[pedalCursor]);pedalCursor+=1
            }
        }
        advanceStream(to:t)
        // Audio reports attacks with their original hardware timestamps. Let
        // the last analysis window arrive before finalizing omissions.
        let latency=micLive ? 0.19:0
        let drained=t>=upper && (!micLive || (now-beatClock)*rate>=phraseClock.play(upper)-phraseClock.play(mark)+latency*rate)
        if mode == .tempo || mode == .memory {
            while missCursor<targets.count && targets[missCursor].start<upper && (targets[missCursor].start<t-(0.18+latency)*rate || drained) {
                let n=targets[missCursor];missCursor+=1
                results.omit(n)
            }
        }
        if drained {
            let echo=earPreview,firstEcho=freshTest && testItem?.kind == .ear
            let excerpt=barPreview
            if takeState == .playing {takeState = .finished}
            pause(finishing:true);save()
            if let excerpt {time=excerpt.lowerBound;return}
            if echo {studyRun(.memory);freshTest=firstEcho && playing;return}
            if mode == .show,accompaniment?.guide != nil,accompaniment?.studyRange==nil {return}
            if let segment,mode == .show {begin(segment,mode:.wait,rate:rate,keepTail:true)}
            else if loop && segment==nil {time=a;resetPractice();play(keepTail:true)}
            else if results.total>0 {
                assess(finished:true)
                finishStudy();report=true
            }
        }
    }
    func key(_ pitch:Int,_ vel:Int) {
        key(pitch,vel,stamp:CACurrentMediaTime())
    }
    func key(_ pitch:Int,_ vel:Int,stamp:Double,acoustic:Bool=false,midi:Bool=false) {
        guard acoustic || !micLive,(0...127).contains(pitch), !original, !loading, !report, !curriculum, !desk else {return}
        if midi && playing && (mode == .tempo || mode == .memory) && vel>0 && stamp<beatClock {return}
        if guessingChord && !playing {
            if !acoustic {answerOnPiano(pitch,velocity:vel)}
            return
        }
        if midi && mode == .wait && vel>0 {advanceWait(to:stamp)}
        let t=mode == .wait ? time:mark+(stamp-beatClock)*rate
        let measuring=playing && mode != .show && (mode == .wait || t>=countTarget-0.18*rate)
        if measuring && acoustic {results.acoustic=true}
        if measuring && (vel>0 || pressed.contains(pitch)) {
            if mode != .wait,results.scoreOrigin==nil {results.scoreOrigin=stamp-t/rate}
            results.record(pitch,vel,at:stamp)
        }
        if ready && !acoustic {audio.play(pitch,velocity:vel)}
        if vel==0 {pressed.remove(pitch);results.release(pitch,at:stamp);return}
        pressed.insert(pitch);mistake=nil
        guard measuring else {return}
        if mode == .wait {
            guard let cue=waiting,!midi || stamp>=beatClock.nextDown else {
                if acoustic || midi,cues.indices.contains(cueCursor-1) {
                    let chord=cues[cueCursor-1]
                    if chord.notes.contains(where:{n in
                        guard let hit=results.touches[n.id] else {return false}
                        return hit.delta==nil && (midi ? hit.onset==stamp:abs(hit.onset-stamp)<0.043)
                    }) {miss(pitch,at:chord.time)}
                }
                return
            }
            if let n=cue.notes.first(where:{$0.pitch==pitch && !results.answered.contains($0.id)}) {
                results.hit(n,at:time,stamp:stamp,rate:rate,free:true)
                for n in cue.notes where n.pitch==pitch {results.answered.insert(n.id)}
                let more=cue.notes.filter{!results.answered.contains($0.id)}
                if more.isEmpty {
                    waiting=nil;cueCursor+=1
                    mark=time;beatClock=midi ? stamp:CACurrentMediaTime()
                } else {waiting=Cue(time:cue.time,notes:more)}
            } else {miss(pitch,at:t)}
        } else {
            let tolerance=0.18*rate
            let i=targets.lowerBound(t-tolerance),j=targets.lowerBound(min(upper,t+tolerance))
            guard j>=i else {return}
            let n=targets[i..<j].filter{$0.pitch==pitch && $0.start>=lower && !results.answered.contains($0.id) && (midi || !results.omissions.contains($0.id))}
                .min{abs($0.start-t)<abs($1.start-t)}
            if let n {results.hit(n,at:t,stamp:stamp,rate:rate,free:false,velocity:midi ? vel:nil)} else {miss(pitch,at:t)}
        }
    }
    private func miss(_ pitch:Int,at t:Double) {
        mistake=pitch
        var lo=0,hi=cues.count
        while lo<hi {
            let mid=(lo+hi)/2
            if cues[mid].time<t {lo=mid+1} else {hi=mid}
        }
        let nearest=[lo-1,lo].filter{cues.indices.contains($0) && (lower..<upper).contains(cues[$0].time)}
            .min{abs(cues[$0].time-t)<abs(cues[$1].time-t)}
        let same=nearest.flatMap{cues[$0].notes.first(where:{$0.pitch==pitch})}
        results.wrongKey(pitch,at:t,expected:same,rate:rate)
    }
}
