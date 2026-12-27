import MetalKit
import simd
import CoreText

final class Renderer {
    let device:MTLDevice
    private let queue:MTLCommandQueue
    private let keys,hands,roll,pre,legend:MTLRenderPipelineState
    private let atlas:LegendAtlas
    private let overlay:MTLDepthStencilState
    private let mesh:HandRig.Mesh
    private let nearest,front:MTLDepthStencilState
    private var depth:MTLTexture?
    init(_ device:MTLDevice,source:URL) throws {
        self.device=device
        guard let commandQueue=device.makeCommandQueue() else {throw ImportError.bad("无法启动 Metal。")}
        queue=commandQueue
        let lib=try device.makeLibrary(source:String(contentsOf:source,encoding:.utf8),options:nil)
        func pipeline(_ vertex:String, _ fragment:String,alpha:Bool) throws -> MTLRenderPipelineState {
            let desc=MTLRenderPipelineDescriptor()
            desc.depthAttachmentPixelFormat = .depth32Float
            desc.vertexFunction=lib.makeFunction(name:vertex)
            if !fragment.isEmpty {desc.fragmentFunction=lib.makeFunction(name:fragment)}
            else {desc.colorAttachments[0].writeMask=[]}
            let c=desc.colorAttachments[0]!
            c.pixelFormat = .bgra8Unorm
            c.isBlendingEnabled=alpha
            c.sourceRGBBlendFactor = .sourceAlpha
            c.destinationRGBBlendFactor = .oneMinusSourceAlpha
            c.sourceAlphaBlendFactor = .one
            c.destinationAlphaBlendFactor = .oneMinusSourceAlpha
            return try device.makeRenderPipelineState(descriptor:desc)
        }
        keys=try pipeline("screenVertex","piano",alpha:false)
        pre=try pipeline("skinVertex","",alpha:false)
        hands=try pipeline("skinVertex","hands",alpha:true)
        let state=MTLDepthStencilDescriptor()
        state.isDepthWriteEnabled=true;state.depthCompareFunction = .less
        nearest=device.makeDepthStencilState(descriptor:state)!
        state.isDepthWriteEnabled=false;state.depthCompareFunction = .lessEqual
        front=device.makeDepthStencilState(descriptor:state)!
        state.depthCompareFunction = .always
        overlay=device.makeDepthStencilState(descriptor:state)!
        legend=try pipeline("legendVertex","legendInk",alpha:true)
        atlas=try LegendAtlas(device)
        let model=Bundle.main.url(forResource:"Pianist",withExtension:"ivh") ?? URL(fileURLWithPath:"Resources/Pianist.ivh")
        mesh=try HandRig.Mesh(device:device,url:model)
        roll=try pipeline("rollVertex","roll",alpha:true)
    }
    func encode(_ f:Performance, to texture:MTLTexture) -> MTLCommandBuffer? {
        let pass=MTLRenderPassDescriptor()
        if depth?.width != texture.width || depth?.height != texture.height {
            let desc=MTLTextureDescriptor.texture2DDescriptor(pixelFormat:.depth32Float,width:texture.width,height:texture.height,mipmapped:false)
            desc.usage = .renderTarget;desc.storageMode = .memoryless
            depth=device.makeTexture(descriptor:desc)
        }
        pass.depthAttachment.texture=depth
        pass.depthAttachment.loadAction = .clear
        pass.depthAttachment.clearDepth=1
        pass.depthAttachment.storeAction = .dontCare
        pass.colorAttachments[0].texture=texture
        pass.colorAttachments[0].loadAction = .dontCare
        pass.colorAttachments[0].storeAction = .store
        guard let cmd=queue.makeCommandBuffer(), let enc=cmd.makeRenderCommandEncoder(descriptor:pass) else {return nil}
        let stride=MemoryLayout<V4>.stride
        enc.setRenderPipelineState(keys)
        enc.setFragmentBytes(f.uniforms,length:f.uniforms.count*stride,index:0)
        enc.setFragmentBytes(f.keyData,length:f.keyData.count*stride,index:1)
        enc.setFragmentBytes(f.joints,length:f.joints.count*stride,index:2)
        enc.drawPrimitives(type:.triangle,vertexStart:0,vertexCount:3)
        if !f.bars.isEmpty, let buffer=device.makeBuffer(bytes:f.bars,length:f.bars.count*stride,options:.storageModeShared) {
            enc.setRenderPipelineState(roll)
            enc.setVertexBytes(f.uniforms,length:f.uniforms.count*stride,index:0)
            enc.setVertexBuffer(buffer,offset:0,index:1)
            enc.setFragmentBuffer(buffer,offset:0,index:1)
            enc.drawPrimitives(type:.triangle,vertexStart:0,vertexCount:6,instanceCount:f.bars.count/2)
        }
        if f.uniforms[4].w>0.001 {
            enc.setVertexBytes(f.uniforms,length:f.uniforms.count*stride,index:0)
            enc.setVertexBuffer(mesh.vertices,offset:0,index:1)
            var joints=[HandRig.Joint]()
            joints.reserveCapacity(34)
            for i in f.transforms.indices {
                // A hidden hand has identity placeholders instead of a rig.
                joints.append(f.uniforms[5][i/17+2]<0.001 ? HandRig.Joint():HandRig.Joint(f.transforms[i],left:i<17))
            }
            enc.setVertexBytes(joints,length:joints.count*MemoryLayout<HandRig.Joint>.stride,index:2)
            enc.setVertexBytes(f.articulation,length:f.articulation.count*MemoryLayout<Float>.stride,index:3)
            enc.setFragmentBytes(f.articulation,length:f.articulation.count*MemoryLayout<Float>.stride,index:3)
            for (pipeline,state) in [(pre,nearest),(hands,front)] {
                enc.setRenderPipelineState(pipeline)
                enc.setDepthStencilState(state)
                if state === front {enc.setDepthBias(-4,slopeScale:0,clamp:0)}
                enc.drawIndexedPrimitives(type:.triangle,indexCount:mesh.count,indexType:mesh.indexType,indexBuffer:mesh.indices,indexBufferOffset:0,instanceCount:2)
            }
        }
        let instances=atlas.instances(f)
        if !instances.isEmpty,let buffer=device.makeBuffer(bytes:instances,length:instances.count*stride,options:.storageModeShared) {
            enc.setDepthStencilState(overlay)
            enc.setRenderPipelineState(legend)
            enc.setVertexBytes(f.uniforms,length:f.uniforms.count*stride,index:0)
            enc.setVertexBuffer(buffer,offset:0,index:1)
            enc.setFragmentTexture(atlas.texture,index:0)
            enc.drawPrimitives(type:.triangle,vertexStart:0,vertexCount:6,instanceCount:instances.count/3)
        }
        enc.endEncoding()
        return cmd
    }
}

