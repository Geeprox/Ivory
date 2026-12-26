import AVFoundation

@main enum ToneAudit {
    static func main() throws {
        let choice:PianoBank=CommandLine.arguments.last=="--studio" ? .studio:CommandLine.arguments.last=="--model-b" ? .modelB:.automatic
        guard let g=Grand.select(choice) else {throw CocoaError(.fileReadUnknown)}
        print("Loaded",g.bank.title,g.count)
        if CommandLine.arguments.contains("--c5") {precondition(g.bank == .salamander && g.count==480)}
        if choice == .studio {precondition(g.bank == .studio && g.count==90)}
        if choice == .modelB {precondition(g.bank == .modelB && g.count==252 && g.pedalSamples==126)}
        precondition(Grand.select(choice,reusing:g) === g)
        let root=URL(fileURLWithPath:CommandLine.arguments[1])
        var pcm=Data()
        var l=[Float](repeating:0,count:16384),r=l
        for pedal in [0,127] {
            for velocity in [45,73,90,112] {
                for key in 21...108 {
                    g.reset()
                    ivoryRender(g.piano,&l,&r,2048)
                    g.pedal(pedal)
                    g.play(key,key,velocity)
                    ivoryRender(g.piano,&l,&r,16384)
                    let mono=zip(l,r).map{($0+$1)*0.5}
                    mono.withUnsafeBytes{pcm.append(contentsOf:$0)}
                    let side=zip(l,r).map{($0-$1)*0.5}
                    side.withUnsafeBytes{pcm.append(contentsOf:$0)}
                }
            }
        }
        try pcm.write(to:root.appendingPathComponent("tone.f32"))
    }
}
