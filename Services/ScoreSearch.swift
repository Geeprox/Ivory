import Foundation
import Darwin

struct PopScore:Identifiable,Sendable {
    let id:String,title:String,artist:String
    private let terms:String,exact:String
    static func simplified(_ s:String)->String {
        guard s.utf8.contains(where:{$0>=128}) else {return s}
        return s.applyingTransform(StringTransform("Traditional-Simplified"),reverse:false) ?? s
    }
    static func key(_ s:String)->String {HostedScore.normalize(simplified(s))}
    static func roman(_ name:String)->(String,String) {
        let latin=(name.applyingTransform(.toLatin,reverse:false) ?? name)
        let initials=String(latin.split(whereSeparator:{!$0.isLetter && !$0.isNumber}).compactMap(\.first))
        return (HostedScore.normalize(latin),HostedScore.normalize(initials))
    }
    static let aliases=["周杰伦":"jaychou","林俊杰":"jjlin","孙燕姿":"stefaniesun","陈奕迅":"easonchan","王菲":"fayewong","五月天":"mayday"]
    static func songTerms(_ title:String,_ artist:String)->String {
        let name=key(title),singer=key(artist)
        let t=roman(title),a=roman(artist)
        return [name+singer,singer+name,t.0,t.1,a.0,a.1,aliases[artist] ?? ""].joined(separator:" ")
    }
    static let all:[Self]={
        let file=Bundle.main.url(forResource:"POP909",withExtension:"tsv") ?? URL(fileURLWithPath:"Resources/POP909.tsv")
        guard let data=try? String(contentsOf:file,encoding:.utf8) else {return []}
        var artists=[String:String]()
        return data.split(separator:"\n").compactMap {line in
            let fields=line.split(separator:"\t").map(String.init)
            guard fields.count==3 else {return nil}
            let (id,title,artist)=(fields[0],fields[1],fields[2])
            guard id.count==3,id.allSatisfy(\.isNumber) else {return nil}
            if artists[artist]==nil {
                let a=roman(artist)
                artists[artist]=[key(artist),a.0,a.1,aliases[artist] ?? ""].joined(separator:" ")
            }
            let t=roman(title),name=key(title),singer=artists[artist]!
            return Self(id:id,title:title,artist:artist,
                        terms:[name,singer,t.0,t.1,name+key(artist),key(artist)+name].joined(separator:" "),
                        exact:name+" "+t.0+" "+t.1)
        }
    }()
    struct Matches {
        var exact=[PopScore]()
        var related=[PopScore]()
        var items:[PopScore] {exact+related}
    }
    static func isCatalogRequest(_ term:String)->Bool {
        let text=term.trimmingCharacters(in:.whitespacesAndNewlines).lowercased()
        return text.hasPrefix("pop909") || (text.hasPrefix("#") && text.dropFirst().first?.isNumber==true)
    }
    private static let ids=Set(all.map(\.id))

