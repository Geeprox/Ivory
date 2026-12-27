import SwiftUI

private struct PhraseButton<Label:View>:View {
    let hint:String
    var selected=false
    let action:()->Void
    @ViewBuilder let label:()->Label
    @Environment(\.isEnabled) private var enabled
    @State private var hovered=false
    var body:some View {
        Button(action:action) {
            label().frame(minWidth:28,minHeight:28)
                .foregroundStyle(selected ? Color.champagne:Color.milk.opacity(hovered ? 1:0.82))
                .background(selected ? Color.champagne.opacity(hovered ? 0.23:0.15):Color.white.opacity(hovered ? 0.11:0),in:Capsule())
                .contentShape(Capsule())
        }.buttonStyle(.plain).help(hint)
            .onHover{hovered=$0}.opacity(enabled ? 1:0.32)
            .accessibilityLabel(hint).accessibilityAddTraits(selected ? .isSelected:[])
    }
}

struct PhraseMenu:View {
    @Bindable var lesson:Lesson
    @State private var open=false
    @State private var anchor:Int?
    private var separator:some View {
        Rectangle().fill(Color.white.opacity(0.18)).frame(width:1,height:14).padding(.horizontal,2)
    }
    var body:some View {
        let current=lesson.segment?.phrase
        let previous=current.flatMap{lesson.adjacentPhrase($0,forward:false)}
        let next=current.flatMap{lesson.adjacentPhrase($0,forward:true)}
        let multiple=lesson.playablePhrases.count>1
        HStack(spacing:1) {
            if current != nil {
                if multiple {
                    PhraseButton(hint:"上一句",action:{if let previous {choose(previous)}}) {
                        Image(systemName:"chevron.left")
                    }.disabled(previous==nil)
                }
            } else {
                PhraseButton(hint:"从播放位置练这句",action:{
                    if let id=lesson.phraseAtPlayhead {choose(id)}
                }) {
                    Label("练这句",systemImage:"music.note").padding(.horizontal,10)
                }
                if multiple {separator}
            }
            if multiple {
                PhraseButton(hint:lesson.segmentName.map{$0+" · 选择乐句"} ?? "选择乐句",selected:current != nil,action:{
                    anchor=current ?? lesson.phraseAtPlayhead
                    open.toggle()
                }) {
                    HStack(spacing:6) {
                        if let name=lesson.segmentName {Text(name).monospacedDigit()}
                        Image(systemName:open ? "chevron.up":"chevron.down").font(.system(size:10,weight:.semibold))
                    }.padding(.horizontal,current == nil ? 0:9)
                }.popover(isPresented:$open,arrowEdge:.top) {list}
            } else if current != nil {
                Text("整句练习").foregroundStyle(Color.champagne).padding(.horizontal,8)
            }
            if current != nil {
                if multiple {
                    PhraseButton(hint:"下一句",action:{if let next {choose(next)}}) {
                        Image(systemName:"chevron.right")
                    }.disabled(next==nil)
                }
                separator
                PhraseButton(hint:"退出分句练习",action:{lesson.exitSegment()}) {
                    Image(systemName:"xmark")
                }
            }
        }.font(.system(size:12,weight:.medium)).fixedSize().padding(3)
            .background(.black.opacity(0.56),in:Capsule())
            .overlay(Capsule().strokeBorder(Color.white.opacity(0.16),lineWidth:0.75).allowsHitTesting(false))
    }
    private var list:some View {
        let current=lesson.segment?.phrase
        let choices=lesson.practiceList
        let marks=lesson.reviewChoices(at:Date())
        let position=choices.first(where:{$0.id==anchor})?.id ?? choices.first(where:{$0.recommended})?.id ?? choices.first?.id
        return VStack(alignment:.leading,spacing:12) {
            HStack{
                Text(lesson.song.isCover ? "钢琴改编":lesson.song.isPianoLine ? "钢琴伴奏":"乐谱分句").font(.headline)
                Spacer()
                Text("\(choices.count) 句 · \(choices.reduce(0){$0+$1.span.count}) \(lesson.song.isPianoLine ? "个音":"组落键")").foregroundStyle(.secondary)
                if let i=lesson.bookmark,let rank=choices.firstIndex(where:{$0.id==i}),i != current {
                    Button("继续第 \(number(i,rank)) 句"){choose(i)}
                }
            }
            if lesson.offersSelection {
                Picker("乐句范围",selection:$lesson.preferRepeated) {
                    Text("精选 · \(lesson.playablePhrases.filter(\.reinforced).count)").tag(true)
                    Text("全部 · \(lesson.playablePhrases.count)").tag(false)
                }.pickerStyle(.segmented).labelsHidden()
            }
            Divider()
            ScrollViewReader {proxy in
                ScrollView {
                    LazyVStack(spacing:2) {
                        ForEach(Array(choices.enumerated()),id:\.element.id) {rank,phrase in
                            Button{
                                if let review=marks[phrase.id] {open=false;lesson.reviewPhrase(review)}
                                else {choose(phrase.id)}
                            } label:{
                                HStack(spacing:12){
                                    Text(String(format:"%02d",number(phrase.id,rank))).foregroundStyle(phrase.id==current ? Color.champagne:Color.milk)
                                    Text(Keys.position(phrase.time)).foregroundStyle(.secondary)
                                    Text(phrase.preview).lineLimit(1)
                                    Spacer()
                                    if lesson.cues[phrase.span].contains(where:{$0.notes.contains(where:{$0.reading?.check==true})}) {
                                        Image(systemName:"ear").foregroundStyle(Color.champagne).accessibilityLabel("建议核听")
                                    }
                                    if let mark=marks[phrase.id] {Text(mark.retest ? "复测":"难点").font(.caption).foregroundStyle(Color.champagne)}
                                    else if phrase.id==current {Image(systemName:"checkmark").foregroundStyle(Color.champagne)}
                                    else if phrase.id==anchor {Text("当前位置").font(.caption).foregroundStyle(.secondary)}
                                    else if phrase.recommended {Text("起步").font(.caption).foregroundStyle(Color.frost)}
                                }.monospacedDigit().padding(8)
                                    .background(Color.champagne.opacity(phrase.id==current ? 0.12:0),in:RoundedRectangle(cornerRadius:7))
                                    .contentShape(Rectangle())
                            }.buttonStyle(.plain).id(phrase.id)
                        }
                    }
                }.frame(maxHeight:308)
                    .onAppear {if let position {proxy.scrollTo(position,anchor:.center)}}
                    .onChange(of:lesson.preferRepeated) {if let position {proxy.scrollTo(position,anchor:.center)}}
            }
            if lesson.song.isAudio && !lesson.song.isCover && lesson.song.skippedAttacks != nil {
                Text("点「对照」听完整伴奏。").font(.caption).foregroundStyle(.secondary)
            }
        }.padding(18).frame(width:368).preferredColorScheme(.dark)
    }
    private func number(_ id:Int,_ rank:Int)->Int {
        (lesson.preferRepeated && lesson.offersSelection ? rank:id)+1
    }
    func choose(_ i:Int){open=false;lesson.choosePhrase(i)}
}
