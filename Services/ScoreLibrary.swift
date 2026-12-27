import Foundation
import CryptoKit

final class ScoreTransport:NSObject,URLSessionTaskDelegate {
    private static let session:URLSession = {
        let config=URLSessionConfiguration.ephemeral
        config.httpShouldSetCookies=false
        config.httpCookieStorage=nil
        config.urlCache=nil
        config.httpMaximumConnectionsPerHost=2
        config.timeoutIntervalForRequest=14
        config.timeoutIntervalForResource=32
        return URLSession(configuration:config,delegate:ScoreTransport(),delegateQueue:nil)
    }()
    func urlSession(_ session:URLSession,task:URLSessionTask,willPerformHTTPRedirection response:HTTPURLResponse,
                    newRequest request:URLRequest,completionHandler:@escaping (URLRequest?)->Void) {
        completionHandler(nil)
    }
    static func retrieve(_ url:URL,limit:Int)async throws->Data {
        let start=SuspendingClock.now
        // A dropped connection can fail before the first byte arrives.
        // Retry short failures only. Never relax TLS, retry invalid scores,
        // or make the user wait on a second long timeout.
        for delay:UInt64 in [450_000_000,1_250_000_000,2_200_000_000] {
            do {
                return try await download(url,limit:limit)
            } catch let error as URLError where [.networkConnectionLost,.cannotConnectToHost,.secureConnectionFailed].contains(error.code) {
                try Task.checkCancellation()
                guard start.duration(to:.now) < .seconds(18) else {throw error}
                try await Task.sleep(nanoseconds:delay)
            }
        }
        return try await download(url,limit:limit)
    }
    private static func download(_ url:URL,limit:Int)async throws->Data {
        try Task.checkCancellation()
        guard url.scheme=="https" else {throw ImportError.bad("谱源地址无效。")}
        let (bytes,response)=try await session.bytes(from:url)
        defer {bytes.task.cancel()}
        guard let http=response as? HTTPURLResponse,http.statusCode==200,http.url==url else {
            throw ImportError.bad("谱库暂时不可用，请稍后重试。")
        }
        guard response.expectedContentLength<=limit else {throw ImportError.bad("下载内容过大。")}
        var data=Data()
        for try await byte in bytes {
            guard data.count<limit else {throw ImportError.bad("下载内容过大。")}
            data.append(byte)
        }
        try Task.checkCancellation()
        return data
    }
}

/// Only individually pinned, historical public-domain editions are bundled.
/// One failed extraction must not hide the other playable scores.
private enum Recital {
    static let editions:[String:(bytes:Data,digest:String)] = {
        let file=Bundle.main.url(forResource:"Recital",withExtension:"zip") ?? URL(fileURLWithPath:"Resources/Recital.zip")
        guard let data=try? Data(contentsOf:file),let zip=try? ScoreContainer.directory(data,maxEntries:512) else {return [:]}
        var result=[String:(Data,String)]()
        for item in HostedScore.mutopia {
            let name=String(item.id.dropFirst("mutopia/".count))+".mid"
            if let digest=item.checksum,let bytes=try? zip.member(name,item.limit),item.matchesEdition(bytes) {result[item.id]=(bytes,digest)}
        }
        return result
    }()
}

