import Foundation
import AVFoundation
import CryptoKit

/// A recording always refers to an existing, locally readable original.
/// No search queries, account data, network requests or source copies.
struct SongRecording:Sendable {
    static let jobs=FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Repository/Friday/data/ktv/runtime/jobs")
    static let arrangements=FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Application Support/Ivory/Arrangements-v1")
    static let extensions=["mp3","m4a","wav","aiff","aif","flac","caf","aac"]
    let url:URL,title:String,artist:String,origin:String
    let seconds:Double
    let sheet:URL
    private let digest:String?
    private let stamp:String
    var prepared:Bool {saved != nil}
    private var saved:Score? {
        // A newly saved file may replace an invalid copy under the same URL.
        let current=URL(fileURLWithPath:sheet.path)
        guard let bytes=Self.regular(current)?.fileSize,bytes>14,bytes<8*1024*1024,
              let score=try? MIDIReader.read(current),score.isCover,!score.notes.isEmpty else {return nil}
        return score
    }
    static var canAnalyze:Bool {
        let home=CoverReader.home.deletingLastPathComponent()
        let fm=FileManager.default
        return ["Pop2Piano-v1/python/bin/python","Audio-v1/python/bin/python"].allSatisfy {
            fm.isExecutableFile(atPath:home.appendingPathComponent($0).path)
        } && ["Pop2Piano-v1/ivory-engine.json","GAME-1.0.3/config.json","GAME-1.0.3/encoder.onnx",
              "GAME-1.0.3/segmenter.onnx","GAME-1.0.3/estimator.onnx","GAME-1.0.3/bd2dur.onnx",
              "GAME-1.0.3/nmp.onnx"].allSatisfy {fm.isReadableFile(atPath:home.appendingPathComponent($0).path)}
    }

