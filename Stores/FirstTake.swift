import Foundation

/// Short, original five-position studies. Reserve a new exercise before the
/// first exposure, so replaying an example never becomes a first try.
struct FirstTake:Codable {
    enum Kind:String,Codable {
        case read,ear
        var name:String {self == .read ? "视奏":"听后模仿"}
        var study:Study {self == .read ? .steps:.echo}
        var next:Kind {self == .read ? .ear:.read}
    }
    struct Item {
        let kind:Kind
        let id:UInt64
        let score:Score
    }
    static let key="practice.firstTake.v1"
    private(set) var next=Kind.read
    private(set) var serial:UInt64=0
    private(set) var last:Date?
    private(set) var reading=0,ear=0
    private var seen=[UInt64]()
    static func load(_ data:Data?)->Self {
        guard let data,let saved=try? JSONDecoder().decode(Self.self,from:data),
              (0...6).contains(saved.reading),(0...6).contains(saved.ear),saved.seen.count<=48 else {return Self()}
        return saved
    }
    func save(_ store:UserDefaults?) {store?.set(try? JSONEncoder().encode(self),forKey:Self.key)}
    mutating func reserve()->Item {
        let level=next == .read ? reading:ear
        let count=level>=4 ? 8:level>=2 ? 6:4
        let step=60.0/(60+Double(level)*4)
        let pitches=[60,62,64,65,67]
        var path=[Int](),id:UInt64=0
        // A permutation of base-4 digits chooses the next distinct key.
        // The first note is an anchor for relative hearing.
        repeat {
            serial &+= 1
            var index=serial &* 37 &+ 9
            path=[0]
            for _ in 1..<count {
                let option=Int(index & 3)
                let order=[0,1,2,3,4].filter{$0 != path.last!}
                path.append(order[option]);index >>= 2
            }
            id=path.reduce(UInt64(1)){$0*6+UInt64($1+1)}
        } while seen.contains(id)
        seen=Array(([id]+seen).prefix(48))
        let notes=path.enumerated().map { i,j -> Note in
            let t=0.65+step*Double(i)
            return Note(id:i,track:0,pitch:pitches[j],velocity:i%4==0 ? 74:67,
                        start:t,end:t+step*0.92,release:t+step*0.92,finger:j+1)
        }
        let name="新短句 · "+next.name
        let score=Score(title:name,tracks:[Track(id:0,name:name,instrument:.piano,count:count,sourceName:"Ivory")],
                        notes:notes,tempos:[Tempo(beat:0,time:0.65,bpm:60/step)],duration:0.65+Double(count)*step+0.25,
                        meter:"4/4",isNight:false,initialTracks:[0],study:next.study)
        return Item(kind:next,id:id,score:score)
    }
    mutating func finish(_ item:Item,pass:Bool,date:Date) {
        guard item.kind==next,idMatches(item) else {return}
        if next == .read {reading=min(6,max(0,reading+(pass ? 1:-1)))}
        else {ear=min(6,max(0,ear+(pass ? 1:-1)))}
        if pass {next=next.next}
        last=date
    }
    func idMatches(_ item:Item)->Bool {item.id==seen.first}
}

extension Lesson {
    func startFirstTake() {
        guard !loading else {return}
        let item=firstTake.reserve()
        firstTake.save(store)
        load(item.score)
        testItem=item
        pendingTest=auditionID
    }
    func presentFirstTake(_ token:Int) {
        guard pendingTest==token,let item=testItem else {return}
        pendingTest=nil
        guard auditionID==token,ready,!playing,!report,!curriculum,!desk,!findingScore,
              mode == .show,rate==1,!loop else {return}
        if item.kind == .ear {listenThenPlay()}
        else {studyRun(.memory)}
        freshTest=playing
    }
    func finishFirstTake(at date:Date) {
        defer {freshTest=false}
        guard let item=testItem,freshTest,firstTake.idMatches(item),mode == .memory,rate==1,
              !loop,part == .both,segment==nil,!results.acoustic,!results.interrupted,
              review.finished,review.points.count==item.score.notes.count,
              results.hits+results.wrong>0 else {return}
        let pass=review.steady
        firstTake.finish(item,pass:pass,date:date)
        firstTake.save(store)
        testResult=pass
        if item.kind == .read {
            recordQuiz(.reading,pass:results.missed+results.wrong==0,at:date,independent:true)
        }
        if pass {reviewNote="第一次就独立弹对了，下一句试试"+firstTake.next.name+"。"}
    }
}
