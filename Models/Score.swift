import Foundation

struct PianoReading {
    enum Source:String {case attack="钢琴起音",echo="重复音型",octave="八度调整",agreement="双路起音",motif="重复乐句",compact="高音移低八度",passage="快速音阶"}
    let source:Source
    let heard:Int
    var check:Bool
    let repeated:Bool
    var bass:Int?
    var harmony:Int?
}
struct Note: Identifiable {
    var id: Int, track: Int, pitch: Int, velocity: Int
    var start: Double, end: Double, release: Double
    var left = false, finger = 0
    var reading:PianoReading?
    // Touch of a connected phrase. Zero keeps the native sample attack.
    var connection:Float=0
    // Only the arranged demonstration has a predicted singing line.
    var singing:Bool=false
    var earlyLift:Double=0
    var x: Float { Keys.x(pitch) }
    var label: String { Keys.name(pitch) }
}

enum Keys {
    static let returnTime=0.081
    static func name(_ n:Int) -> String {
        ["C","D♭","D","E♭","E","F","G♭","G","A♭","A","B♭","B"][n%12]+String(n/12-1)
    }
    static func syllable(_ n:Int) -> String {
        ["Do","Re♭","Re","Mi♭","Mi","Fa","Sol♭","Sol","La♭","La","Si♭","Si"][n%12]
    }
    static func black(_ n:Int) -> Bool { [1,3,6,8,10].contains(n%12) }
    // One world unit per white key. C4 is the origin.
    static func x(_ n:Int) -> Float {
        let offsets: [Float] = [0,0.41,1,1.59,2,3,3.39,4,4.5,5,5.61,6]
        return Float((n/12-5)*7) + offsets[n%12]
    }
    static func position(_ t:Double)->String {
        let ticks=Int((max(0,t)*10).rounded())
        return String(format:"%02d:%02d.%d",ticks/600,ticks/10%60,ticks%10)
    }
    static func label(_ t:Double) -> String {
        String(format:"%02d:%02d",Int(max(t,0))/60,Int(max(t,0))%60)
    }
}
struct Track: Identifiable {
    let id:Int, name:String, instrument:Instrument, count:Int
    let sourceName:String
}
struct PedalEvent {
    let time:Double
    let level:Int
    let track:Int
    var down:Bool {level>=64}

    init(time:Double,level:Int,track:Int = -1) {
        self.time=time
        self.level=min(127,max(0,level))
        self.track=track
    }
    init(time:Double,down:Bool,track:Int = -1) {
        self.init(time:time,level:down ? 127:0,track:track)
    }
}
struct Tempo {
    let beat:Double, time:Double, bpm:Double
}
/// The opening signature narrows the candidates. A key signature alone
/// doesn't distinguish a major key from its relative minor.
struct ScoreKey {
    let fifths:Int
    let minor:Bool?
    var major:Int {((fifths*7)%12+12)%12}
}
struct PrintedScore {
    // Each track is a single (part, staff, voice). The written hand is a
    // preference for the full score. A melody reduction can use both hands.
    var left:[Int:Bool]=[:]
    var fingers:[Int:Int]=[:]
    var order=[Int]()
    var bars=[Double]()
    var warnings=[String]()
    var catalogPath:String?
}
/// Historical filenames remain stable for bookmarks, edits and exports.
/// Use the musical content of the file to describe what can be practised.
enum PianoEdition:String,CaseIterable {
    case revised="校订版",chords="和声版",concert="演奏版",score="曲谱版",arranged="钢琴改编",melody="旋律版"
    static func split(_ stem:String)->(title:String,edition:Self?) {
        for edition in allCases {
            for separator in ["-"," · "] {
                let ending=separator+edition.rawValue
                if stem.hasSuffix(ending),stem.count>ending.count {
                    return (String(stem.dropLast(ending.count)),edition)
                }
            }
        }
        return (stem,nil)
    }
    static func recentTitle(_ file:URL)->String {
        split(file.deletingPathExtension().lastPathComponent).title
    }
    static func recentKey(_ file:URL)->String {
        let stem=file.deletingPathExtension().lastPathComponent
        let (name,edition)=split(stem)
        guard edition != nil,["mid","midi"].contains(file.pathExtension.lowercased()) else {return file.path}
        return file.deletingLastPathComponent().appendingPathComponent(name).path+".ivory-editions"
    }
}