    private static func regular(_ url:URL)->URLResourceValues? {
        guard let v=try? url.resourceValues(forKeys:[.isRegularFileKey,.isSymbolicLinkKey,.fileSizeKey,
                .contentModificationDateKey,.isUbiquitousItemKey,.ubiquitousItemDownloadingStatusKey]),
              v.isRegularFile==true,v.isSymbolicLink != true,
              v.isUbiquitousItem != true || v.ubiquitousItemDownloadingStatus == .current else {return nil}
        return v
    }
    private static func fingerprint(_ url:URL)->String? {
        guard let info=regular(URL(fileURLWithPath:url.path)),let size=info.fileSize,size>128,size<=512*1024*1024,
              let date=info.contentModificationDate else {return nil}
        return url.standardizedFileURL.path+"\n\(size)\n\(date.timeIntervalSince1970.bitPattern)"
    }
    private static func hex(_ digest:SHA256.Digest)->String {
        digest.map{String(format:"%02x",$0)}.joined()
    }
    init?(_ url:URL,label:String?=nil,performer:String="",origin:String="本机音乐",
          sha256:String?=nil,store:URL=arrangements) {
        guard url.isFileURL,Self.extensions.contains(url.pathExtension.lowercased()),
              let mark=Self.fingerprint(url),let audio=try? AVAudioFile(forReading:url) else {return nil}
        let length=Double(audio.length)/audio.processingFormat.sampleRate
        guard (4...720).contains(length) else {return nil}
        var stem=(label ?? url.deletingPathExtension().lastPathComponent).trimmingCharacters(in:.whitespacesAndNewlines)
        if label != nil, Self.extensions.contains((stem as NSString).pathExtension.lowercased()) {
            stem=(stem as NSString).deletingPathExtension
        }
        let parts=stem.components(separatedBy:" - ")
        let name=(parts.last ?? stem).trimmingCharacters(in:.whitespacesAndNewlines)
        guard !name.isEmpty,name.count<=200 else {return nil}
        title=name
        artist=performer.isEmpty && parts.count>1
            ? parts[0].replacingOccurrences(of:#"^\d{1,3}\.\s+"#,with:"",options:.regularExpression):performer
        self.url=url;self.origin=origin;seconds=length;stamp=mark;digest=sha256
        let key=Self.hex(SHA256.hash(data:Data((sha256 ?? mark).utf8)))
        sheet=store.appendingPathComponent(key+".mid")
    }

    /// Cache only a successfully decoded local arrangement. The recording is
    /// still required and its identity is checked again at selection time.
    func arrange(worker:URL?=Bundle.main.url(forResource:"Cover",withExtension:"py"),
                 job:Progress,progress:(Double)->Bool) throws ->Score {
        let changed=ImportError.bad("录音已更换或移走，请刷新曲库。")
        guard !job.isCancelled,progress(0) else {throw CancellationError()}
        guard Self.fingerprint(url)==stamp else {throw changed}
        if let digest {
            let handle=try FileHandle(forReadingFrom:url)
            defer {try? handle.close()}
            var hash=SHA256()
            while let block=try handle.read(upToCount:1024*1024), !block.isEmpty {
                if job.isCancelled {throw CancellationError()}
                hash.update(data:block)
            }
            guard Self.hex(hash.finalize())==digest else {throw changed}
        }
        var score:Score
        if let saved {
            score=saved
        } else {
            score=try CoverReader.read(url,worker:worker,titleHint:title,job:job,progress:progress)
            guard !job.isCancelled,progress(0.99) else {throw CancellationError()}
            guard Self.fingerprint(url)==stamp else {throw changed}
            if let midi=score.coverMIDI {
                do {
                    let dir=sheet.deletingLastPathComponent()
                    try FileManager.default.createDirectory(at:dir,withIntermediateDirectories:true,attributes:[.posixPermissions:0o700])
                    guard dir.resolvingSymlinksInPath().standardizedFileURL.path==dir.standardizedFileURL.path else {throw changed}
                    try midi.write(to:sheet,options:.atomic)
                } catch {score.openingNote="练习谱未能保存，下次需重新估谱。"}
            }
        }
        guard !job.isCancelled else {throw CancellationError()}
        score.url=url;score.isAudio=true;score.fromSongLibrary=true;score.duration=max(seconds,score.duration)
        score.title=title+" · "+score.arrangementName
        return score
    }

    // Only the ready state, title and declared original are decoded. Never
    // use an arbitrary path from a job or access Friday's account/services.
    private struct Ready:Decodable {
        struct Media:Decodable {
            struct File:Decodable {let filename:String,bytes:Int,sha256:String}
            let original:File
        }
        let id:String,title:String,state:String,simulated:Bool,media:Media
        let song_id:String?
    }
    private static func directory(_ url:URL)->Bool {
        guard let info=try? url.resourceValues(forKeys:[.isDirectoryKey,.isSymbolicLinkKey]) else {return false}
        return info.isDirectory==true && info.isSymbolicLink != true
    }
    private static func children(_ folder:URL)->[URL] {
        guard directory(folder) else {return []}
        return ((try? FileManager.default.contentsOfDirectory(at:folder,includingPropertiesForKeys:nil,
            options:.skipsHiddenFiles)) ?? []).sorted{$0.lastPathComponent<$1.lastPathComponent}
    }
    private static func performer(in jobs:URL,id:String?,title:String)->String {
        guard let id,!id.isEmpty,id.count<=24,id.allSatisfy({$0.isASCII && $0.isNumber}) else {return ""}
        // Read local title/artist tags only when they match the prepared song.
        let source=jobs.deletingLastPathComponent().appendingPathComponent("cloud-downloads/"+id+"/source.audio")
        guard source.resolvingSymlinksInPath().path==source.path,regular(source) != nil else {return ""}
        var file:AudioFileID?
        guard AudioFileOpenURL(source as CFURL,.readPermission,0,&file)==noErr,let file else {return ""}
        defer {AudioFileClose(file)}
        var tags:Unmanaged<CFDictionary>?
        var size=UInt32(MemoryLayout.size(ofValue:tags))
        guard AudioFileGetProperty(file,kAudioFilePropertyInfoDictionary,&size,&tags)==noErr,
              let values=tags?.takeRetainedValue() as? [String:Any],
              let tag=values[kAFInfoDictionary_Title as String] as? String,tag==title,
              let artist=values[kAFInfoDictionary_Artist as String] as? String else {return ""}
        return artist
    }
    static func household(in folder:URL=jobs,store:URL=arrangements)->[Self] {
        var songs=[Self]()
        guard folder.resolvingSymlinksInPath().path==folder.standardizedFileURL.path else {return []}
        for dir in children(folder) {
            if Task.isCancelled {break}
            let state=dir.appendingPathComponent("state.json")
            guard UUID(uuidString:dir.lastPathComponent) != nil,directory(dir),
                  let bytes=regular(state)?.fileSize,bytes<=256*1024,
                  let data=try? Data(contentsOf:state),let job=try? JSONDecoder().decode(Ready.self,from:data),
                  job.id==dir.lastPathComponent,job.state=="ready",!job.simulated else {continue}
            let meta=job.media.original
            guard ["original.wav","original.m4a","original.mp3","original.flac"].contains(meta.filename),
                  meta.sha256.count==64,meta.sha256.allSatisfy(\.isHexDigit) else {continue}
            let url=dir.appendingPathComponent(meta.filename)
            guard regular(url)?.fileSize==meta.bytes else {continue}
            let artist=performer(in:folder,id:job.song_id,title:job.title)
            if let song=Self(url,label:job.title,performer:artist,origin:"家庭 KTV",sha256:meta.sha256.lowercased(),store:store) {
                songs.append(song)
            }
        }
        return songs
    }

    static func collect(folders:[URL],linked:[URL],includeHousehold:Bool,store:URL=arrangements)->[Self] {
        var songs=[Self](),seen=Set<URL>()
        let selected=Set(linked)
        var scanned=Set<URL>()
        for folder in folders+linked {
            if Task.isCancelled {return []}
            guard scanned.insert(folder.standardizedFileURL).inserted else {continue}
            if selected.contains(folder) && folder.lastPathComponent=="jobs" {
                songs+=household(in:folder,store:store)
                continue
            }
            for file in children(folder) where extensions.contains(file.pathExtension.lowercased()) {
                if Task.isCancelled {return []}
                if seen.insert(file.standardizedFileURL).inserted,let song=Self(file,store:store) {songs.append(song)}
            }
        }
        if includeHousehold {songs+=household(store:store)}
        var paths=Set<URL>()
        return songs.filter{paths.insert($0.sheet).inserted}
    }
}
