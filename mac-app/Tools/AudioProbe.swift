import Foundation
import CoreAudio

func streams(_ id: AudioDeviceID, _ scope: AudioObjectPropertyScope) -> Int {
    var address = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyStreams, mScope: scope, mElement: kAudioObjectPropertyElementMain)
    var size: UInt32 = 0
    guard AudioObjectGetPropertyDataSize(id, &address, 0, nil, &size) == noErr else { return 0 }
    return Int(size) / MemoryLayout<AudioStreamID>.size
}
var address = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDevices, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
var size: UInt32 = 0
guard AudioObjectGetPropertyDataSize(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size) == noErr else { fatalError("Cannot enumerate CoreAudio devices") }
var devices = [AudioDeviceID](repeating: 0, count: Int(size) / MemoryLayout<AudioDeviceID>.size)
let result = devices.withUnsafeMutableBytes { AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, $0.baseAddress!) }
guard result == noErr else { fatalError("Cannot read CoreAudio device list") }
var found = false
for device in devices {
    var nameAddress = AudioObjectPropertyAddress(mSelector: kAudioObjectPropertyName, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
    let name = UnsafeMutablePointer<CFString?>.allocate(capacity: 1)
    name.initialize(to: nil)
    defer { name.deinitialize(count: 1); name.deallocate() }
    var nameSize = UInt32(MemoryLayout<CFString?>.size)
    guard AudioObjectGetPropertyData(device, &nameAddress, 0, nil, &nameSize, name) == noErr, let value = name.pointee else { continue }
    let text = value as String
    if text == "Vibe Key 麦克风" {
        found = true
        print("\(text): input_streams=\(streams(device, kAudioDevicePropertyScopeInput)), output_streams=\(streams(device, kAudioDevicePropertyScopeOutput))")
    }
}
if !found { print("Vibe Key microphone not enumerated") }
print("Read-only probe; no audio capture, playback or default-device changes performed")
