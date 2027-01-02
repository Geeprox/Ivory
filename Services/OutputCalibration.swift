import Foundation
import CryptoKit

/// Local, measured playback correction. Never part of a voice, a score,
/// the listening model or a recording of the player's key events.
final class DisplayResponse {
    static let url=FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Application Support/Ivory/DisplayResponse.json")

    static func identity(output:String,display:String)->String {
        SHA256.hash(data:Data((output+"\0"+display).utf8)).map{String(format:"%02x",$0)}.joined()
    }

    private struct Profile:Decodable {
        let version:Int,route:String,bands:[Band]
    }
    private struct Band:Decodable {
        let hz:Double,q:Double,cutDB:Double
    }

    static func decode(_ data:Data,for route:String)->DisplayResponse? {
        guard let p=try? JSONDecoder().decode(Profile.self,from:data),
              p.version==1,p.route==route,(1...2).contains(p.bands.count),
              p.bands.allSatisfy({ (180...440).contains($0.hz) && (8...18).contains($0.q) &&
                                  $0.cutDB>0 && $0.cutDB<=3.25 }),
              p.bands.reduce(0,{$0+$1.cutDB})<=5.5 else {return nil}
        let bands=p.bands.sorted{$0.hz<$1.hz}
        if bands.count==2 && bands[1].hz<bands[0].hz*1.14 {return nil}
        return DisplayResponse(bands)
    }

    // The queue is always fed 44.1 kHz stereo floats, even on a 48 kHz
    // device. Coefficients and state are allocated once before it starts.
    private final class Stage {
        let b0:Double,b1:Double,b2:Double,a2:Double
        var s1=SIMD2<Double>.zero,s2=SIMD2<Double>.zero
        init(_ band:Band) {
            let w=2*Double.pi*band.hz/44100
            let alpha=sin(w)/(2*band.q),a=pow(10,-band.cutDB/40)
            let norm=1/(1+alpha/a)
            b0=(1+alpha*a)*norm
            b1 = -2*cos(w)*norm  // b1 and a1 are identical for a peaking EQ
            b2=(1-alpha*a)*norm
            a2=(1-alpha/a)*norm
        }
        func apply(_ pcm:UnsafeMutablePointer<Float>,frames:Int) {
            var u=s1,v=s2
            for i in 0..<frames {
                let x=SIMD2(Double(pcm[2*i]),Double(pcm[2*i+1]))
                let y=b0*x+u
                u=b1*(x-y)+v
                v=b2*x-a2*y
                pcm[2*i]=Float(y.x)
                pcm[2*i+1]=Float(y.y)
            }
            s1=u;s2=v
        }
    }
    private let stages:[Stage]
    private init(_ bands:[Band]) {stages=bands.map(Stage.init)}
    func process(_ pcm:UnsafeMutablePointer<Float>,frames:Int) {
        for stage in stages {stage.apply(pcm,frames:frames)}
    }
}
