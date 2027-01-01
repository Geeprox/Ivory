import AVFoundation
import QuartzCore

protocol ListeningInput:AnyObject {
    func start(polyphonic:Bool,key:@escaping (PitchFollower.Event)->Void,failure:@escaping (String)->Void)throws
    func stop()
}

extension AcousticInput:ListeningInput {}

extension Lesson {
    func setActive(_ active:Bool) {
        activeWindow=active
        if !active {
            releaseComputer()
            if micLive {pause()}
        }
    }
    func useMicrophone(_ value:Bool) {
        if !value {
            micRequest=nil
            if micLive {pause()}
            micEnabled=false;return
        }
        guard !micEnabled,micRequest==nil,activeWindow else {return}
        let resume=playing && mode != .show
        if resume {pause()}
        let request=UUID(),context=auditionID
        micRequest=request
        AVCaptureDevice.requestAccess(for:.audio){[weak self] granted in
            DispatchQueue.main.async {
                guard let self,self.micRequest==request else {return}
                self.micRequest=nil
                guard self.auditionID==context else {return}
                self.micEnabled=granted
                guard granted else {
                    self.message="未获麦克风权限。可在系统设置的「隐私与安全性」中开启，也可用 MIDI 或电脑键盘。"
                    return
                }
                if resume && self.activeWindow && !self.playing {self.play()}
            }
        }
    }
    func startListening()->Bool {
        let context=auditionID
        let chords=cues.contains{(lower..<upper).contains($0.time) && $0.pitches.count>1}
        do {
            try microphone.start(polyphonic:chords,key:{[weak self] event in
                guard let self,self.auditionID==context,self.playing,self.micLive,!self.report else {return}
                self.key(event.key,event.velocity,stamp:event.stamp,acoustic:true)
            },failure:{[weak self] text in
                guard let self,self.auditionID==context,self.micLive else {return}
                self.pause()
                self.results.interrupted=true
                self.message=text
            })
            micLive=true;results.acoustic=true
            return true
        } catch {
            microphone.stop()
            micLive=false
            message="麦克风未能启动。"+error.localizedDescription+" 按空格重试，或在「琴键与输入」中关闭听琴。"
            return false
        }
    }
    func stopListening() {
        if micLive {microphone.stop()}
        micLive=false
    }
    var heardNotes:String {
        guard !memory,!pressed.isEmpty else {return "听琴"}
        let keys=pressed.sorted().prefix(3).map(Keys.name).joined(separator:" ")
        return pressed.count>3 ? keys+"…":keys
    }
}
