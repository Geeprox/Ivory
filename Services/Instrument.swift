import AVFoundation

enum Instrument: Hashable {
    case piano, preset(String,Int), gm(Int,Bool)
    static let bank = URL(fileURLWithPath:"/System/Library/Components/CoreAudio.component/Contents/Resources/gs_instruments.dls")
    static let samplerDir = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Audio/Presets/Apple/AUSampler")
    func load(_ sampler: AVAudioUnitSampler) throws -> String {
        var program = 0, drum = false
        switch self {
        case .piano:
            if loadGrand(sampler) { return "Grand Piano" }
        case .preset(let name, let fallback):
            let url = Self.samplerDir.appendingPathComponent(name+".aupreset")
            if FileManager.default.fileExists(atPath: url.path), (try? sampler.loadInstrument(at:url)) != nil { return name }
            program = fallback
        case .gm(let pc,let percussion): program = pc; drum = percussion
        }
        try sampler.loadSoundBankInstrument(at:Self.bank, program:UInt8(clamping:program), bankMSB:drum ? 120:121, bankLSB:0)
        return drum ? "GM Drums":"GM \(program+1)"
    }

    // Build velocity layers from locally installed samples without copying any media.
    private func loadGrand(_ sampler: AVAudioUnitSampler) -> Bool {
        let folder = URL(fileURLWithPath:"/Library/Application Support/GarageBand/Instrument Library/Sampler/Sampler Files/Grand Piano")
        guard let files = try? FileManager.default.contentsOfDirectory(atPath:folder.path),
              var state = (NSDictionary(contentsOf:Self.samplerDir.appendingPathComponent("VII 01 Mallet.aupreset")) as? [String:Any]) ?? sampler.auAudioUnit.fullState,
              var instrument = state["Instrument"] as? [String:Any],
              var layers = instrument["Layers"] as? [[String:Any]], !layers.isEmpty else {return false}
        var zones = [[String:Any]](), references = [String:String]()
        for (suffix, lo, hi) in [("S",0,52),("M",53,92),("H",93,127)] {
            let samples = files.filter{$0.hasSuffix("KM56_\(suffix).wav")}.sorted()
            guard samples.count>8 else {return false}
            var from = 0
            for (i,name) in samples.enumerated() {
                let id = 268435458 + zones.count
                guard let key = Int(name.prefix(3)) else {return false}
                let to = i+1 < samples.count ? (key+(Int(samples[i+1].prefix(3)) ?? key))/2 : 127
                zones.append(["ID":zones.count,"enabled":true,"loop enabled":false,"max key":to,"min key":from,
                              "root key":key,"min velocity":lo,"max velocity":hi,"waveform":id])
                references["Sample:\(id)"] = folder.appendingPathComponent(name).path
                from = to+1
            }
        }
        layers[0]["Zones"]=zones
        if var envs = layers[0]["Envelopes"] as? [[String:Any]], !envs.isEmpty,
           var stages = envs[0]["Stages"] as? [[String:Any]], stages.count>6 {
            stages[6]["time"]=0.38
            envs[0]["Stages"]=stages
            layers[0]["Envelopes"]=envs
        }
        instrument["Layers"]=layers
        state["Instrument"]=instrument
        state["file-references"]=references
        state["name"]="Ivory Grand"
        if !sampler.auAudioUnit.renderResourcesAllocated { try? sampler.auAudioUnit.allocateRenderResources() }
        sampler.auAudioUnit.fullState=state
        for _ in 0..<60 {
            if (sampler.auAudioUnit.fullState?["file-references"] as? [String:Any])?.count == references.count {return true}
            Thread.sleep(forTimeInterval:0.01)
        }
        return false
    }
}
