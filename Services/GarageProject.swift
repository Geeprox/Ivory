import Foundation

/// Read MIDI regions of a local GarageBand arrangement. Only accept the
/// observed Song / MSeq v5 / EvSq v1 layout. Track strips, plug-ins, undo
/// history, media and backups are never deserialized or executed.
enum GarageProject {
    private static var unsupported:ImportError {.bad("这个工程的乐器分轨需要从 MIDI 打开。")}
    private struct Lane {
        var name:String
        var events=[MIDIReader.Event]()
        var pedals=[(Int,Int)]()
    }
    static func read(_ url:URL)throws->Score {
        let fm=FileManager.default
        var directory=url
        for component in ["","Alternatives","000"] {
            if !component.isEmpty {directory.appendPathComponent(component,isDirectory:true)}
            let values=try directory.resourceValues(forKeys:[.isDirectoryKey,.isSymbolicLinkKey])
            guard values.isDirectory==true,values.isSymbolicLink != true else {throw unsupported}
        }
        guard try fm.contentsOfDirectory(at:directory.deletingLastPathComponent().resolvingSymlinksInPath(),
                  includingPropertiesForKeys:nil,options:.skipsHiddenFiles).filter({
            $0.lastPathComponent.count==3 && Int($0.lastPathComponent) != nil
        }).count==1 else {throw unsupported}
        func file(_ name:String,_ limit:Int)throws->Data {
            let file=directory.appendingPathComponent(name)
            let info=try file.resourceValues(forKeys:[.isRegularFileKey,.isSymbolicLinkKey,.fileSizeKey])
            guard info.isRegularFile==true,info.isSymbolicLink != true,let size=info.fileSize,
                  size>0,size<=limit else {throw unsupported}
            let input=try FileHandle(forReadingFrom:file)
            defer {try? input.close()}
            guard let bytes=try input.read(upToCount:size+1),bytes.count==size else {throw unsupported}
            return bytes
        }
        let meta=try file("MetaData.plist",4*1024*1024)
        guard let info=try PropertyListSerialization.propertyList(from:meta,format:nil) as? [String:Any],
              let top=info["SongSignatureNumerator"] as? Int,(1...64).contains(top),
              let bottom=info["SongSignatureDenominator"] as? Int,[1,2,4,8,16,32,64].contains(bottom),
              let bpm=info["BeatsPerMinute"] as? Double,(10...500).contains(bpm) else {throw unsupported}
        let data=try file("ProjectData",64*1024*1024)
        var score=try decode(data,title:url.deletingPathExtension().lastPathComponent,
                             meter:"\(top)/\(bottom)",bpm:bpm)
        score.url=url
        score.openingNote="已读取 GarageBand 乐器分轨。"
        if score.isNight {score.initialTracks=[6,7];score.pianoExcerpt=true}
        return score
    }

