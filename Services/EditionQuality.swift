import Foundation

/// Evidence for choosing between existing editions of one work. Durations
/// and note counts alone cannot distinguish a full melody from a busy intro.
struct EditionQuality {
    struct Reference {
        let id:String
        let melody:[Note],piano:[Note]
        let span:Double
        let usesPedal:Bool
        init?(_ score:Score,id:String) {
            let roles=score.tracks.map{$0.sourceName.uppercased()}
            guard let lead=roles.firstIndex(of:"MELODY"),let keys=roles.firstIndex(of:"PIANO") else {return nil}
            melody=score.notes.filter{$0.track==lead}
            piano=score.notes.filter{$0.track==keys}
            span=EditionQuality.span(score.notes)
            guard melody.count>=8,!piano.isEmpty,span>0 else {return nil}
            usesPedal=score.pedalEvents.contains{$0.down}
            self.id=id
        }
    }

    let referenceID:String?
    let compared:Bool,playingSpan:Double
    let melody:Double,accompaniment:Double,coverage:Double
    let timingError:Double,unplayable:Double
    let bothHands:Bool,pedal:Bool,expectsPedal:Bool
    let events:Int

    /// Name a concrete difference only when all other attacks still align.
    /// Note durations may change when a repeated key is inserted.
    static func extraAttack(_ revised:[Note],over earlier:[Note])->Double? {
        guard revised.count==earlier.count+1,!earlier.isEmpty else {return nil}
        var j=0,extra:Double?
        for note in revised {
            if j<earlier.count,earlier[j].track==note.track,earlier[j].pitch==note.pitch,
               abs(earlier[j].start-note.start)<0.005 {
                j+=1
            } else if extra==nil {extra=note.start}
            else {return nil}
        }
        return j==earlier.count ? extra:nil
    }

    // Use the written pitches and times before simplification. Compare
    // the upper voice at each attack and count every reference note once.
    init(_ score:Score,against ref:Reference?) {
        let selected=score.notes.filter{score.initialTracks.contains($0.track)}
        let right=score.tracks.first{$0.sourceName.hasSuffix(" RH")}?.id
        let left=score.tracks.first{$0.sourceName.hasSuffix(" LH")}?.id
        let visible=selected.filter{(21...108).contains($0.pitch)}
        compared=ref != nil
        playingSpan=Self.span(visible)
        let groups=Cue.group(visible)
        events=groups.count
        pedal=score.pedalEvents.contains{$0.down}
        expectsPedal=ref?.usesPedal ?? false
        bothHands=(right != nil && left != nil && selected.contains{$0.track==right} &&
                   selected.contains{$0.track==left}) || (score.printed?.left.values.contains(true)==true &&
                   score.printed?.left.values.contains(false)==true)
        let bad=groups.reduce(0){$0+(Self.fits($1) ? 0:1)}
        unplayable=max(Double(bad)/Double(max(1,events)),
                       Double(selected.count-visible.count)/Double(max(1,selected.count)))
        guard let ref,events>=8,events<=30_000 else {
            referenceID=nil;melody=0;accompaniment=0;timingError=1
            coverage=ref==nil ? 1:0
            return
        }
        coverage=min(1,playingSpan/ref.span)
        let upper=Cue.group(right==nil ? visible:visible.filter{$0.track==right}).compactMap {
            $0.notes.max{$0.pitch<$1.pitch}
        }
        let offset=Self.offset(ref.melody,upper)
        let lead=Self.compare(ref.melody,upper,offset:offset)
        melody=lead.fraction
        timingError=lead.error
        let ids=Set(upper.map(\.id))
        accompaniment=Self.compare(ref.piano,visible.filter{!ids.contains($0.id)},offset:offset).fraction
        // This is a content match, not an inference from the title.
        referenceID=melody>=0.8 && coverage>=0.8 ? ref.id:nil
    }

    var complete:Bool {
        referenceID != nil && melody>=0.95 && coverage>=0.90 && timingError<=0.055 &&
        bothHands && unplayable<=0.01 && accompaniment>=0.70 && (!expectsPedal || pedal)
    }
    private static func span(_ line:[Note])->Double {
        guard let first=line.first,let last=line.last else {return 0}
        return max(0,last.start-first.start)
    }
    private static func fits(_ cue:Cue)->Bool {
        let keys=cue.pitches.sorted()
        guard keys.count<=10 else {return false}
        // Permit a split between any two adjacent keys and an octave
        // in each hand. Keep one-hand chords and single notes valid.
        for split in max(0,keys.count-5)...min(5,keys.count) {
            if split>0 && keys[split-1]-keys[0]>12 {continue}
            if split<keys.count && keys[keys.count-1]-keys[split]>12 {continue}
            return true
        }
        return false
    }
    private static func offset(_ source:[Note],_ target:[Note])->Double {
        // Local edits may remove leading silence. Vote for a single shift,
        // never stretch the timeline to make inaccurate rhythm match.
        var votes=[Int:Int](),start=0
        for n in source.prefix(512) {
            while start<target.count && target[start].start<n.start-12 {start+=1}
            for m in target[start...].prefix(600) {
                if m.start>n.start+12 {break}
                guard m.pitch%12==n.pitch%12 else {continue}
                let bin=Int(((m.start-n.start)*50).rounded())
                votes[bin,default:0]+=1
            }
        }
        let best=votes.max{($0.value,-abs($0.key),$0.key)<($1.value,-abs($1.key),$1.key)}
        return Double(best?.key ?? 0)/50
    }
    private static func compare(_ source:[Note],_ target:[Note],offset:Double)->(fraction:Double,error:Double) {
        var times=[[Double]](repeating:[],count:12)
        for note in target {times[note.pitch%12].append(note.start)}
        var next=[Int](repeating:0,count:12),matched=0,sum=0.0
        for note in source {
            let pitch=note.pitch%12,t=note.start+offset,line=times[pitch]
            var i=next[pitch]
            while i<line.count && line[i]<t-0.10 {i+=1}
            next[pitch]=i
            guard i<line.count,line[i]<=t+0.10 else {continue}
            sum+=abs(line[i]-t);matched+=1
            next[pitch]=i+1
        }
        return (Double(matched)/Double(max(1,source.count)),matched==0 ? 1:sum/Double(matched))
    }
}
