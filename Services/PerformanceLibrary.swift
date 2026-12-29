import Foundation

/// Only scan subfolders when the user explicitly links their own library.
/// Don't force iCloud to hydrate a collection just to list titles.
enum LinkedScores {
    // Upgrade the former single folder only on an explicit edit. An empty
    // saved list is intentional and must not resurrect a removed link.
    static func locations(_ saved:Data,legacy:String)->[URL] {
        let paths=(try? JSONDecoder().decode([String].self,from:saved)) ?? (legacy.isEmpty ? []:[legacy])
        return paths.filter{$0.hasPrefix("/")}.map{URL(fileURLWithPath:$0)}
    }
    static func encode(_ urls:[URL])throws->Data {
        var seen=Set<String>()
        let paths=urls.filter(\.isFileURL).map{$0.standardizedFileURL.path}.filter{seen.insert($0).inserted}
        return try JSONEncoder().encode(paths)
    }

    static func remote(_ url:URL)->Bool {
        guard let info=try? URL(fileURLWithPath:url.path).resourceValues(forKeys:[
            .isUbiquitousItemKey,.ubiquitousItemDownloadingStatusKey]) else {return false}
        return info.isUbiquitousItem==true && info.ubiquitousItemDownloadingStatus == .notDownloaded
    }

    static func prepare(_ file:URL)async throws {
        guard remote(file) else {return}
        try Task.checkCancellation()
        try FileManager.default.startDownloadingUbiquitousItem(at:file)
        for _ in 0..<120 {
            try Task.checkCancellation()
            if !remote(file),FileManager.default.isReadableFile(atPath:file.path) {return}
            try await Task.sleep(nanoseconds:250_000_000)
        }
        throw ImportError.bad("乐谱尚未从 iCloud 同步完成，请稍后重试。")
    }

    static func numberedMIDI(_ url:URL)->String? {
        PopScore.midiID(url.lastPathComponent)
    }

    // Probe only deliberately labelled files. A bare 001.mid in Downloads
    // could be any project. Don't enumerate other downloads or use shortcuts.
    static func exportedMIDIs(in directory:URL)->[URL] {
        guard let flags=try? directory.resourceValues(forKeys:[.isDirectoryKey,.isSymbolicLinkKey]),
              flags.isDirectory==true,flags.isSymbolicLink != true else {return []}
        var files=[URL]()
        for song in PopScore.all {
            if Task.isCancelled {break}
            let stem="POP909_\(song.id)_\(song.id)"
            for ext in ["mid","midi"] {
                let url=directory.appendingPathComponent(stem+"."+ext,isDirectory:false)
                if FileManager.default.fileExists(atPath:url.path),
                   let attrs=try? url.resourceValues(forKeys:[.isRegularFileKey,.isSymbolicLinkKey]),
                   attrs.isRegularFile==true,attrs.isSymbolicLink != true,!remote(url) {
                    files.append(url);break
                }
            }
        }
        return files
    }

    // Look up only the conventional package names. Never enumerate the
    // contents of Downloads or add it as a general music library.
    static func packages(in directory:URL,includeCloud:Bool=false)->[URL] {
        let names=["POP909","POP909-Dataset","POP909-Dataset-main","POP909-Dataset-master"]
        return names.flatMap{[$0+".zip",$0]}.compactMap { name -> URL? in
            let url=directory.appendingPathComponent(name)
            guard FileManager.default.fileExists(atPath:url.path),
                  let flags=try? url.resourceValues(forKeys:[.isSymbolicLinkKey,.isDirectoryKey,.isRegularFileKey]),
                  flags.isSymbolicLink != true else {return nil}
            if name.hasSuffix(".zip") {return flags.isRegularFile==true && (includeCloud || !remote(url)) ? url:nil}
            return flags.isDirectory==true ? url:nil
        }
    }

    static func personalCloud(in documents:URL)->[URL] {
        // Look up only dedicated score collections in the user's iCloud
        // Drive. Never walk all of Documents, and never download on search.
        let folders=["Ivory","SheetMusic"].compactMap{name -> URL? in
            let folder=documents.appendingPathComponent(name,isDirectory:true)
            guard let info=try? folder.resourceValues(forKeys:[.isSymbolicLinkKey,.isDirectoryKey]),
                  info.isSymbolicLink != true,info.isDirectory==true else {return nil}
            return folder
        }
        return folders+packages(in:documents,includeCloud:true)
    }
    static func nested(in root:URL)->[URL] {
        guard let files=FileManager.default.enumerator(at:root,includingPropertiesForKeys:[
            .isDirectoryKey,.isRegularFileKey,.isSymbolicLinkKey],
            options:[.skipsHiddenFiles,.skipsPackageDescendants]) else {return []}
        var scores=[URL]()
        let formats=Set(MusicXML.formats+["mid","midi"])
        for case let file as URL in files {
            if Task.isCancelled || scores.count>=5000 {break}
            guard let info=try? file.resourceValues(forKeys:[.isDirectoryKey,.isRegularFileKey,.isSymbolicLinkKey]),
                  info.isSymbolicLink != true else {files.skipDescendants();continue}
            if info.isDirectory==true {
                let name=file.lastPathComponent.lowercased()
                if file.pathExtension.lowercased()=="band" {
                    if files.level>1 {scores.append(file)}
                    files.skipDescendants()
                    continue
                }
                if files.level>=6 || name=="pop909" || (files.level==1 && name.count==3 && Int(name) != nil) {
                    files.skipDescendants()
                }
                continue
            }
            guard files.level>1,info.isRegularFile==true,formats.contains(file.pathExtension.lowercased()) else {continue}
            scores.append(file)
        }
        return scores.sorted{$0.path<$1.path}
    }
}

