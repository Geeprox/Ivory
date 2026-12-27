import Foundation

/// Sections of the fixed eight-beat study, never a playback preference.
enum TouchDrill:String,CaseIterable {
    case joined="连奏",detached="断奏"
    var span:Range<Int> {self == .joined ? 0..<4:4..<8}
    var guide:String {
        self == .joined ? "靠近下一音再松手，让四个音连起来":"轻轻回弹，音与音之间留出空隙"
    }
}

/// Explicit note-to-finger mappings. Do not send studies through the
/// arrangement or motion planner's alternative-finger search.
enum Study:Int,CaseIterable,Identifiable {
    // Values 0...8 are persisted in existing lesson histories. Navigation
    // follows the curriculum below rather than assuming adjoining IDs.
    case middle,rightFive,leftFive,rightScale,leftScale,together,pedal,change,song
    case pulse,echo,rest,steps,intervals,alternating,heldBass,staccato,triads,inversion
    case waltz,broken,voicing,counterpoint,sixEight,offbeat,minor,threeTwo,recital
    // Append only. Progress is keyed by ID, not the order of the course.
    case bassMap,chordColor,passingTone,bassPattern,harmonize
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
        case .bassMap:return "听低音，找落点"
        case .chordColor:return "同一个音，两种和声"
        case .passingTone:return "经过音要换和弦吗"
        case .bassPattern:return "从根音到分解和弦"
        case .harmonize:return "给新旋律配左手"
        default:return drill.title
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
        case .bassMap:return "C 大调，每小节先弹一个低音。和弦的根音是给它取名的音。左手 5、2、1 指分别放在 C、F、G 上。听第三小节的 G 怎样回到 C。"
        case .chordColor:return "选第 4 小节，比较 C 和 F。旋律音 C 在两个和弦里都有。听哪一个更像句号。I、IV、V 表示从音阶第 1、4、5 级起的和弦。"
        case .passingTone:return "听第三小节的 B、A、G。A 只在弱拍经过，左手可以保持 G 和弦。先试每小节一次，再判断有没有必要多换一次。"
        case .bassPattern:return "和弦不变，比较四种弹法。先把根音弹稳，再加五度。柱式把三个音一起弹，分解把它们拆开。换和弦时整只手移过去，左手比右手轻。"
        case .harmonize:return "先听右手，找强拍和长音。点小节，为它选 C、F 或 G，试着让最后一小节听起来安稳。整句连起来听，再合手背奏。"
        default:return drill.guide
        }
    }
    var usesPedal:Bool {self == .pedal || self == .change || self == .recital}
    var splitKeys:Bool {
        teachesBass || [.together,.alternating,.heldBass,.waltz,.broken,.voicing,.counterpoint,.threeTwo,.recital].contains(self)
    }
    var teachesBass:Bool {[Study.bassMap,.chordColor,.passingTone,.bassPattern,.harmonize].contains(self)}
    var leftOnly:Bool {self == .leftFive || self == .leftScale}
    var score:Score {
        if teachesBass {return BassStudy(self).score}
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
        default:return drill.make(self)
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
                     duration:max(notes.last!.end,events.last?.time ?? 0)+0.75,meter:"4/4",
                     isNight:false,initialTracks:[0],pedalEvents:events,study:self)
    }
    func tip(_ cue:Cue)->String {
        guard let n=cue.notes.first else {return ""}
        if self == .middle {return "两枚黑键左下方"}
        if usesPedal {return "先落键，留意右踏板"}
        return cue.notes.count==1 ? n.fingerName:Set(cue.notes.map(\.left)).count==1 ? "和弦同时落键":"双手同时落键"
    }
}

