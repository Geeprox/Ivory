import Foundation
@main struct Ergonomics {
    static func main() throws {
        setbuf(stdout,nil)
        let work=URL(fileURLWithPath:CommandLine.arguments[1])
        let files=try FileManager.default.contentsOfDirectory(at:work.appendingPathComponent("performances"),includingPropertiesForKeys:nil)
            .filter{$0.pathExtension=="tsv"}.sorted{$0.lastPathComponent<$1.lastPathComponent}
        precondition(files.count==11 && PlayingProfile.shared.usage.reduce(0,+)==1350)
        var training=[Int](repeating:0,count:6)
        for path in files.prefix(8) {
            let rows=try String(contentsOf:path,encoding:.utf8).split(separator:"\n").dropFirst().map{$0.split(separator:"\t")}
            var reduced=PlayingProfile.shared.transitions
            var hands=[[Note]]()
            for h in ["L","R"] {
                let truth=rows.filter{$0[5]==h}
                let keys=truth.enumerated().map{(i,r) in
                    Note(id:i,track:0,pitch:Int(r[3])!,velocity:70,start:Double(r[0])!,end:Double(r[1])!,release:Double(r[1])!,left:h=="L",finger:Int(r[6])!)
                }
                hands.append(keys)
                for (a,b) in zip(keys,keys.dropFirst()) {
                    let d=(b.pitch-a.pitch)*(a.left ? -1:1)
                    if abs(d)<=12 && b.start-a.start<=0.72 {
                        let index=(b.start-a.start<0.043 ? 625:0)+(d+12)*25+(a.finger-1)*5+b.finger-1
                        reduced[index]-=1
                    }
                }
            }
            let table=PlayingProfile.table(reduced)
            for truth in hands {
                for i in training.indices {
                    var line=truth
                    for j in line.indices {line[j].finger=0}
                    Fingering.assign(&line,edits:[:],solo:false,technique:Technique(),priorTable:table,strength:Float(i)*0.25)
                    training[i]+=zip(truth,line).filter{$0.0.finger==$0.1.finger}.count
                }
            }
        }
        print("training, excluding same piece from transitions, 0 to 1.25 in steps of .25",training)
        var total=[0,0]
        for path in files.suffix(3) {
            let rows=try String(contentsOf:path,encoding:.utf8).split(separator:"\n").dropFirst().map{$0.split(separator:"\t")}
            var hits=[0,0]
            for h in ["L","R"] {
                let truth=rows.filter{$0[5]==h}
                for mode in 0...1 {
                    var line=truth.enumerated().map{(i,r) in
                        Note(id:i,track:0,pitch:Int(r[3])!,velocity:Int(r[4])!,start:Double(r[0])!,end:Double(r[1])!,release:Double(r[1])!,left:h=="L")
                    }
                    Fingering.assign(&line,edits:[:],solo:false,technique:mode==0 ? nil:Technique())
                    hits[mode]+=zip(truth,line).filter{Int($0.0[6])==$0.1.finger}.count
                }
            }
            print(path.lastPathComponent,rows.count,hits)
            for i in 0...1 {total[i]+=hits[i]}
        }
        print("450 unseen finger labels, hand given. Previous and new",total)
        let rows=try JSONDecoder().decode([[Double]].self,from:Data(contentsOf:work.appendingPathComponent("line.json")))
        var song=Score.demo
        song.study=nil;song.isAudio=true;song.isolatedPiano=Data()
        song.notes=rows.enumerated().map{i,r in Note(id:i,track:0,pitch:Int(r[2]),velocity:75,start:r[0],end:r[1],release:r[1])}
        for reach in Reach.allCases {
            let notes=Fingering.arrange(song,tracks:[0],version:.line,technique:Technique(reach:reach))
            var repeats=0,consistent=0,seen=[[Int]:[Int]](),leaps=0
            for i in 0...(notes.count-5) {
                let part=notes[i..<(i+5)]
                let gaps=zip(part,part.dropFirst()).map{$1.start-$0.start}
                if notes[i].left==notes[i+1].left && gaps[0]<0.36 && abs(notes[i].x-notes[i+1].x)>reach.width {leaps+=1}
                guard gaps.allSatisfy({$0<0.74}) else {continue}
                let k=part.map(\.pitch)+gaps.map{Int(($0/0.17).rounded())}
                let f=part.map{$0.finger*($0.left ? -1:1)}
                if let old=seen[k] {repeats+=1;if f==old {consistent+=1} else if reach == .octave {print("Variation",i,part.map(\.pitch),old,f)}} else {seen[k]=f}
            }
            print(reach,"real line",notes.count,"first",notes.prefix(5).map(\.finger),"left",notes.filter(\.left).count,"fast leaps",leaps,"same hands+fingering",consistent,"/",repeats)
            precondition(leaps==0 && consistent==repeats)
            precondition(notes.count==rows.count && notes[song.exercise!].map(\.finger)==[1,3,2,1,5])
        }
    }
}
