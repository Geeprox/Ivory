import Foundation

/// Read a batch from a local library over stdin. Return anonymous feature
/// rows over stdout. No audio, MIDI or features are written to disk.
@main enum PopExamples {
    static func main() throws {
        let input=FileHandle.standardInput,output=FileHandle.standardOutput
        while true {
            let header=input.readData(ofLength:4)
            if header.isEmpty {break}
            let size=header.reduce(0){$0*256+Int($1)}
            guard header.count==4,(15...2_000_000).contains(size) else {throw ImportError.bad("Invalid example")}
            let score=try MIDIReader.decode(input.readData(ofLength:size),title:"")
            var rows=[Float]()
            for track in score.tracks {
                let voice=track.sourceName.uppercased().trimmingCharacters(in:.whitespaces)
                guard voice=="PIANO" || voice=="BRIDGE" else {continue}
                let notes=score.notes.filter{$0.track==track.id}
                guard notes.count>=48,Set(notes.map(\.velocity)).count>=12 else {continue}
                let lane=PopContext(notes,score:score,lead:voice=="BRIDGE")
                let means=lane.groups.map{g in
                    Double(g.notes.map(\.velocity).reduce(0,+))/Double(g.notes.count)
                }
                let baseline=means.reduce(0,+)/Double(means.count)
                guard means.map({abs($0-baseline)}).reduce(0,+)/Double(means.count)>3 else {continue}
                let swell=lane.phrases.flatMap{lane.windows($0,radius:2.5,means)}
                lane.visit { i,n,features in
                    precondition(features.count==PopContext.width)
                    let local=(Double(n.velocity)-swell[i])/16
                    let long=(swell[i]-baseline)/16
                    let next=i+1<lane.groups.count ? lane.groups[i+1].time-n.start:0
                    // A rest, a final note and a repeated attack with near-zero
                    // separation cannot teach the fraction of a connected touch.
                    let gate=(0.09...1.15).contains(next) ? min(1.15,(n.end-n.start)/next):-1
                    rows.append(contentsOf:features)
                    rows.append(Float(min(2,max(-2,local))))
                    rows.append(Float(min(2,max(-2,long))))
                    rows.append(Float(gate))
                }
            }
            var count=UInt32(rows.count).bigEndian
            output.write(withUnsafeBytes(of:&count){Data($0)})
            if !rows.isEmpty {output.write(rows.withUnsafeBytes{Data($0)})}
        }
    }
}
