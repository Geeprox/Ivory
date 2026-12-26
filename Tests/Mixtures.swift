import AVFoundation

/// Test-only mix. The event list is the piano recording's ground truth.
/// The recognizer receives the rendered stereo mixture, never the events.
enum Mixtures {
    struct Example {
        let url:URL
        let expected:[(Double,Int)]
    }
    static func make(dir:URL,voice:[Float],bass:[Float],flexible:Bool,chords:Bool=false)throws->Example {
        let challenge=flexible && chords
        guard let piano=Grand.select(.automatic) else {throw ImportError.bad("找不到本机大钢琴")}
        let sampleRate=44100, duration=28
        let samples=sampleRate*duration
        let buffer=AVAudioPCMBuffer(pcmFormat:Grand.format,frameCapacity:AVAudioFrameCount(samples))!
        buffer.frameLength=buffer.frameCapacity
        let left=buffer.floatChannelData![0],right=buffer.floatChannelData![1]
        var expected=[(Double,Int)](),events=[(Int,Int,Int,Int)]()
        // New melodies and registers, held and released pedal, repeated notes,
        // a changed return, and uneven phrasing. No notes from the test song.
        // Fourth example added after the recognizer was frozen. The backing
        // comes from a different location in the same recording.
        let themes = challenge ?
            [[56,62,65,63,66,66,70,67,62,61,63,60],
             [72,79,78,76,73,76,74,69,64,67,66,62],
             [65,70,76,77,78,79,80,77,70,72,66,65],
             [69,67,74,72,71,69,62,61,61,63,66,62]]:chords ?
            [[63,67,70,75,74,72,70,67,68,70,72,70],
             [67,72,75,77,75,74,72,70,68,67,65,63],
             [66,70,73,78,77,75,73,70,71,73,75,73],
             [70,75,78,80,78,77,75,73,71,70,68,66]]:flexible ?
            [[56,60,63,65,63,63,60,58,55,51,53,56],
             [70,69,68,66,63,68,66,63,65,67,68,68],
             [74,75,78,82,80,78,75,73,70,68,66,63],
             [54,58,61,63,61,61,58,56,53,49,51,54]]:
            [[60,64,67,72,71,69,67,65,64,62,62,60],
             [67,71,74,79,78,76,74,72,71,69,69,67],
             [60,64,67,72,71,69,67,65,64,62,59,60],
             [72,76,79,84,83,81,79,77,76,74,74,72]]
        for (section,melody) in themes.enumerated() {
            var t=2.0+6*Double(section)
            let hold=section%2==1
            if hold {events.append((Int(t*44100)+1200,-1,0,108))}
            for (i,pitch) in melody.enumerated() {
                let delta = flexible ? [0.35,0.24,0.41,0.32,0.29,0.56,0.22,0.39,0.34,0.30,0.46,0.36][i]*(1.0+0.030*Double(section)) : (i%4==3 ? 0.625:0.3125)
                let tick=Int((t*44100).rounded()),id=expected.count
                expected.append((Double(tick)/44100,pitch))
                events.append((tick,id,pitch,62+((section*19+i*7)%30)))
                events.append((tick+Int(44100*delta*(hold ? 0.50:0.86)),id,pitch,0))
                if chords && i%4==0 {
                    let low=(challenge ? [37,43,41,38]:[39,48,42,51])[section]+[0,5,7][i/4]
                    for p in [low,low+7] {
                        events.append((tick,1000+id*2+p,p,47))
                        events.append((tick+42000,1000+id*2+p,p,0))
                    }
                }
                t+=delta
            }
            if hold {events.append((Int(t*44100),-1,0,0))}
        }
        var cursor=0
        func render(_ end:Int) {
            if end>cursor {ivoryRender(piano.piano,left+cursor,right+cursor,Int32(end-cursor))}
            cursor=end
        }
        for (at,id,n,v) in events.sorted(by:{$0.0<$1.0}) {
            render(at)
            if id<0 {piano.pedal(v)} else {piano.play(id,n,v)}
        }
        render(samples)
        let source=(challenge ? 90:chords ? 121:(flexible ? 155:58))*22050
        let rms=sqrt((0..<samples).reduce(Double.zero){$0+Double(left[$1]*left[$1])}/Double(samples))
        let gain=Float((flexible ? 0.065:0.083)/max(0.0001,rms))
        for i in 0..<samples {
            let x=source+i/2
            let backing:Float=(voice[x]*(challenge ? 1.06:0.72)+bass[x]*0.58)*0.5
            left[i]=(gain*left[i]*0.5+backing)
            right[i]=(gain*right[i]*0.5+backing)
        }
        let url=dir.appendingPathComponent(challenge ? "challenge.wav":chords ? "harmony.wav":flexible ? "free.wav":"steady.wav")
        let settings=AVAudioFormat(commonFormat:.pcmFormatFloat32,sampleRate:44100,channels:2,interleaved:true)!.settings
        let file=try AVAudioFile(forWriting:url,settings:settings)
        try file.write(from:buffer)
        return Example(url:url,expected:expected)
    }
    static func compare(_ notes:[Note],with example:Example)->Int {
        var used=Set<Int>()
        for n in notes {
            if let i=example.expected.indices.first(where:{!used.contains($0) && n.pitch==example.expected[$0].1 && abs(n.start-example.expected[$0].0)<0.05}) {used.insert(i)}
        }
        print(example.url.lastPathComponent,"50ms one-to-one",used.count,"matched,",notes.count-used.count,"extra,",example.expected.count-used.count,"missed, F1",2*Double(used.count)/Double(notes.count+example.expected.count))
        return used.count
    }
}