/// The finder can only return something the player can decode. In particular
/// a PopScore (metadata) is never an item without a corresponding local MIDI.
struct PerformanceItem:Identifiable {
    enum Source {
        case file(URL),packed(ScoreContainer.Zip,String),garage(URL),pop(URL,PopScore),member(ScoreContainer.Zip,String,PopScore)
        case classical(HostedScore,ScoreShelf),study(Study),recording(SongRecording)
    }
    let id:String,title:String,subtitle:String
    let source:Source
    var needsAnalysis=false
    var terms=""
    var estimated=false
    var reduceTracks=false
    var downloaded:URL?
    var quality:EditionQuality?
    var workKey:String?
    // Keep original filenames and editions searchable even when the visible
    // subtitle describes the music rather than an internal export name.
    var practiceSubtitle:String?
    var displaySubtitle:String {practiceSubtitle ?? subtitle}
    var comparisonSubtitle:String?
    func subtitle(comparing:Bool)->String {
        (comparing ? comparisonSubtitle:nil) ?? displaySubtitle
    }
    var needsDownload:Bool {
        if case .classical=source {return downloaded==nil && !bundled}
        return false
    }
    var groupKey:String {PopScore.key(title)}
    var isPop:Bool {
        switch source {case .pop,.member:return true;default:return false}
    }
    var bundled:Bool {
        if case .classical(let score,let shelf)=source {return shelf.bundled(score) != nil}
        return false
    }
    var practiceEntry:Bool {
        if case .packed=source {return true}
        return bundled || isPop || quality?.referenceID != nil
    }
    private enum Preference:Int {
        case complete,prepared,matching,tracks,score,unconfirmed,excerpt,estimate,transcribe
    }
    private var preference:Preference {
        if estimated {return needsAnalysis ? .transcribe:.estimate}
        if isPop {return reduceTracks ? .prepared:.tracks}
        if workKey != nil,let quality,quality.events<8 {return .excerpt}
        if let q=quality,q.compared {
            if q.complete {return .complete}
            if q.referenceID != nil && q.unplayable<=0.01 {return .matching}
            if q.coverage<0.8 || q.unplayable>0.01 {return .excerpt}
            if q.referenceID==nil {return .unconfirmed}
        }
        return .score
    }
    func preferred(to other:PerformanceItem,fullSpan:Double=0)->Bool {
        if preference != other.preference {return preference.rawValue<other.preference.rawValue}
        if preference == .score {
            // With no reference, detect obvious excerpts relative to the
            // whole group. A pairwise duration ratio is not transitive.
            func local(_ item:PerformanceItem)->(Int,Int,Int,Int) {
                guard let q=item.quality else {return (0,0,0,0)}
                let short=fullSpan>=6 && q.playingSpan<fullSpan*0.55
                return (short ? -1:0,q.unplayable>0.01 ? -1:0,q.bothHands ? 1:0,q.pedal ? 1:0)
            }
            if local(self) != local(other) {return local(self)>local(other)}
        } else if let a=quality,let b=other.quality {
            // Differences below one percentage point do not outweigh
            // editorial corrections, e.g. a repeated attack in a pickup.
            func evidence(_ q:EditionQuality)->(Int,Int,Int,Int,Int,Int) {
                (Int(q.melody*100),-Int(q.timingError*100),-Int(q.unplayable*100),
                 Int(q.accompaniment*100),Int(q.coverage*100),q.pedal ? 1:0)
            }
            if evidence(a) != evidence(b) {return evidence(a)>evidence(b)}
        }
        func fallback(_ item:PerformanceItem)->(Int,Int,Int,String) {
            var edition=0
            if case .classical(let score,_)=item.source {
                // Preserve full repeats and prefer a pinned edition when offline status ties.
                edition=score.id.hasSuffix("_no_repeat") ? 2:score.checksum==nil ? 1:0
            }
            return (item.needsDownload ? 1:0,edition,item.rank,item.id)
        }
        return fallback(self)<fallback(other)
    }
    // Read the local reference once, only if another version needs
    // comparison. Leave online-only files alone until explicitly selected.
    func reference()->EditionQuality.Reference? {
        let data:Data?,item:PopScore
        switch source {
        case .pop(let url,let entry):
            guard !LinkedScores.remote(url),let size=try? url.resourceValues(forKeys:[.fileSizeKey]).fileSize,
                  size<=2_000_000 else {return nil}
            data=try? Data(contentsOf:url);item=entry
        case .member(let archive,let path,let entry):
            data=try? archive.member(path,2_000_000);item=entry
        default:return nil
        }
        guard let data,let raw=try? MIDIReader.decode(data,title:item.title) else {return nil}
        return EditionQuality.Reference(raw,id:item.id)
    }
    var rank:Int {
        switch source {
        case .file(let url):
            let stem=url.deletingPathExtension().lastPathComponent
            return PianoEdition.split(stem).edition.flatMap{PianoEdition.allCases.firstIndex(of:$0)} ?? 6
        case .packed:return 6
        case .garage:return 7
        case .pop,.member:return 8
        case .classical:return 9
        case .study:return 10
        case .recording:return needsAnalysis ? 12:11
        }
    }
    var icon:String {
        switch source {
        case .classical:return "music.quarternote.3"
        case .study:return "book"
        case .pop,.member:return "pianokeys"
        case .garage:return "waveform"
        case .file,.packed:return "music.note.list"
        case .recording:return needsAnalysis ? "waveform":"pianokeys"
        }
    }
    func read(progress:@escaping @Sendable (Double)->Void={_ in})async throws->Score {
        try Task.checkCancellation()
        let score:Score
        switch source {
        case .file(let file),.pop(let file,_):
            try await LinkedScores.prepare(file)
        default:break
        }
        switch source {
        case .recording(let song):
            let job=Progress(totalUnitCount:100)
            score=try await withTaskCancellationHandler(operation:{
                try Task.checkCancellation()
                return try song.arrange(job:job){portion in
                    guard !job.isCancelled,!Task.isCancelled else {return false}
                    progress(portion)
                    return true
                }
            },onCancel:{job.cancel()})
        case .classical(let item,let shelf):score=try await item.fetch(in:shelf)
        case .study(let lesson):score=lesson.score
        case .file(let url):
            score=MusicXML.formats.contains(url.pathExtension.lowercased()) ? try MusicXML.read(url):try MIDIReader.read(url)
        case .packed(let archive,let path):
            score=try Self.decode(archive,path,title)
        case .garage(let url):score=try MIDIReader.pianoExcerpt(url)
        case .pop(let url,let item):
            guard let size=try url.resourceValues(forKeys:[.fileSizeKey]).fileSize,size<=8*1024*1024 else {
                throw ImportError.bad("分轨谱超过 8 MB。")
            }
            let data=try Data(contentsOf:url)
            var raw=Self.named(try MIDIReader.decode(data,title:item.title),item)
            raw.url=url
            score=reduceTracks ? try await ScoreHands.arrange(data,raw:raw):raw
        case .member(let archive,let path,let item):
            let data=try archive.member(path,8*1024*1024)
            let raw=Self.named(try MIDIReader.decode(data,title:item.title),item)
            score=reduceTracks ? try await ScoreHands.arrange(data,raw:raw):raw
        }
        try Task.checkCancellation()
        guard score.notes.contains(where:{score.initialTracks.contains($0.track) && (21...108).contains($0.pitch)}) else {
            throw ImportError.bad("这份谱没有可以演奏的钢琴音符。")
        }
        return score
    }
    static func decode(_ archive:ScoreContainer.Zip,_ path:String,_ title:String)throws->Score {
        let bytes=try archive.member(path,8*1024*1024)
        let ext=(path as NSString).pathExtension.lowercased()
        guard !MusicXML.formats.contains(ext) else {
            var score=try MusicXML.decode(bytes,title:title)
            score.title=title
            return score
        }
        return try MIDIReader.decode(bytes,title:title)
    }
    private static func named(_ input:Score,_ item:PopScore)->Score {
        var score=input
        score.title=item.title+" · POP909 "+item.id
        let tracks=score.tracks.filter{["PIANO","MELODY","BRIDGE"].contains($0.sourceName.uppercased())}
        if tracks.contains(where:{$0.sourceName.uppercased()=="PIANO"}) {
            score.initialTracks=Set(tracks.map(\.id))
        }
        return score
    }
}

