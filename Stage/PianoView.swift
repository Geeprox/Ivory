import MetalKit
import SwiftUI

struct PianoView:NSViewRepresentable {
    let input:StageInput
    let onKey:(Int,Int)->Void
    let onAdjust:(Lens,Float,Float)->Void
    let onError:(String)->Void
    func makeNSView(context:Context)->StageView {
        let view=StageView(frame:.zero,device:MTLCreateSystemDefaultDevice())
        view.isPaused=true
        view.enableSetNeedsDisplay=true
        view.autoResizeDrawable=false
        view.colorPixelFormat = .bgra8Unorm
        view.onKey=onKey
        view.onAdjust=onAdjust
        do {
            guard let gpu=view.device,let src=Bundle.main.url(forResource:"Ivory",withExtension:"metal") else {
                throw ImportError.bad("无法初始化 3D 琴台，请检查 Metal 和应用资源。")
            }
            view.renderer=try Renderer(gpu,source:src)
        } catch {DispatchQueue.main.async{onError(error.localizedDescription)}}
        return view
    }
    func updateNSView(_ v:StageView,context:Context) {v.setScene(input)}
}
final class StageView:MTKView {
    var renderer:Renderer?
    var scene:StageInput?
    var onPresentation:((Double)->Void)?
    var onRender:((Double)->Void)?
    private var link:CADisplayLink?
    private var displayTime:Double?
    private func syncDisplay() {
        guard scene?.clock != nil,window != nil else {
            link?.invalidate();link=nil;displayTime=nil
            return
        }
        guard link==nil else {return}
        let driver=displayLink(target:self,selector:#selector(refresh(_:)))
        let fps=Float(max(30,min(60,window?.screen?.maximumFramesPerSecond ?? 60)))
        driver.preferredFrameRateRange=CAFrameRateRange(minimum:fps,maximum:fps,preferred:fps)
        driver.add(to:.main,forMode:.common)
        link=driver
    }
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        syncDisplay()
    }
    @objc private func refresh(_ driver:CADisplayLink) {
        guard scene?.clock != nil,window?.occlusionState.contains(.visible)==true else {return}
        displayTime=driver.targetTimestamp
        draw()
        displayTime=nil
    }
    func setScene(_ input:StageInput) {
        let wasPlaying=scene?.clock != nil
        scene=input
        let continuous=input.clock != nil
        if continuous != wasPlaying {
            isPaused=true
            fitDrawable()
            enableSetNeedsDisplay = !continuous
            syncDisplay()
        }
        if !continuous {needsDisplay=true}
    }
    var onKey:((Int,Int)->Void)?
    var onAdjust:((Lens,Float,Float)->Void)?
    private var panning=false
    private var camera:Lens?
    private var held:Int?
    private var redrawLatest=false
    private let inFlight=DispatchSemaphore(value:2)
    override func layout() {
        super.layout()
        fitDrawable()
        needsDisplay=true
    }
    private func fitDrawable() {
        // The paused frame and playing frame share one sampling grid.
        let pixels:CGFloat=4_096_000
        let area=max(1,bounds.width*bounds.height)
        let ratio=min(window?.backingScaleFactor ?? 1,sqrt(pixels/area),2560/max(1,bounds.width))
        let size=CGSize(width:round(bounds.width*ratio),height:round(bounds.height*ratio))
        if size != drawableSize && min(size.width,size.height)>0 {drawableSize=size}
    }
    override func draw(_ dirtyRect:NSRect) {
        guard let renderer,var scene,bounds.width>0,bounds.height>0 else {return}
        // A wait cue or seek may be the final update for several seconds.
        // Coalesce when the GPU is busy, then always present that last pose.
        guard inFlight.wait(timeout:.now()) == .success else {redrawLatest=true;return}
        redrawLatest=false
        guard let drawable=currentDrawable else {inFlight.signal();return}
        if let clock=scene.clock {scene.time=clock.score(displayTime ?? CACurrentMediaTime())}
        let size=V2(Float(drawable.texture.width),Float(drawable.texture.height))
        let frame=Performance(scene,size:size,pixelsPerPoint:size.x/Float(bounds.width))
        guard let cmd=renderer.encode(frame,to:drawable.texture) else {inFlight.signal();return}
        cmd.addCompletedHandler{[weak self,inFlight] _ in
            inFlight.signal()
            DispatchQueue.main.async {
                if let self,self.redrawLatest {self.needsDisplay=true}
            }
        }
        if let onPresentation {
            drawable.addPresentedHandler {d in
                let stamp=d.presentedTime
                DispatchQueue.main.async {onPresentation(stamp)}
            }
        }
        if let onRender {
            cmd.addCompletedHandler { buffer in
                let duration=buffer.gpuEndTime-buffer.gpuStartTime
                DispatchQueue.main.async {onRender(duration)}
            }
        }
        if let displayTime {cmd.present(drawable,atTime:displayTime)}
        else {cmd.present(drawable)}
        cmd.commit()
        camera=frame.lens
    }
    private func touch(_ e:NSEvent) {
        guard let camera else {return}
        let point=convert(e.locationInWindow,from:nil)
        let uv=V2(Float(point.x/bounds.width),Float(isFlipped ? point.y/bounds.height:1-point.y/bounds.height))
        let key=camera.pick(uv*camera.size)
        if held != key {
            if let held {onKey?(held,0)}
            if let key {onKey?(key,82)}
            held=key
        }
    }
    override func magnify(with event:NSEvent) {
        if let camera {onAdjust?(camera,0,1+Float(event.magnification))}
    }
    override func scrollWheel(with event:NSEvent) {
        guard event.modifierFlags.contains(.option),let camera else {super.scrollWheel(with:event);return}
        let delta=Float(event.scrollingDeltaY)*(event.hasPreciseScrollingDeltas ? 0.006:0.08)
        onAdjust?(camera,0,exp(delta))
    }
    override func mouseDown(with event:NSEvent) {
        panning=event.modifierFlags.contains(.option)
        if !panning {touch(event)}
    }
    override func mouseDragged(with event:NSEvent) {
        if !panning {touch(event)}
        else if let camera {onAdjust?(camera,Float(event.deltaX/max(1,bounds.width)),1)}
    }
    override func mouseUp(with event:NSEvent) {
        if let held {onKey?(held,0)}
        held=nil;panning=false
    }
}
