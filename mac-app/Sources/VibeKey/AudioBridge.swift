import AVFoundation
import AudioToolbox
import CoreAudio
import Foundation

struct AudioRoute: Identifiable {
    var id: AudioDeviceID
    /// 系统报告的设备名（kAudioObjectPropertyName），由驱动/固件注册，通常只读。
    var name: String
    var uid: String
    /// 用户在 Vibe Key 里起的显示别名；为空时显示系统名。
    var alias: String? = nil
    var title: String { alias ?? name }
}

/// 回环设备的显示别名。只影响 Vibe Key 里的显示，不改动系统设备名。
enum RouteAlias {
    private static let prefix = "routeAlias:"
    static func name(for uid: String, defaults: UserDefaults = .standard) -> String? {
        guard let value = defaults.string(forKey: prefix + uid)?.trimmingCharacters(in: .whitespacesAndNewlines),
              !value.isEmpty else { return nil }
        return value
    }
    static func set(_ value: String?, for uid: String, defaults: UserDefaults = .standard) {
        let trimmed = value?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if trimmed.isEmpty { defaults.removeObject(forKey: prefix + uid) } else { defaults.set(trimmed, forKey: prefix + uid) }
    }
}
final class AudioBridge {
    private var engine: AVAudioEngine?
    private var player: AVAudioPlayerNode?
    private var generation = UUID()
    private var pending = 0
    private var finish: (() -> Void)?
    private var watchdog: DispatchWorkItem?
    var onFailure: ((String) -> Void)?
    static func routes() -> [AudioRoute] {
        var a = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDevices, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(AudioObjectID(kAudioObjectSystemObject), &a, 0, nil, &size) == noErr else { return [] }
        var ids = [AudioDeviceID](repeating: 0, count: Int(size) / 4)
        guard ids.withUnsafeMutableBytes({ AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &a, 0, nil, &size, $0.baseAddress!) }) == noErr else { return [] }
        func string(_ id: AudioDeviceID, _ property: AudioObjectPropertySelector) -> String {
            var a = AudioObjectPropertyAddress(mSelector: property, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
            let pointer = UnsafeMutablePointer<CFString?>.allocate(capacity: 1); pointer.initialize(to: nil)
            defer { pointer.deinitialize(count: 1); pointer.deallocate() }
            var size = UInt32(MemoryLayout<CFString?>.size)
            guard AudioObjectGetPropertyData(id, &a, 0, nil, &size, pointer) == noErr, let result = pointer.pointee else { return "" }
            return result as String
        }
        return ids.compactMap { id in
            let name = string(id, kAudioObjectPropertyName), uid = string(id, kAudioDevicePropertyDeviceUID)
            guard Self.isAcceptedLoopback(name: name, uid: uid) else { return nil }
            for scope in [kAudioDevicePropertyScopeInput,kAudioDevicePropertyScopeOutput] {
                var a = AudioObjectPropertyAddress(mSelector:kAudioDevicePropertyStreams,mScope:scope,mElement:kAudioObjectPropertyElementMain)
                var count:UInt32=0
                guard AudioObjectGetPropertyDataSize(id,&a,0,nil,&count)==noErr,count>0 else { return nil }
            }
            return AudioRoute(id: id, name: name, uid: uid, alias: nil)
        }
    }
    // Only our stable driver UID may receive Passport audio; names or aliases cannot redirect it.
    static func isAcceptedLoopback(name: String, uid: String) -> Bool {
        uid == MicrophoneDriver.uid
    }
    func prepare(uid: String) throws {
        if engine != nil { return }
        guard let route = Self.routes().first(where: { $0.uid == uid }) else { throw BridgeError.message("Vibe Key 麦克风尚未注册，请先安装独立麦克风组件") }
        let engine = AVAudioEngine(), player = AVAudioPlayerNode()
        guard let unit = engine.outputNode.audioUnit else { throw BridgeError.message("无法创建音频输出") }
        var id = route.id
        let status = AudioUnitSetProperty(unit, kAudioOutputUnitProperty_CurrentDevice, kAudioUnitScope_Global, 0, &id, UInt32(MemoryLayout.size(ofValue: id)))
        guard status == noErr else { throw BridgeError.message("选择音频输出失败：\(status)") }
        engine.attach(player)
        let format = AVAudioFormat(standardFormatWithSampleRate: 16000, channels: 1)!
        engine.connect(player, to: engine.mainMixerNode, format: format)
        engine.prepare(); try engine.start(); player.play()
        self.engine = engine; self.player = player; generation = UUID(); pending = 0
    }
    func enqueue(_ pcm: Data) throws {
        guard let player, let format = AVAudioFormat(standardFormatWithSampleRate: 16000, channels: 1), pending < 50,
              let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(pcm.count / 2)) else { throw BridgeError.message("音频队列不可用或积压超过一秒") }
        buffer.frameLength = buffer.frameCapacity
        for i in 0..<Int(buffer.frameLength) {
            let bits = UInt16(pcm[pcm.startIndex + i*2]) | UInt16(pcm[pcm.startIndex + i*2+1]) << 8
            buffer.floatChannelData![0][i] = Float(Int16(bitPattern: bits)) / 32768
        }
        pending += 1; let token = generation
        player.scheduleBuffer(buffer, completionCallbackType: .dataPlayedBack) { [weak self] _ in
            DispatchQueue.main.async {
                guard let self, self.generation == token else { return }
                self.pending -= 1
                if self.pending == 0, let finish = self.finish { self.finish = nil; self.watchdog?.cancel(); finish() }
            }
        }
    }
    func drain(_ completion: @escaping () -> Void) {
        if pending == 0 { completion(); return }
        finish = completion
        let token = generation
        let timeout = DispatchWorkItem { [weak self] in
            guard let self, self.generation == token, self.pending > 0 else { return }
            self.onFailure?("音频尾包排空超时，本次标记为中断")
        }
        watchdog = timeout; DispatchQueue.main.asyncAfter(deadline: .now() + 3, execute: timeout)
    }
    func stop() {
        watchdog?.cancel(); watchdog = nil; finish = nil; generation = UUID(); pending = 0
        player?.stop(); engine?.stop(); player = nil; engine = nil
    }
}
enum BridgeError: LocalizedError {
    case message(String)
    var errorDescription: String? { if case let .message(text) = self { return text }; return nil }
}