    // An exported path can appear as POP909_001_001.mid. Both numbers
    // must agree. Don't treat a take number or a suffix as another song.
    static func midiID(_ name:String)->String? {
        let file=name.lowercased() as NSString
        guard ["mid","midi"].contains(file.pathExtension) else {return nil}
        let stem=file.deletingPathExtension
        if ids.contains(stem) {return stem}
        let parts=stem.split(separator:"_",omittingEmptySubsequences:false)
        guard parts.count==3,parts[0]=="pop909",parts[1]==parts[2] else {return nil}
        let id=String(parts[1])
        return ids.contains(id) ? id:nil
    }
    static func find(_ query:String)->Matches {
        var input=simplified(query).lowercased().trimmingCharacters(in:.whitespacesAndNewlines)
        if let code=midiID(input) {return Matches(exact:all.filter{$0.id==code})}
        if input.hasPrefix("pop909") {
            input=String(input.dropFirst(6)).trimmingCharacters(in:.whitespacesAndNewlines)
        }
        let words=input.split(whereSeparator:\.isWhitespace).map{HostedScore.normalize(String($0))}.filter{!$0.isEmpty && $0 != "pop909"}
        if words.isEmpty {return Matches(related:all)}
        let q=words.joined()
        let number=Int(q)
        var best=[Self](),other=[Self]()
        for item in all {
            if item.id==q || (number != nil && number==Int(item.id) && q.count<=3) {
                best.insert(item,at:0)
            } else if !input.hasPrefix("#") && words.allSatisfy({item.terms.contains($0) || item.id==$0}) {
                let titles=item.exact.split(separator:" ")
                if titles.contains(Substring(q)) || words.contains(where:{titles.contains(Substring($0))}) {
                    best.append(item)
                }
                else {other.append(item)}
            }
        }
        return Matches(exact:best,related:other)
    }
    // A single directory listing for a flat collection, plus matching numbered
    // folders in the official layout. Never traverse unrelated subtrees.
    static func files(in root:URL)->[String:URL] {
        let fm=FileManager.default
        let root=root.standardizedFileURL.resolvingSymlinksInPath()
        func entries(_ dir:URL)->[URL] {
            ((try? fm.contentsOfDirectory(at:dir,includingPropertiesForKeys:[.isDirectoryKey,.isRegularFileKey,.isSymbolicLinkKey],
                                         options:.skipsHiddenFiles)) ?? []).sorted{$0.path<$1.path}
        }
        var result=[String:URL]()
        func add(_ file:URL,expected:String?=nil) {
            guard let id=midiID(file.lastPathComponent),expected==nil || id==expected,
                  let v=try? file.resourceValues(forKeys:[.isRegularFileKey,.isSymbolicLinkKey]),
                  v.isRegularFile==true,v.isSymbolicLink != true else {return}
            result[id]=file
        }
        var dirs=[root]
        let child=root.appendingPathComponent("POP909",isDirectory:true)
        if (try? child.resourceValues(forKeys:[.isSymbolicLinkKey]).isSymbolicLink)==false {dirs.append(child)}
        for dir in dirs {
            for entry in entries(dir) {
                let code=entry.lastPathComponent
                if ids.contains(code) {
                    guard let v=try? entry.resourceValues(forKeys:[.isDirectoryKey,.isSymbolicLinkKey]),
                          v.isDirectory==true,v.isSymbolicLink != true else {continue}
                    for file in entries(entry) {add(file,expected:code)}
                } else {add(entry)}
            }
        }
        return result
    }
}

/// Same reducer as recording alignment, with zero shift and no PCM. Ship only
/// code. The caller supplies the chosen MIDI (possibly from a local ZIP).
enum ScoreHands {
    static var worker:URL? {
        if let url=Bundle.main.url(forResource:"Harmony",withExtension:"py") {return url}
        guard Bundle.main.bundleURL.pathExtension != "app" else {return nil}
        return URL(fileURLWithPath:"Resources/Harmony.py")
    }
    static let python=CoverReader.home.appendingPathComponent("python/bin/python")
    static var available:Bool {
        guard let worker else {return false}
        return FileManager.default.isExecutableFile(atPath:python.path) && FileManager.default.isReadableFile(atPath:worker.path)
    }
    static func arrange(_ bytes:Data,raw:Score)async throws->Score {
        let tracks=Set(raw.tracks.map{$0.sourceName.uppercased()})
        guard tracks.isSuperset(of:["MELODY","PIANO"]),raw.duration>12,bytes.count<=2_000_000,
              let worker,available else {return raw}
        try Task.checkCancellation()
        let process=Process(),input=Pipe(),output=Pipe()
        process.executableURL=python
        process.arguments=["-IB",worker.path]
        process.currentDirectoryURL=CoverReader.home
        process.standardInput=input;process.standardOutput=output;process.standardError=FileHandle.nullDevice
        try process.run()
        let writer=input.fileHandleForWriting,reader=output.fileHandleForReading
        _=fcntl(writer.fileDescriptor,F_SETNOSIGPIPE,1)
        defer {
            try? writer.close()
            if process.isRunning {process.terminate()}
            process.waitUntilExit()
            try? reader.close()
        }
        let timeout=DispatchWorkItem{if process.isRunning {process.terminate()}}
        DispatchQueue.global().asyncAfter(deadline:.now()+25,execute:timeout)
        defer {timeout.cancel()}
        return try await withTaskCancellationHandler(operation:{
            try Task.checkCancellation()
            try writer.write(contentsOf:bytes)
            try writer.close()
            let data=try reader.readToEnd() ?? Data()
            process.waitUntilExit()
            try Task.checkCancellation()
            guard process.terminationStatus==0,
                let arranged=try? MIDIReader.decode(data,title:raw.title+" · 双手版"),
                arranged.referenceName != nil,arranged.initialTracks.count==2 else {
                throw ImportError.bad("无法为这份谱分配左右手。可展开「其他版本」试听原来的音轨。")
            }
            return arranged
        },onCancel:{if process.isRunning {process.terminate()}})
    }
}