    static func decode(_ data:Data,title:String,meter:String,bpm:Double)throws->Score {
        guard data.count>=60,data.count<=64*1024*1024,(10...500).contains(bpm) else {throw unsupported}
        let bytes=[UInt8](data)
        func short(_ p:Int)->Int {Int(bytes[p]) | Int(bytes[p+1])<<8}
        func word(_ p:Int)->Int {short(p) | short(p+2)<<16}
        guard word(0)==0xabc04723,word(16)==bytes.count-24,word(20)==0,word(24)==0x536f6e67 else {throw unsupported}
        let origin=38400,division=960
        var marks=[0:Int((6e7/bpm).rounded())]
        var lanes=[Int:Lane]()
        var at=24,total=0,blocks=0
        var region:Int?,strip:Int?
        while at<bytes.count {
            guard bytes.count-at>=36,word(at+32)==0,blocks<150000 else {throw unsupported}
            let size=word(at+28),start=at+36,stop=start+size
            guard stop<=bytes.count else {throw unsupported}
            let kind=word(at),group=word(at+6)
            blocks+=1
            defer {at=stop}
            if kind==0x4d536571 { // MSeq
                region=short(at+4)==5 && group==23 && size>=297 ? at:nil
                strip=nil
                continue
            }
            if kind==0x5472616b { // Trak
                strip=group==23 && size==0 ? at:nil
                continue
            }
            guard kind==0x45765371,group==3 || group==23 else {continue} // EvSq
            guard short(at+4)==1,size>=16,size%16==0,word(stop-16)==0xf1 else {throw unsupported}
            if group==3 {
                // Tempo values are in ten-thousandths of a beat per minute.
                guard (size-16)%32==0 else {throw unsupported}
                for e in stride(from:start,to:stop-16,by:32) {
                    let value=word(e+16)
                    guard word(e)==96,word(e+20)==0x88400000,(100000...5000000).contains(value) else {throw unsupported}
                    marks[max(0,word(e+4)-origin)]=Int((6e11/Double(value)).rounded())
                }
                continue
            }
            if size==16 {continue}
            // Ignore arrangement indexes, which also have event lists but
            // contain references to tracks instead of performance events.
            if word(start)==32 {continue}
            guard let seq=region,let strip,strip+36==at,seq+36+word(seq+28)==strip,
                  word(seq+44)==word(at+14),word(seq+10)==word(strip+10) else {throw unsupported}
            let length=short(seq+52),track=65536-short(strip-67)
            guard length<=word(seq+28)-297,(1...1024).contains(track) else {throw unsupported}
            let name=String(decoding:bytes[(seq+54)..<(seq+54+length)],as:UTF8.self)
                .trimmingCharacters(in:.controlCharacters)
            let shift=Int(Int32(bitPattern:UInt32(word(strip-55))))-origin
            var lane=lanes.removeValue(forKey:track) ?? Lane(name:name.isEmpty ? "音轨 \(track)":name)
            var e=start
            while e<stop-16 {
                let status=word(e),type=status & 0xf0
                let tick=word(e+4)+shift
                let key=Int(bytes[e+12]),velocity=Int(bytes[e+11])
                if type==0x90 {
                    guard e+32<=stop-16,word(e+16)==0,bytes[e+23]==0x89,
                          key<128,velocity>0,velocity<128,tick>=0 else {throw unsupported}
                    let end=tick+word(e+28)
                    guard end>tick,end<100_000_000,total<500000 else {throw unsupported}
                    lane.events.append(MIDIReader.Event(start:tick,pitch:key,velocity:velocity,
                                                       channel:status&15,end:end,release:end))
                    total+=1
                    e+=32
                } else {
                    if type==0xb0 && key==64 && tick>=0 {lane.pedals.append((tick,velocity))}
                    e+=16
                }
            }
            lanes[track]=lane
        }
        guard total>0 else {throw unsupported}
        var parts=[[MIDIReader.Event]](),names=[String](),sounds=[Instrument](),pedals=[[(Int,Int)]]()
        for track in lanes.keys.sorted() {
            guard var lane=lanes.removeValue(forKey:track),!lane.events.isEmpty else {continue}
            let piano=["piano","钢琴","鋼琴","grand","steinway","bosendorfer"].contains{
                lane.name.localizedStandardContains($0)
            }
            sounds.append(piano ? .piano:.gm(0,false))
            names.append(lane.name)
            lane.pedals.sort{$0.0<$1.0}
            lane.pedals=lane.pedals.reduce(into:[(Int,Int)]()) {if ($0.last?.1 ?? 0) != $1.1 {$0.append($1)}}
            let moves=lane.pedals.reduce(into:[(Int,Bool)]()) { if ($0.last?.1 ?? false) != ($1.1>=64) {$0.append(($1.0,$1.1>=64))} }
            if !moves.isEmpty {
                var index=0
                for i in lane.events.indices.sorted(by:{lane.events[$0].end<lane.events[$1].end}) {
                    let end=lane.events[i].end
                    while index<moves.count && moves[index].0<=end {index+=1}
                    if index>0 && index<moves.count && moves[index-1].1 {lane.events[i].release=moves[index].0}
                }
            }
            pedals.append(lane.pedals)
            parts.append(lane.events.sorted{($0.start,$0.pitch)<($1.start,$1.pitch)})
        }
        return try MIDIReader.assemble(title:title,division:division,marks:marks,meter:meter,openingKey:nil,
                                       names:names,sounds:sounds,parts:parts,pedals:pedals,data:nil)
    }
}
