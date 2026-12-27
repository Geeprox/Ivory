import Foundation

/// Short, previously unseen interval exercises. Move the tonal centre,
/// the order of the chord tones and the position of a passing note.
enum HarmonyTransfer {
    static func study(_ id:Int)->Score {
        let n=min(max(0,id),1_000_000)
        let circle=[0,1,-1,2,-2,3,-3,4,-4,5,-5,6]
        let key=ScoreKey(fifths:circle[n%circle.count],minor:false)
        let tonic=60+(key.major>7 ? key.major-12:key.major)
        let scale=[0,2,4,5,7,9,11,12,14,16,17,19]
        let degrees=[[0,3,4,0],[0,5,4,0],[0,1,4,0],[0,3,0,4]]
        let roots=degrees[(n/12+n)%degrees.count]
        let unit=60.0/72
        var notes=[Note]()
        for (bar,root) in roots.enumerated() {
            let turn=(n/4+n/12+bar)%3
            let order=[[0,2,4],[2,4,0],[4,2,0]][turn]
            let passing=(n+bar+n/36)%2==1
            let rhythm=passing ? [1.0,0.5,0.5,2.0]:[1.5,0.5,2.0]
            let line=passing ? [order[0],(order[0]+order[1])/2,order[1],order[2]]:order
            var t=Double(bar*4)*unit
            for (slot,length) in rhythm.enumerated() {
                let end=t+length*unit*0.96
                let pitch=tonic+scale[root+line[slot]]
                notes.append(Note(id:notes.count,track:0,pitch:pitch,velocity:slot==0 ? 76:69,
                                  start:t,end:end,release:end,left:false,finger:0))
                t+=length*unit
            }
        }
        let track=Track(id:0,name:"右手",instrument:.piano,count:notes.count,sourceName:"Ivory")
        return Score(title:"给新旋律配伴奏 · \(n+1)",tracks:[track],notes:notes,
                     tempos:[Tempo(beat:0,time:0,bpm:72)],duration:16*unit+0.4,meter:"4/4",
                     isNight:false,initialTracks:[0],openingKey:key)
    }
}
