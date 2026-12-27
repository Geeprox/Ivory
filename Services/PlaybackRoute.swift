import AudioToolbox
import Foundation
import CoreAudio

/// A duplex virtual output (e.g. a TV loopback driver) also publishes input
/// streams. On macOS, creating an IOProc on that device may synchronously ask
/// TCC for microphone access *before* the client can disable its input streams.
/// A private, non-persistent playback aggregate keeps the same destination.
/// Never change the system default, volume, mute, sample rate or input device.
final class PlaybackRoute {
    static let system=AudioObjectID(kAudioObjectSystemObject)
    static var defaultAddress:AudioObjectPropertyAddress {address(kAudioHardwarePropertyDefaultOutputDevice)}
    static func address(_ selector:AudioObjectPropertySelector,
                        _ scope:AudioObjectPropertyScope=kAudioObjectPropertyScopeGlobal)->AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector:selector,mScope:scope,mElement:kAudioObjectPropertyElementMain)
    }
    static func value(_ id:AudioObjectID,_ property:AudioObjectPropertySelector)->UInt32 {
        var a=address(property),n:UInt32=4,v:UInt32=0
        return AudioObjectGetPropertyData(id,&a,0,nil,&n,&v)==noErr && n==4 ? v:0
    }
    static var current:AudioObjectID {value(system,kAudioHardwarePropertyDefaultOutputDevice)}
    static func streams(_ id:AudioObjectID,_ scope:AudioObjectPropertyScope)->Int {
        var a=address(kAudioDevicePropertyStreams,scope),n:UInt32=0
        return AudioObjectGetPropertyDataSize(id,&a,0,nil,&n)==noErr ? Int(n)/4 : -1
    }
    let target:AudioObjectID
    private(set) var aggregate=AudioObjectID(0)
    private let uid=UUID().uuidString
    enum Failure:Error {case unavailable}
    init() throws {
        target=Self.current
        guard target != 0 else {throw Failure.unavailable}
        let type=Self.value(target,kAudioDevicePropertyTransportType)
        guard type==kAudioDeviceTransportTypeVirtual || type==kAudioDeviceTransportTypeAggregate,
              Self.streams(target,kAudioObjectPropertyScopeInput) != 0 else {return}
        var a=Self.address(kAudioDevicePropertyDeviceUID),n=UInt32(MemoryLayout<CFString>.size)
        var key:Unmanaged<CFString>?
        guard AudioObjectGetPropertyData(target,&a,0,nil,&n,&key)==noErr,
              let output=key?.takeRetainedValue() else {throw Failure.unavailable}
        let spec:[String:Any]=[
            kAudioAggregateDeviceNameKey:"Ivory Playback",kAudioAggregateDeviceUIDKey:uid,
            kAudioAggregateDeviceIsPrivateKey:1,kAudioAggregateDeviceIsStackedKey:1,
            kAudioAggregateDeviceSubDeviceListKey:[[kAudioSubDeviceUIDKey:output,
                kAudioSubDeviceInputChannelsKey:0,kAudioSubDeviceOutputChannelsKey:2]]
        ]
        var id=AudioObjectID(0)
        guard AudioHardwareCreateAggregateDevice(spec as CFDictionary,&id)==noErr,id != 0 else {throw Failure.unavailable}
        // HAL publishes stream lists asynchronously. Fail closed if the
        // driver cannot expose just the output side of this device.
        for _ in 0..<40 {
            if Self.streams(id,kAudioObjectPropertyScopeInput)==0 &&
                Self.streams(id,kAudioObjectPropertyScopeOutput)>0 && Self.current==target {
                aggregate=id
                return
            }
            Thread.sleep(forTimeInterval:0.012)
        }
        AudioHardwareDestroyAggregateDevice(id)
        throw Failure.unavailable
    }
    func bind(_ queue:AudioQueueRef)throws {
        guard aggregate != 0 else {return}
        var selected=uid as CFString
        let result=withUnsafePointer(to:&selected) {
            AudioQueueSetProperty(queue,kAudioQueueProperty_CurrentDevice,$0,UInt32(MemoryLayout<CFString>.size))
        }
        guard result==noErr else {throw Failure.unavailable}
    }
    deinit {if aggregate != 0 {AudioHardwareDestroyAggregateDevice(aggregate)}}
}