struct ScoreShelf:Sendable {
    var includesRecital=false
    var offlineIDs:Set<String> {includesRecital ? Set(Recital.editions.keys):[]}
    func bundled(_ score:HostedScore)->Data? {
        guard includesRecital,let edition=Recital.editions[score.id],score.checksum==edition.digest else {return nil}
        return edition.bytes
    }
    let directory:URL
    static let shared=Self(includesRecital:true,directory:FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Application Support/Ivory/OnlineScores-v1",isDirectory:true))

    func file(_ item:HostedScore)->URL {
        // The remote title and server-provided filename are never used as paths.
        let key=item.id.map{ $0.isLetter || $0.isNumber || $0=="-" ? $0:"_" }
        return directory.appendingPathComponent(String(key)).appendingPathExtension(item.isMIDI ? "mid":"musicxml")
    }
    private struct Receipt:Codable {
        let digest:String
        let listing:MutopiaListing?
    }
    private func receipt(_ item:HostedScore)->URL {
        directory.appendingPathComponent("."+file(item).lastPathComponent+".json")
    }
    private func proof(_ path:URL)->Receipt? {
        guard let data=read(path,limit:8192) else {return nil}
        return try? JSONDecoder().decode(Receipt.self,from:data)
    }
    func discovered()->[HostedScore] {
        guard usable,let files=try? FileManager.default.contentsOfDirectory(atPath:directory.path) else {return []}
        let known=Set(HostedScore.catalog.map(\.id))
        return files.sorted().compactMap { name in
            guard name.hasPrefix(".mutopia_"),name.hasSuffix(".mid.json"),
                  let entry=proof(directory.appendingPathComponent(name))?.listing?.score,
                  !known.contains(entry.id),name==receipt(entry).lastPathComponent,stored(entry) != nil else {return nil}
            return entry
        }
    }
    private var usable:Bool {
        guard let info=try? directory.resourceValues(forKeys:[.isDirectoryKey,.isSymbolicLinkKey]) else {return false}
        return info.isDirectory==true && info.isSymbolicLink != true
    }
    private func read(_ path:URL,limit:Int)->Data? {
        guard let info=try? path.resourceValues(forKeys:[.isRegularFileKey,.isSymbolicLinkKey,.fileSizeKey]),
              info.isRegularFile==true,info.isSymbolicLink != true,let size=info.fileSize,
              (1...limit).contains(size),let bytes=try? Data(contentsOf:path),bytes.count==size else {return nil}
        return bytes
    }
    func stored(_ item:HostedScore)->Data? {
        guard usable,let bytes=read(file(item),limit:item.limit) else {return nil}
        // For unpinned editions use the digest recorded on first open. Check the
        // bytes we successfully opened, without reparsing every score on ⌘F.
        if item.checksum==nil {
            guard let saved=proof(receipt(item)),saved.listing==item.listing,
                  saved.digest==HostedScore.digest(bytes) else {return nil}
        }
        return bytes
    }
    func available(in scores:[HostedScore]=HostedScore.catalog)->[String:URL] {
        guard usable,let files=try? FileManager.default.contentsOfDirectory(atPath:directory.path),!files.isEmpty else {return [:]}
        let names=Set(files)
        var valid=[String:URL]()
        for item in scores where names.contains(file(item).lastPathComponent) {
            if Task.isCancelled {break}
            guard let bytes=stored(item),item.checksum==nil || item.matchesEdition(bytes) else {continue}
            valid[item.id]=file(item)
        }
        return valid
    }
    func save(_ data:Data,for item:HostedScore)throws {
        try FileManager.default.createDirectory(at:directory,withIntermediateDirectories:true)
        let dst=file(item)
        let paths=item.checksum==nil ? [dst,receipt(item)]:[dst]
        guard usable,paths.allSatisfy({(try? $0.resourceValues(forKeys:[.isSymbolicLinkKey]))?.isSymbolicLink != true}) else {
            throw ImportError.bad("无法存入下载目录。")
        }
        try data.write(to:dst,options:.atomic)
        if item.checksum==nil {
            let info=Receipt(digest:HostedScore.digest(data),listing:item.listing)
            try JSONEncoder().encode(info).write(to:receipt(item),options:.atomic)
        }
    }
}

struct HostedScore:Identifiable,Sendable {
    let id:String
    let title:String
    let composer:String
    let searchable:String
    let url:URL
    var checksum:String?=nil
    var edition:String?=nil
    var listing:MutopiaListing?=nil
    var isMIDI:Bool {checksum != nil || listing != nil}
    var sourceLabel:String {isMIDI ? "Mutopia · MIDI":"ASAP · MusicXML"}
    var limit:Int {isMIDI ? 1024*1024:ScoreContainer.limit}
    // Use the same key across the two catalogues only when both the
    // work and the movement are identified. A BWV or opus alone can
    // refer to several separate pieces.
    var workKey:String {
        if !isMIDI {return id.hasSuffix("_no_repeat") ? String(id.dropLast("_no_repeat".count)):id}
        guard checksum != nil else {return id}
        let parts=composer.components(separatedBy:" · ")
        guard let author=parts.first,parts.count>=2 else {return id}
        let work=parts[1]
        let number=work.split(separator:" ").last.map(String.init) ?? ""
        switch author {
        case "巴赫" where work.hasPrefix("BWV "):
            if title.hasSuffix("赋格") {return "Bach/Fugue/bwv_"+number}
            if title.hasSuffix("前奏曲") {return "Bach/Prelude/bwv_"+number}
        case "贝多芬":
            let sonatas=["Op. 2 No. 1":"1","Op. 10 No. 1":"5","Op. 10 No. 2":"6","Op. 13":"8",
                         "Op. 31 No. 2":"17","Op. 49 No. 1":"19","Op. 49 No. 2":"20","Op. 57":"23",
                         "Op. 78":"24","Op. 79":"25","Op. 90":"27"]
            if let piece=sonatas[work],let movement=["第一乐章","第二乐章","第三乐章","第四乐章"].firstIndex(where:{title.hasSuffix($0)}) {
                return "Beethoven/Piano_Sonatas/"+piece+"-"+String(movement+1)
            }
        case "肖邦":
            if work=="Op. 28 No. 4" {return "Chopin/Prelude/28-4"}
            if work=="Op. 35",parts.last=="IV" {return "Chopin/Sonata_2/4th"}
            for opus in ["10","25"] where work.hasPrefix("Op. "+opus+" No. ") {
                return "Chopin/Etudes_op_"+opus+"/"+number
            }
        case "舒伯特":
            if work=="D. 780 No. 3" {return "Schubert/Moment_musical_no_3"}
            if work.hasPrefix("D. 899 No. ") {return "Schubert/Impromptu_op.90_D.899/"+number}
            if work.hasPrefix("D. 935 No. ") {return "Schubert/Impromptu_op142/"+number}
        default:break
        }
        return id
    }
    // Use only individually checked transcriptions of identified historical
    // public domain editions. A website title alone is not a score.
    static let mutopia:[Self] = {
        let file=Bundle.main.url(forResource:"Mutopia",withExtension:"tsv") ?? URL(fileURLWithPath:"Resources/Mutopia.tsv")
        guard let contents=try? String(contentsOf:file,encoding:.utf8) else {return []}
        var seen=Set<String>()
        return contents.split(separator:"\n").compactMap{row in
            // ID, display title, composer, work, edition year bound, source
            // path, digest, original title and aliases, edition record.
            let f=row.split(separator:"\t").map(String.init)
            guard f.count==9,Int(f[0]) != nil,let year=Int(f[4]),(1600...1930).contains(year),
                  f[6].count==64,f[6].allSatisfy(\.isHexDigit),
                  let url=MutopiaListing.midiURL(f[5]),
                  seen.insert(f[0]).inserted else {return nil}
            let name=f[1].components(separatedBy:" · ")[0]
            let terms=[f[1],f[2],f[3],f[7],"Mutopia 公版 MIDI",PopScore.songTerms(name,f[2])]
            return Self(id:"mutopia/"+f[0],title:f[1],composer:f[2]+" · "+f[3],
                        searchable:terms.joined(separator:" "),url:url,checksum:f[6],edition:f[8])
        }
    }()
    static let origin=URL(string:"https://github.com/fosfrancesco/asap-dataset")!
    static let license=URL(string:"https://creativecommons.org/licenses/by-nc-sa/4.0/")!
    static func nearby(_ source:URL?,recent:[String],lessons:URL?=nil)->[URL] {
        let formats=MusicXML.formats+["mid","midi","band"]
        var files=[URL]()
        if let source {
            let folder=source.deletingLastPathComponent()
            let title=source.deletingPathExtension().lastPathComponent
            for stem in [title,query(title)] where !stem.isEmpty && stem != "." && stem != ".." {
                let base=folder.appendingPathComponent(stem)
                files+=formats.map{base.appendingPathExtension($0)}
            }
        }
        files+=recent.map{URL(fileURLWithPath:$0)}
        if let lessons,let entries=try? FileManager.default.contentsOfDirectory(at:lessons,
                includingPropertiesForKeys:[.isRegularFileKey],options:.skipsHiddenFiles) {
            files+=entries.filter{formats.contains($0.pathExtension.lowercased()) &&
                ($0.pathExtension.lowercased()=="band" || (try? $0.resourceValues(forKeys:[.isRegularFileKey]).isRegularFile)==true)}
                .sorted{$0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending}
        }
        var seen=Set<URL>()
        return files.filter {url in
            formats.contains(url.pathExtension.lowercased()) && seen.insert(url.standardizedFileURL).inserted &&
                FileManager.default.fileExists(atPath:url.path)
        }
    }
    private static let authors=[
        "Bach":"巴赫","Balakirev":"巴拉基列夫","Beethoven":"贝多芬","Brahms":"勃拉姆斯",
        "Chopin":"肖邦","Debussy":"德彪西","Glinka":"格林卡","Haydn":"海顿","Liszt":"李斯特",
        "Mozart":"莫扎特","Prokofiev":"普罗科菲耶夫","Rachmaninoff":"拉赫玛尼诺夫",
        "Ravel":"拉威尔","Schubert":"舒伯特","Schumann":"舒曼","Scriabin":"斯克里亚宾"]
    private static let types=[
        "Prelude":"前奏曲","Fugue":"赋格","Piano_Sonatas":"钢琴奏鸣曲","Keyboard_Sonatas":"键盘奏鸣曲",
        "Italian_concerto":"意大利协奏曲","Ballades":"叙事曲","Polonaises":"波兰舞曲","Scherzos":"谐谑曲",
        "Images_Book_1":"意象集 第一册","Barcarolle":"船歌","The_Lark":"云雀","Hungarian_Rhapsodies":"匈牙利狂想曲",
        "Toccata":"托卡塔","Sonatas":"奏鸣曲","Miroirs":"镜","Transcendental_Etudes":"超技练习曲"]
    static func normalize(_ s:String)->String {
        s.folding(options:[.diacriticInsensitive,.caseInsensitive,.widthInsensitive],locale:Locale(identifier:"en_US_POSIX"))
            .filter{$0.isLetter || $0.isNumber}
    }
    static func matches(_ title:String,_ term:String)->Bool {
        let base=normalize(title)
        return term.split(whereSeparator:{$0.isWhitespace}).allSatisfy{base.contains(normalize(String($0)))}
    }
    static func query(_ title:String)->String {
        let parts=title.components(separatedBy:" - ")
        let name=(parts.last ?? title).components(separatedBy:" · ").first?.trimmingCharacters(in:.whitespaces) ?? title
        return PianoEdition.split(name).title
    }
    static var all:[Self] = {
        let file=Bundle.main.url(forResource:"ASAP",withExtension:"txt") ?? URL(fileURLWithPath:"Resources/ASAP.txt")
        guard let contents=try? String(contentsOf:file,encoding:.utf8) else {return []}
        var items=[Self]()
        for path in contents.split(separator:"\n").map(String.init) {
            let fields=path.components(separatedBy:"/")
            guard fields.count>=2,!fields.contains(".."),let cn=authors[fields[0]],
                  let url=URL(string:"https://raw.githubusercontent.com/fosfrancesco/asap-dataset/master/"+path+"/xml_score.musicxml") else {continue}
            var name=types[fields[1]] ?? fields[1].replacingOccurrences(of:"_",with:" ")
            for (source,target) in [("Etudes","练习曲"),("Impromptu","即兴曲"),("Preludes","前奏曲"),("Sonata","奏鸣曲")] {
                name=name.replacingOccurrences(of:source,with:target)
            }
            if fields.count>=3 {name+="  "+fields.dropFirst(2).joined(separator:" · ").replacingOccurrences(of:"_",with:" ").replacingOccurrences(of:"bwv",with:"BWV")}
            if path=="Bach/Prelude/bwv_846" {name="C 大调前奏曲  BWV 846"}
            if path=="Mozart/Piano_Sonatas/11-3" {name="土耳其进行曲  K. 331 · III"}
            if path=="Beethoven/Piano_Sonatas/14-3" {name="月光奏鸣曲  Op. 27 No. 2 · III"}
            let aliases=path.hasPrefix("Bach/") ? "平均律":""
            items.append(Self(id:path,title:name,composer:cn+" · "+fields[0],
                              searchable:path+" "+cn+name+aliases+" ASAP MusicXML",url:url))
        }
        let first=["Bach/Prelude/bwv_846","Mozart/Piano_Sonatas/11-3","Chopin/Etudes_op_10/3","Beethoven/Piano_Sonatas/14-3"]
        return items.sorted{(first.firstIndex(of:$0.id) ?? 99,$0.id)<(first.firstIndex(of:$1.id) ?? 99,$1.id)}
    }()
    static let catalog=mutopia+all
    // A translated title may omit a movement number, or denote more than
    // one work. Accept only an exact, unambiguous title with composer or
    // a full movement title. Do not join bare opus numbers or nicknames.
    private static let localTitles:[String:Self] = {
        var byName=[String:Self](),ambiguous=Set<String>()
        for entry in catalog {
            let composer=entry.composer.components(separatedBy:" · ")[0]
            var names=[composer+entry.title,entry.title+composer]
            if entry.title.contains("乐章") || entry.title.contains("BWV ") {names.append(entry.title)}
            for name in names {
                let key=normalize(name)
                if let other=byName[key],other.workKey != entry.workKey {ambiguous.insert(key)}
                else {byName[key]=entry}
            }
        }
        for key in ambiguous {byName[key]=nil}
        return byName
    }()
    static func localWork(_ stem:String)->Self? {localTitles[normalize(PianoEdition.split(stem).title)]}
    private static let editions=Dictionary(grouping:catalog,by:\.workKey)
    static func related(to key:String)->[Self] {editions[key] ?? []}
    private static let index=catalog.map { item in
        (text:normalize(item.searchable),numbers:Set(item.searchable.split(whereSeparator:{!$0.isNumber}).map(String.init)))
    }
    static func find(_ term:String)->[Self] {
        let words=PopScore.simplified(term).split(whereSeparator:{$0.isWhitespace})
            .map{normalize(String($0))}.filter{!$0.isEmpty}
        if words.isEmpty {return term.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty ? catalog:[]}
        if term.hasPrefix("#") || term.lowercased().hasPrefix("pop909") {return []}
        return catalog.indices.compactMap {i in
            let match=words.allSatisfy { word in
                word.allSatisfy(\.isNumber) ? index[i].numbers.contains(word):index[i].text.contains(word)
            }
            return match ? catalog[i]:nil
        }
    }
    func fetch(in shelf:ScoreShelf = .shared,request:((URL)async throws->Data)?=nil)async throws->Score {
        try Task.checkCancellation()
        if let data=shelf.bundled(self) ?? shelf.stored(self),let score=try? decode(data) {
            try Task.checkCancellation()
            return score
        }
        let data:Data
        if let request {data=try await request(url)}
        else {data=try await ScoreTransport.retrieve(url,limit:limit)}
        try Task.checkCancellation()
        var score=try decode(data)
        try Task.checkCancellation()
        do {try shelf.save(data,for:self)}
        catch {score.openingNote="已打开乐谱，未能保存离线副本。"}
        return score
    }
    static func digest(_ data:Data)->String {
        SHA256.hash(data:data).map{String(format:"%02x",$0)}.joined()
    }
    func matchesEdition(_ data:Data)->Bool {
        guard let checksum,!data.isEmpty,data.count<=limit else {return false}
        return Self.digest(data)==checksum
    }
    func decode(_ data:Data)throws->Score {
        guard !data.isEmpty,data.count<=limit else {throw ImportError.bad("乐谱为空或文件过大。")}
        var score:Score
        if isMIDI {
            if checksum != nil && !matchesEdition(data) {throw ImportError.bad("在线谱版本已变化，未载入。")}
            score=try MIDIReader.decode(data,title:title)
            score.initialTracks=Set(score.tracks.map(\.id))
        } else {
            score=try MusicXML.decode(data,title:title)
            score.title=title
            score.printed?.catalogPath=id
        }
        guard score.notes.contains(where:{score.initialTracks.contains($0.track) && (21...108).contains($0.pitch)}) else {
            throw ImportError.bad("这份谱没有可以演奏的钢琴音符。")
        }
        return score
    }
}