enum CourseLevel:Int,CaseIterable,Identifiable {
    case beginning,reading,coordination,harmony,accompaniment,voices,performance
    var id:Int {rawValue}
    var title:String {["从零开始","读谱与触键","双手协调","和声与踏板","左手伴奏","声部与节拍","独立演奏"][id]}
    var goal:String {
        ["找准中央 C，听过一小句后能模仿。","能从谱上认出相邻音和跳进，保持拍子。","双手独立，旋律与低音各有时值。",
         "把和弦连起来，听清换踏后和声的变化。","只给右手旋律，自己选左手的低音、和弦和节奏。",
         "在不同节奏里听清主声部，也能听见另一条线。",
         "自己设计力度与呼吸，撤掉画面后完整演奏。"][id]
    }
    var lessons:[Study] {
        switch self {
        case .beginning:return [.middle,.pulse,.echo,.rightFive,.leftFive]
        case .reading:return [.steps,.rest,.intervals,.song,.staccato]
        case .coordination:return [.alternating,.heldBass,.rightScale,.leftScale,.together]
        case .harmony:return [.triads,.inversion,.broken,.pedal,.change]
        case .accompaniment:return [.bassMap,.chordColor,.passingTone,.bassPattern,.harmonize]
        case .voices:return [.waltz,.sixEight,.offbeat,.voicing,.counterpoint]
        case .performance:return [.minor,.threeTwo,.recital]
        }
    }
}

extension Study {
    static let path=CourseLevel.allCases.flatMap(\.lessons)
    var level:CourseLevel {CourseLevel.allCases.first{$0.lessons.contains(self)}!}
    var number:Int {Self.path.firstIndex(of:self)!+1}
    var following:Study? {Self.path.dropFirst(number).first}
    var isCheckpoint:Bool {level.lessons.last==self}