struct Score {
    var url:URL?
    var title:String
    var tracks:[Track], notes:[Note], tempos:[Tempo]
    var duration:Double, meter:String, isNight:Bool
    var initialTracks:Set<Int>
    var openingNote:String?
    var isAudio=false
    var fromSongLibrary=false
    var coverMIDI:Data?
    var isCover:Bool {coverMIDI != nil}
    var referenceName:String? {
        guard isCover,let name=tracks.first?.sourceName else {return nil}
        if name.hasPrefix("Ivory Score ") {return "分轨谱"}
        if name.hasPrefix("Ivory Session ") {return "GarageBand 分轨"}
        return nil
    }
    var followsMelody:Bool {isCover && (referenceName != nil || tracks.first?.sourceName.hasPrefix("Ivory Melody ")==true)}
    var hasHarmony:Bool {isCover && tracks.first?.sourceName.hasPrefix("Ivory Score Harmony ")==true}
    var arrangementName:String {
        if hasHarmony {return "和声版"}
        return referenceName == nil ? "旋律版":tracks.first?.sourceName.contains(" Concert ")==true ? "演奏版":"曲谱版"
    }
    var arrangementSource:String {referenceName ?? (followsMelody ? "音频估谱":"Pop2Piano")}
    var displayTitle:String {
        let base=isCover ? PianoEdition.split(title).title:title
        // Keep the catalogue number in the stable title used by saved progress.
        if base.contains(" · POP909 ") {
            return base.replacingOccurrences(of:#" · POP909 [0-9]{3}( · 双手版)?$"#,with:"",options:.regularExpression)
        }
        return base
    }
    var practiceDetail:String {
        if title.hasSuffix(" · 双手版") && title.contains(" · POP909 ") {return "旋律与伴奏已分给左右手"}
        if PianoEdition.split(title).edition == .revised {return hasHarmony ? "旋律配和弦 · 已修订":"已修订的琴谱"}
        if hasHarmony {return "旋律配和弦"}
        if referenceName==nil {return followsMelody ? "从录音识别旋律":"从录音估算伴奏"}
        if tracks.first?.sourceName.contains(" Concert ")==true {return "旋律配伴奏 · 加入强弱变化"}
        return "旋律配伴奏 · 按原谱节拍"
    }
    var melodyTrack:Int? {isCover ? tracks.first{$0.sourceName.hasSuffix(" RH")}?.id:nil}
    var isolatedPiano:Data?
    var skippedAttacks:Int?
    var isPianoLine:Bool {isolatedPiano != nil}
    var pedalEvents=[PedalEvent]()
    var study:Study?
    var printed:PrintedScore?
    var openingKey:ScoreKey?
    var canPhrase:Bool {study==nil && (!isAudio || isPianoLine || isCover)}
    var pianoExcerpt=false
    func tempo(at t:Double) -> Tempo {tempos.last(where:{$0.time<=t}) ?? tempos[0]}
    func beat(at t:Double) -> Double {let p=tempo(at:t); return p.beat+(t-p.time)*p.bpm/60}
    func time(beat b:Double) -> Double {
        let p = tempos.last(where:{$0.beat <= b}) ?? tempos[0]
        return p.time + (b-p.beat)*60/p.bpm
    }

    static let nightNames = ["瓷音琴","独奏弦乐","短弓与间奏","弦乐队","机械声与鼓击","毡音琴与低音","钢琴左手","高音钢琴","低音弦乐","原声鼓","电子鼓","指弹贝斯","弦乐和声","竖琴","圆号","古典吉他"]
    static let nightTags = ["01 Mallet","02 Legato","03 Spiccato","04 Chamber","05 Mechanism","06 Felt","07 Steinway","08 Treble","09 Low Strings","10 Acoustic","11 Electric","12 Bass","13 Section","14 Harp","15 Horn","16 Nylon"]
    static let nightSounds: [Instrument] = [
        .preset("VII 01 Mallet",10),.preset("VII 00D Legato",40),.preset("VII 00B Spiccato",45),
        .preset("VII 00E Chamber",48),.preset("VII 05 Mechanism",115),.preset("VII 06 Felt",0),
        .piano,.piano,.gm(48,false),.gm(0,true),.gm(0,true),.gm(33,false),.gm(48,false),.gm(46,false),.gm(60,false),.gm(24,false)]
    static var demo:Score {Study.together.score}
}
enum ImportError: LocalizedError {
    case bad(String)
    var errorDescription:String? {switch self {case .bad(let message): return message}}
}

extension Array where Element == Note {
    func lowerBound(_ t:Double) -> Int {
        var a=0, b=count
        while a<b {
            let m=(a+b)/2
            if self[m].start<t {a=m+1} else {b=m}
        }
        return a
    }
}
