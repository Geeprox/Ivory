import AppKit

@main enum Icon {
    static func main() throws {
        let dir=URL(fileURLWithPath:CommandLine.arguments[1])
        try FileManager.default.createDirectory(at:dir,withIntermediateDirectories:true)
        for k in [16,32,128,256,512] {
            for scale in 1...2 {
                let side=k*scale
                let b=NSBitmapImageRep(bitmapDataPlanes:nil,pixelsWide:side,pixelsHigh:side,bitsPerSample:8,samplesPerPixel:4,hasAlpha:true,isPlanar:false,colorSpaceName:.deviceRGB,bytesPerRow:0,bitsPerPixel:0)!
                let ctx=NSGraphicsContext(bitmapImageRep:b)!
                NSGraphicsContext.current=ctx
                let size=Double(side)/1024
                ctx.cgContext.scaleBy(x:size,y:size)
                func color(_ rgb:UInt32)->NSColor {
                    NSColor(red:Double(rgb>>16)/255,green:Double(rgb>>8&255)/255,blue:Double(rgb&255)/255,alpha:1)
                }
                func shape(_ x:Double,_ y:Double,_ w:Double,_ h:Double,_ r:Double,_ colors:[UInt32],_ angle:Double=90) {
                    let path=NSBezierPath(roundedRect:CGRect(x:x,y:y,width:w,height:h),xRadius:r,yRadius:r)
                    NSGradient(colors:colors.map(color))!.draw(in:path,angle:angle)
                    NSColor.white.withAlphaComponent(0.17).setStroke()
                    path.lineWidth=3;path.stroke()
                }
                shape(84,84,856,856,194,[0x0b0e15,0x121317,0x3f352c],60)
                shape(116,116,792,792,168,[0x18191d,0x07070a,0x2e251e],75)
                let shadow=NSShadow()
                shadow.shadowColor=color(0xffbf70).withAlphaComponent(0.32)
                shadow.shadowBlurRadius=32*size;shadow.set()
                for i in 0..<3 {
                    shape(237+Double(i)*188,269,174,486,24,i==0 ? [0x548cb8,0xc4e8ff,0x7690a9]:i==1 ? [0xa97a4c,0xfff0d2,0xe4c599]:[0xbd7631,0xffd990,0xd9984e])
                }
                shadow.shadowColor=NSColor.black.withAlphaComponent(0.83)
                shadow.shadowBlurRadius=12*size;shadow.shadowOffset=CGSize(width:2*size,height:-13*size);shadow.set()
                for x in [348.0,554.0] {
                    shape(x,453,121,316,14,[0x111015,0x42404a,0x0c0c0f])
                    shape(x+7,484,107,281,10,[0x26252b,0x070709],20)
                }
                NSGraphicsContext.current=nil
                let file="icon_\(k)x\(k)"+(scale==2 ? "@2x":"")+".png"
                try b.representation(using:.png,properties:[:])!.write(to:dir.appendingPathComponent(file))
            }
        }
    }
}