struct PerformanceLibrary {
    enum Scope:String,CaseIterable {
        case all="全部",songs="歌曲",personal="现成谱",pop="POP909",classic="古典",study="课程"
        var needsRecordings:Bool {self == .all || self == .songs}
        func resolved(for query:String)->Self {
            (self == .all || self == .personal) && PopScore.isCatalogRequest(query) ? .pop:self
        }
    }
    struct Group:Identifiable {
        let id:String
        var first:PerformanceItem
        var others=[PerformanceItem]()
    }
    struct Results {
        var groups=[Group]()
        var catalogOnly=[PopScore]()
        var missing:PopScore?
        var otherScore:PerformanceItem?
        // A matching title in the catalog need not have a file. Return must
        // never open a different song just because it shares a few characters.
        var returnItem:PerformanceItem? {missing==nil ? groups.first?.first:nil}
    }
    private(set) var local=[PerformanceItem]()
    private(set) var pop=[PerformanceItem]()
    private(set) var embeddedCount=0
    private(set) var recordings=[PerformanceItem]()
    private let shelf:ScoreShelf
    private let discovered:[HostedScore]
    private(set) var downloads:[String:URL]
    var offlineCount:Int {shelf.offlineIDs.union(downloads.keys).count}
    var onlineCount:Int {HostedScore.catalog.count+discovered.count}
    var songCount:Int {Set(recordings.map(\.groupKey)).count}
    private let supportsReduction:Bool
    private(set) var collectionIssue:String?
    private var unmatched=[URL]()
    private(set) var cloudArchives=[URL]()
    func prepareCollection(_ id:String,hydrate:(URL)async throws->Void=LinkedScores.prepare)async throws {
        guard PopScore.all.contains(where:{$0.id==id}) else {throw ImportError.bad("无效的曲目编号。")}
        var failure:Error?
        for archive in cloudArchives {
            do {
                try Task.checkCancellation()
                try await hydrate(archive)
                try Task.checkCancellation()
                if Self(roots:[archive]).pop.contains(where:{$0.id=="pop/"+id}) {return}
            } catch is CancellationError {throw CancellationError()}
            catch {failure=error}
        }
        if let failure {throw failure}
        throw ImportError.bad("已同步的个人谱库中没有这份分轨谱。")
    }
    private var titles=[String:PopScore]()

