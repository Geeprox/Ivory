import Foundation

extension MelodyHarmony {
    func index(at time:Double)->Int {
        var a=0,b=decisions.count
        while a<b {
            let mid=(a+b)/2
            if decisions[mid].window.start<=time+0.002 {a=mid+1} else {b=mid}
        }
        return max(0,a-1)
    }

    func preceding(_ i:Int)->Chord? {
        guard i>0,decisions[i].window.start-decisions[i-1].window.end<0.85 else {return nil}
        return decisions[i-1].chord
    }
    func summary(_ i:Int)->String {
        let step=decisions[i],w=step.window
        if step.pitches.isEmpty {return "旋律较低，左手休息"}
        guard let previous=preceding(i) else {return w.label+" · 从 "+step.chord.symbol+" 开始"}
        if step.chord != previous {return w.label+" · "+previous.symbol+" 换到 "+step.chord.symbol}
        return w.label+(step.newAttack ? " · 仍用 ":" · 保持 ")+step.chord.symbol
    }
    func upcoming(_ i:Int)->String {
        let current=decisions[i]
        guard i+1<decisions.count else {return "收尾"}
        let next=decisions[i+1]
        if next.pitches.isEmpty {return "接着休息"}
        let place=next.window.bar==current.window.bar ? next.window.beatLabel:
            next.window.bar==current.window.bar+1 && next.window.beat==0 && !next.window.offbeat ? "下一小节":next.window.label
        if next.chord==current.chord {return place+"不换"}
        return place+"换 "+next.chord.symbol
    }
    func tones(_ chord:Chord)->String {chord.tones.map(key.name).joined(separator:"  ")}
    func anchor(_ w:Window)->String {
        let n=w.anchor
        let type=n.strong ? "重拍音":n.duration>=0.85 ? "长音":"旋律音"
        return type+" "+key.name(n.pitch)
    }
    func why(_ i:Int,comparing choice:Chord?=nil)->String {
        let step=decisions[i],w=step.window,c=step.chord
        let other=choice ?? step.alternative
        let sorted=w.tones.sorted{$0.weight>$1.weight}
        var names=[String]()
        for n in sorted where c.contains(n.pitch) && !names.contains(key.name(n.pitch)) {
            names.append(key.name(n.pitch))
        }
        if names.isEmpty {return "这处没有直接吻合的和弦音。先听低音与旋律的张力，也可以留白。"}
        if !c.contains(w.anchor.pitch) {
            return anchor(w)+" 在和弦外。这里用 "+c.symbol+" 托住 "+names[0]+"，再听前后的连接。"
        }
        let core=anchor(w)+(names.count>1 ? " 和 "+names[1]:"")
        if let n=sorted.last(where:{!c.contains($0.pitch) && $0.duration<0.55 && !$0.strong}) {
            return core+" 在 "+c.symbol+" 和弦里。"+key.name(n.pitch)+" 一闪而过，不必跟着它换和弦。"
        }
        if !other.voicing(below:w.floor).isEmpty {
            if let note=sorted.first(where:{c.contains($0.pitch) && !other.contains($0.pitch)}) {
                return key.name(note.pitch)+" 在 "+c.symbol+" 和弦里，换成 "+other.symbol+" 就成了和弦外的音。听听哪里更紧张。"
            }
            if c.root != other.root {
                let common=c.tones.filter(other.contains).map(key.name).joined(separator:"、")
                return c.symbol+" 和 "+other.symbol+" 共有 "+common+"。右手不变，听低音 "+key.name(c.root)+" 和 "+key.name(other.root)+" 的区别。"
            }
            return "低音都是 "+key.name(c.root)+"。听和弦中间的音从 "+key.name(c.root+c.third)+" 换到 "+key.name(other.root+other.third)+"，感觉有什么变化？"
        }
        return core+" 在 "+c.symbol+" 和弦里。先弹低音 "+key.name(c.root)+"，再一起弹和弦。"
    }
    func timing(_ i:Int)->String {
        let current=decisions[i],c=current.chord,w=current.window
        if current.pitches.isEmpty {return "这处没有足够的低音空间，等旋律回到高处再进。"}
        if preceding(i)==c {
            return current.newAttack ? "和声没变。"+w.beatLabel+"再弹一次，和弦可以不换。":"这里继续用 "+c.symbol+"。旋律在走，左手不用跟着每个音换。"
        }
        guard let previous=preceding(i) else {
            return "先找重拍和长音。把它们放进同一组和弦音里，再听低音是否平稳。"
        }
        let change=w.beatLabel+"换到 "+c.symbol+"。"
        if c.tonic && (previous.dominant || i==decisions.count-1) {
            return change+"回到主和弦，听听前面的紧张感怎样落稳。"
        }
        if !previous.contains(w.anchor.pitch) && c.contains(w.anchor.pitch) {
            let reason=w.anchor.duration>=0.85 ? " 在这里停得久":" 落在这里"
            return change+anchor(w)+reason+"，上一组和弦里没有它。"
        }
        if let next=decisions.dropFirst(i+1).first(where:{$0.chord != c})?.chord {
            if c.dominant && next.tonic {return change+"听属和弦怎样把旋律带回 "+next.symbol+"。"}
            if c.preparation && next.dominant {return change+"给接下来的 "+next.symbol+" 做准备，听听两个低音怎样衔接。"}
        }
        return change+"先唱右手，再弹左手，听低音从 "+key.name(previous.root)+" 走到 "+key.name(c.root)+" 是否连贯。"
    }
    func plausible(_ chord:Chord,at i:Int)->Bool {
        let reference=suggested[i],w=decisions[i].window
        return chord==reference || (chord.contains(w.anchor.pitch) && w.fit(chord)+0.16>=w.fit(reference))
    }
    func feedback(_ pick:Chord,at i:Int)->String {
        let step=decisions[i]
        if pick==suggested[i] {return "与建议和弦相同"}
        if plausible(pick,at:i) {return pick.symbol+" 也能托住"+anchor(step.window)}
        if !pick.contains(step.window.anchor.pitch) {
            return anchor(step.window)+" 不在 "+pick.symbol+" 里，听听差别"
        }
        return "这个音合适，再听周围的旋律"
    }

