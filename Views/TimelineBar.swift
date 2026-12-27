import SwiftUI

// Resolve the drag once, before the playback cursor can move underneath it.
enum LoopDrag:Equatable {
    case start,end,selection
    static func target(at point:Double,start:Double,end:Double)->Self {
        let left=abs(point-start),right=abs(point-end)
        if min(left,right)>8 {return .selection}
        return left<=right ? .start:.end
    }
    func bounds(from origin:Double,to point:Double,lesson:Lesson)->Range<Double> {
        switch self {
        case .start:return lesson.loopBounds(min(point,lesson.b-0.15),lesson.b)
        case .end:return lesson.loopBounds(lesson.a,point)
        case .selection:return lesson.loopBounds(min(origin,point),max(origin,point))
        }
    }
}

struct TimelineBar:View {
    let lesson:Lesson
    @State private var levels=[Double]()
    @State private var start:Double?
    @State private var drag=LoopDrag.selection
    @State private var hover:Double?
    @State private var end=0.0
    func update() {
        var bins=Array(repeating:0.0,count:370)
        for n in lesson.notes {
            let j=Int(n.start/lesson.song.duration*Double(bins.count))
            if bins.indices.contains(j) {bins[j]+=Double(n.velocity)}
        }
        let maxV=max(1,bins.max() ?? 0)
        levels=bins.map{sqrt($0/maxV)}
    }
    var body:some View {
        let duration=lesson.song.duration, time=lesson.time, fraction=time/duration
        let guide=lesson.accompaniment?.guide
        let looping=lesson.loop && (guide==nil || lesson.accompaniment?.studyRange != nil)
        let bounds=start.map{drag.bounds(from:$0,to:end,lesson:lesson)}
        let rangeA=bounds?.lowerBound ?? lesson.a
        let rangeB=bounds?.upperBound ?? lesson.b
        HStack(spacing:14) {
            Text(Keys.label(time))
            GeometryReader{g in
                let width=g.size.width
                ZStack(alignment:.leading){
                    Canvas{context,size in
                        let mid=size.height/2
                        let step=size.width/Double(max(1,levels.count))
                        context.fill(Path(CGRect(x:0,y:mid-0.5,width:size.width,height:1)),with:.color(.white.opacity(0.25)))
                        if looping || start != nil {
                            context.fill(Path(CGRect(x:size.width*rangeA/duration,y:0,width:size.width*(rangeB-rangeA)/duration,height:size.height)),with:.color(.champagne.opacity(0.24)))
                        }
                        for (i,value) in levels.enumerated() where !lesson.memory {
                            let h=2+value*22, x=Double(i)*step
                            context.fill(Path(roundedRect:CGRect(x:x,y:mid-h/2,width:max(1,step-1),height:h),cornerRadius:0.9),
                                         with:.color(x<=size.width*fraction ? .champagne:.white.opacity(0.43)))
                        }
                        if let guide,!lesson.memory,!lesson.guessingChord {
                            var last = -6.0
                            for i in guide.decisions.indices.dropFirst() {
                                let step=guide.decisions[i]
                                guard !step.pitches.isEmpty,let prior=guide.preceding(i),prior != step.chord else {continue}
                                let x=size.width*step.window.start/duration
                                if x-last<5 {continue}
                                last=x
                                context.fill(Path(ellipseIn:CGRect(x:x-1.5,y:0,width:3,height:3)),with:.color(.frost))
                            }
                        }
                        if lesson.pedalMode != .off && !lesson.original && !lesson.memory {
                            var down:Double?
                            for event in lesson.pedalPlan.events {
                                if event.down {down=event.time}
                                else if let from=down {
                                    let a=from*size.width/duration,b=event.time*size.width/duration
                                    context.fill(Path(CGRect(x:a,y:size.height-2,width:max(1,b-a),height:2)),with:.color(.frost.opacity(event.time>time && from<=time ? 1:0.55)))
                                    down=nil
                                }
                            }
                        }
                        if looping || start != nil || lesson.choosingEnd {
                            let points=lesson.choosingEnd && start==nil ? [rangeA]:[rangeA,rangeB]
                            for edge in points {
                                let px=edge*size.width/duration
                                context.fill(Path(CGRect(x:px-0.75,y:1,width:1.5,height:size.height-2)),with:.color(.champagne))
                                if lesson.segment==nil {
                                    context.fill(Path(roundedRect:CGRect(x:px-3.5,y:0,width:7,height:6),cornerRadius:2),with:.color(.champagne))
                                }
                            }
                        }
                        let x=size.width*fraction
                        context.fill(Path(roundedRect:CGRect(x:x-1,y:0,width:2,height:size.height),cornerRadius:1),with:.color(.champagne))
                        context.fill(Path(ellipseIn:CGRect(x:x-3,y:mid-3,width:6,height:6)),with:.color(.champagne))
                    }
                    if let value=start==nil ? hover:(drag == .start ? rangeA:drag == .end ? rangeB:end) {
                        Text(Keys.position(value)).font(.caption.monospacedDigit()).padding(5).background(.black.opacity(0.82),in:RoundedRectangle(cornerRadius:6))
                            .offset(x:max(-6,min(width-42,value/duration*width-22)),y:-24).allowsHitTesting(false)
                    }
                }.contentShape(Rectangle())
                .onContinuousHover{phase in
                    if case let .active(p)=phase {hover=max(0,min(1,p.x/max(width,1)))*duration} else {hover=nil}
                }
                .gesture(DragGesture(minimumDistance:0).onChanged{point in
                    if start==nil {
                        start=max(0,min(1,point.startLocation.x/max(width,1)))*duration
                        drag=looping && lesson.segment==nil ? LoopDrag.target(at:point.startLocation.x,start:lesson.a*width/duration,end:lesson.b*width/duration):.selection
                    }
                    end=max(0,min(1,point.location.x/max(width,1)))*duration
                }.onEnded{pt in
                    let position=max(0,min(1,pt.location.x/max(width,1)))*duration
                    if let start,abs(pt.translation.width)>(drag == .selection ? 6:2) {
                        let span=drag.bounds(from:start,to:position,lesson:lesson)
                        lesson.range(span.lowerBound,span.upperBound)
                    }
                    else {
                        let cancel=lesson.loop && !(lesson.a...lesson.b).contains(position)
                        lesson.seek(position,leaveLoop:cancel)
                    }
                    start=nil
                })
            }.frame(height:26)
                .accessibilityLabel("乐曲进度").accessibilityValue(Keys.label(time))
                .help(looping && lesson.segment==nil ? "拖动两端调整循环，点选段外退出":"单击跳转，拖出一段循环练习")
            Text(Keys.label(duration)).foregroundStyle(.white.opacity(0.67))
        }.font(.system(size:11,weight:.medium).monospacedDigit())
        .onAppear{update()}.onChange(of:lesson.focus){update()}.onChange(of:lesson.song.title){update()}
        .onChange(of:lesson.version){update()}.onChange(of:lesson.notes.count){update()}
    }
}
