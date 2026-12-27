import SwiftUI

/// The chord readout occupies the usual pedal space. Stop on the event
/// the learner clicked, even if the popover opens on the following frame.
struct HarmonyStrip:View {
    let lesson:Lesson
    let guide:MelodyHarmony
    @State private var opened=false
    @State private var start=0
    @State private var blind=false
    private func open(_ i:Int,blind:Bool) {
        lesson.pause();lesson.save()
        start=i;self.blind=blind;lesson.guessingChord=blind;opened=true
    }
    var body:some View {
        let i=guide.index(at:lesson.time)
        let step=guide.decisions[i]
        HStack(spacing:10) {
            Button {open(i,blind:false)} label:{
                HStack(spacing:7) {
                    Text(lesson.guessingChord ? "？":step.chord.symbol)
                        .font(.system(size:19,weight:.semibold,design:.rounded)).foregroundStyle(Color.frost)
                    if !lesson.guessingChord {
                        ViewThatFits(in:.horizontal) {
                            Text(guide.upcoming(i)).foregroundStyle(.secondary).fixedSize()
                            Color.clear.frame(width:0,height:1)
                        }
                    }
                    Text("为什么").foregroundStyle(Color.milk)
                }.padding(.horizontal,10).frame(height:32).contentShape(Capsule())
                    .background(.black.opacity(0.56),in:Capsule())
            }.buttonStyle(.plain)
                .accessibilityLabel(lesson.guessingChord ? "听旋律":"为什么用 "+step.chord.symbol+"，"+guide.upcoming(i))
                .help("暂停，看这里为什么换或不换和弦")
            Button("自己配"){open(i,blind:true)}
                .buttonStyle(.plain).foregroundStyle(Color.milk).help("先听旋律，再自己决定")
            if lesson.accompaniment?.studyRange != nil {
                Button("整曲"){lesson.playWholeHarmony()}.buttonStyle(.plain).foregroundStyle(Color.champagne)
            }
        }.font(.system(size:12,weight:.medium)).lineLimit(1)
        .popover(isPresented:$opened,arrowEdge:.top) {
            HarmonyWorkshop(lesson:lesson,guide:guide,index:start,blind:blind){opened=false}
        }
        .onChange(of:opened){if !opened {lesson.guessingChord=false;lesson.stopExample()}}
        .onDisappear {lesson.guessingChord=false;lesson.stopExample()}
    }
}

