import Foundation

/// Prepare explicitly named personal practice pieces in the same store as
/// the app. No media or personal data is copied to the source repository.
@main enum PrepareSongs {
    static func main() throws {
        setbuf(stdout,nil)
        let catalog=SongRecording.household()
        print("Local songs",Set(catalog.map(\.title)).count,"tagged",catalog.filter{!$0.artist.isEmpty}.count)
        let worker=URL(fileURLWithPath:"Resources/Cover.py")
        for title in CommandLine.arguments.dropFirst() {
            guard let recording=catalog.first(where:{$0.title==title}) else {throw ImportError.bad("本机没有这首录音")}
            let start=Date()
            var last = -1
            let result=try recording.arrange(worker:worker,job:Progress(totalUnitCount:100)){p in
                if Int(p*5)>last {last=Int(p*5);print(title,Int(p*100),"%",Int(Date().timeIntervalSince(start)),"s")}
                return true
            }
            let saved=try recording.arrange(worker:nil,job:Progress(totalUnitCount:100)){_ in true}
            guard result.isCover,saved.notes.count==result.notes.count,saved.title==result.title,
                  saved.tracks.count==2,saved.initialTracks.count==2,saved.canPhrase,
                  saved.url==recording.url,saved.duration==result.duration else {throw ImportError.bad("无法复用双手练习谱")}
            print(title,recording.artist,result.arrangementSource,result.notes.count,"events",Int(result.duration),"seconds, reopened")
        }
    }
}
