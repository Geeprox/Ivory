import Foundation

enum Reach:String,CaseIterable,Codable {
    case sixth="六度",seventh="七度",octave="八度"
    var width:Float {
        switch self {case .sixth:return 5.05;case .seventh:return 6.05;case .octave:return 7.05}
    }
}
enum Articulation:String,CaseIterable,Codable {case natural="随乐句",joined="连奏",detached="断奏"}
struct Technique:Codable,Equatable {
    var reach=Reach.octave
    var touch=Articulation.natural
    var beginner=true
    var stretch:Float {reach.width/Reach.octave.width}
    func lift(_ n:Note,interval:Double)->Double {
        let gap=min(0.064,interval*0.24)
        switch touch {
        case .natural:return min(n.end,n.start+interval-gap)
        case .joined:return n.start+interval-min(0.020,interval*0.075)
        case .detached:return min(n.end,n.start+min(0.25,interval*0.48))
        }
    }
}

// Aggregate measurements only. The two experiments used different tempi.
// Interpolate the overlap estimates, not complete performances or note grids.
struct PianistProfile:Decodable {
    struct Touch:Decodable {let count:Int,overlap:Double,delta:Double}
    struct Fixed:Decodable {let ioiMS:Double,legatoMS:Double,neutral:Double,soft:Double,loud:Double}
    struct Varied:Decodable {let legatoRatio:Double,soft:Double,loud:Double}
    let step:Touch,leap:Touch,backing:Touch
    let repeated:Touch
    let experiment1:Fixed,experiment2:Varied
    enum CodingKeys:String,CodingKey {case step,leap,backing,repeated="repeat",experiment1,experiment2}
    static let shared:Self? = {
        let url=Bundle.main.url(forResource:"Pianist",withExtension:"json") ?? URL(fileURLWithPath:"Resources/Pianist.json")
        guard let data=try? Data(contentsOf:url),let p=try? JSONDecoder().decode(Self.self,from:data),
              (100...500).contains(p.experiment1.ioiMS),(0...80).contains(p.experiment1.legatoMS),
              (0...0.3).contains(p.experiment2.legatoRatio),
              [p.step,p.leap,p.backing,p.repeated].allSatisfy({$0.count>0 && (1...30).contains($0.delta) && abs($0.overlap)<=1})
        else {return nil}
        return p
    }()
    func touch(_ distance:Int)->Touch {distance==0 ? repeated:distance<5 ? step:leap}
    var span:Double {
        ((experiment1.loud-experiment1.soft)+(experiment2.loud-experiment2.soft))/2
    }
    func overlap(_ seconds:Double)->Double {
        let weight=min(1,max(0,(seconds-experiment1.ioiMS/1000)/0.32))
        let ratio=experiment1.legatoMS/experiment1.ioiMS
        return min(0.052,seconds*(ratio+weight*(experiment2.legatoRatio-ratio)))
    }
}

// PianoVAM aggregates, bundled separately with attribution. The prior can
// choose between feasible paths but never overrule a manual assignment.
struct PlayingProfile:Decodable {
    let transitions:[Float],usage:[Float],offset:[Float],travel:Float
    static let shared:Self = {
        let path=Bundle.main.url(forResource:"touch",withExtension:"json") ?? URL(fileURLWithPath:"Resources/touch.json")
        guard let data=try? Data(contentsOf:path),let value=try? JSONDecoder().decode(Self.self,from:data),
              value.transitions.count==1250,value.usage.count==10,value.offset.count==5 else {
            return Self(transitions:Array(repeating:0,count:1250),usage:Array(repeating:0,count:10),
                        offset:[-2.27,-1.13,0.04,1.16,2.42],travel:16)
        }
        return value
    }()
    static let prior:[Float]=table(shared.transitions)
    static func table(_ counts:[Float])->[Float] {
        var out=[Float](repeating:0,count:1250)
        for chord in [0,625] {
            for d in -12...12 {
                var weights=[Float]()
                for a in 0..<5 {for b in 0..<5 {
                    let direct=counts[chord+(d+12)*25+5*a+b]
                    let back=counts[chord+(12-d)*25+5*b+a]
                    weights.append(direct+0.52*back+0.7)
                }}
                let mean=weights.reduce(0,+)/25
                for k in weights.indices {
                    let row=weights[(k/5*5)..<(k/5*5+5)].reduce(0,+)/5
                    out[chord+(d+12)*25+k] = -log(weights[k]/(0.58*mean+0.42*row))
                }
            }
        }
        return out
    }
    static func price(_ a:Int,_ b:Int,_ dp:Int,_ chord:Bool,_ table:[Float])->Float {
        guard abs(dp)<=12 else {return 0}
        return table[(chord ? 625:0)+(dp+12)*25+(a-1)*5+b-1]
    }
}
