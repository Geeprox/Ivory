import AppKit
import Metal

// Render the real Metal stage and the same teaching plan as Lesson.rebuild.
// Pipe complete frames to the encoder. No screen recording or microphone.
@main enum CoverPreview {
    static func main() {
        do {try make()} catch {print(error);exit(1)}
    }
    // Take every frame of the same 60 Hz passage and show it once at
    // 30 Hz. The two sides use the shipping player lens of each version.
    static func compare(_ old:URL,_ current:URL,_ work:URL,poise:Bool,tendon:Bool=false) throws {
        let head=work.appendingPathComponent("comparison-header.png")
        let output=work.appendingPathComponent(tendon ? "蒲公英的约定-宽和弦对照.mp4":poise ? "蒲公英的约定-松弛手型对照.mp4":"蒲公英的约定-手指联动对照.mp4")
        guard let ctx=CGContext(data:nil,width:1908,height:82,bitsPerComponent:8,bytesPerRow:0,
            space:CGColorSpaceCreateDeviceRGB(),bitmapInfo:CGImageAlphaInfo.premultipliedLast.rawValue) else {
            throw ImportError.bad("Comparison banner")
        }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current=NSGraphicsContext(cgContext:ctx,flipped:false)
        ctx.setFillColor(CGColor(red:0.080,green:0.067,blue:0.057,alpha:1))
        ctx.fill(CGRect(x:0,y:0,width:1908,height:82))
        let gold=NSColor(srgbRed:1,green:0.84,blue:0.59,alpha:1)
        func line(_ s:String,_ x:CGFloat,_ weight:NSFont.Weight,_ color:NSColor) {
            let attr:[NSAttributedString.Key:Any]=[.font:NSFont.systemFont(ofSize:weight == .medium ? 22:28,weight:weight),.foregroundColor:color]
            s.draw(at:NSPoint(x:x,y:41-s.size(withAttributes:attr).height/2),withAttributes:attr)
        }
        line("上一版",36,.semibold,.white)
        line(tendon ? "新版 · 宽和弦与换位":poise ? "新版 · 放松与换指":"新版 · 手指联动",992,.semibold,gold)
        line("蒲公英的约定    /    右手慢放    0.5×",1520,.medium,.white)
        NSGraphicsContext.restoreGraphicsState()
        guard let image=ctx.makeImage(),let data=NSBitmapImageRep(cgImage:image).representation(using:.png,properties:[:]) else {
            throw ImportError.bad("Comparison labels")
        }
        try data.write(to:head)
        let first=poise || tendon ? 122:198
        let window="trim=start_frame=\(first):end_frame=\(first+432),crop=952:610:636:350,settb=1/30,setpts=N"
        let pair="[0:v]\(window),pad=956:610:0:0:color=0x14110e[l];[1:v]\(window)[r];[l][r]hstack=inputs=2[body];[2:v][body]vstack=inputs=2,format=yuv420p[out]"
        let ff=Process()
        ff.executableURL=URL(fileURLWithPath:"/opt/homebrew/bin/ffmpeg")
        ff.arguments=["-v","error","-y","-i",old.path,"-i",current.path,"-framerate","30","-loop","1","-i",head.path,
                      "-filter_complex",pair,"-map","[out]","-an","-r","30","-frames:v","432","-c:v","libx264",
                      "-preset","veryfast","-crf","15","-movflags","+faststart",output.path]
        try ff.run()
        ff.waitUntilExit()
        guard ff.terminationStatus==0 else {throw ImportError.bad("Comparison encoding")}
    }
    static func make() throws {
        let args=CommandLine.arguments
        let work=URL(fileURLWithPath:args[1])
        guard args.count==5,let start=Double(args[3]),let seconds=Int(args[4]),(1...60).contains(seconds),
              let device=MTLCreateSystemDefaultDevice() else {throw ImportError.bad("Expected MIDI, start in seconds and length 1...60")}
        let midi=URL(fileURLWithPath:args[2])
        let score=try MIDIReader.read(midi)
        let title=score.title.replacingOccurrences(of:"-钢琴改编",with:"").replacingOccurrences(of:"-"+score.arrangementName,with:"").replacingOccurrences(of:"-校订版",with:"")
        let express=ProcessInfo.processInfo.environment["IVORY_EXPRESSION"]=="1"
        let flow=ProcessInfo.processInfo.environment["IVORY_FLOW"]=="1"
        let folder=flow ? work:midi.deletingLastPathComponent()
        let matched=flow && ProcessInfo.processInfo.environment["IVORY_SAME_AUDIO"]=="1"
        let poise=matched && ProcessInfo.processInfo.environment["IVORY_POISE"]=="1"
        let tendon=flow && !matched && ProcessInfo.processInfo.environment["IVORY_TENDON"]=="1"
        let gesture=flow && ProcessInfo.processInfo.environment["IVORY_GESTURE"]=="1"
        let reference=gesture && ProcessInfo.processInfo.environment["IVORY_BASELINE"]=="1"
        let mp3=gesture ? midi.deletingLastPathComponent().appendingPathComponent(title+"-C5演奏.mp3"):
            matched ? midi.deletingLastPathComponent().appendingPathComponent(title+(poise ? "-手指联动.mp4":"-乐句示范.mp4")):
            express ? folder.appendingPathComponent(title+"-演绎版.mp3"):midi.deletingPathExtension().appendingPathExtension("mp3")
        let dest=folder.appendingPathComponent(title+(gesture ? (reference ? "-原手势.mp4":"-手势.mp4"):flow ? "-连续动作60.mp4":express ? "-演绎示范60.mp4":score.hasHarmony ? "-和声示范60.mp4":"-演奏示范60.mp4"))
        guard score.isCover,start>=0,start+Double(seconds)<=score.duration,FileManager.default.fileExists(atPath:mp3.path) else {throw ImportError.bad("Expected a generated lesson and matching MP3")}
        let keys=Fingering.arrange(score,tracks:score.initialTracks,version:.playable)
        let motion=Motion(keys,simplify:true,pedalEvents:score.pedalEvents),notes=motion.apply(keys)
        let timing=PhraseClock(notes,score:score)
        let plan=PedalPlan.performance(notes,score:score,focus:score.initialTracks)
        let harmony=score.hasHarmony ? HarmonyGuide(notes:notes,melodyTrack:score.melodyTrack ?? -1,plan:plan):HarmonyGuide()
        let renderer=try Renderer(device,source:URL(fileURLWithPath:"Resources/Ivory.metal"))
        let w=1600,h=1000,fps=60
        let desc=MTLTextureDescriptor.texture2DDescriptor(pixelFormat:.bgra8Unorm,width:w,height:h,mipmapped:false)
        desc.usage=[.renderTarget,.shaderRead]
        guard let texture=device.makeTexture(descriptor:desc),
              let ctx=CGContext(data:nil,width:w,height:h,bitsPerComponent:8,bytesPerRow:w*4,space:CGColorSpaceCreateDeviceRGB(),
                  bitmapInfo:CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue) else {throw ImportError.bad("GPU")}
        let ff=Process(),pipe=Pipe(),out=work.appendingPathComponent(dest.lastPathComponent)
        let files=FileManager.default
        let refresh=express && ProcessInfo.processInfo.environment["IVORY_REFRESH_PREVIEW"]=="1" &&
            files.fileExists(atPath:out.path) && files.contentsEqual(atPath:out.path,andPath:dest.path)
        ff.executableURL=URL(fileURLWithPath:"/opt/homebrew/bin/ffmpeg")
        if matched || tendon {
            let starts=["花海":76.57,"晴天":84.53,"蒲公英的约定":77.89]
            guard starts[title]==start,seconds<=14 else {throw ImportError.bad("Mismatched comparison window")}
        }
        let audioArgs=matched ? ["-c:a","copy"]:["-af","afade=t=in:d=0.10,afade=t=out:st=\(Double(seconds)-0.45):d=0.45","-c:a","aac","-b:a","224k"]
        ff.arguments=["-v","error","-y","-f","rawvideo","-pix_fmt","bgra","-s","\(w)x\(h)","-r","\(fps)","-i","-",
                      "-ss",matched ? "0":"\(start)","-t","\(seconds)","-i",mp3.path,"-map","0:v:0","-map","1:a:0","-vf","scale=out_color_matrix=bt709,format=yuv420p",
                      "-c:v","libx264","-preset","veryfast","-crf","16","-colorspace","bt709","-color_primaries","bt709",
                      "-color_trc","bt709"]+audioArgs+["-movflags","+faststart"]
        // The raw stream has exactly fps*seconds frames. A copied AAC
        // packet may end earlier and truncate the last frames with -shortest.
        if !matched {ff.arguments?.append("-shortest")}
        ff.arguments?.append(out.path)
        ff.standardInput=pipe
        try ff.run()
        let writer=pipe.fileHandleForWriting
        _=fcntl(writer.fileDescriptor,F_SETNOSIGPIPE,1)
        defer {try? writer.close();if ff.isRunning {ff.terminate()};ff.waitUntilExit()}
        var hidden=0
        for i in 0..<(fps*seconds) {
            try autoreleasepool {
                let time=timing.score(start+Double(i)/Double(fps))
                let f=Performance(StageInput(time:time,notes:notes,motion:motion,names:true),size:V2(Float(w),Float(h)),pixelsPerPoint:Float(w)/1280)
                if f.limited {hidden+=1}
                guard let command=renderer.encode(f,to:texture) else {throw ImportError.bad("Render failed")}
                command.commit();command.waitUntilCompleted()
                if let err=command.error {throw err}
                texture.getBytes(ctx.data!,bytesPerRow:w*4,from:MTLRegionMake2D(0,0,w,h),mipmapLevel:0)
                NSGraphicsContext.saveGraphicsState()
                NSGraphicsContext.current=NSGraphicsContext(cgContext:ctx,flipped:false)
                let gold=NSColor(srgbRed:1,green:0.84,blue:0.59,alpha:1)
                let blue=NSColor(srgbRed:0.60,green:0.84,blue:1,alpha:1)
                func label(_ text:String,_ x:CGFloat,_ y:CGFloat,_ font:NSFont,_ color:NSColor,width:CGFloat=0,height:CGFloat=28,background:NSColor?=nil) {
                    let attr:[NSAttributedString.Key:Any]=[.font:font,.foregroundColor:color]
                    let size=text.size(withAttributes:attr)
                    if let background {
                        background.setFill()
                        NSBezierPath(roundedRect:NSRect(x:x-width/2,y:CGFloat(h)-y-height/2,width:width,height:height),xRadius:height/2,yRadius:height/2).fill()
                    }
                    text.draw(at:NSPoint(x:x-(width>0 ? size.width/2:0),y:CGFloat(h)-y-size.height/2),withAttributes:attr)
                }
                label("I V O R Y",54,52,NSFont(name:"Baskerville",size:30) ?? .systemFont(ofSize:28),gold)
                label(title+"   /   双手示范",55,91,.systemFont(ofSize:20,weight:.medium),.white)
                if let chord=harmony.at(time) {
                    label("伴奏   "+chord.symbol,54,CGFloat(h)-217,.systemFont(ofSize:23,weight:.semibold),blue)
                }
                label(Keys.position(time),1430,52,.monospacedDigitSystemFont(ofSize:21,weight:.regular),.white)
                ctx.saveGState()
                ctx.translateBy(x:46,y:115)
                ctx.scaleBy(x:1.55,y:-1.55)
                PedalCue(plan:plan,time:time,rate:1,limit:score.duration).draw(ctx,width:314)
                ctx.restoreGState()
                NSGraphicsContext.restoreGraphicsState()
                if i==fps*3 {
                    try NSBitmapImageRep(cgImage:ctx.makeImage()!).representation(using:.png,properties:[:])!.write(to:work.appendingPathComponent("keyframe.png"))
                }
                if express && i==(flow ? 29:34) {
                    let image=NSBitmapImageRep(cgImage:ctx.makeImage()!)
                    try image.representation(using:.png,properties:[:])!.write(to:work.appendingPathComponent(title+"-触键.png"))
                }
                try writer.write(contentsOf:Data(bytesNoCopy:ctx.data!,count:w*h*4,deallocator:.none))
            }
        }
        try writer.close();ff.waitUntilExit()
        guard ff.terminationStatus==0 else {throw ImportError.bad("Video encoding failed")}
        print(device.name,fps*seconds,"frames. Restricted poses:",hidden)
        if flow {
            guard hidden==0 else {throw ImportError.bad("Check pose visibility")}
            if matched && title=="蒲公英的约定" && seconds==14 {try compare(mp3,out,work,poise:poise)}
            if tendon && title=="蒲公英的约定" && seconds==14 {
                let baseline=midi.deletingLastPathComponent().appendingPathComponent(title+"-松弛手型.mp4")
                try compare(baseline,out,work,poise:false,tendon:true)
            }
            return
        }
        if refresh {try Data(contentsOf:out).write(to:dest,options:.atomic)}
        else if !files.fileExists(atPath:dest.path) {try files.copyItem(at:out,to:dest)}
        if express && (hidden>0 || !files.contentsEqual(atPath:out.path,andPath:dest.path)) {
            throw ImportError.bad("Check pose visibility or existing preview")
        }
    }
}
