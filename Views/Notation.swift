import SwiftUI

/// A short pitch-reading exercise. Horizontal spacing is by attack. Stems
/// and flags approximate the pulse subdivision, never a published score.
struct Notation:View {
    let group:[Cue],selected:Int,offset:Int,reveal:Bool,score:Score
    var sightReading=false
    let choose:(Int)->Void
    static func step(_ key:Int)->Int {
        key/12*7+[0,1,1,2,2,3,4,4,5,5,6,6][key%12]
    }
    static func treble(_ note:Note)->Bool {
        note.pitch>60 || (note.pitch==60 && !note.left)
    }
    static func sharedStem(_ notes:[Note])->Bool {
        guard notes.count>1,let first=notes.first else {return false}
        return notes.allSatisfy {
            (41...83).contains($0.pitch) && abs($0.start-first.start)<0.008 && abs($0.end-first.end)<0.008
        } && zip(notes,notes.dropFirst()).allSatisfy {step($1.pitch)-step($0.pitch)>1}
    }
    static func hint(_ cue:Cue,left:Bool)->String {
        let notes=cue.notes.filter{$0.left==left}.sorted{$0.pitch<$1.pitch}
        let numbers=notes.map{(1...5).contains($0.finger) ? String($0.finger):"–"}
        if notes.count==1 {return notes[0].label+" · "+numbers[0]}
        return numbers.joined(separator:" ")
    }
    var body:some View {
        GeometryReader {proxy in
            let w=(proxy.size.width-84)/CGFloat(max(1,group.count))
            Canvas {ctx,size in
                if sightReading {ctx.translateBy(x:0,y:-17)}
                let ink=Color(white:0.88)
                func line(_ x:CGFloat,_ y:CGFloat,_ u:CGFloat,_ v:CGFloat,_ color:Color,_ weight:CGFloat=1) {
                    var path=Path()
                    path.move(to:CGPoint(x:x,y:y));path.addLine(to:CGPoint(x:u,y:v))
                    ctx.stroke(path,with:.color(color),lineWidth:weight)
                }
                func caption(_ str:String,_ x:CGFloat,_ y:CGFloat,_ size:CGFloat,_ color:Color) {
                    ctx.draw(Text(str).font(.system(size:size,weight:.medium)).foregroundColor(color),at:CGPoint(x:x,y:y))
                }
                let ox:CGFloat=66
                let rect=CGRect(x:ox+CGFloat(selected)*w+3,y:6,width:w-6,height:size.height-12)
                if group.indices.contains(selected) {
                    ctx.fill(Path(roundedRect:rect,cornerRadius:10),with:.color(Color.champagne.opacity(0.10)))
                }
                let bottom:CGFloat=sightReading ? 85:173
                for bottom:CGFloat in sightReading ? [85]:[85,173] {
                    for i in 0...4 {
                        let y=bottom-CGFloat(i)*10
                        line(18,y,size.width-18,y,ink.opacity(0.44),0.8)
                    }
                }
                line(18,45,18,bottom,ink.opacity(0.54))
                line(size.width-18,45,size.width-18,bottom,ink.opacity(0.54))
                if sightReading && group.count>4 {line(ox+4*w,45,ox+4*w,85,ink.opacity(0.54))}
                Self.clefs(&ctx,ink,trebleOnly:sightReading)
                if reveal {
                    caption("右手",40,228,11,.champagne)
                    caption("左手",40,247,11,.frost)
                }
                for (i,cue) in group.enumerated() {
                    let center=ox+(CGFloat(i)+0.5)*w
                    var lastStep = -100,alternate=false,lastTreble=false
                    let ordered=cue.notes.sorted{$0.pitch<$1.pitch}
                    for n in ordered {
                        let beats=score.beat(at:n.end)-score.beat(at:n.start)
                        let top=Self.treble(n),base=top ? 37:25
                        let octave=n.pitch>=96 ? 2:n.pitch>=84 ? 1:n.pitch<29 ? -2:n.pitch<41 ? -1:0
                        let step=Self.step(n.pitch)-7*octave-base
                        alternate=top==lastTreble && step==lastStep+1 && !alternate
                        lastTreble=top
                        lastStep=step
                        let x=center+(alternate ? 10:0),bottom:CGFloat=top ? 85:173
                        let y=bottom-CGFloat(step)*5
                        let color=n.left ? Color.frost:Color.champagne
                        if step < -1 || step>9 {
                            for k in stride(from:step<0 ? -2:10,through:step,by:step<0 ? -2:2) {
                                let yy=bottom-CGFloat(k)*5
                                line(x-10,yy,x+10,yy,ink.opacity(0.8))
                            }
                        }
                        if Keys.black(n.pitch) {caption("♭",x-13,y-4,20,color)}
                        if octave != 0 {caption(["15mb","8vb","","8va","15ma"][octave+2],x,top ? 12:211,10,ink)}
                        let head=Path(ellipseIn:CGRect(x:x-6,y:y-4,width:12,height:8))
                        if beats<1.7 {ctx.fill(head,with:.color(color))}
                        else {ctx.stroke(head,with:.color(color),lineWidth:2)}
                        if beats<3.6 {
                            let stack=ordered.filter{$0.left==n.left && Self.treble($0)==top}
                            let shared=Self.sharedStem(stack)
                            if shared && n.id != stack.first?.id {continue}
                            let high=shared ? Self.step(stack.last!.pitch)-base:step
                            let dir:CGFloat=step+high>=8 ? -1:1
                            let topY=bottom-CGFloat(high)*5
                            let sx=x+dir*5.4,sy=(dir>0 ? topY:y)-28*dir
                            line(sx,dir>0 ? y:topY,sx,sy,color,1.25)
                            for j in 0..<(beats<0.37 ? 2:beats<0.72 ? 1:0) {
                                let yy=sy+CGFloat(j)*dir*5
                                var flag=Path()
                                flag.move(to:CGPoint(x:sx,y:yy))
                                flag.addQuadCurve(to:CGPoint(x:sx+7,y:yy+dir*12),control:CGPoint(x:sx+10,y:yy+dir*4))
                                ctx.stroke(flag,with:.color(color),lineWidth:1.7)
                            }
                        }
                    }
                    if reveal {
                        caption(Self.hint(cue,left:false),center,228,12,.champagne)
                        caption(Self.hint(cue,left:true),center,247,12,.frost)
                    }
                }
            }.accessibilityHidden(true)
            if !sightReading {HStack(spacing:0) {
                ForEach(group.indices,id:\.self){i in
                    Button {choose(i)} label:{Color.clear.contentShape(Rectangle())}
                        .buttonStyle(.plain).frame(width:w,height:proxy.size.height)
                        .accessibilityLabel("第 \(offset+i+1) 组音")
                        .accessibilityValue(reveal ? group[i].notes.map { n in
                            (n.left ? "左手":"右手")+"\(n.finger) 指 "+n.label
                        }.joined(separator:"、"):"")
                        .accessibilityAddTraits(i==selected ? .isSelected:[])
                }
            }.padding(.leading,66)}
        }.frame(height:sightReading ? 100:reveal ? 267:224)
            .background(Color.black.opacity(sightReading ? 0:0.24),in:RoundedRectangle(cornerRadius:12))
    }
    private static func clefs(_ c:inout GraphicsContext,_ color:Color,trebleOnly:Bool) {
        func p(_ x:CGFloat,_ y:CGFloat)->CGPoint {CGPoint(x:x,y:y)}
        var g=Path()
        g.move(to:p(40,80))
        g.addCurve(to:p(49,69),control1:p(30,72),control2:p(42,63))
        g.addCurve(to:p(34,84),control1:p(59,77),control2:p(47,91))
        g.addCurve(to:p(45,48),control1:p(15,71),control2:p(46,61))
        g.addCurve(to:p(40,35),control1:p(48,42),control2:p(44,37))
        g.addCurve(to:p(46,93),control1:p(31,42),control2:p(42,60))
        g.addCurve(to:p(35,94),control1:p(47,103),control2:p(32,104))
        c.stroke(g,with:.color(color),style:StrokeStyle(lineWidth:2.35,lineCap:.round))
        c.fill(Path(ellipseIn:CGRect(x:31.7,y:90.7,width:6.6,height:6.6)),with:.color(color))
        if trebleOnly {return}
        var f=Path()
        f.move(to:p(33,143))
        f.addCurve(to:p(49,146),control1:p(30,131),control2:p(50,128))
        f.addCurve(to:p(30,164),control1:p(48,155),control2:p(39,161))
        c.stroke(f,with:.color(color),lineWidth:3.1)
        for (x,y,r):(CGFloat,CGFloat,CGFloat) in [(34,143,3.7),(55,138,1.7),(55,148,1.7)] {
            c.fill(Path(ellipseIn:CGRect(x:x-r,y:y-r,width:r*2,height:r*2)),with:.color(color))
        }
    }
}