    // A private build can travel without the original library. Shared builds
    // have no such resource. User-linked editions still participate in ranking.
    static var privatePack:URL? {Bundle.main.url(forResource:"Ivory-Personal-POP909",withExtension:"zip")}
    /// Make the local recommendations playable before touching Downloads,
    /// iCloud, recent external volumes, or user-linked folders.
    static func initialIndex(pack:URL?=privatePack,lessons:URL?=nil)async->Self {
        let local=lessons ?? Bundle.main.bundleURL.deletingLastPathComponent().appendingPathComponent("Lessons")
        return Self(files:HostedScore.nearby(nil,recent:[],lessons:local),personalPack:pack)
    }
    static func current(source:URL?,recent:[String],linked:[URL],fullBank:Bool=false)async->Self {
        let base=Bundle.main.bundleURL.deletingLastPathComponent()
        let home=FileManager.default.homeDirectoryForCurrentUser
        let roots=[base.appendingPathComponent("SheetMusic"),
                   home.appendingPathComponent("Music/Ivory"),
                   home.appendingPathComponent("Music/SheetMusic"),
                   home.appendingPathComponent("Library/Application Support/Ivory/SheetMusic")]
        let music=home.appendingPathComponent("Music")
        let downloads=home.appendingPathComponent("Downloads",isDirectory:true)
        let downloaded=fullBank ? []:LinkedScores.exportedMIDIs(in:downloads)+LinkedScores.packages(in:downloads)
        let cloud=LinkedScores.personalCloud(in:home.appendingPathComponent("Library/Mobile Documents/com~apple~CloudDocs"))
        let sources=cloud+downloaded+roots+LinkedScores.packages(in:music)
        let archives=Self.archives(in:music)
        let found=HostedScore.nearby(source,recent:recent,lessons:base.appendingPathComponent("Lessons"))
        return Self(files:found,roots:sources+archives,linked:linked,personalPack:privatePack)
    }
    // AudioFileOpenURL may stall on an unavailable audio service. Never put
    // recording metadata on the path to the sheet music catalog or playback.
    func includingRecordings(linked:[URL],household:Bool)async->Self {
        let music=FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Music")
        let folders=["网易云音乐","QQ音乐","Ivory","SheetMusic"].map{music.appendingPathComponent($0)}
        let recordings=SongRecording.collect(folders:folders,linked:linked,includeHousehold:household)
        var updated=self
        if !Task.isCancelled {updated.indexRecordings(recordings,canAnalyze:SongRecording.canAnalyze)}
        return updated
    }
    private static func archives(in folder:URL)->[URL] {
        ((try? FileManager.default.contentsOfDirectory(at:folder,includingPropertiesForKeys:nil,options:.skipsHiddenFiles)) ?? [])
            .filter{$0.pathExtension.lowercased()=="zip" && $0.lastPathComponent.lowercased().hasPrefix("pop909")}
            .sorted{$0.path<$1.path}
    }
    private static func archive(_ url:URL)throws->ScoreContainer.Zip {
        let attrs=try url.resourceValues(forKeys:[.isRegularFileKey,.fileSizeKey,.isSymbolicLinkKey])
        guard attrs.isRegularFile==true,attrs.isSymbolicLink != true,let size=attrs.fileSize,size<=256*1024*1024 else {
            throw ImportError.bad("曲库压缩包不可读或超过 256 MB。")
        }
        return try ScoreContainer.directory(Data(contentsOf:url,options:.mappedIfSafe),maxEntries:32000)
    }
    private static func playableFile(_ file:URL)->Bool {
        let ext=file.pathExtension.lowercased()
        if LinkedScores.remote(file) {return true}
        if ext=="band" {
            guard let info=try? file.resourceValues(forKeys:[.isDirectoryKey,.isSymbolicLinkKey]) else {return false}
            return info.isDirectory==true && info.isSymbolicLink != true
        }
        guard let attrs=try? file.resourceValues(forKeys:[.isRegularFileKey,.isSymbolicLinkKey,.fileSizeKey]),
              attrs.isRegularFile==true,attrs.isSymbolicLink != true,let size=attrs.fileSize,size>14,
              FileManager.default.isReadableFile(atPath:file.path) else {return false}
        if MusicXML.formats.contains(ext) {return size<=ScoreContainer.limit}
        guard ["mid","midi"].contains(ext),size<64*1024*1024,
              let handle=try? FileHandle(forReadingFrom:file) else {return false}
        defer {try? handle.close()}
        return (try? handle.read(upToCount:4))==Data("MThd".utf8)
    }
    init(files:[URL]=[],roots:[URL]=[],linked:[URL]=[],personalPack:URL?=nil,recordings:[SongRecording]=[],canAnalyze:Bool=true,
         shelf:ScoreShelf = .shared,supportsReduction:Bool=ScoreHands.available,
         isRemote:(URL)->Bool=LinkedScores.remote) {
        self.shelf=shelf
        self.supportsReduction=supportsReduction
        discovered=shelf.discovered()
        downloads=shelf.available(in:HostedScore.catalog+discovered)
        let catalog=Dictionary(uniqueKeysWithValues:PopScore.all.map{($0.id,$0)})
        for item in PopScore.all where titles[item.title]==nil {titles[item.title]=item}
        var byID=[String:PerformanceItem](),seen=Set<URL>(),named=files
        // Only index named scores in a library explicitly linked by the user.
        // No extraction to disk and no scanning arbitrary ZIPs in Downloads.
        var packed=[(String,String,PerformanceItem.Source,Score)]()
        let chosen=Set(linked.map{$0.standardizedFileURL.path})
        var sleeping=[URL]()
        var embedded=Set<String>()
        func addArchive(_ url:URL) -> Bool {
            if isRemote(url) {
                if url.lastPathComponent.lowercased().hasPrefix("pop909") || chosen.contains(url.standardizedFileURL.path) {
                    sleeping.append(url);return true
                }
                return false
            }
            var added=false
            let namedScores=chosen.contains(url.standardizedFileURL.path)
            if !namedScores && !embedded.isEmpty && embedded.count==catalog.count {return true}
            guard let zip=try? Self.archive(url) else {return false}
            var remaining=128*1024*1024
            for path in zip.names.sorted() {
                if Task.isCancelled {return false}
                let parts=path.split(separator:"/")
                guard !path.hasPrefix("/"),!path.contains("\\"),!path.contains(":"),
                      !parts.contains(where:{$0.hasPrefix(".") || $0=="__MACOSX"}),
                      let name=parts.last.map(String.init) else {continue}
                let leaf=name.lowercased()
                if let code=PopScore.midiID(name),let item=catalog[code] {
                    guard parts.count==1 || parts.dropLast().last==Substring(code) || parts.dropLast().last?.lowercased()=="pop909" else {continue}
                    if !namedScores && embedded.contains(code) {continue}
                    byID[code]=Self.popItem(item,.member(zip,path,item));added=true
                    continue
                }
                guard namedScores,!parts.contains(where:{$0.lowercased()=="pop909"}),
                      !(leaf as NSString).deletingPathExtension.allSatisfy(\.isNumber),remaining>0,
                      (["mid","midi"]+MusicXML.formats).contains((leaf as NSString).pathExtension) else {continue}
                let stem=(name as NSString).deletingPathExtension
                let title=HostedScore.query(stem)
                guard !title.isEmpty,let parsed=try? PerformanceItem.decode(zip,path,title),
                      parsed.notes.contains(where:{parsed.initialTracks.contains($0.track) && (21...108).contains($0.pitch)})
                else {continue}
                remaining-=max(4096,parsed.notes.count*MemoryLayout<Note>.stride)
                packed.append((url.standardizedFileURL.path+"#"+path,stem,.packed(zip,path),parsed))
                added=true
            }
            return added
        }
        var scanned=Set<String>()
        if let personalPack,addArchive(personalPack) {
            embedded=Set(byID.keys)
            embeddedCount=byID.count
            scanned.insert(personalPack.standardizedFileURL.path)
        }
        for root in roots+linked {
            if Task.isCancelled {return}
            let path=root.standardizedFileURL.path
            guard scanned.insert(path).inserted else {continue}
            var collected=false
            if root.pathExtension.lowercased()=="zip" {collected=addArchive(root)}
            else if let code=LinkedScores.numberedMIDI(root),let item=catalog[code] {
                if !chosen.contains(path) && embedded.contains(code) {continue}
                if Self.playableFile(root) {
                    seen.insert(root.standardizedFileURL)
                    byID[code]=Self.popItem(item,.pop(root,item));collected=true
                }
            }
            else if chosen.contains(path),(["mid","midi","band"]+MusicXML.formats).contains(root.pathExtension.lowercased()),
                    Self.playableFile(root) {
                named.append(root);collected=true
            }
            else {
                let packages=LinkedScores.packages(in:root)
                for archive in Self.archives(in:root) where scanned.insert(archive.standardizedFileURL.path).inserted {
                    if addArchive(archive) {collected=true}
                }
                var map=PopScore.files(in:root)
                for folder in packages where folder.pathExtension.isEmpty && folder.lastPathComponent.lowercased() != "pop909" {
                    map.merge(PopScore.files(in:folder)){_,new in new}
                }
                for (code,url) in map {
                    if !chosen.contains(path) && embedded.contains(code) {continue}
                    guard let item=catalog[code],Self.playableFile(url) else {continue}
                    seen.insert(url.standardizedFileURL)
                    byID[code]=Self.popItem(item,.pop(url,item));collected=true
                }
                var other=HostedScore.nearby(nil,recent:[],lessons:root).filter{!map.values.contains($0)}
                if chosen.contains(path) {other+=LinkedScores.nested(in:root)}
                named+=other
                collected=collected || !other.isEmpty
            }
            if chosen.contains(path) && !collected {unmatched.append(root)}
        }
        cloudArchives=sleeping
        pop=byID.keys.sorted().compactMap{byID[$0]}
        var references=[String:EditionQuality.Reference](),inspected=Set<String>()
        func describe(_ key:String,_ stem:String,_ source:PerformanceItem.Source,_ parsed:Score?,parent:String,xml:Bool,remote:Bool=false)->PerformanceItem {
            let title=HostedScore.query(stem)
            let variant=stem.hasPrefix(title) ? String(stem.dropFirst(title.count)).trimmingCharacters(in:CharacterSet(charactersIn:" -·")):""
            let artist=titles[title]?.artist ?? (stem.contains(" - ") ? stem.components(separatedBy:" - ")[0]:"")
            let inferred=parsed?.isCover==true && parsed?.referenceName==nil
            let kind=xml ? "MusicXML":key.lowercased().hasSuffix(".band") ? "GarageBand":inferred ? "音频估谱":parsed?.referenceName ?? "MIDI"
            var quality:EditionQuality?
            if let parsed,!inferred {
                let code=titles[title]?.id
                if let code,let source=byID[code],inspected.insert(code).inserted {
                    references[code]=source.reference()
                }
                quality=EditionQuality(parsed,against:code.flatMap{references[$0]})
            }
            let origin=quality?.referenceID.map{"POP909 "+$0} ?? (remote ? "iCloud · "+kind:kind)
            let detail=[artist,variant.isEmpty ? parent:variant,origin].filter{!$0.isEmpty}.joined(separator:" · ")
            var result=PerformanceItem(id:key,title:title,subtitle:detail,source:source,
                                       terms:PopScore.songTerms(title,artist),estimated:inferred,quality:quality)
            if !inferred,let work=HostedScore.localWork(stem) {
                // Preserve the movement in the visible title as well as in
                // the grouping key. A filename alone never verifies notes.
                result=PerformanceItem(id:key,title:work.title,subtitle:detail,source:source,
                    terms:stem+" "+work.searchable,quality:quality,workKey:work.workKey)
            }
            if let parsed,parsed.isCover {
                let content=parsed.practiceDetail
                let length=quality.map{$0.compared && $0.coverage<0.8}==true ? "片段":""
                result.practiceSubtitle=[artist,length,content].filter{!$0.isEmpty}.joined(separator:" · ")
            }
            return result
        }
        // Compare sibling exports only, reusing the normal indexing pass.
        var siblings=[String:(index:Int,notes:[Note],edition:PianoEdition)]()
        for file in named where seen.insert(file.standardizedFileURL).inserted && Self.playableFile(file) {
            let stem=file.deletingPathExtension().lastPathComponent
            let xml=MusicXML.formats.contains(file.pathExtension.lowercased())
            let remote=LinkedScores.remote(file)
            let parsed=remote ? nil:(xml ? try? MusicXML.read(file):try? MIDIReader.read(file))
            if parsed==nil && !remote {continue}
            if parsed?.isNight==true {
                let name=HostedScore.query(stem)
                local.append(PerformanceItem(id:file.standardizedFileURL.path,title:name,
                                             subtitle:"GarageBand · 只弹钢琴伴奏",source:.garage(file),
                                             terms:PopScore.songTerms(name,titles[name]?.artist ?? "")))
                continue
            }
            let result=describe(file.standardizedFileURL.path,stem,.file(file),parsed,
                                parent:file.deletingLastPathComponent().lastPathComponent,xml:xml,remote:remote)
            local.append(result)
            if let parsed,parsed.hasHarmony,let edition=PianoEdition.split(stem).edition,
               edition == .revised || edition == .chords {
                let key=PianoEdition.recentKey(file)
                let entry=(index:local.count-1,notes:parsed.notes,edition:edition)
                if let other=siblings.removeValue(forKey:key),other.edition != edition {
                    let (new,old)=edition == .revised ? (entry,other):(other,entry)
                    if let t=EditionQuality.extraAttack(new.notes,over:old.notes) {
                        let time=t<60 ? String(format:"%.1f 秒",t):Keys.position(t)
                        local[new.index].comparisonSubtitle="旋律配和弦 · "+time+"处多一次落键"
                        local[old.index].comparisonSubtitle="旋律配和弦 · 修订前"
                    }
                } else {siblings[key]=entry}
            }
        }
        for (id,stem,source,parsed) in packed {
            let item=describe(id,stem,source,parsed,parent:"ZIP",xml:parsed.printed != nil)
            local.append(item)
        }
        local.sort{($0.estimated ? 1:0,$0.rank,$0.title)<($1.estimated ? 1:0,$1.rank,$1.title)}
        indexRecordings(recordings,canAnalyze:canAnalyze)
    }
    private mutating func indexRecordings(_ recordings:[SongRecording],canAnalyze:Bool) {
        self.recordings=[]
        collectionIssue=nil
        if let root=unmatched.first(where:{root in !recordings.contains(where:{$0.url.path.hasPrefix(root.path+"/")})}) {
            collectionIssue="「"+root.lastPathComponent+"」中没有找到可用的乐谱或录音。"
        }
        for recording in recordings {
            if Task.isCancelled {return}
            let ready=recording.prepared
            if !ready && !canAnalyze {
                collectionIssue="本机缺少音频估谱模型，仅显示已备好的曲目。"
                continue
            }
            let subtitle=[recording.artist,recording.origin,ready ? "音频估谱 · 已就绪":"首次需估谱"].filter{!$0.isEmpty}.joined(separator:" · ")
            self.recordings.append(PerformanceItem(id:"audio/"+recording.sheet.lastPathComponent,
                title:recording.title,subtitle:subtitle,source:.recording(recording),needsAnalysis:!ready,
                terms:PopScore.songTerms(recording.title,recording.artist),estimated:true))
        }
        self.recordings.sort{($0.rank,$0.title,$0.id)<($1.rank,$1.title,$1.id)}
    }
    private static func popItem(_ item:PopScore,_ source:PerformanceItem.Source,hands:Bool=false)->PerformanceItem {
        let detail=hands ? "旋律与伴奏已分给左右手":"可单独听旋律或伴奏"
        return PerformanceItem(id:(hands ? "hands/pop/":"pop/")+item.id,title:item.title,
                               subtitle:item.artist+" · "+detail+" · POP909 "+item.id,source:source,reduceTracks:hands)
    }

