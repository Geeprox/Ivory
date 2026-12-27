import SwiftUI

struct StripChoice:View {
    let title:String
    let active:Bool
    var color:Color = .champagne
    var expands=false
    let action:()->Void
    var body:some View {
        Button(action:action) {
            Text(title).font(.system(size:12,weight:active ? .semibold:.medium))
                .monospacedDigit().lineLimit(1).padding(.horizontal,expands ? 4:10)
                .frame(maxWidth:expands ? .infinity:nil,minHeight:28)
                .contentShape(Capsule()).foregroundStyle(active ? color:Color.milk.opacity(0.82))
                .background(color.opacity(active ? 0.15:0),in:Capsule())
        }.buttonStyle(.plain).accessibilityAddTraits(active ? .isSelected:[])
    }
}
private extension View {
    func strip()->some View {
        fixedSize().padding(3).background(.black.opacity(0.56),in:Capsule())
            .overlay(Capsule().strokeBorder(Color.white.opacity(0.16),lineWidth:0.75))
    }
}

struct ActivitySwitch:View {
    let lesson:Lesson
    var body:some View {
        HStack(spacing:0) {
            ForEach(Mode.allCases,id:\.self) {mode in
                let reading=lesson.freshTest && lesson.testItem?.kind == .read && mode == .memory
                StripChoice(title:reading ? "视奏":mode.rawValue,active:mode==lesson.mode) {lesson.startActivity(mode)}
                    .help(reading ? "看谱独奏":[Mode.show:"听示范",.wait:"弹对再继续",.tempo:"跟节拍弹",.memory:"撤掉提示独奏"][mode]!)
            }
        }.strip()
    }
}

struct HandSwitch:View {
    let lesson:Lesson
    var body:some View {
        HStack(spacing:0) {
            ForEach([Part.left,.both,.right],id:\.self) {hand in
                StripChoice(title:hand.rawValue,active:lesson.part==hand,color:hand == .left ? .frost:.champagne) {
                    lesson.changePart(hand)
                }.help(lesson.mode == .show ? (hand == .both ? "听双手":"单独听"+hand.rawValue):"练"+hand.rawValue)
            }
        }.strip()
    }
}

struct LoopRange:View {
    let lesson:Lesson
    private var marks:some View {
        HStack(spacing:7) {
            Button(Keys.position(lesson.a)){lesson.markLoopStart()}
                .help("用当前位置重设起点  ⌘[").accessibilityLabel("循环起点 "+Keys.position(lesson.a))
            Image(systemName:"arrow.right").font(.caption2).opacity(0.6)
            Button(lesson.choosingEnd ? "设为终点":Keys.position(lesson.b)){lesson.markLoopEnd()}
                .help("用当前位置设终点  ⌘]").disabled(!lesson.canMarkLoopEnd)
                .accessibilityLabel(lesson.choosingEnd ? "设为终点":"循环终点 "+Keys.position(lesson.b))
        }
        .buttonStyle(.plain).font(.system(size:12,weight:.medium).monospacedDigit())
        .foregroundStyle(Color.champagne).fixedSize()
    }
    var body:some View {
        let short=lesson.beatRange(8),long=lesson.beatRange(16)
        HStack(spacing:10) {
            if !lesson.choosingEnd && short != long {
                HStack(spacing:0) {
                    ForEach([8,16],id:\.self) {length in
                        let span=length==8 ? short:long
                        StripChoice(title:"\(length) 拍",active:span == lesson.a..<lesson.b) {
                            if span != lesson.a..<lesson.b {lesson.section(length)}
                        }.help("从起点所在小节循环 \(length) 拍")
                    }
                }.strip()
            }
            marks
        }
    }
}

struct BassBench:View {
    let lesson:Lesson
    let practice:BassStudy
    private var bar:Int {practice.bar}
    var body:some View {
        VStack(spacing:7) {
            HStack(spacing:6) {
                ForEach(0..<4,id:\.self){i in
                    let chord=practice.chords[i]?.rawValue ?? "？"
                    Button {lesson.hearBar(i)} label:{
                        HStack(spacing:9) {
                            Text("\(i+1)").font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                            Text(chord).font(.system(size:16,weight:.semibold,design:.rounded))
                                .foregroundStyle(i==bar ? Color.frost:.milk)
                        }.frame(width:55,height:28).contentShape(Rectangle())
                            .background(Color.frost.opacity(i==bar ? 0.17:0.045),in:RoundedRectangle(cornerRadius:7))
                    }.buttonStyle(.plain).accessibilityLabel("试听第 \(i+1) 小节 "+chord)
                        .accessibilityAddTraits(i==bar ? .isSelected:[])
                }
                Button{lesson.hearBar(bar,melodyOnly:true)}label:{Label("只听旋律",systemImage:"ear")}
                    .buttonStyle(.plain).foregroundStyle(Color.champagne).padding(.leading,8)
            }
            HStack(spacing:4) {
                if practice.study == .bassPattern {
                    ForEach(BassStudy.Pattern.allCases,id:\.self) {pattern in
                        StripChoice(title:pattern.rawValue,active:practice.pattern==pattern,color:.frost){
                            lesson.hearBar(bar,pattern:pattern)
                        }
                    }
                } else {
                    Text("旋律 "+practice.focusTones).foregroundStyle(Color.champagne).padding(.horizontal,7)
                    ForEach(BassStudy.Chord.allCases,id:\.self) {chord in
                        StripChoice(title:chord.rawValue+"  "+chord.degree,active:practice.chords[bar]==chord,color:.frost) {
                            lesson.hearBar(bar,chord:chord)
                        }.help(chord.tones).accessibilityLabel("选择 "+chord.rawValue+" 和弦")
                    }
                }
            }.strip()
            HStack(spacing:8) {
                if let chord=practice.chords[bar] {
                    Text(chord.tones).fontWeight(.medium).foregroundStyle(Color.frost)
                }
                Text(practice.hearing).foregroundStyle(Color.milk.opacity(0.9))
            }.font(.system(size:12)).lineLimit(1).minimumScaleFactor(0.85)
        }.disabled(!lesson.ready && !lesson.visualDemo)
    }
}

struct BackingSwitch:View {
    let lesson:Lesson
    let practice:Accompaniment
    var body:some View {
        HStack(spacing:0) {
            ForEach(practice.available,id:\.self) {pattern in
                StripChoice(title:pattern.rawValue,active:pattern==practice.pattern,color:.frost) {
                    guard pattern != practice.pattern else {return}
                    lesson.setBacking(pattern,hand:lesson.part,activity:lesson.mode)
                }.accessibilityLabel("左手伴奏 · "+pattern.rawValue)
                    .help(pattern.tip)
            }
        }.strip()
    }
}
