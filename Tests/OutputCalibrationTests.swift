import Foundation

@main enum OutputCalibrationTests {
    static func main() {
        let route=DisplayResponse.identity(output:"relay",display:"display")
        func make(_ bands:String,_ id:String=route)->DisplayResponse? {
            let json=#"{"version":1,"route":"\#(route)","bands":[\#(bands)]}"#
            return DisplayResponse.decode(Data(json.utf8),for:id)
        }
        let first=#"{"hz":310,"q":10,"cutDB":2}"#
        let second=#"{"hz":400,"q":11,"cutDB":3}"#
        let valid=first+","+second
        precondition(make(valid,DisplayResponse.identity(output:"relay",display:"other"))==nil)
        precondition(make(valid,DisplayResponse.identity(output:"headphones",display:"display"))==nil)
        precondition(DisplayResponse.decode(Data(),for:route)==nil)
        for invalid in ["",first+","+first,valid+","+second,
                        second.replacingOccurrences(of:":3}",with:":-1}"),
                        second.replacingOccurrences(of:":3}",with:":5}"),
                        first.replacingOccurrences(of:"310",with:"90"),
                        first.replacingOccurrences(of:"10,",with:"1,")] {
            precondition(make(invalid)==nil)
        }
        func render(_ hz:Double,_ block:Int)->[Float] {
            let response=make(valid)!
            var x=[Float](repeating:0,count:2*44100)
            for i in 0..<44100 {x[2*i]=Float(sin(2*Double.pi*hz*Double(i)/44100))}
            x.withUnsafeMutableBufferPointer { pcm in
                for i in stride(from:0,to:44100,by:block) {
                    response.process(pcm.baseAddress!+i*2,frames:min(44100-i,block))
                }
            }
            return x
        }
        for hz:Double in [55,110,220,310,400,660,1320,4000] {
            let x=render(hz,256)
            precondition(x==render(hz,103))
            var energy=0.0
            for i in 0..<44100 {
                precondition(x[2*i+1]==0 && x[2*i].isFinite)
                if i>=22050 {energy+=Double(x[2*i])*Double(x[2*i])}
            }
            let db=10*log10(energy/11025)
            if hz==310 || hz==400 {
                precondition(abs(db+(hz==310 ? 2:3))<0.16)
            } else {
                precondition(db > -0.1 && db < 0.0001,"Broad or boosted response")
            }
        }
        print("PASS display correction: identity, limits, stereo isolation, chunk size, fundamentals and upper partials")
    }
}
