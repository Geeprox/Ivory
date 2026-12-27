import Foundation
@main enum IsolationCheck {
    static func main() {
        setbuf(stdout,nil)
        let dir=URL(fileURLWithPath:CommandLine.arguments[1])
        let started=Date()
        do {
            func progress(_ p:Double)->Bool {
                print(String(format:"%.1f s · %.2f",Date().timeIntervalSince(started),p))
                return true
            }
            if CommandLine.arguments.last=="--second" {
                let data=try PianoStems.secondPiano(PracticeFiles.recording,worker:URL(fileURLWithPath:"Resources/VerifyPiano.py"),progress:progress)
                try data.withUnsafeBytes{try Data($0).write(to:dir.appendingPathComponent("stem4.f32"))}
                print("Second piano",data.count,"peak",data.map{abs($0)}.max() ?? 0)
                return
            }
            let stem=try PianoStems.read(PracticeFiles.recording,worker:URL(fileURLWithPath:"Resources/Separate.py"),progress:progress)
            for (i,line) in [stem.piano,stem.voice,stem.other,stem.bass].enumerated() {
                try line.withUnsafeBytes{try Data($0).write(to:dir.appendingPathComponent("stem\(i).f32"))}
                print(i,line.count,"peak",line.map{abs($0)}.max() ?? 0)
                print(stride(from:0,to:line.count,by:220500).map{start in
                    Int(10*log10(line[start..<min(line.count,start+220500)].reduce(Float(0.00001)){$0+$1*$1}/220500))
                })
            }
        } catch {print(error);exit(1)}
    }
}
