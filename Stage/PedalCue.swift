import AppKit
import CoreText

/// Pedal diagram in top-down points. Both the Metal movie and the practice
/// controls use the score's clock. Position means actual travel in manual mode.
struct PedalCue {
    var plan:PedalPlan
    var time:Double
    var rate:Double
    var limit:Double
    var manual:Int?
    var target:PedalEvent?
    var due:PedalEvent?
    var holdForKey=false
    var hiddenText:String?
    var reduced=false
    var index:Int {plan.cueIndex(time)}
    var event:PedalEvent? {
        if let e=target ?? due {return e}
        if manual != nil {return nil}
        return index<plan.cues.count && plan.cues[index].time<limit ? plan.cues[index]:nil
    }
    var active:Bool {manual.map{$0>=64} ?? plan.down(time)}
    var half:Bool {(1..<64).contains(manual ?? plan.level(time))}
    var title:String {hiddenText ?? ("右踏板  "+(active ? "踩住":half ? "半踏":"抬起"))}
    var subtitle:String {
        if hiddenText != nil {return "延音踏板"}
        if let e=event {
            let i=plan.cueIndex(e.time)
            let quick = !e.down && i<plan.cues.count && plan.cues[i].down && plan.cues[i].time<limit && plan.cues[i].time-e.time<0.165
            let action=e.down ? "踩下":e.level>0 ? (active ? "松至半踏":"轻踩"):quick && target==nil ? "换踏":"抬起"
            let dt=(e.time-time)/max(0.05,rate)
            if holdForKey && target==nil && dt<0.6 {return "落键后"+action}
            if target != nil || dt<0.055 {return "现在"+action}
            if dt<6 {return String(format:"%.1f 秒后",dt)+action}
        }
        return manual != nil ? "自己踩":active ? "保持延音":half ? "轻踩延音":"保持松开"
    }
    var travel:CGFloat {
        if let manual {return CGFloat(manual)/127}
        if reduced || (!plan.depths.isEmpty && !plan.brushed) {return CGFloat(plan.level(time))/127}
        // Keep the ordinary foot animation between fractional returns.
        // Finish each step before the next one, even at practice speed.
        let points=plan.playback,i=plan.playbackIndex(time)
        guard i>0 else {return 0}
        let e=points[i-1],from=i>1 ? points[i-2].level:0
        let gap=i<points.count ? points[i].time-e.time:Double.infinity
        let dt=min(1,max(0,(time-e.time)/max(0.001,min(0.053*rate,gap))))
        let s=dt*dt*(3-2*dt)
        return CGFloat(Double(from)+s*Double(e.level-from))/127
    }
    func draw(_ c:CGContext,width w:CGFloat) {
        c.saveGState()
        defer {c.restoreGState()}
        let amber=NSColor(srgbRed:1,green:0.792,blue:0.455,alpha:1)
        let ivory=NSColor(srgbRed:0.99,green:0.969,blue:0.922,alpha:1)
        let muted=NSColor(white:0.77,alpha:1)
        let ink=active || half ? amber:ivory
        func rounded(_ x:CGFloat,_ y:CGFloat,_ width:CGFloat,_ height:CGFloat,_ r:CGFloat,_ color:NSColor) {
            c.setFillColor(color.cgColor)
            c.addPath(CGPath(roundedRect:CGRect(x:x,y:y,width:width,height:height),cornerWidth:r,cornerHeight:r,transform:nil))
            c.fillPath()
        }
        func text(_ str:String,_ x:CGFloat,_ y:CGFloat,_ size:CGFloat,_ color:NSColor,_ weight:NSFont.Weight) {
            let font=NSFont.monospacedDigitSystemFont(ofSize:size,weight:weight)
            let line=CTLineCreateWithAttributedString(NSAttributedString(string:str,attributes:[.font:font,.foregroundColor:color]))
            c.saveGState()
            c.translateBy(x:x,y:y);c.scaleBy(x:1,y:-1)
            c.textMatrix = .identity;c.textPosition = .zero
            CTLineDraw(line,c);c.restoreGState()
        }
        let rect=CGRect(x:0.6,y:0.6,width:w-1.2,height:46.8)
        let plate=CGPath(roundedRect:rect,cornerWidth:15,cornerHeight:15,transform:nil)
        c.addPath(plate)
        c.setFillColor(NSColor(white:0.054,alpha:0.943).cgColor)
        c.setStrokeColor(ink.withAlphaComponent(target != nil ? 0.9:active ? 0.45:0.21).cgColor)
        c.setLineWidth(1);c.drawPath(using:.fillStroke)
        rounded(12,35,35,2,1,muted.withAlphaComponent(0.53))
        c.saveGState()
        c.translateBy(x:16,y:30)
        c.rotate(by:-0.44*(1-travel))
        rounded(-3,-3,32,6,3,ink)
        rounded(15,-5,16,7,3,ink)
        rounded(-1.6,-1.6,3.2,3.2,1.6,.black)
        c.restoreGState()
        if hiddenText==nil {
            let dy:CGFloat=active ? 1:-1
            c.setStrokeColor(ink.cgColor);c.setLineWidth(1.7);c.setLineCap(.round);c.setLineJoin(.round)
            c.move(to:CGPoint(x:22,y:13-4*dy));c.addLine(to:CGPoint(x:22,y:13+4*dy))
            c.move(to:CGPoint(x:18.8,y:13+dy));c.addLine(to:CGPoint(x:22,y:13+4*dy))
            c.addLine(to:CGPoint(x:25.2,y:13+dy));c.strokePath()
        }
        text(title,56,20,13,ink,.semibold)
        text(subtitle,56,37,11.5,target != nil ? amber:muted,.medium)
        guard w>202,hiddenText==nil else {return}
        let x:CGFloat=162,end=w-14
        let scale=(end-x)/CGFloat(2.4*rate)
        c.clip(to:CGRect(x:x-12,y:7,width:end-x+12,height:34))
        rounded(x-12,29,end-x+12,2,1,muted.withAlphaComponent(0.32))
        var i=plan.cueIndex(time-0.35*rate)
        if i>0 {i-=1}
        // The bright vertical line is now. Empty notches are pedal changes.
        while i<plan.cues.count {
            let e=plan.cues[i];i+=1
            if e.time>min(limit,time+2.4*rate) {break}
            guard e.level>0 else {continue}
            let stop=i<plan.cues.count ? min(limit,plan.cues[i].time):limit
            let a=x+CGFloat(e.time-time)*scale,b=x+CGFloat(stop-time)*scale
            if b<x-12 {continue}
            let top:CGFloat=e.down ? 18:24
            rounded(a,top,max(2,b-a-1.5),31-top,3,amber.withAlphaComponent(a<=x && x<b ? 0.93:0.51))
            rounded(a,top,max(2,b-a-1.5),2,1,amber)
        }
        rounded(x-1,10,2,28,1,ivory)
        rounded(x-3,9,6,6,3,ivory)
    }
}
