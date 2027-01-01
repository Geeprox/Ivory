import Foundation
import CoreMIDI
import AVFoundation
import Observation

final class MIDIInput {
    @Observable final class Monitor {
        var strike:(pitch:Int,velocity:Int,source:UInt32)?
        var pedal:(value:Int,source:UInt32)?
        func clear(source:UInt32?=nil) {
            if source==nil || strike?.source==source {strike=nil}
            if source==nil || pedal?.source==source {pedal=nil}
        }
    }
    weak var monitor:Monitor?
    private(set) var timestamp:Double?
    var onChange:([String])->Void = {_ in}
    var onKey:(Int,Int)->Void = {_,_ in}
    var onPedal:(Int)->Void = {_ in}
    var onReset:(_ keys:Set<Int>,_ resetPedal:Bool)->Void = {_,_ in}
    private var client=MIDIClientRef(), port=MIDIPortRef()
    private var connections=[UInt32:MIDIEndpointRef]()
    private var nextConnection:UInt32=0
    private var keys=[UInt32:Set<Int>]()
    private var pedalSource:UInt32?
    private var since=0.0
    private var opening=false
    func start() {
        guard !opening else {return}
        guard client==0 else {refresh();return}
        opening=true
        DispatchQueue.global(qos:.userInitiated).async { [self] in
            let result=register()
            DispatchQueue.main.async { [self] in
                opening=false
                if let result {
                    (client,port)=result
                    refresh()
                }
                LaunchCheck.post("midi")
            }
        }
    }
    private func register()->(MIDIClientRef,MIDIPortRef)? {
        var client=MIDIClientRef(),port=MIDIPortRef()
        guard MIDIClientCreateWithBlock("Ivory" as CFString,&client,{[weak self] msg in
            let id=msg.pointee.messageID
            if id == .msgObjectAdded || id == .msgObjectRemoved || id == .msgSetupChanged {
                DispatchQueue.main.async{self?.refresh()}
            }
        })==noErr else {return nil}
        guard MIDIInputPortCreateWithBlock(client,"Ivory In" as CFString,&port,{ [weak self] list,context in
            let source=UInt32(UInt(bitPattern:context))
            Self.forEachPacket(in:list) { bytes,seconds in
                DispatchQueue.main.async {
                    guard let self,self.connections[source] != nil else {return}
                    self.receive(bytes,stamp:seconds,source:source)
                }
            }
        })==noErr else {MIDIClientDispose(client);return nil}
        return (client,port)
    }
    static func forEachPacket(in list:UnsafePointer<MIDIPacketList>,_ receive:([UInt8],Double)->Void) {
        let ptr=UnsafeRawPointer(list).advanced(by:MemoryLayout<MIDIPacketList>.offset(of:\.packet)!)
        var packet=ptr.assumingMemoryBound(to:MIDIPacket.self)
        for _ in 0..<Int(list.pointee.numPackets) {
            let data=UnsafeRawPointer(packet).advanced(by:MemoryLayout<MIDIPacket>.offset(of:\.data)!).assumingMemoryBound(to:UInt8.self)
            let bytes=Array(UnsafeBufferPointer(start:data,count:Int(packet.pointee.length)))
            let hostTime=packet.pointee.timeStamp
            receive(bytes,hostTime==0 ? ProcessInfo.processInfo.systemUptime:AVAudioTime.seconds(forHostTime:hostTime))
            packet=UnsafePointer(MIDIPacketNext(packet))
        }
    }
    func refresh() {
        guard port != 0 else {return}
        let current=(0..<MIDIGetNumberOfSources()).map{MIDIGetSource($0)}.filter{$0 != 0}
        for (source,endpoint) in connections where !current.contains(endpoint) {
            disconnect(source)
        }
        for endpoint in current where !connections.values.contains(endpoint) {
            nextConnection+=1
            let context=UnsafeMutableRawPointer(bitPattern:UInt(nextConnection))
            if MIDIPortConnectSource(port,endpoint,context)==noErr {connections[nextConnection]=endpoint}
        }
        onChange(current.filter{connections.values.contains($0)}.map{ endpoint in
            var name:Unmanaged<CFString>?
            MIDIObjectGetStringProperty(endpoint,kMIDIPropertyDisplayName,&name)
            return (name?.takeRetainedValue() as String?) ?? "MIDI"
        })
    }
    func disconnect(_ source:UInt32=0) {
        if let endpoint=connections.removeValue(forKey:source) {MIDIPortDisconnectSource(port,endpoint)}
        reset(source)
    }
    func clear(at stamp:Double) {
        since=stamp
        monitor?.clear()
        keys.removeAll()
        pedalSource=nil
    }
    private func releaseKeys(_ source:UInt32)->Set<Int> {
        guard var released=keys.removeValue(forKey:source) else {return []}
        for held in keys.values {released.subtract(held)}
        return released
    }
    private func reset(_ source:UInt32) {
        monitor?.clear(source:source)
        let released=releaseKeys(source)
        let pedal=pedalSource==source
        if pedal {pedalSource=nil}
        if pedal || !released.isEmpty {onReset(released,pedal)}
    }
    func receive(_ bytes:[UInt8],stamp:Double?=nil,source:UInt32=0) {
        if let stamp,stamp<since {return}
        timestamp=stamp
        defer {timestamp=nil}
        var status=0,values=[Int]()
        for b in bytes {
            if b>=248 {continue}
            if b>=128 {status=Int(b>>4);values=[];continue}
            guard [8,9,11].contains(status) else {continue}
            values.append(Int(b))
            if values.count<2 {continue}
            let key=values[0], vel=values[1]
            values=[]
            if status==11 {
                switch key {
                case 64 where pedalSource==nil || pedalSource==source:
                    pedalSource=vel==0 ? nil:source
                    monitor?.pedal=(vel,source)
                    onPedal(vel)
                case 120:reset(source)
                case 123:for pitch in releaseKeys(source) {onKey(pitch,0)}
                default:break
                }
            } else if status==9 && vel>0 {
                keys[source,default:[]].insert(key)
                monitor?.strike=(key,vel,source)
                onKey(key,vel)
            } else if keys[source]?.remove(key) != nil,!keys.values.contains(where:{$0.contains(key)}) {
                onKey(key,0)
            }
        }
    }
    deinit {if port != 0 {MIDIPortDispose(port)};if client != 0 {MIDIClientDispose(client)}}
}