    // Recents are references to editions, not queries. A different file with
    // the same title must not silently replace the one the player opened.
    func item(withID id:String)->PerformanceItem? {
        if id.hasPrefix("hands/pop/") || id.hasPrefix("pop/") {
            let hands=id.hasPrefix("hands/")
            guard !hands || supportsReduction,
                  let raw=pop.first(where:{(hands ? "hands/"+$0.id:$0.id)==id}) else {return nil}
            switch raw.source {
            case .pop(_,let entry),.member(_,_,let entry):return Self.popItem(entry,raw.source,hands:hands)
            default:return nil
            }
        }
        if id.hasPrefix("hosted/") {
            guard let score=(HostedScore.catalog+discovered).first(where:{"hosted/"+$0.id==id}) else {return nil}
            return PerformanceItem(id:id,title:score.title,subtitle:score.composer,
                source:.classical(score,shelf),downloaded:downloads[score.id])
        }
        if let study=Study.path.first(where:{"study/\($0.id)"==id}) {
            return PerformanceItem(id:id,title:study.title,subtitle:study.level.title,source:.study(study))
        }
        return local.first{$0.id==id} ?? recordings.first{$0.id==id}
    }
    static func reopen(_ id:String,recent:[String],linked:[URL],household:Bool)async throws->Score {
        try Task.checkCancellation()
        let index:Self
        if id.hasPrefix("audio/") {
            index=await Self().includingRecordings(linked:linked,household:household)
        } else if id.hasPrefix("hosted/") || id.hasPrefix("study/") {
            index=Self()
        } else {
            // Use the embedded pack without scanning other volumes. A user
            // linked folder may contain an override of an embedded entry.
            if linked.isEmpty,(id.hasPrefix("hands/pop/") || id.hasPrefix("pop/")),
               let pack=privatePack,let entry=Self(personalPack:pack).item(withID:id) {
                return try await entry.read()
            }
            index=await current(source:nil,recent:recent,linked:linked)
        }
        try Task.checkCancellation()
        guard let entry=index.item(withID:id) else {
            throw ImportError.bad("找不到上次打开的版本，请检查原曲库或重新找谱。")
        }
        return try await entry.read()
    }

