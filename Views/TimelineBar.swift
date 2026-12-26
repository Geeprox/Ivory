import SwiftUI

struct TimelineBar:View {
    let lesson:Lesson
    @State private var levels=[Double]()
    @State private var start:Double?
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
        let looping=lesson.loop
        let rangeA=min(start ?? lesson.a,start==nil ? lesson.b:end)
        let rangeB=max(start ?? lesson.a,start==nil ? lesson.b:end)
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
                            for x in [rangeA,rangeB] {context.fill(Path(CGRect(x:x*size.width/duration,y:1,width:1.5,height:size.height-2)),with:.color(.champagne))}
                        }
                        for (i,value) in levels.enumerated() where !lesson.memory {
                            let h=2+value*22, x=Double(i)*step
                            context.fill(Path(roundedRect:CGRect(x:x,y:mid-h/2,width:max(1,step-1),height:h),cornerRadius:0.9),
                                         with:.color(x<=size.width*fraction ? .champagne:.white.opacity(0.43)))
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
                        let x=size.width*fraction
                        context.fill(Path(roundedRect:CGRect(x:x-1,y:0,width:2,height:size.height),cornerRadius:1),with:.color(.champagne))
                        context.fill(Path(ellipseIn:CGRect(x:x-3,y:mid-3,width:6,height:6)),with:.color(.champagne))
                    }
                    if let value=hover {
                        Text(Keys.label(value)).font(.caption.monospacedDigit()).padding(5).background(.black.opacity(0.82),in:RoundedRectangle(cornerRadius:6))
                            .offset(x:max(-6,min(width-42,value/duration*width-22)),y:-24).allowsHitTesting(false)
                    }
                }.contentShape(Rectangle())
                .onContinuousHover{phase in
                    if case let .active(p)=phase {hover=max(0,min(1,p.x/max(width,1)))*duration} else {hover=nil}
                }
                .gesture(DragGesture(minimumDistance:0).onChanged{point in
                    if start==nil {start=max(0,min(1,point.startLocation.x/max(width,1)))*duration}
                    end=max(0,min(1,point.location.x/max(width,1)))*duration
                }.onEnded{pt in
                    if let start,abs(pt.translation.width)>6 {lesson.range(min(start,end),max(start,end))}
                    else {
                        let cancel=lesson.loop && !(lesson.a...lesson.b).contains(end)
                        lesson.seek(end,leaveLoop:cancel)
                    }
                    start=nil
                })
            }.frame(height:26)
                .accessibilityLabel("乐曲进度").accessibilityValue(Keys.label(time))
                .help("单击跳转，拖出一段循环练习")
            Text(Keys.label(duration)).foregroundStyle(.white.opacity(0.67))
        }.font(.system(size:11,weight:.medium).monospacedDigit())
        .onAppear{update()}.onChange(of:lesson.focus){update()}.onChange(of:lesson.song.title){update()}
        .onChange(of:lesson.version){update()}.onChange(of:lesson.notes.count){update()}
    }
}
