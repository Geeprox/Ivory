import AVFoundation
import QuartzCore

extension Lesson {
    func useMicrophone(_ value:Bool) {
        micRequest+=1
        let request=micRequest
        if !value {
            if micLive {pause()}
            micEnabled=false;micNote=nil;return
        }
        let resume=playing && mode != .show
        if resume {pause()}
        AVCaptureDevice.requestAccess(for:.audio){[weak self] granted in
            DispatchQueue.main.async {
                guard let self,self.micRequest==request else {return}
                self.micEnabled=granted
                guard granted else {
                    self.message="未获麦克风权限。可在系统设置的「隐私与安全性」中开启，也可用 MIDI 或电脑键盘。"
                    return
                }
                if resume && !self.playing {self.play()}
            }
        }
    }
    func startListening() {
        guard micEnabled,mode != .show,!original else {return}
        guard !cues.contains(where:{(lower..<upper).contains($0.time) && $0.pitches.count>1}) else {
            flash("这段有同时按下的和弦，麦克风已暂停。可改用单手或钢琴主线。")
            return
        }
        do {
            micNote=nil
            try microphone.start(key:{[weak self] event in
                guard let self,self.playing,self.micLive,!self.report else {return}
                if event.velocity>0 {self.micNote=event.key}
                self.key(event.key,event.velocity,stamp:event.stamp,acoustic:true)
            },failure:{[weak self] text in self?.pause();self?.message=text})
            micLive=true;results.acoustic=true
        } catch {
            micEnabled=false;micLive=false
            message="麦克风未能启动。"+error.localizedDescription
        }
    }
    func stopListening() {
        if micLive {microphone.stop()}
        micLive=false;micNote=nil
    }
}