    func search(_ term:String,in selected:Scope,downloadedOnly:Bool=false,online:[HostedScore]=[])->Results {
        let text=PopScore.simplified(term).trimmingCharacters(in:.whitespacesAndNewlines)
        let scope=selected.resolved(for:text)
        let hits=text.isEmpty ? PopScore.Matches():PopScore.find(text)
        let matches=hits.items
        let ids=Set(matches.map(\.id)),names=Set(matches.map(\.title))
        var results=Results(),slots=[String:Int]()
        func sortedEditions(_ items:[PerformanceItem])->[PerformanceItem] {
            let span=items.compactMap{$0.quality?.playingSpan}.max() ?? 0
            return items.sorted{$0.preferred(to:$1,fullSpan:span)}
        }
        func append(_ item:PerformanceItem,group:String?=nil) {
            let key=group ?? item.id
            if let i=slots[key] {results.groups[i].others.append(item)}
            else {slots[key]=results.groups.count;results.groups.append(Group(id:key,first:item))}
        }
        let songs=scope == .songs
        let audioMatches=(scope == .all || songs) ? recordings.filter{
            text.isEmpty || names.contains($0.title) || HostedScore.matches($0.terms,text)
        }:[]
        let matchedTitles=Set(audioMatches.map(\.groupKey))
        let classicScope=scope == .all || scope == .classic || scope == .personal
        let catalog=classicScope ? HostedScore.find(text):[]
        let explicitSource=text.lowercased().split(whereSeparator:\.isWhitespace).contains{
            ["mutopia","asap","musicxml","midi"].contains(String($0))
        }
        var works=Set(catalog.map(\.workKey))
        if classicScope || songs {
            for item in local {
                if let key=item.workKey,!songs {
                    let fields=item.title+" "+item.subtitle+(explicitSource ? "":" "+item.terms)
                    guard (!explicitSource && works.contains(key)) || text.isEmpty || HostedScore.matches(fields,text)
                    else {continue}
                    append(item,group:"hosted/"+key)
                    works.insert(key)
                    continue
                }
                if scope == .classic {continue}
                if scope == .personal && item.estimated {continue}
                let match=matchedTitles.contains(item.groupKey)
                guard match || (!songs && (text.isEmpty || names.contains(item.title) ||
                    HostedScore.matches(item.title+" "+item.subtitle+" "+item.terms,text))) else {continue}
                append(item,group:"song/"+item.groupKey)
            }
        }
        if scope == .all || scope == .personal || scope == .pop || songs {
            if scope == .pop {
                for item in local {
                    guard let id=item.quality?.referenceID,text.isEmpty || ids.contains(id) else {continue}
                    append(item,group:"pop/"+id)
                }
            }
            for item in pop {
                guard matchedTitles.contains(item.groupKey) || (!songs && (text.isEmpty || ids.contains(String(item.id.suffix(3))))) else {continue}
                let group=scope == .pop ? item.id:"song/"+item.groupKey
                if supportsReduction {
                    switch item.source {
                    case .pop(_,let entry),.member(_,_,let entry):
                        append(Self.popItem(entry,item.source,hands:true),group:group)
                    default:break
                    }
                }
                append(item,group:group)
            }
        }
        if classicScope {
            let saved=discovered.filter{text.isEmpty || HostedScore.matches($0.searchable,text)}
            // If one source alone knows the alias, include the same
            // movement's offline editions as well. Respect source filters.
            let related=explicitSource || text.isEmpty ? []:works.sorted().flatMap{HostedScore.related(to:$0)}
            let matches=saved+online+catalog+related
            var seen=Set<String>()
            for entry in matches where seen.insert(entry.id).inserted && (!downloadedOnly || downloads[entry.id] != nil || shelf.bundled(entry) != nil) {
                let file=downloads[entry.id]
                let item=PerformanceItem(id:"hosted/"+entry.id,title:entry.title,
                    subtitle:entry.composer+" · "+(shelf.bundled(entry) != nil ? "内置":entry.sourceLabel),source:.classical(entry,shelf),downloaded:file)
                append(item,group:"hosted/"+entry.workKey)
            }
        }
        if scope == .all || songs {
            for item in audioMatches {append(item,group:"song/"+item.groupKey)}
        }
        for i in results.groups.indices where !results.groups[i].others.isEmpty {
            let group=results.groups[i]
            let versions=sortedEditions([group.first]+group.others)
            results.groups[i].first=versions[0]
            results.groups[i].others=Array(versions.dropFirst())
        }
        // Keep exact sheet files and offline editions ahead of network
        // transfers, and both ahead of any optional audio transcription.
        func tier(_ item:PerformanceItem)->Int {
            if !item.estimated {return item.needsDownload ? 1:0}
            return item.needsAnalysis ? 3:2
        }
        results.groups.sort{tier($0.first)<tier($1.first)}
        if scope == .all || scope == .study || (scope == .personal && !text.isEmpty) {
            for study in Study.path where HostedScore.matches(study.title+" "+study.level.title+" 课程",text) {
                append(PerformanceItem(id:"study/\(study.id)",title:study.title,subtitle:study.level.title+" · 第"+String(study.number)+"课",source:.study(study)))
            }
        }
        if scope == .pop {
            results.catalogOnly=(text.isEmpty ? PopScore.all:matches).filter{slots["pop/"+$0.id]==nil}
        }
        if scope != .classic && scope != .study {
            // Joining by ID and merging editions above loses the lookup's
            // exact-first order. Restore it without reordering editions.
            if !hits.exact.isEmpty {
                let exactTitles=Set(hits.exact.map(\.title))
                let exact=results.groups.filter{exactTitles.contains($0.first.title)}
                if !exact.isEmpty {
                    results.groups=exact
                    results.catalogOnly.removeAll{!exactTitles.contains($0.title)}
                } else if hits.exact.count==1 {
                    results.missing=hits.exact.first
                }
            } else if results.groups.isEmpty && matches.count==1 {
                results.missing=matches.first
            }
        }
        // Offer an explicitly labelled local edition. A missing POP909
        // score still has no implicit Return action or audio transcription.
        if scope == .pop,let missing=results.missing {
            let title=PopScore.key(missing.title)
            results.otherScore=sortedEditions(local.filter{!$0.estimated && $0.groupKey==title}).first
        }
        return results
    }
}
