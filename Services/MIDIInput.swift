import Foundation
import CoreMIDI
import AVFoundation

final class MIDIInput {
    private(set) var timestamp:Double?
    var onChange:([String])->Void = {_ in}
    var onKey:(Int,Int)->Void = {_,_ in}
    private var client=MIDIClientRef(), port=MIDIPortRef()
    private var sources=[MIDIEndpointRef]()
    var onPedal:(Int)->Void = {_ in}
    private var keys=Set<Int>()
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
        guard MIDIInputPortCreateWithBlock(client,"Ivory In" as CFString,&port,{ [weak self] list,_ in
            let ptr=UnsafeRawPointer(list).advanced(by:MemoryLayout<MIDIPacketList>.offset(of:\.packet)!)
            var packet=ptr.assumingMemoryBound(to:MIDIPacket.self)
            for _ in 0..<Int(list.pointee.numPackets) {
                let data=UnsafeRawPointer(packet).advanced(by:MemoryLayout<MIDIPacket>.offset(of:\.data)!).assumingMemoryBound(to:UInt8.self)
                let bytes=Array(UnsafeBufferPointer(start:data,count:Int(packet.pointee.length)))
                let hostTime=packet.pointee.timeStamp
                let seconds=hostTime==0 ? ProcessInfo.processInfo.systemUptime:AVAudioTime.seconds(forHostTime:hostTime)
                DispatchQueue.main.async {self?.receive(bytes,stamp:seconds)}
                packet=UnsafePointer(MIDIPacketNext(packet))
            }
        })==noErr else {MIDIClientDispose(client);return nil}
        return (client,port)
    }
    func refresh() {
        guard port != 0 else {return}
        let current=(0..<MIDIGetNumberOfSources()).map{MIDIGetSource($0)}.filter{$0 != 0}
        if sources != current {
            for key in keys {onKey(key,0)}
            keys.removeAll();onPedal(0)
            for src in sources {MIDIPortDisconnectSource(port,src)}
            sources=current.filter{MIDIPortConnectSource(port,$0,nil)==noErr}
        }
        onChange(sources.map{ endpoint in
            var name:Unmanaged<CFString>?
            MIDIObjectGetStringProperty(endpoint,kMIDIPropertyDisplayName,&name)
            return (name?.takeRetainedValue() as String?) ?? "MIDI"
        })
    }
    func receive(_ bytes:[UInt8],stamp:Double?=nil) {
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
                if key==64 {onPedal(vel)}
                if key==120 || key==123 {
                    for n in keys {onKey(n,0)}
                    keys.removeAll();onPedal(0)
                }
            } else if status==9 && vel>0 {
                keys.insert(key);onKey(key,vel)
            } else {
                keys.remove(key)
                onKey(key,0)
            }
        }
    }
    deinit {if port != 0 {MIDIPortDispose(port)};if client != 0 {MIDIClientDispose(client)}}
}