// One texture upload for the complete, closed set of teaching labels.
// Draw every label in the same command buffer as its supporting geometry.
private final class LegendAtlas {
    let texture:MTLTexture
    private var slots=[String:V2]()
    static let cell=V2(60,28)
    private let columns=16
    init(_ device:MTLDevice) throws {
        let pitches=(21...108).map(Keys.name)
        let numbers=(1...5).map(String.init)
        let guides=pitches.flatMap{["← "+$0,"→ "+$0]}+["看琴键"]
        let entries=[pitches+(0..<12).map(Keys.syllable)+numbers,guides,numbers]
        let count=entries.reduce(0){$0+$1.count}
        let w=Int(Self.cell.x)*2,h=Int(Self.cell.y)*2
        let width=columns*w,height=((count+columns-1)/columns)*h
        let desc=MTLTextureDescriptor.texture2DDescriptor(pixelFormat:.r8Unorm,width:width,height:height,mipmapped:false)
        desc.usage = .shaderRead
        guard let tex=device.makeTexture(descriptor:desc),
              let ctx=CGContext(data:nil,width:width,height:height,bitsPerComponent:8,bytesPerRow:width,
                 space:CGColorSpaceCreateDeviceGray(),bitmapInfo:CGImageAlphaInfo.none.rawValue) else {
            throw ImportError.bad("无法绘制教学音名。")
        }
        texture=tex
        ctx.setAllowsFontSmoothing(false)
        ctx.setShouldAntialias(true)
        ctx.setFillColor(gray:1,alpha:1)
        var i=0
        for (kind,entries) in entries.enumerated() {
            let font=NSFont.monospacedDigitSystemFont(ofSize:[23,24,34][kind],weight:kind==2 ? .bold:.semibold)
            for text in entries {
                let attrs:[NSAttributedString.Key:Any]=[.font:font,.foregroundColor:NSColor.white]
                let line=CTLineCreateWithAttributedString(NSAttributedString(string:text,attributes:attrs))
                let bounds=CTLineGetBoundsWithOptions(line,.useGlyphPathBounds)
                let x=(i%columns)*w+w/2,y=(i/columns)*h+h/2
                ctx.textPosition=CGPoint(x:CGFloat(x)-bounds.midX,y:CGFloat(height-y)-bounds.midY)
                CTLineDraw(line,ctx)
                slots[String(kind)+text]=V2(Float(x),Float(y))
                i+=1
            }
        }
        tex.replace(region:MTLRegionMake2D(0,0,width,height),mipmapLevel:0,withBytes:ctx.data!,bytesPerRow:width)
    }
    func instances(_ f:Performance)->[V4] {
        var result=[V4]()
        let p=f.pixelsPerPoint
        func add(_ xy:V2,_ text:String,_ kind:Int,_ left:Bool?=nil,opacity:Float=1,scale:Float=1) {
            guard opacity>0.001,let uv=slots[String(kind)+text] else {return}
            let radius:Float=kind==0 ? (text=="Sol♭" ? 17:13):kind==1 ? 25:12.5
            result.append(V4(xy.x,xy.y,radius*p*scale,[8,10,12.5][kind]*p*scale))
            result.append(V4(uv.x,uv.y,p*scale,Float(kind)))
            result.append(V4(left.map{$0 ? -1:1} ?? 0,opacity,0,0))
        }
        for key in f.keyLegends() {add(key.position,Keys.name(key.pitch),0,opacity:key.alpha,scale:key.scale)}
        for (i,item) in f.caption.enumerated() {
            add(item.position,item.text,0,item.left,opacity:f.captionAlpha(i))
        }
        if f.limited && f.uniforms[4].w>0 {
            add(V2(f.lens.size.x-80*p,f.lens.size.y*0.80),"看琴键",1)
        }
        for (xy,text,left) in f.guide {add(xy,text,1,left)}
        for (xy,text,left) in f.resting {add(xy,text,0,left,opacity:f.clearance(xy))}
        for (xy,text,left) in f.labels {add(xy,text,2,left)}
        return result
    }
}

