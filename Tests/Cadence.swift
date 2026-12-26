import MetalKit

/// Use the app's display clock, renderer and label layers. Exclude warmup
/// from the measurements and avoid changing any playback preferences.
@main enum Cadence {
    @MainActor static func main() {
        do {try measure()} catch {print(error);exit(1)}
    }
    @MainActor static func measure() throws {
        let args=CommandLine.arguments
        guard args.count==3,let start=Double(args[2]),let device=MTLCreateSystemDefaultDevice() else {throw ImportError.bad("Expected MIDI and time")}
        let score=try MIDIReader.read(URL(fileURLWithPath:args[1]))
        let keys=Fingering.arrange(score,tracks:score.initialTracks,version:.playable)
        let motion=Motion(keys,simplify:true,pedalEvents:score.pedalEvents)
        _=NSApplication.shared
        NSApp.setActivationPolicy(.accessory)
        NSApp.finishLaunching()
        let window=NSWindow(contentRect:NSRect(x:0,y:0,width:1280,height:800),styleMask:[.titled],backing:.buffered,defer:false)
        let view=StageView(frame:window.contentView!.bounds,device:device)
        view.isPaused=true
        view.autoResizeDrawable=false
        view.enableSetNeedsDisplay=true
        view.renderer=try Renderer(device,source:URL(fileURLWithPath:"Resources/Ivory.metal"))
        window.title="Ivory · 连续动作显示测试"
        window.contentView=view
        window.center()
        window.makeKeyAndOrderFront(nil)
        window.orderFrontRegardless()
        defer {view.isPaused=true; window.orderOut(nil)}
        var times=[Double](),reported=0,encoded=0,gpu=[Double]()
        view.onPresentation={reported+=1;if $0>0 {times.append($0)}}
        view.onRender={encoded+=1;gpu.append($0*1000)}
        let played=motion.apply(keys)
        let clock=StageClock(origin:start,host:CACurrentMediaTime(),speed:1,limit:start+9,timing:PhraseClock(played,score:score))
        view.setScene(StageInput(time:start,notes:played,motion:motion,names:true,clock:clock))
        let until=Date(timeIntervalSinceNow:8)
        while until.timeIntervalSinceNow>0 {
            if let e=NSApp.nextEvent(matching:.any,until:Date(timeIntervalSinceNow:0.008),inMode:.default,dequeue:true) {NSApp.sendEvent(e)}
            NSApp.updateWindows()
        }
        print("Visible",window.occlusionState.contains(.visible),"resolution",view.drawableSize,"completed",encoded,"callbacks",reported,"timestamps",times.count)
        if !gpu.isEmpty {print("GPU ms p95",gpu.sorted()[gpu.count*95/100])}
        let gaps=zip(times,times.dropFirst()).dropFirst(15).map{($1-$0)*1000}.sorted()
        let shown=(times.last ?? 0)-(times.first ?? 0)
        guard gaps.count>60,shown>7,window.occlusionState.contains(.visible) else {
            print("Incomplete display measurement. Span:",shown,"Main display asleep:",CGDisplayIsAsleep(CGMainDisplayID()) != 0)
            // The display link can be suspended for an obscured window.
            // Time the same scene offscreen, including its CPU pose solve.
            view.isPaused=true
            let width=Int(view.drawableSize.width),height=Int(view.drawableSize.height)
            let desc=MTLTextureDescriptor.texture2DDescriptor(pixelFormat:.bgra8Unorm,width:width,height:height,mipmapped:false)
            desc.usage=[.renderTarget,.shaderRead]
            guard let texture=device.makeTexture(descriptor:desc),let renderer=view.renderer else {throw ImportError.bad("Missing render target")}
            var cpu=[Double](),elapsed=[Double]()
            gpu=[]
            for i in 0..<480 {
                try autoreleasepool {
                    let t=CACurrentMediaTime()
                    let input=StageInput(time:start+Double(i)/60,notes:played,motion:motion,names:true)
                    let frame=Performance(input,size:V2(Float(width),Float(height)),pixelsPerPoint:Float(width)/Float(view.bounds.width))
                    let run=CACurrentMediaTime()
                    guard let command=renderer.encode(frame,to:texture) else {throw ImportError.bad("Encode error")}
                    command.commit()
                    command.waitUntilCompleted()
                    if let error=command.error {throw error}
                    cpu.append((run-t)*1000)
                    gpu.append((command.gpuEndTime-command.gpuStartTime)*1000)
                    elapsed.append((CACurrentMediaTime()-t)*1000)
                }
            }
            print("OFFSCREEN ONLY",device.name,"p95 ms pose, GPU, serial frame",[cpu,gpu,elapsed].map{$0.sorted()[456]},"serial frames over budget",elapsed.filter{$0>1000/60}.count)
            return
        }
        print(device.name,view.drawableSize,times.count,"displayed frames, after warmup",gaps.count,
              "ms p50/95/99/max",[50,95,99].map{gaps[$0*gaps.count/100]},gaps.last!,
              "over 25.5ms",gaps.filter{$0>25.5}.count)
    }
}