    // Small, original motor and ear-training drills. Beats are quarter
    // notes, including in compound meter. Hands have independent releases.
    fileprivate struct Drill {
        let title:String,guide:String,bpm:Double,meter:String
        var notes=[Note](),pedal=[PedalEvent]()
        init(_ title:String,_ guide:String,_ bpm:Double,_ meter:String="4/4") {
            self.title=title;self.guide=guide;self.bpm=bpm;self.meter=meter
        }
        func time(_ beat:Double)->Double {0.65+beat*60/bpm}
        mutating func strike(_ beat:Double,_ pitch:Int,_ finger:Int,_ length:Double=0.91,
                             _ velocity:Int=72,left:Bool=false) {
            let end=time(beat+length)
            notes.append(Note(id:notes.count,track:0,pitch:pitch,velocity:velocity,start:time(beat),end:end,
                              release:end,left:left,finger:finger))
        }
        func make(_ study:Study)->Score {
            var ordered=notes.sorted{($0.start,$0.pitch)<($1.start,$1.pitch)}
            for i in ordered.indices {ordered[i].id=i}
            let track=Track(id:0,name:title,instrument:.piano,count:ordered.count,sourceName:"Ivory")
            return Score(title:title,tracks:[track],notes:ordered,tempos:[Tempo(beat:0,time:time(0),bpm:bpm)],
                         duration:max(ordered.map(\.end).max()!,pedal.last?.time ?? 0)+0.75,meter:meter,isNight:false,
                         initialTracks:[0],pedalEvents:pedal,study:study)
        }
    }
    private var drill:Drill {
        let white=[60,62,64,65,67,69,71,72]
        var d:Drill
        switch self {
        case .pulse,.rest:
            let rest=self == .rest
            d=rest ? Drill("听见休止","第三拍不弹，心里照常数拍，第四拍再进。",64):
                     Drill("第一拍到第四拍","先用手拍四下，数一二三四。再用拇指弹，每拍一次。",56)
            for i in 0..<8 where !rest || i%4 != 2 {d.strike(Double(i),60,1,0.61,i%4==0 ? 77:64)}
        case .echo,.steps,.intervals,.staccato:
            let pattern:[Int]
            switch self {
            case .echo:
                d=Drill("听一句，回一句","先听高低和长短，再用右手前三指模仿。预备两拍后再弹。",60)
                pattern=[0,1,2,1,0]
            case .steps:
                d=Drill("相邻的线与间","打开读谱。从中央 C 向上看，谱上的线和间交替出现，每次走一个白键。",66)
                pattern=[0,1,2,3,2,1,2,1,0]
            case .intervals:
                d=Drill("跳过一个白键","打开读谱。线到下一条线，或间到下一个间，右手跳过一根手指。",62)
                pattern=[0,2,4,2,1,3,1,0]
            default:
                d=Drill("同一手位，连与断","前四拍让声音相接，后四拍轻轻回弹。保持相同的起音间距。",68)
                pattern=[0,1,2,3,0,1,2,3]
            }
            for (i,k) in pattern.enumerated() {
                let beat=self == .echo ? [0,1,1.5,2,3][i]:Double(i)
                let length:Double=self == .echo && (i==1 || i==2) ? 0.43:self == .staccato && TouchDrill.detached.span.contains(i) ? 0.34:0.97
                d.strike(beat,white[k],k+1,length,74-abs(2-k)*4)
            }
        case .alternating,.heldBass:
            d=self == .alternating ? Drill("左右手接力","左手给出第一拍，右手接第二拍。两只手之间别多停一拍。",62):
                                    Drill("左手长音","左手小指按住四拍，右手走四步。先分手练，再合起来听。",64)
            for i in 0..<8 {
                let k=i%4
                if self == .alternating {
                    d.strike(Double(i),white[i/2]-(i%2==0 ? 12:0),i%2==0 ? 5-i/2:i/2+1,0.90,68,left:i%2==0)
                } else {
                    if k==0 {d.strike(Double(i),48,5,3.92,54,left:true)}
                    d.strike(Double(i),white[k],k+1,0.96,71+2*k)
                }
            }
        case .triads,.inversion:
            d=self == .triads ? Drill("三和弦","右手 1、3、5 指先分别弹，再同时落下。听三个音是否一起响。",60):
                                Drill("和弦转位","同一个和弦，最低音依次换成根音、三音、五音。先看下一组的拇指。",64)
            if self == .triads {
                for i in 0...2 {d.strike(Double(i),white[i*2],1+i*2,0.83)}
                for k in [0,2,4] {d.strike(3,white[k],k+1,1.72)}
            } else {
                for (i,chord) in [[60,64,67],[64,67,72],[67,72,76],[64,67,72],[60,64,67]].enumerated() {
                    for (j,p) in chord.enumerated() {d.strike(2*Double(i),p,[1,i%2==1 ? 2:3,5][j],1.69)}
                }
            }
        case .broken,.waltz,.voicing,.recital:
            let triple=self == .waltz
            switch self {
            case .broken:d=Drill("分解和弦","左手小指、中指、拇指依次交接，右手的长音不断。",68)
            case .waltz:d=Drill("三拍子的重心","数一二三。低音轻轻落稳，第二、三拍收轻，右手唱出长线。",84,"3/4")
            case .voicing:d=Drill("让旋律浮出来","右手唱，左手轻。录入力度需要 MIDI 琴，电脑按键只适合检查落点。",72)
            default:d=Drill("八小节独立演奏","先划分两个四小节乐句。第二句向高点推进，末尾收轻。低音换了再换踏板。",78)
            }
            for bar in 0..<(self == .recital ? 8:4) {
                let length=triple ? 3:4,base=Double(bar*length)
                let bass=bar%4==1 || bar%4==2 ? [50,53,55]:[48,52,55]
                let fingers=bass[0]==50 ? [4,2,1]:[5,3,1]
                let swell=bar>=4 ? [4,9,2,-6][bar-4]:0
                for i in 0..<length {
                    let t=base+Double(i),j=[0,1,2,1][i]
                    let k=[0,2,4,2,1,3,2,1,3,2,1,3,2,1,0,0][(bar%4)*4+i]
                    if triple && i>0 {
                        for m in 1...2 {d.strike(t,bass[m],fingers[m],0.68,47,left:true)}
                    } else {d.strike(t,bass[j],fingers[j],0.91,(i==0 ? 57:48)+swell/2,left:true)}
                    if self == .broken {
                        if i==0 {d.strike(t,white[k],k+1,3.82,74)}
                    } else if bar%4 != 3 || i<2 {
                        d.strike(t,white[k],k+1,0.96,72+2*k+swell)
                    } else if i==2 {d.strike(t,60,1,Double(length-2)-0.05,66+swell)}
                }
                if self == .recital {
                    d.pedal.append(PedalEvent(time:d.time(base+0.24),down:true))
                    d.pedal.append(PedalEvent(time:d.time(base+(bar==7 ? 3.86:4.06)),down:false))
                }
            }
        case .sixEight,.offbeat:
            d=self == .sixEight ? Drill("六八拍的两大拍","每组三个八分音符，第一和第四个音稍重。跟着两次大拍走。",96,"6/8"):
                                  Drill("切分与延续","第二个音提前半拍进入，跨过下一拍。数拍时别再敲一次。",68)
            for bar in 0..<3 {
                let offsets=self == .sixEight ? [0,0.5,1,1.5,2,2.5]:[0,0.5,1.5,2,3]
                for (i,t) in offsets.enumerated() {
                    let k=[0,1,2,4,2,1][i]
                    let gap=i+1<offsets.count ? offsets[i+1]-t:self == .sixEight ? 0.5:1
                    d.strike(Double(bar)*(self == .sixEight ? 3:4)+t,white[k],k+1,gap*0.9,i%3==0 ? 78:62)
                }
            }
        case .counterpoint,.threeTwo:
            d=self == .threeTwo ? Drill("二对三","两拍为一组，左手均分两下，右手均分三下。只在每组开头对齐。",54):
                                  Drill("两条旋律","右手先唱四音动机，隔两拍左手模仿。分别听清每只手的句尾。",72)
            for i in 0..<12 {
                let k=[0,1,3,2,1,3,4,2,3,1,2,0][i]
                if self == .threeTwo {
                    d.strike(Double(i)*2/3,white[k],k+1,0.58,72)
                    if i<8 {d.strike(Double(i),i%2==0 ? 48:55,i%2==0 ? 5:1,0.85,59,left:true)}
                } else {
                    d.strike(Double(i),white[k],k+1,0.95,i<4 ? 76:68)
                    d.strike(Double(i+2),white[k]-12,5-k,0.95,i<4 ? 72:63,left:true)
                }
            }
        case .minor:
            d=Drill("和声小调与黑键","右手弹 C 和声小调，听降 A 到 B 的距离。拇指在 F 接住，手腕随手位向右移动。",72)
            for i in 0..<15 {
                let k=min(i,14-i)
                d.strike(Double(i)/2,[60,62,63,65,67,68,71,72][k],[1,2,3,1,2,3,4,5][k],0.48)
            }
        default:preconditionFailure("Basic studies use their original fixed fingerings")
        }
        return d
    }
}

