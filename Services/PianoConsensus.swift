import Foundation
import Darwin

/// The isolated piano hypotheses come from different networks. The only
/// metadata sent to the local worker is a clock and the first path's attacks.
/// A missing model is an error, never a silent fallback to a mixed vocal line.
enum PianoConsensus {
    private struct Request: Encodable {
        let count:Int, step:Double, phase:Double, regular:Bool
        let guide:[[Double]]
    }
    private struct Response: Decodable {
        struct Key:Decodable {
            let at:Double, end:Double, key:Int, recorded:Int, level:Float
            let direct:Bool, repeated:Bool, run:Bool
        }
        let notes:[Key]
        let skipped:Int
    }
    static func decode(_ audio:PianoStems,grid:PianoLine.Grid,first:[PianoEvidence.Event],
                       context:PianoEvidence.Context,worker:URL?,
                       progress:(Double)->Bool)throws->([Note],Int) {
        let streams=[audio.piano,audio.second,audio.voice,audio.other]
        let frames=audio.piano.count
        guard let worker,frames>0,streams.allSatisfy({$0.count==frames}) else {
            throw ImportError.bad("钢琴分轨长度不一致，无法交叉核对。")
        }
        let header=Request(count:frames,step:grid.step,phase:grid.phase,regular:grid.regular,
                           guide:first.map{[$0.candidate.time,Double($0.candidate.pitch)]})
        let proc=Process(),input=Pipe(),output=Pipe()
        proc.executableURL=PianoStems.runtime.appendingPathComponent("python/bin/python")
        proc.currentDirectoryURL=PianoStems.runtime
        proc.arguments=["-I","-B","-u",worker.path]
        proc.standardInput=input;proc.standardOutput=output
        try proc.run()
        let writer=input.fileHandleForWriting, reader=output.fileHandleForReading
        _=fcntl(writer.fileDescriptor,F_SETNOSIGPIPE,1)
        defer {
            try? writer.close()
            if proc.isRunning {proc.terminate()}
            try? reader.close()
            proc.waitUntilExit()
        }
        let failed=ImportError.bad("本机钢琴识别未完成，请检查转录模型。未使用人声生成琴谱。")
        let rate=PianoStems.sampleRate, block=8*rate, window=10*rate
        let request=try JSONEncoder().encode(header)
        var body=Data()
        do {
            try writer.write(contentsOf:request+Data([10]))
            for start in stride(from:0,to:frames,by:block) {
                guard progress(Double(start)/Double(frames)) else {throw CancellationError()}
                let lo=max(0,start-rate),hi=min(frames,start+9*rate)
                let offset=lo-(start-rate)
                for stream in streams {
                    var data=Data(count:window*4)
                    data.withUnsafeMutableBytes{dst in
                        stream.withUnsafeBufferPointer {src in
                            dst.baseAddress!.advanced(by:offset*4).copyMemory(from:src.baseAddress!+lo,byteCount:(hi-lo)*4)
                        }
                    }
                    try writer.write(contentsOf:data)
                }
                guard try reader.read(upToCount:1)==Data([43]) else {throw failed}
            }
            try writer.close()
            guard progress(0.995) else {throw CancellationError()}
            body=try reader.readToEnd() ?? Data()
            proc.waitUntilExit()
        } catch is CancellationError {throw CancellationError()}
          catch {throw failed}
        guard proc.terminationStatus==0,let decoded=try? JSONDecoder().decode(Response.self,from:body),
              decoded.skipped>=0 else {throw failed}
        var result=[Note]()
        let end=Double(frames)/Double(rate)
        for key in decoded.notes {
            guard (21...108).contains(key.key),(key.recorded==key.key || key.recorded==key.key+12),
                  key.recorded<=108,key.level.isFinite,key.at>=0,key.end>key.at,key.end<=end+0.001,
                  key.at-(result.last?.start ?? -1)>0.1,key.direct || key.repeated || key.run else {throw failed}
            let kind:PianoReading.Source=key.recorded != key.key ? .compact:key.run ? .passage:key.direct ? .agreement:.motif
            var reading=PianoReading(source:kind,heard:key.recorded,check:false,repeated:key.repeated)
            let i=Int(grid.index(key.at))
            if context.bass.indices.contains(i) {reading.bass=context.bass[i];reading.harmony=context.harmony[i]}
            let velocity=min(102,max(44,Int(68+(key.level+35)*1.24)))
            // The network estimates sounding time including pedal resonance.
            // Release the finger before a new attack; let the pedal carry it.
            let lift=min(key.end,key.at+0.62)
            if let last=result.indices.last {
                result[last].end=min(result[last].end,key.at-0.018)
                result[last].release=result[last].end
            }
            result.append(Note(id:result.count,track:0,pitch:key.key,velocity:velocity,
                               start:key.at,end:lift,release:lift,reading:reading))
        }
        return (result,decoded.skipped)
    }
}