extension Performance {
    struct KeyLegend {let pitch:Int,position:V2,alpha:Float,scale:Float}
    func keyLegends()->[KeyLegend] {
        guard names else {return []}
        let occlusion=keyNameCoverage()
        let p=pixelsPerPoint
        var result=[KeyLegend]()
        // Each pitch owns one slot on the fixed front rail. Neighbours
        // don't get re-assigned when a hand or a cue crosses that slot.
        for key in 21...108 where !Keys.black(key) {
            let x=Keys.x(key)
            let pos=lens.project(V3(x,0.02,5.95))
            let edge=ramp((min(pos.x,lens.size.x-pos.x)/p-10)/9)
            guard edge>0 else {continue}
            let space=min(abs(lens.project(V3(x-1,0.02,5.95)).x-pos.x),
                          abs(lens.project(V3(x+1,0.02,5.95)).x-pos.x))/p
            let density=key%12==0 ? 1:ramp((space-21)/6)
            let alpha=edge*density*(1-(occlusion[key] ?? 0))
            result.append(KeyLegend(pitch:key,position:pos,alpha:alpha,scale:max(0.78,min(1,(space-1)/26))))
        }
        return result
    }
    private func ramp(_ v:Float)->Float {
        let u=min(1,max(0,v));return u*u*(3-2*u)
    }
    func clearance(_ point:V2)->Float {
        var alpha:Float=1
        for (p,_,_) in labels {
            let d=simd_abs(point-p)/pixelsPerPoint
            alpha=min(alpha,ramp((max(d.x/26,d.y/21)-0.92)*4))
        }
        return alpha
    }
    func captionAlpha(_ i:Int)->Float {
        let item=caption[i],pos=item.position
        var alpha=item.visibility*ramp((min(pos.x,lens.size.x-pos.x)/pixelsPerPoint-10)/9)
        // A nearer strike has priority. Cross-fade using continuous
        // geometric separation, never move a name to another bar.
        for other in caption.prefix(i) where other.visibility>0 {
            let d=simd_abs(other.position-pos)/pixelsPerPoint
            let width:Float=(item.text=="Sol♭" || other.text=="Sol♭") ? 31:27
            let space=max(d.x/width,d.y/17)
            alpha=min(alpha,1-other.visibility*(1-ramp((space-0.88)*5)))
        }
        return alpha
    }
}