/// Four-bar ear and harmony exercises. The melody is independent of the
/// learner's choices. Only these original exercises generate a new left part.
struct BassStudy {
    enum Chord:String,CaseIterable {
        case tonic="C",away="F",dominant="G"
        var root:Int {self == .tonic ? 48:self == .away ? 53:55}
        var pitches:[Int] {[root,root+4,root+7]}
        var tones:String {pitches.map{String(Keys.name($0).dropLast())}.joined(separator:" ")}
        var degree:String {self == .tonic ? "I":self == .away ? "IV":"V"}
        func contains(_ pitch:Int)->Bool {pitches.contains{$0%12==pitch%12}}
    }
    enum Pattern:String,CaseIterable {
        case bass="根音",fifth="根音＋五度",block="柱式",broken="分解"
    }
    let study:Study
    var chords:[Chord?]
    var bar:Int
    var pattern:Pattern
    init(_ study:Study) {
        self.study=study
        chords=study == .harmonize ? Array(repeating:nil,count:4):[.tonic,.away,.dominant,.tonic]
        bar=study == .chordColor ? 3:study == .passingTone ? 2:0
        switch study {
        case .chordColor,.passingTone:pattern = .block
        case .bassPattern:pattern = .broken
        default:pattern = .bass
        }
    }
    // Strong or sustained pitches to harmonize. The passing A on beat 2
    // has no harmonic obligation. A sustained G may take either I or V.
    func anchors(_ i:Int)->[Int] {
        if study == .harmonize {return [[67],[69,72],[71,67],[72]][i]}
        return [[64,67],[69,65],[71,67],[72]][i]
    }
    var focusTones:String {anchors(bar).map{String(Keys.name($0).dropLast())}.joined(separator:" · ")}
    func fits(_ i:Int)->Bool {
        guard let chord=chords[i] else {return false}
        return anchors(i).allSatisfy(chord.contains)
    }
    var needsChoice:Int? {
        guard study == .harmonize else {return nil}
        return chords.indices.first{!fits($0) || ($0==3 && chords[$0] != .tonic)}
    }
    var hearing:String {
        if study == .bassPattern {
            switch pattern {
            case .bass:return "第一拍给出根音，听满四拍"
            case .fifth:return "第一拍弹根音，第三拍加五音"
            case .block:return "三个音一起轻轻落下"
            case .broken:return "一拍一个音，根音、三音、五音、三音"
            }
        }
        guard let selected=chords[bar] else {return "听旋律，选一个能托住 "+focusTones+" 的和弦"}
        if let outside=anchors(bar).first(where:{!selected.contains($0)}) {
            return String(Keys.name(outside).dropLast())+" 不在 "+selected.rawValue+" 和弦里，换一个听听"
        }
        switch bar {
        case 3:return selected == .tonic ? "旋律 C 和低音 C 一起落稳":"F 也含 C，想听到句号再试 C"
        case 2:return study == .harmonize ? "B 和 G 都在 G 和弦里，听它怎样走向结尾":"弱拍的 A 经过，左手不用换"
        case 1:return "F 和弦让旋律暂时离开主和弦"
        default:return study == .harmonize ? "C 和 G 都含 G，听哪个更像开头":"E 和 G 都在 C 和弦里"
        }
    }
    var score:Score {
        var drill=Study.Drill(study.title,study.guide,72)
        for i in chords.indices {
            let beat=Double(i*4)
            let main=anchors(i)
            let passing=i==2 && study != .harmonize
            let fingers=[64:1,65:2,67:3,69:4,71:5,72:5]
            drill.strike(beat,main[0],fingers[main[0]]!,main.count==1 ? 3.75:passing ? 0.94:1.93,75)
            if passing {drill.strike(beat+1,69,4,0.94,64)}
            if main.count==2 {drill.strike(beat+2,main[1],fingers[main[1]]!,1.86,70)}
            guard let chord=chords[i] else {continue}
            let tones=chord.pitches
            switch pattern {
            case .bass:
                let finger=chord == .tonic ? 5:chord == .away ? 2:1
                drill.strike(beat,chord.root,finger,3.72,54,left:true)
            case .fifth:
                drill.strike(beat,tones[0],5,1.87,54,left:true)
                drill.strike(beat+2,tones[2],1,1.56,47,left:true)
            case .block:
                for k in 0..<3 {drill.strike(beat,tones[k],[5,3,1][k],3.54,k==0 ? 50:44,left:true)}
            case .broken:
                for (j,k) in [0,1,2,1].enumerated() {
                    drill.strike(beat+Double(j),tones[k],[5,3,1][k],j==3 ? 0.65:0.94,j==0 ? 54:46,left:true)
                }
            }
        }
        return drill.make(study)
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
