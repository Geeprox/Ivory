import AudioToolbox
import Foundation
import CoreAudio

/// A duplex virtual output (e.g. a TV loopback driver) also publishes input
/// streams. On macOS, creating an IOProc on that device may synchronously ask
/// TCC for microphone access *before* the client can disable its input streams.
/// A private, non-persistent playback aggregate keeps the same destination.
/// Never change the system default, volume, mute, sample rate or input device.
final class PlaybackRoute {
    // HAL can announce a temporary endpoint and restore the same default
    // while AudioQueue still owns its device lock. Return from the listener
    // before touching the queue and service only the last notification.
    final class Changes {
        private var pending:DispatchWorkItem?
        func notify(on queue:DispatchQueue,settled:@escaping ()->Void) {
            dispatchPrecondition(condition:.onQueue(queue))
            pending?.cancel()
            let work=DispatchWorkItem(block:settled)
            pending=work
            queue.asyncAfter(deadline:.now()+0.45,execute:work)
        }
        func needsRestart(bound:AudioObjectID?,current:AudioObjectID,running:@autoclosure ()->Bool)->Bool {
            bound != current || !running()
        }
    }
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
    static var display:AudioObjectID {value(system,kAudioHardwarePropertyDefaultSystemOutputDevice)}
    static var displayAddress:AudioObjectPropertyAddress {address(kAudioHardwarePropertyDefaultSystemOutputDevice)}
    static func streams(_ id:AudioObjectID,_ scope:AudioObjectPropertyScope)->Int {
        var a=address(kAudioDevicePropertyStreams,scope),n:UInt32=0
        return AudioObjectGetPropertyDataSize(id,&a,0,nil,&n)==noErr ? Int(n)/4 : -1
    }
    let target:AudioObjectID
    private let systemOutput:AudioObjectID
    private(set) var correction:DisplayResponse?
    var displayChanged:Bool {
        systemOutput != Self.display && (correction != nil || FileManager.default.fileExists(atPath:DisplayResponse.url.path))
    }
    private(set) var aggregate=AudioObjectID(0)
    private var verificationDisplay:CFString?
    private let uid=UUID().uuidString
    enum Failure:Error {case unavailable}
    init() throws {
        target=Self.current
        systemOutput=Self.display
        guard target != 0 else {throw Failure.unavailable}
        let type=Self.value(target,kAudioDevicePropertyTransportType)
        // Match both ends of a measured relay. A TV connected to the Mac
        // is not evidence that the current output goes through that TV.
        correction=Self.response(target,type,systemOutput)
        // A system-wide recording can contain both a virtual output and
        // its delayed HDMI relay. A verification launch can address the
        // same display once. Never edit a HAL default or persist its ID.
        let arguments=ProcessInfo.processInfo.arguments
        let prefix="--verify-display="
        if let option=arguments.first(where:{$0.hasPrefix(prefix)}),LaunchCheck.nonce != nil {
            guard let display=AudioObjectID(option.dropFirst(prefix.count)),display != 0,
                  type==kAudioDeviceTransportTypeVirtual,
                  display==systemOutput,
                  [kAudioDeviceTransportTypeHDMI,kAudioDeviceTransportTypeDisplayPort].contains(Self.value(display,kAudioDevicePropertyTransportType)),
                  Self.streams(display,kAudioObjectPropertyScopeInput)==0,
                  Self.streams(display,kAudioObjectPropertyScopeOutput)>0 else {throw Failure.unavailable}
            verificationDisplay=try Self.deviceUID(display)
            return
        }
        guard type==kAudioDeviceTransportTypeVirtual || type==kAudioDeviceTransportTypeAggregate,
              Self.streams(target,kAudioObjectPropertyScopeInput) != 0 else {return}
        let output=try Self.deviceUID(target)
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
    private static func response(_ output:AudioObjectID,_ transport:UInt32,_ screen:AudioObjectID)->DisplayResponse? {
        let url=DisplayResponse.url
        guard screen != 0,output==screen || transport==kAudioDeviceTransportTypeVirtual,
              let file=try? url.resourceValues(forKeys:[.isRegularFileKey,.isSymbolicLinkKey,.fileSizeKey]),
              file.isRegularFile==true,file.isSymbolicLink==false,(file.fileSize ?? Int.max)<=4096,
              [kAudioDeviceTransportTypeHDMI,kAudioDeviceTransportTypeDisplayPort].contains(value(screen,kAudioDevicePropertyTransportType)),
              streams(screen,kAudioDevicePropertyScopeInput)==0,streams(screen,kAudioDevicePropertyScopeOutput)>0,
              let port=try? deviceUID(output),let panel=try? deviceUID(screen),
              let data=try? Data(contentsOf:url) else {return nil}
        let key=DisplayResponse.identity(output:port as String,display:panel as String)
        return DisplayResponse.decode(data,for:key)
    }
    private static func deviceUID(_ id:AudioObjectID)throws->CFString {
        var a=address(kAudioDevicePropertyDeviceUID),n=UInt32(MemoryLayout<CFString>.size)
        var key:Unmanaged<CFString>?
        guard AudioObjectGetPropertyData(id,&a,0,nil,&n,&key)==noErr,
              let output=key?.takeRetainedValue() else {throw Failure.unavailable}
        return output
    }
    func bind(_ queue:AudioQueueRef)throws {
        guard aggregate != 0 || verificationDisplay != nil else {return}
        var selected=verificationDisplay ?? (uid as CFString)
        let result=withUnsafePointer(to:&selected) {
            AudioQueueSetProperty(queue,kAudioQueueProperty_CurrentDevice,$0,UInt32(MemoryLayout<CFString>.size))
        }
        guard result==noErr else {throw Failure.unavailable}
    }
    deinit {if aggregate != 0 {AudioHardwareDestroyAggregateDevice(aggregate)}}
}
