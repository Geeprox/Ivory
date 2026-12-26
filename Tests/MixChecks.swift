import Foundation
@main enum MixChecks {
    static func main() throws {
        setbuf(stdout,nil)
        let dir=URL(fileURLWithPath:CommandLine.arguments[1])
        func raw(_ i:Int)throws->[Float] {
            let data=try Data(contentsOf:dir.appendingPathComponent("stem\(i).f32"))
            return data.withUnsafeBytes{Array($0.bindMemory(to:Float.self))}
        }
        let model=dir.appendingPathComponent("nmp.mlmodelc")
        for (free,chords) in [(false,false),(true,false),(false,true),(true,true)] {
            let example=try Mixtures.make(dir:dir,voice:raw(1),bass:raw(3),flexible:free,chords:chords)
            let url=example.url
            print("Mixture",url.lastPathComponent,example.expected.count)
            var stems=try PianoStems.read(url,worker:URL(fileURLWithPath:"Resources/Separate.py")){_ in true}
            stems.second=try PianoStems.secondPiano(url,worker:URL(fileURLWithPath:"Resources/VerifyPiano.py")){_ in true}
            var single=stems
            single.second=[]
            let old=try PianoLine.extract(single,url:url,model:model)
            print("First pass",old.tempos.first!.bpm)
            _=Mixtures.compare(old.notes,with:example)
            let updated=try PianoLine.extract(stems,url:url,model:model,worker:URL(fileURLWithPath:"Resources/Transcribe.py"))
            let hits=Mixtures.compare(updated.notes,with:example)
            print("missing",example.expected.filter{t,p in !updated.notes.contains{$0.pitch==p && abs($0.start-t)<0.05}})
            print("extras",updated.notes.filter{n in !example.expected.contains{abs($0.0-n.start)<0.05 && n.pitch==$0.1}}.map{($0.start,$0.pitch)})
            let minHits=free && chords ? 38:46
            guard hits>=minHits && updated.notes.count-hits<=4 else {throw ImportError.bad("Too many missed or extra notes in "+url.lastPathComponent)}
        }
    }
}
