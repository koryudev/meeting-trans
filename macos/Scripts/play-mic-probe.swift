import AVFoundation
import CoreAudio
import Foundation

func stringProperty(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector) -> String? {
    var address = AudioObjectPropertyAddress(mSelector: selector, mScope: kAudioObjectPropertyScopeGlobal,
                                             mElement: kAudioObjectPropertyElementMain)
    var value: Unmanaged<CFString>?
    var bytes = UInt32(MemoryLayout.size(ofValue: value))
    guard AudioObjectGetPropertyData(object, &address, 0, nil, &bytes, &value) == noErr else { return nil }
    return value?.takeRetainedValue() as String?
}

let args = CommandLine.arguments
guard args.count == 3 else {
    fatalError("Usage: swift Scripts/play-mic-probe.swift build/tones/431.wav 'External Headphones'")
}
let system = AudioObjectID(kAudioObjectSystemObject)
var address = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDevices, mScope: kAudioObjectPropertyScopeGlobal,
                                         mElement: kAudioObjectPropertyElementMain)
var bytes: UInt32 = 0
guard AudioObjectGetPropertyDataSize(system, &address, 0, nil, &bytes) == noErr else { fatalError("No audio devices") }
var devices = [AudioObjectID](repeating: 0, count: Int(bytes) / MemoryLayout<AudioObjectID>.stride)
guard !devices.isEmpty,
      (devices.withUnsafeMutableBytes { AudioObjectGetPropertyData(system, &address, 0, nil, &bytes, $0.baseAddress!) }) == noErr,
      let device = devices.first(where: { stringProperty($0, kAudioObjectPropertyName) == args[2] }),
      let uid = stringProperty(device, kAudioDevicePropertyDeviceUID) else { fatalError("Audio device unavailable") }

let player = try AVAudioPlayer(contentsOf: URL(fileURLWithPath: args[1]))
player.currentDevice = uid
guard player.play() else { fatalError("Could not start probe playback") }
print("\(ISO8601DateFormatter().string(from: .now)) played fixture via \(args[2])")
while player.isPlaying { RunLoop.current.run(until: .now.addingTimeInterval(0.1)) }