    /// Use the same excerpt for all auditions. Clip sustained notes at
    /// the comparison boundary so a tied melody is still audible.
    func preview(_ i:Int,melody:[Note],chord:Chord?)->[Note] {
        let w=decisions[i].window
        var line=[Note]()
        for var n in melody where n.end>w.start+0.001 && n.start<w.end-0.001 {
            n.start=max(n.start,w.start);n.end=min(n.end,w.end);n.release=n.end
            line.append(n)
        }
        if let chord,let first=line.first {
            let id=(line.map(\.id).max() ?? 0)+1
            for (j,pitch) in chord.voicing(below:w.floor).enumerated() {
                line.append(Note(id:id+j,track:first.track,pitch:pitch,velocity:j==0 ? 46:38,
                                 start:w.start,end:w.end,release:w.end,left:true))
            }
        }
        return line.sorted{($0.start,$0.id)<($1.start,$1.id)}
    }

    /// Gradually remove hints after the learner can make distinct decisions
    /// without looking at the answer. Do not score aesthetic preferences.
    func options(_ i:Int,mastery:Int)->[Chord] {
        let step=decisions[i]
        var list=[step.chord,step.alternative]
        for c in choices where !list.contains(c) {list.append(c)}
        let limit=mastery<3 ? 2:mastery<7 ? 3:choices.count
        return list.filter{$0 != preceding(i)}.prefix(limit).sorted{
            $0.root==$1.root ? $0.third<$1.third:$0.root<$1.root
        }
    }
}
