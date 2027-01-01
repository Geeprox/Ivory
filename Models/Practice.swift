import Foundation

enum Mode:String,CaseIterable {
    case show="示范", wait="等我弹", tempo="跟弹", memory="背奏"
}

struct Touch {
    let onset:Double
    let delta:Double?
    let rate:Double
    var release:Double?
    var velocity:Int?
}

/// Playback uses elapsed time for the learner and score time for the example.
/// A nil pitch carries a damper change. These events stay in memory.
struct PerformanceEvent {
    enum Source {case player,automatic,cleanup}
    let time:Double,pitch:Int?,value:Int
    var source:Source = .player
}

struct Practice {
    var hits=0, wrong=0, missed=0
    var offsets=[Double](), lengths=[Double]()
    var touches=[Int:Touch]()
    var down=[Int:(id:Int,expected:Double)]()
    var answered=Set<Int>(), omissions=Set<Int>()
    struct Extra {
        let time:Double, pitch:Int
        let message:String?
        var offsetMS:Int?
    }
    var miskeys=[Extra]()
    var mistimed=Set<Int>()
    struct PedalIssue {
        let time:Double,detail:String
        var missed:PedalEvent?
    }
    var pedalErrors=[PedalIssue]()
    var take=[PerformanceEvent]()
    // Offset from score zero to host time. Keep it even when every key
    // missed, so the comparison doesn't move a late attack onto the beat.
    var scoreOrigin:Double?
    var interrupted=false
    var inputLost=false
    var acoustic=false
    var last=""
    var total:Int {hits+wrong+missed}
    var percent:Int {total==0 ? 0:Int((100.0*Double(hits)/Double(total)).rounded())}
    var meanError:Int? {
        guard !offsets.isEmpty else {return nil}
        return Int((offsets.reduce(0){$0+abs($1)}/Double(offsets.count)*1000).rounded())
    }
    mutating func record(_ pitch:Int?,_ value:Int,at stamp:Double,source:PerformanceEvent.Source = .player) {
        if pitch==nil && take.last?.pitch==nil && take.last?.value==value && take.last?.source==source {return}
        take.append(PerformanceEvent(time:stamp,pitch:pitch,value:value,source:source))
    }
    mutating func hit(_ n:Note,at t:Double,stamp:Double,rate:Double,free:Bool,velocity:Int?=nil) {
        if omissions.remove(n.id) != nil {missed-=1}
        hits+=1;answered.insert(n.id)
        let delta=(t-n.start)/rate
        if !free {
            if scoreOrigin==nil {scoreOrigin=stamp-t/rate}
            offsets.append(delta)
        }
        touches[n.id]=Touch(onset:stamp,delta:free ? nil:delta,rate:rate,velocity:velocity)
        down[n.pitch]=(n.id,(n.end-n.start)/rate)
        last=n.label+(free ? "  正确":abs(delta)<0.055 ? "  正拍":delta>0 ? "  晚了 \(Int((delta*1000).rounded())) ms":"  早了 \(Int((-delta*1000).rounded())) ms")
    }
    mutating func release(_ key:Int,at stamp:Double) {
        guard let item=down.removeValue(forKey:key),var touch=touches[item.id] else {return}
        touch.release=max(touch.onset,stamp)
        touches[item.id]=touch
        if touch.delta != nil && !interrupted {
            lengths.append(abs((touch.release!-touch.onset)-item.expected))
        }
    }
    mutating func omit(_ n:Note) {
        guard !answered.contains(n.id),!mistimed.contains(n.id),omissions.insert(n.id).inserted else {return}
        missed+=1
    }
    mutating func wrongKey(_ pitch:Int,at time:Double,expected:Note?,rate:Double) {
        wrong+=1
        let name=Keys.name(pitch)
        var message:String?
        var offsetMS:Int?
        if let target=expected,target.pitch==pitch {
            if answered.contains(target.id) || !mistimed.insert(target.id).inserted {
                message=name+" 重复按下了"
            } else {
                if omissions.remove(target.id) != nil {missed-=1}
                let ms=Int(((time-target.start)*1000/rate).rounded())
                offsetMS=ms
                message=name+" "+Review.describe(ms)+"，超出跟弹范围"
            }
        }
        miskeys.append(Extra(time:time,pitch:pitch,message:message,offsetMS:offsetMS))
        last=message ?? "刚才弹了 "+name
    }
    mutating func stop(at stamp:Double,keys:Set<Int>,finished:Bool) {
        if !take.isEmpty {
            let end=max(stamp,take.last!.time)
            for p in keys {record(p,0,at:end,source:.cleanup)}
            if (take.last{$0.pitch==nil}?.value ?? 0)>0 {record(nil,0,at:end,source:.cleanup)}
        }
        down.removeAll()
        if !finished && total>0 {interrupted=true}
    }
}

struct Attempt:Codable,Identifiable {
    var id=UUID(), date=Date()
    let title:String, mark:Double, end:Double, mode:String, count:Int, score:Int
    // Optional fields keep earlier local histories readable.
    var rate:Double?
    var timingMS:Int?
    var focus:String?
}
