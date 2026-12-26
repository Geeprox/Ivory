import Foundation

/// A live listing has no bundled fingerprint. Preserve the exact edition
/// with its file so it stays searchable offline after restarting the app.
struct MutopiaListing:Codable,Equatable,Sendable {
    let number:String,title:String,author:String,opus:String,instrument:String,edition:String,license:String,path:String
    static let origin="https://www.mutopiaproject.org/ftp/"
    static func midiURL(_ path:String)->URL? {
        guard path.count<=360,path.hasSuffix(".mid"),!path.hasPrefix("/"),!path.contains(".."),
              path.allSatisfy({$0.isASCII && ($0.isLetter || $0.isNumber || "-_./".contains($0))}) else {return nil}
        return URL(string:origin+path)
    }
    // Require an identified historical source as well as Mutopia's current
    // public-domain designation. Dates in author biographies alone don't count.
    private static let editions=Set(HostedScore.mutopia.compactMap(\.edition)).union([
        "Bach-Gesellschaft Ausgabe 1851-1899 Band 43 (1894)","Franz Wullner edition, 1893 (on IMSLP)",
        "Bach-Gesellschaft, Leipzig: Breitkopf und Härtel, 1866","Bach Gesellschaft Ausgabe 1851-1899 Band 14 (1866)",
        "Bach Gesellschaft Ausgabe, 1853","Breitkopf & Härtel, 1885","J. Maho, 1870s",
        "C. M. Cady, Pub. 1878","Kunkel Brothers, 1870","Henry A. French, April 20, 1900",
        "Cincinnati: The John Church Company, 1897","J. W. Pepper 1896","Thiebes-Stierlin Music Co. c.1903",
        "Sydney: Nicholson & Co., (1890s)","Calcografía de B. ESLAVA, c. 1870",
        "Century Music Publishing Co. c.1916","Calcografía de la 'Nueva Biblioteca Musical Económica', 1857-1869"
    ])
    static let composers=["巴赫":"BachJS","贝多芬":"BeethovenLv","乔普林":"JoplinS","布格缪勒":"BurgmullerJFF",
        "布格穆勒":"BurgmullerJFF","莫扎特":"MozartWA","舒伯特":"SchubertF","舒曼":"SchumannR","肖邦":"ChopinFF",
        "车尔尼":"CzernyC","海顿":"HaydnFJ","格里格":"GriegE","勃拉姆斯":"BrahmsJ","柴可夫斯基":"TchaikovskyPI",
        "德彪西":"DebussyC","门德尔松":"Mendelssohn-BartholdyF","亨德尔":"HandelGF","威尔第":"VerdiG",
        "库劳":"KuhlauF","拉莫":"RameauJP","斯卡拉蒂":"ScarlattiD","斯克里亚宾":"ScriabinA","苏萨":"SousaJP"]
    static let words=["波兰舞曲":"Polonaise","波洛奈兹":"Polonaise","小步舞曲":"Minuet","赋格":"Fuga",
        "前奏曲":"Prelude","回旋曲":"Rondo","小奏鸣曲":"Sonatina","奏鸣曲":"Sonata","圣咏":"Chorale",
        "托卡塔":"Toccata","茶花女":"Traviata","饮酒歌":"Brindisi","致爱丽丝":"Elise","月光":"Clair de Lune",
        "坦诉":"La Candeur","演艺人":"The Entertainer","阿拉伯风格曲":"Arabesque","拉格":"Rag","进行曲":"March"]
    var score:HostedScore? {
        guard license=="Public Domain",Self.editions.contains(edition),
              !number.isEmpty,number.count<=8,number.allSatisfy({$0.isASCII && $0.isNumber}),
              !title.isEmpty,title.count<=220,opus.count<=100,author.count<=120,
              author.range(of:#"\([0-9]{4}[–-](1[5-8][0-9]{2}|19[0-2][0-9])\)$"#,options:.regularExpression) != nil,
              let url=Self.midiURL(path) else {return nil}
        let instruments=instrument.replacingOccurrences(of:"for ",with:"").split(whereSeparator:{",/ ".contains($0)})
        guard instruments.contains("Piano"),instruments.allSatisfy({["Piano","Harpsichord","Clavichord"].contains($0)}) else {return nil}
        let code=String(path.prefix(while:{$0 != "/"}))
        let names=Self.composers.filter{$0.value==code}.keys.sorted()
        let artist=author.replacingOccurrences(of:"by ",with:"").components(separatedBy:" (").first ?? author
        let known=names.first ?? artist
        let cn=Self.words.filter{title.localizedCaseInsensitiveContains($0.value)}.keys.joined(separator:" ")
        let terms=[title,artist,names.joined(separator:" "),cn,opus,"Mutopia 公版 MIDI",PopScore.songTerms(cn,known)]
        let byline=[known,opus].filter{!$0.isEmpty}.joined(separator:" · ")
        return HostedScore(id:"mutopia/"+number,title:title,composer:byline,searchable:terms.joined(separator:" "),
                           url:url,edition:edition,listing:self)
    }
}

enum MutopiaSearch {
    struct Page:Sendable {
        let results:[HostedScore]
        let next:Int?
    }
    static func url(_ query:String,offset:Int)->URL? {
        var text=PopScore.simplified(query).trimmingCharacters(in:.whitespacesAndNewlines)
        guard !text.isEmpty,text.count<=120,offset>=0,offset<=1000,offset%10==0 else {return nil}
        let composer=MutopiaListing.composers.keys.sorted().first{text.contains($0)}
        if let composer {text=text.replacingOccurrences(of:composer,with:"")}
        text=text.trimmingCharacters(in:.whitespacesAndNewlines)
        let term=MutopiaListing.words[text] ?? text
        var url=URLComponents(string:"https://www.mutopiaproject.org/cgibin/make-table.cgi")!
        var items=[URLQueryItem(name:"searchingfor",value:term),URLQueryItem(name:"Instrument",value:"Piano"),
                   URLQueryItem(name:"solo",value:"1")]
        if let composer {items.append(URLQueryItem(name:"Composer",value:MutopiaListing.composers[composer]))}
        if offset>0 {items.append(URLQueryItem(name:"startat",value:String(offset)))}
        url.queryItems=items
        url.percentEncodedQuery=url.percentEncodedQuery?.replacingOccurrences(of:"+",with:"%2B")
        return url.url
    }
    static func lookup(_ query:String,offset:Int=0)async throws->Page {
        var page=offset,found=[HostedScore]()
        // Some result pages contain only unsuitable editions. Keep one
        // explicit request bounded, and let the reader ask for the next page.
        for _ in 0..<3 {
            guard let target=url(query,offset:page) else {throw ImportError.bad("请用较短的曲名或作曲家查找。")}
            let data=try await ScoreTransport.retrieve(target,limit:512*1024)
            let result=try parse(data,offset:page)
            try Task.checkCancellation()
            found+=result.results
            guard let next=result.next else {return Page(results:found,next:nil)}
            page=next
            if !found.isEmpty {break}
        }
        return Page(results:found,next:page)
    }
    static func parse(_ data:Data,offset:Int)throws->Page {
        guard data.count<=512*1024,let html=String(data:data,encoding:.utf8) else {
            throw ImportError.bad("无法读取在线目录。")
        }
        if html.contains("Sorry, no matches were found for your search criteria.") {return Page(results:[],next:nil)}
        let rows=html.components(separatedBy:"class=\"table-bordered result-table\">").dropFirst()
        guard !rows.isEmpty,rows.count<=20 else {throw ImportError.bad("谱源目录暂时不可用。")}
        var seen=Set<String>(),scores=[HostedScore]()
        for row in rows {
            guard let end=row.range(of:"</table>") else {continue}
            let body=row[..<end.lowerBound].replacingOccurrences(of:"&nbsp;",with:" ")
            guard !body.contains("<!"),!body.contains("<?"),
                  let doc=try? XMLDocument(xmlString:"<table>"+body+"</table>",options:.nodeLoadExternalEntitiesNever),
                  let cells=try? doc.nodes(forXPath:"/table/tr/td") as? [XMLElement],cells.count>=14 else {continue}
            func field(_ i:Int)->String {(cells[i].stringValue ?? "").split(whereSeparator:\.isWhitespace).joined(separator:" ")}
            func link(_ i:Int)->String {cells[i].elements(forName:"a").first?.attribute(forName:"href")?.stringValue ?? ""}
            let prefix="piece-info.cgi?id=",info=link(10),path=link(13)
            guard info.hasPrefix(prefix),path.hasPrefix(MutopiaListing.origin) else {continue}
            let listing=MutopiaListing(number:String(info.dropFirst(prefix.count)),title:field(0),author:field(1),
                opus:field(2),instrument:field(4),edition:field(8),license:field(9),
                path:String(path.dropFirst(MutopiaListing.origin.count)))
            guard let score=listing.score,seen.insert(score.id).inserted else {continue}
            if let pinned=HostedScore.mutopia.first(where:{$0.id==score.id}) {
                if pinned.url==score.url && pinned.edition==score.edition {scores.append(pinned)}
            } else {scores.append(score)}
        }
        let more=offset<1000 && html.contains("startat=\(offset+10)&") && html.contains(">Next ")
        return Page(results:scores,next:more ? offset+10:nil)
    }
}