private struct HarmonyWorkshop:View {
    let lesson:Lesson
    let guide:MelodyHarmony
    @State private var index:Int
    @State private var blind:Bool
    @State private var change:Bool?
    @State private var pick:MelodyHarmony.Chord?
    let close:()->Void
    init(lesson:Lesson,guide:MelodyHarmony,index:Int,blind:Bool,close:@escaping ()->Void) {
        self.lesson=lesson;self.guide=guide
        _index=State(initialValue:index);_blind=State(initialValue:blind);self.close=close
    }
    private var step:MelodyHarmony.Decision {guide.decisions[index]}
    private var prior:MelodyHarmony.Chord? {guide.preceding(index)}
    private var level:Int {lesson.harmonyRecall.count}
    private func visit(_ i:Int,quiz:Bool) {
        guard guide.decisions.indices.contains(i) else {return}
        lesson.stopExample()
        index=i;blind=quiz;change=nil;pick=nil
        lesson.guessingChord=quiz
        if quiz {lesson.hearHarmony(i,chord:nil)}
    }
    private func choose(_ chord:MelodyHarmony.Chord) {
        pick=chord;blind=false
        lesson.rememberHarmony(index,changed:change,pick:chord)
        lesson.hearHarmony(index,chord:chord)
    }
    private func practise(_ chord:MelodyHarmony.Chord) {
        lesson.stopExample();lesson.guessingChord=false;close()
        lesson.harmonyBar(index,using:chord)
    }
    var body:some View {
        VStack(alignment:.leading,spacing:14) {
            HStack {
                Text(step.window.label).font(.headline)
                Text((guide.inferred ? "推测 ":"")+guide.key.title).foregroundStyle(.secondary)
                Spacer()
                Button {visit(index-1,quiz:blind)} label:{Image(systemName:"chevron.left")}
                    .disabled(index==0).accessibilityLabel("上一处")
                Button {visit(index+1,quiz:blind)} label:{Image(systemName:"chevron.right")}
                    .disabled(index+1>=guide.decisions.count).accessibilityLabel("下一处")
                CloseSheet(close:close)
            }.buttonStyle(.plain)
            if blind {question} else {explanation}
        }
        .lineLimit(nil).padding(18).frame(width:388,alignment:.leading)
        .preferredColorScheme(.dark).tint(Color.champagne)
        .onAppear{if blind {lesson.hearHarmony(index,chord:nil)}}
        .onDisappear{lesson.stopExample();lesson.guessingChord=false}
    }
    @ViewBuilder private var question:some View {
        HStack {
            Text(prior != nil && change==nil ? "这一拍要换和弦吗？":"你会用哪个和弦？").font(.title3.weight(.medium))
            Spacer()
            listen("听旋律",nil)
        }
        if level<3,let prior,change==nil {
            Text("上一组是 "+guide.tones(prior)+"。里面有"+guide.anchor(step.window)+" 吗？").foregroundStyle(.secondary)
        } else if level<7 {
            Text(level<3 ? "先找"+guide.anchor(step.window)+"，看看哪一组音里有它。":"先听重拍和长音，短音可以经过。").foregroundStyle(.secondary)
        }
        if let prior,change==nil {
            HStack {
                Button("保留 "+prior.symbol){change=false;choose(prior)}
                Button("换和弦"){change=true}
                Spacer()
                listen("听上一处",prior,at:index-1)
            }.controlSize(.large)
        } else {
            let options=guide.options(index,mastery:level)
            LazyVGrid(columns:[GridItem(.flexible()),GridItem(.flexible())],spacing:7) {
                ForEach(options,id:\.symbol){c in
                    Button {choose(c)} label:{
                        HStack {
                            Text(c.symbol).font(.headline)
                            Spacer()
                            if level<7 {Text(guide.tones(c)).font(.caption).foregroundStyle(.secondary)}
                        }.frame(height:28)
                    }
                }
            }
        }
        Button("看示范与原因"){visit(index,quiz:false)}.buttonStyle(.plain).foregroundStyle(.secondary)
    }

    @ViewBuilder private var explanation:some View {
        let c=step.chord
        let other=pick.flatMap{$0==c ? nil:$0} ?? step.alternative
        if let pick {Text(guide.feedback(pick,at:index)).font(.callout.weight(.medium)).foregroundStyle(Color.champagne)}
        HStack(alignment:.firstTextBaseline,spacing:10){
            Text(c.symbol).font(.system(size:28,weight:.semibold,design:.rounded)).foregroundStyle(Color.frost)
            Text(guide.tones(c)).font(.title3)
            Spacer()
            Text(c==guide.suggested[index] ? "建议和弦":"你的配法").foregroundStyle(.secondary)
        }
        Text(guide.why(index,comparing:other)).fixedSize(horizontal:false,vertical:true)
        Text(guide.timing(index)).foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)
        HStack {
            listen("听旋律",nil)
            if !step.pitches.isEmpty {listen("听 "+c.symbol,c)}
            if !other.voicing(below:step.window.floor).isEmpty {listen("听 "+other.symbol,other)}
        }
        Divider()
        HStack {
            if let pick,pick != c,!pick.voicing(below:step.window.floor).isEmpty {
                Button("用 "+pick.symbol+" 试弹"){practise(pick)}
            } else if c != guide.suggested[index] {
                Button("还原建议"){practise(guide.suggested[index])}
            }
            if !step.pitches.isEmpty {Button("练这小节"){practise(c)}}
            Spacer()
            if index+1<guide.decisions.count {
                Button("下一处我来"){visit(index+1,quiz:true)}.buttonStyle(.borderedProminent)
            } else {
                Button("从头试配"){visit(0,quiz:true)}.buttonStyle(.borderedProminent)
            }
        }.controlSize(.large)
    }
    private func listen(_ title:String,_ chord:MelodyHarmony.Chord?,at i:Int?=nil)->some View {
        Button{lesson.hearHarmony(i ?? index,chord:chord)} label:{Label(title,systemImage:"speaker.wave.2")}
            .disabled(!lesson.ready)
    }
}
