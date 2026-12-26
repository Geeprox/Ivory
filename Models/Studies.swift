import Foundation

/// Explicit note-to-finger mappings. Do not send studies through the
/// arrangement or motion planner's alternative-finger search.
enum Study:Int,CaseIterable,Identifiable {
    case middle,rightFive,leftFive,rightScale,leftScale,together,pedal,change,song
    var id:Int {rawValue}
    var title:String {
        switch self {
        case .middle:return "找到中央 C"
        case .rightFive:return "右手五指"
        case .leftFive:return "左手五指"
        case .rightScale:return "右手穿指"
        case .leftScale:return "左手跨指"
        case .together:return "双手同向"
        case .pedal:return "听见延音"
        case .change:return "换踏板"
        case .song:return "右手五指 · 折返练习"
        }
    }
    var guide:String {
        switch self {
        case .middle:return "找键盘中间两枚黑键，左下方是 C4。右手拇指用侧面落键，手腕放平。"
        case .rightFive:return "拇指到小指依次是 1 到 5。右手从 C4 起，每指一键，手指自然弯曲，指关节别塌下去。"
        case .leftFive:return "左手从 C3 起，小指是 5，拇指是 1。让五指贴近键面，手腕不要跟着每个音上下弹。"
        case .rightScale:return "上行弹完 E4，用拇指从中指下穿到 F4。下行从 F4 回 E4 时中指跨过拇指。手腕跟随前臂平移。"
        case .leftScale:return "上行从 G3 到 A3，中指跨过拇指。下行回 G3 时，拇指从中指下穿过。动作小，节奏均匀。"
        case .together:return "左右手相隔一个八度，先看两边不同的指号。慢到每一对音都能同时落下，再加速。"
        case .pedal:return "右脚跟落地。弹下 C4 再踩住右踏板，松开拇指听余音。看到抬起提示后松脚，听声音收住。"
        case .change:return "保持旧踏板，弹出新音后马上抬脚，手指还按着时再次踩下。比较低音有没有混成一团。"
        case .song:return "右手拇指放在 D4，小指放在 A4。从拇指走到小指，再回到中指。让每次触键都一样轻。"
        }
    }
    var usesPedal:Bool {self == .pedal || self == .change}
    var score:Score {
        let up=[60,62,64,65,67,69,71,72]
        let five=Array(up.prefix(5))
        let pitches:[Int]
        let fingers:[Int]
        var events=[PedalEvent]()
        var step=0.76
        switch self {
        case .middle:pitches=[60,60,60];fingers=[1,1,1];step=1.2
        case .rightFive,.leftFive:
            pitches=five+five.dropLast().reversed()
            fingers=self == .rightFive ? [1,2,3,4,5,4,3,2,1]:[5,4,3,2,1,2,3,4,5]
        case .rightScale,.leftScale,.together:
            pitches=up+up.dropLast().reversed()
            let first=self == .leftScale ? [5,4,3,2,1,3,2,1]:[1,2,3,1,2,3,4,5]
            fingers=first+first.dropLast().reversed()
        case .pedal,.change:
            step=self == .pedal ? 2.6:1.9
            pitches=self == .pedal ? [60,64,67]:[60,62,60,62,60]
            fingers=self == .pedal ? [1,3,5]:[1,2,1,2,1]
            for i in pitches.indices {
                let t=0.65+Double(i)*step
                events.append(PedalEvent(time:t+0.23,down:true))
                events.append(PedalEvent(time:t+(self == .change && i<pitches.count-1 ? step+0.045:step-0.54),down:false))
            }
        case .song:fingers=[1,2,4,5,3];pitches=fingers.map{up[$0]};step=0.55
        }
        let left=[5,4,3,2,1,3,2,1,2,3,1,2,3,4,5]
        var notes=[Note]()
        for (i,pitch) in pitches.enumerated() {
            let time=0.65+step*Double(i)
            let end=time+(usesPedal ? 0.68:self == .middle ? 0.62:self == .song && i==pitches.count-1 ? 1.05:step*(self == .song ? 0.90:0.98))
            for hand in (self == .together ? [true,false]:[self == .leftFive || self == .leftScale]) {
                notes.append(Note(id:notes.count,track:0,pitch:pitch-(hand ? 12:0),velocity:76,start:time,end:end,release:end,
                                  left:hand,finger:hand && self == .together ? left[i]:fingers[i]))
            }
        }
        let track=Track(id:0,name:title,instrument:.piano,count:notes.count,sourceName:"Ivory")
        return Score(title:title,tracks:[track],notes:notes,tempos:[Tempo(beat:0,time:0.65,bpm:60/step)],
                     duration:max(notes.last!.end,events.last?.time ?? 0)+0.75,meter:"入门 \(rawValue+1) / \(Self.allCases.count)",
                     isNight:false,initialTracks:[0],pedalEvents:events,study:self)
    }
    func tip(_ cue:Cue)->String {
        guard let n=cue.notes.first else {return ""}
        if self == .middle {return "两枚黑键左下方"}
        if usesPedal {return "先落键，留意右踏板"}
        return cue.notes.count==1 ? n.fingerName:"双手同时落键"
    }
}

extension Note {
    var fingerName:String {
        (1...5).contains(finger) ? ["拇指","食指","中指","无名指","小指"][finger-1]:"待定"
    }
}

extension Score {
    // Choose a coherent, playable first exercise after a rest, never a
    // hardcoded timestamp. Require a five-key position in the middle register.
    var exercise:Range<Int>? {
        isPianoLine ? Self.fivePosition(notes):nil
    }
    static func fivePosition(_ notes:[Note])->Range<Int>? {
        guard notes.count>=5 else {return nil}
        for i in 0...notes.count-5 {
            let phrase=notes[i..<(i+5)]
            guard i==0 || notes[i].start-notes[i-1].start>0.55 else {continue}
            if notes[i+4].start-notes[i].start>3.6 {continue}
            let xs=phrase.map(\.x)
            if phrase.allSatisfy({!Keys.black($0.pitch) && (57...81).contains($0.pitch)}),
               Set(xs).count>=3,xs.max()!-xs.min()! == 4 {return i..<(i+5)}
        }
        return nil
    }
    var exerciseTime:Double {exercise.map{notes[$0.lowerBound].start} ?? notes.first?.start ?? 0}
}
