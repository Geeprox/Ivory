import Foundation
import zlib

/// Read the MusicXML rootfile only. No archive paths are ever used on disk.
enum ScoreContainer {
    static let limit=24*1024*1024
    static let broken=ImportError.bad("压缩谱损坏，或采用了不支持的压缩方式。请重新导出 MusicXML。")
    static func unpack(_ data:Data)throws->Data {
        guard !data.isEmpty,data.count<=limit else {throw ImportError.bad("乐谱为空，或超过 24 MB。")}
        guard data.starts(with:[0x50,0x4b]) else {return data}
        let zip=try directory(data,maxEntries:4096)
        func read(_ path:String,maxSize:Int)throws->Data {try zip.member(path,maxSize)}
        let container=try xml(read("META-INF/container.xml",maxSize:262144))
        guard container.localName=="container",let path=container.child("rootfiles")?.childrenNamed("rootfile")
            .first(where:{["","application/vnd.recordare.musicxml+xml","application/xml","text/xml"].contains($0.attr("media-type"))})?.attr("full-path") else {throw broken}
        return try read(path,maxSize:limit)
    }

    struct Zip {
        let names:[String]
        let member:(String,Int)throws->Data
    }
    // No extraction. Validate sizes, local names and CRC before returning
    // just the selected entry. MusicXML and local MIDI collections share it.
    static func directory(_ data:Data,maxEntries:Int)throws->Zip {
        guard data.startIndex==0 else {throw broken}
        let bytes=data
        func u16(_ i:Int)->Int {Int(bytes[i]) | Int(bytes[i+1])<<8}
        func u32(_ i:Int)->Int {u16(i) | u16(i+2)<<16}
        guard bytes.count>=22,let tail=stride(from:bytes.count-22,through:max(0,bytes.count-65557),by:-1)
            .first(where:{u32($0)==0x06054b50 && $0+22+u16($0+20)==bytes.count}),
            u32(tail+4)==0,u16(tail+10)<=maxEntries else {throw broken}
        var entries=[String:Int]()
        var i=u32(tail+16)
        for _ in 0..<u16(tail+10) {
            guard i+46<=tail,u32(i)==0x02014b50 else {throw broken}
            let end=i+46+u16(i+28)
            guard end<=tail,let name=String(bytes:bytes[i+46..<end],encoding:.utf8),entries[name]==nil else {throw broken}
            entries[name]=i
            i=end+u16(i+30)+u16(i+32)
        }
        let directory=entries
        return Zip(names:Array(directory.keys)) { path,maxSize in
            guard let dir=directory[path],u16(dir+8)&1==0 else {throw broken}
            let method=u16(dir+10),compressed=u32(dir+20),size=u32(dir+24),local=u32(dir+42)
            guard local+30<=tail,u32(local)==0x04034b50,size>0,size<=maxSize,compressed>0,
                  method==u16(local+8) else {throw broken}
            let start=local+30+u16(local+26)+u16(local+28)
            guard start+compressed<=tail, String(bytes:bytes[(local+30)..<(local+30+u16(local+26))],encoding:.utf8)==path else {throw broken}
            var out=Data(count:size)
            if method==0 && compressed==size {out=data.subdata(in:start..<(start+size))}
            else if method==8 {
                var stream=z_stream()
                guard inflateInit2_(&stream,-MAX_WBITS,ZLIB_VERSION,Int32(MemoryLayout<z_stream>.size))==Z_OK else {throw broken}
                defer {inflateEnd(&stream)}
                let result=data.withUnsafeBytes{ (input:UnsafeRawBufferPointer) in
                    out.withUnsafeMutableBytes{ (dst:UnsafeMutableRawBufferPointer) in
                        stream.next_in=UnsafeMutablePointer(mutating:input.bindMemory(to:Bytef.self).baseAddress!+start)
                        stream.avail_in=uInt(compressed)
                        stream.next_out=dst.bindMemory(to:Bytef.self).baseAddress!
                        stream.avail_out=uInt(size)
                        return inflate(&stream,Z_FINISH)
                    }
                }
                guard result==Z_STREAM_END,stream.total_out==size else {throw broken}
            } else {throw broken}
            let crc=out.withUnsafeBytes{crc32(0,$0.bindMemory(to:Bytef.self).baseAddress,uInt(size))}
            guard crc==u32(dir+16) else {throw broken}
            return out
        }
    }
    static func xml(_ data:Data)throws->XMLElement {
        // Accept ordinary external MusicXML DOCTYPE declarations without
        // fetching them. Reject entity declarations and internal subsets.
        guard !data.contains(0),let utf=String(data:data,encoding:.utf8),
              !utf.contains("<!ENTITY"), !utf.contains("<![INCLUDE") else {
            throw ImportError.bad("请选择 UTF-8 编码、无自定义实体的 MusicXML 乐谱。")
        }
        if let dtd=utf.range(of:"<!DOCTYPE"),utf[dtd.upperBound...].prefix(while:{$0 != ">"}).contains("[") {
            throw ImportError.bad("不支持带内部 DTD 的乐谱。")
        }
        guard let doc=try? XMLDocument(data:data,options:[.nodeLoadExternalEntitiesNever]),
              let element=doc.rootElement() else {throw ImportError.bad("XML 结构不完整，请重新导出乐谱。")}
        // Detach to keep the root valid independently of the document.
        element.detach()
        return element
    }
}
extension XMLElement {
    var elements:[XMLElement] {(children ?? []).compactMap{$0 as? XMLElement}}
    func child(_ name:String)->XMLElement? {elements.first{$0.localName==name}}
    func childrenNamed(_ name:String)->[XMLElement] {elements.filter{$0.localName==name}}
    func attr(_ name:String)->String {attribute(forName:name)?.stringValue ?? ""}
    var textValue:String {(stringValue ?? "").trimmingCharacters(in:.whitespacesAndNewlines)}
    func field(_ name:String)->String {child(name)?.textValue ?? ""}
}
