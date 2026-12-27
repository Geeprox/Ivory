import SwiftUI

struct PhraseMenu:View {
    @Bindable var lesson:Lesson
    @State private var open=false
    var body:some View {
        let current=lesson.segment?.phrase
        let choices=lesson.practiceList
        let previous=current.flatMap{lesson.adjacentPhrase($0,forward:false)}
        let next=current.flatMap{lesson.adjacentPhrase($0,forward:true)}
        HStack(spacing:2) {
            if current != nil {
                Tool("chevron.left","上一句"){if let previous {lesson.practicePhrase(previous)}}.disabled(previous==nil)
            }
            Tool("list.bullet",lesson.segmentName ?? "逐句学",lesson.segmentName ?? "选择要学的钢琴乐句",lit:true){open.toggle()}
                .popover(isPresented:$open,arrowEdge:.top) {
                    VStack(alignment:.leading,spacing:12) {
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
                                Text("精选 · \(lesson.phrases.filter(\.reinforced).count)").tag(true)
                                Text("全部 · \(lesson.phrases.count)").tag(false)
                            }.pickerStyle(.segmented).labelsHidden()
                        }
                        Divider()
                        ScrollViewReader {proxy in
                            ScrollView {
                                LazyVStack(spacing:2) {
                                    ForEach(Array(choices.enumerated()),id:\.element.id) {rank,phrase in
                                        Button{choose(phrase.id)} label:{
                                            HStack(spacing:12){
                                                Text(String(format:"%02d",number(phrase.id,rank))).foregroundStyle(Color.champagne)
                                                Text(Keys.position(phrase.time)).foregroundStyle(.secondary)
                                                Text(phrase.preview).lineLimit(1)
                                                Spacer()
                                                if lesson.cues[phrase.span].contains(where:{$0.notes.contains(where:{$0.reading?.check==true})}) {
                                                    Image(systemName:"ear").foregroundStyle(Color.champagne).accessibilityLabel("建议核听")
                                                }
                                                if phrase.id==current {Image(systemName:"checkmark")}
                                                else if phrase.recommended {Text("起步").font(.caption).foregroundStyle(Color.frost)}
                                            }.monospacedDigit().padding(8)
                                                .background(.white.opacity(phrase.id==current ? 0.10:0),in:RoundedRectangle(cornerRadius:7))
                                                .contentShape(Rectangle())
                                        }.buttonStyle(.plain).id(phrase.id)
                                    }
                                }
                            }.frame(maxHeight:308)
                                .onAppear {proxy.scrollTo(current ?? lesson.bookmark ?? choices.first(where:{$0.recommended})?.id ?? 0,anchor:.center)}
                        }
                        if !lesson.song.isAudio || lesson.song.isCover {
                            Text(lesson.song.printed==nil ? "按停顿与手位分句。每一组同时落下的音算一次。":"按谱面小节分句，每句最多八组落键。和弦可逐个按下。")
                                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)
                        } else if lesson.offersSelection {
                            Label("精选优先练原曲中多次出现、音高和节奏一致的片段。切到「全部」可练完整主线。",systemImage:"pianokeys")
                                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)
                        } else if lesson.song.skippedAttacks != nil {
                            Label("只练自动筛选的主线。点「对照」可听完整伴奏。",systemImage:"pianokeys")
                                .font(.caption).foregroundStyle(.secondary)
                        } else {
                            Text("耳朵标记表示有不确定的音，可对照分离钢琴核听。").font(.caption).foregroundStyle(.secondary)
                        }
                    }.padding(18).frame(width:368).preferredColorScheme(.dark)
                }
            if current != nil {
                Tool("chevron.right","下一句"){if let next {lesson.practicePhrase(next)}}.disabled(next==nil)
            }
        }
    }
    private func number(_ id:Int,_ rank:Int)->Int {
        (lesson.preferRepeated && lesson.offersSelection ? rank:id)+1
    }
    func choose(_ i:Int){open=false;lesson.practicePhrase(i)}
}
