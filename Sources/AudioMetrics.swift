import AudioToolbox
import AVFoundation
import CoreMedia
import Darwin
import Foundation
import ScreenCaptureKit

/// Core Audio input timestamps and this clock use the same Mach host timebase.
enum AudioHostClock {
    static func seconds(at hostTime: UInt64) -> Double {
        AVAudioTime.seconds(forHostTime: hostTime)
    }

    static func now() -> Double { seconds(at: mach_absolute_time()) }
}

enum AudioSource: String, CaseIterable, Codable, Sendable {
    case desktop, microphone

    var label: String { self == .desktop ? ui("App", "Ứng dụng") : ui("Mic", "Micro") }
}

struct SourceStats: Codable {
    var buffers = 0
    var frames = 0
    var nonSilentBuffers = 0
    var unreadableBuffers = 0
    var firstPTS: Double?
    var lastPTS: Double?
    var lastArrival: TimeInterval?
    var lastReadableArrival: TimeInterval?
    var firstReadablePTS: Double?
    var lastReadableEnd: Double?
    var rms: Double = 0
    var maxRMS: Double = 0
    var tone997Buffers = 0
    var tone431Buffers = 0
    var maxTone997: Double = 0
    var maxTone431: Double = 0
    var coherent431Windows = 0
    var maxCoherent431: Double = 0
    var maxCoherent431SNR: Double = 0
}

struct CaptureStats: Codable {
    var desktop = SourceStats()
    var microphone = SourceStats()
    var overlapSeconds: Double = 0
    var taggedOverlapSeconds: Double = 0
}

private struct Measurement {
    let rms: Double
    let tone997: Double
    let tone431: Double
    let coherent: [ToneBin]
    let mono: [Float]
}

private struct ToneBin {
    var real = 0.0
    var imaginary = 0.0
}

private let probeBins = [431.0, 427.0, 435.0]

private func measure(_ buffers: UnsafeMutableAudioBufferListPointer, frames: Int, format: AudioStreamBasicDescription,
                     testTones: Bool, coherentPTS: Double? = nil, collectSpeech: Bool = false) -> Measurement? {
    let bytes = Int(format.mBitsPerChannel / 8)
    let floatingPoint = format.mFormatFlags & kAudioFormatFlagIsFloat != 0
    guard format.mFormatID == kAudioFormatLinearPCM,
          (floatingPoint && bytes == 4) || (!floatingPoint && bytes == 2),
          format.mFormatFlags & kAudioFormatFlagIsBigEndian == 0 else { return nil }
    func sample(_ data: UnsafeMutableRawPointer, _ index: Int) -> Double {
        floatingPoint
            ? Double(data.load(fromByteOffset: index * bytes, as: Float.self))
            : Double(data.load(fromByteOffset: index * bytes, as: Int16.self)) / 32768
    }
    var power = 0.0
    var count = 0
    var tones = [0.0, 0.0]
    var coherent = probeBins.map { _ in ToneBin() }
    var mono = collectSpeech ? [Float](repeating: 0, count: frames) : []
    let totalChannels = Float(max(1, format.mChannelsPerFrame))
    var strongest: (data: UnsafeMutableRawPointer, offset: Int, stride: Int, length: Int, power: Double)?
    for (bufferIndex, buffer) in buffers.enumerated() {
        guard let data = buffer.mData else { continue }
        let channels = Int(buffer.mNumberChannels)
        guard channels > 0 else { continue }
        let length = min(Int(buffer.mDataByteSize) / bytes, frames * channels)
        var real = [0.0, 0.0]
        var imaginary = [0.0, 0.0]
        var channelSum = [Double](repeating: 0, count: channels)
        var channelCount = [Int](repeating: 0, count: channels)
        var bufferPower = 0.0
        for index in 0..<length {
            let value = sample(data, index)
            guard value.isFinite else { continue }
            let channel = index % channels
            if collectSpeech { mono[index / channels] += Float(value) / totalChannels }
            bufferPower += value * value
            channelSum[channel] += value
            channelCount[channel] += 1
            count += 1
            if testTones && channel == 0 {
                let seconds = Double(index / channels) / format.mSampleRate
                for (bin, frequency) in [997.0, 431.0].enumerated() {
                    let phase = 2 * Double.pi * frequency * seconds
                    real[bin] += value * cos(phase)
                    imaginary[bin] += value * sin(phase)
                }
                if bufferIndex == 0, let coherentPTS {
                    let time = coherentPTS.truncatingRemainder(dividingBy: 1) + seconds
                    for (bin, frequency) in probeBins.enumerated() {
                        let phase = 2 * Double.pi * frequency * time
                        coherent[bin].real += value * cos(phase)
                        coherent[bin].imaginary += value * sin(phase)
                    }
                }
            }
        }
        for channel in channelSum.indices where channelCount[channel] > 0 {
            bufferPower -= channelSum[channel] * channelSum[channel] / Double(channelCount[channel])
        }
        power += max(0, bufferPower)
        if testTones && length >= channels {
            for bin in tones.indices {
                tones[bin] = max(tones[bin], 2 * hypot(real[bin], imaginary[bin])
                                 / Double(length / channels))
            }
        }
    }
    guard count > 0 else { return nil }
    // The meter measures each channel separately. Opposite polarities can
    // cancel during downmix even when both channels carry clear speech.
    if collectSpeech, totalChannels > 1, power > 0 {
        let monoPower = mono.reduce(0.0) { $0 + Double($1) * Double($1) }
        if monoPower * Double(count) < 0.04 * power * Double(frames) {
            // Only rescan the channels on a severe (>14 dB) drop.
            for buffer in buffers {
                guard let data = buffer.mData, buffer.mNumberChannels > 0 else { continue }
                let channels = Int(buffer.mNumberChannels)
                let length = min(Int(buffer.mDataByteSize) / bytes, frames * channels)
                for channel in 0..<channels {
                    var sum = 0.0, square = 0.0, n = 0.0
                    for index in stride(from: channel, to: length, by: channels) {
                        let value = sample(data, index)
                        guard value.isFinite else { continue }
                        sum += value
                        square += value * value
                        n += 1
                    }
                    let energy = n > 0 ? square - sum * sum / n : 0
                    if energy > (strongest?.power ?? 0) {
                        strongest = (data, channel, channels, length, energy)
                    }
                }
            }
            if let best = strongest {
                for frame in mono.indices {
                    let index = frame * best.stride + best.offset
                    let value = index < best.length ? sample(best.data, index) : 0
                    mono[frame] = value.isFinite ? Float(value) : 0
                }
            }
        }
    }
    return Measurement(rms: sqrt(power / Double(count)),
                       tone997: tones[0], tone431: tones[1], coherent: coherent, mono: mono)
}

// A single serial queue handles both callbacks. Only the most recent pending PTS
// ranges are needed for intersection. No PCM survives the callback.
private struct Overlap {
    private var desktop: [Range<Double>] = []
    private var microphone: [Range<Double>] = []
    private(set) var seconds: Double = 0

    mutating func add(_ interval: Range<Double>, source: AudioSource) {
        switch source {
        case .desktop: Self.add(interval, own: &desktop, other: &microphone, seconds: &seconds)
        case .microphone: Self.add(interval, own: &microphone, other: &desktop, seconds: &seconds)
        }
    }

    private static func add(_ interval: Range<Double>, own: inout [Range<Double>],
                            other: inout [Range<Double>], seconds: inout Double) {
        let start = max(interval.lowerBound, own.last?.upperBound ?? interval.lowerBound)
        guard start < interval.upperBound else { return }
        let current = start..<interval.upperBound
        for previous in other {
            seconds += max(0, min(current.upperBound, previous.upperBound)
                           - max(current.lowerBound, previous.lowerBound))
        }
        own.append(current)
        own.removeAll { $0.upperBound < start - 3 }
        other.removeAll { $0.upperBound <= start }
    }
}

final class AudioMetrics: NSObject, SCStreamOutput, SCStreamDelegate {
    let queue = DispatchQueue(label: "meeting-trans.audio")
    var onUnexpectedStop: ((Error) -> Void)?
    private let testTones: Bool
    private let speech: ((PCMChunk) -> Void)?
    private var stats = CaptureStats()
    private var overlap = Overlap()
    private var taggedOverlap = Overlap()
    private var micBins = probeBins.map { _ in ToneBin() }
    private var micWindowStart: Double?
    private var micWindowFrames = 0
    private var active = true

    init(testTones: Bool, speech: ((PCMChunk) -> Void)? = nil) {
        self.testTones = testTones
        self.speech = speech
    }

    func snapshot() -> CaptureStats { queue.sync { stats } }

    func clearInput(_ source: AudioSource) {
        queue.sync {
            if source == .desktop { stats.desktop = SourceStats() }
            else { stats.microphone = SourceStats() }
        }
    }

    func beginInput(_ source: AudioSource) {
        queue.sync {
            let key = source == .desktop ? \CaptureStats.desktop : \CaptureStats.microphone
            stats[keyPath: key].firstReadablePTS = nil
            stats[keyPath: key].lastReadableArrival = nil
            stats[keyPath: key].rms = 0
            if source == .microphone {
                micWindowStart = nil
                micWindowFrames = 0
                micBins = probeBins.map { _ in ToneBin() }
            }
        }
    }

    func freeze() -> CaptureStats {
        queue.sync {
            active = false
            return stats
        }
    }

    func stream(_ stream: SCStream, didStopWithError error: Error) {
        onUnexpectedStop?(error)
    }

    func stream(_ stream: SCStream, didOutputSampleBuffer sample: CMSampleBuffer,
                of type: SCStreamOutputType) {
        guard active else { return }
        let source: AudioSource
        switch type {
        case .audio: source = .desktop
        case .microphone: source = .microphone
        default: return
        }

        let frames = sample.numSamples
        let format = sample.formatDescription?.audioStreamBasicDescription
        let pts = sample.presentationTimeStamp.seconds
        let levels = try? sample.withAudioBufferList { buffers, _ -> Measurement? in
            guard sample.isValid, frames > 0, let format, format.mSampleRate > 0 else { return nil }
            return measure(buffers, frames: frames, format: format, testTones: testTones,
                           coherentPTS: source == .microphone && pts.isFinite ? pts : nil,
                           collectSpeech: speech != nil)
        }
        update(source, frames: frames, pts: pts,
               rate: format?.mSampleRate ?? 0, levels: levels)
    }

    func microphoneInput(_ buffer: AVAudioPCMBuffer, time: AVAudioTime) {
        let format = buffer.format.streamDescription.pointee
        let frames = Int(buffer.frameLength)
        guard frames > 0, format.mSampleRate > 0 else { return }
        let pts = time.isHostTimeValid ? AudioHostClock.seconds(at: time.hostTime) : .nan
        let levels = measure(UnsafeMutableAudioBufferListPointer(buffer.mutableAudioBufferList),
                             frames: frames, format: format, testTones: testTones,
                             coherentPTS: pts.isFinite ? pts : nil, collectSpeech: speech != nil)
        queue.async {
            guard self.active else { return }
            self.update(.microphone, frames: frames, pts: pts, rate: format.mSampleRate, levels: levels)
        }
    }

    func desktopTap(_ data: UnsafePointer<AudioBufferList>, time: AudioTimeStamp, format: AudioStreamBasicDescription) {
        guard active, format.mSampleRate > 0, format.mBytesPerFrame > 0 else { return }
        let buffers = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: data))
        guard let first = buffers.first else { return }
        let frames = Int(first.mDataByteSize / format.mBytesPerFrame)
        guard frames > 0 else { return }
        let levels = measure(buffers, frames: frames, format: format, testTones: testTones,
                             collectSpeech: speech != nil)
        let pts = time.mFlags.contains(.hostTimeValid) ? AudioHostClock.seconds(at: time.mHostTime) : .nan
        update(.desktop, frames: frames, pts: pts, rate: format.mSampleRate, levels: levels)
    }

    private func update(_ source: AudioSource, frames: Int, pts: Double, rate: Double, levels: Measurement?) {
        let key = source == .desktop ? \CaptureStats.desktop : \CaptureStats.microphone
        var current = stats[keyPath: key]
        current.buffers += 1
        current.frames += frames
        current.lastArrival = AudioHostClock.now()
        defer { stats[keyPath: key] = current }

        if pts.isFinite {
            current.firstPTS = current.firstPTS ?? pts
            current.lastPTS = pts
        }
        guard let levels, rate > 0, pts.isFinite else {
            current.unreadableBuffers += 1
            return
        }
        current.lastReadableArrival = current.lastArrival
        current.firstReadablePTS = current.firstReadablePTS ?? pts
        current.lastReadableEnd = pts + Double(frames) / rate
        if !levels.mono.isEmpty {
            speech?(PCMChunk(source: source, rate: rate, pts: pts, samples: levels.mono))
        }

        current.rms = levels.rms
        current.maxRMS = max(current.maxRMS, levels.rms)
        if levels.rms >= 0.001 { current.nonSilentBuffers += 1 }
        let has997 = levels.tone997 >= 0.002 && levels.tone997 >= levels.rms * 0.25
        let has431 = levels.tone431 >= 0.002 && levels.tone431 >= levels.rms * 0.25
        if has997 { current.tone997Buffers += 1 }
        if has431 { current.tone431Buffers += 1 }
        current.maxTone997 = max(current.maxTone997, levels.tone997)
        current.maxTone431 = max(current.maxTone431, levels.tone431)
        if pts.isFinite {
            let interval = pts..<(pts + Double(frames) / rate)
            if levels.rms >= 0.001 {
                overlap.add(interval, source: source)
                stats.overlapSeconds = overlap.seconds
            }
            if source == .desktop && has997 {
                taggedOverlap.add(interval, source: source)
                stats.taggedOverlapSeconds = taggedOverlap.seconds
            }
            if source == .microphone && testTones {
                updateMicProbe(interval, frames: frames, rate: rate, levels: levels, stats: &current)
            }
        }
    }

    private func updateMicProbe(_ interval: Range<Double>, frames: Int, rate: Double,
                                levels: Measurement, stats current: inout SourceStats) {
        let start = micWindowStart ?? interval.lowerBound
        if abs(interval.lowerBound - (start + Double(micWindowFrames) / rate)) > 0.02 {
            micWindowFrames = 0
            micWindowStart = interval.lowerBound
            micBins = probeBins.map { _ in ToneBin() }
        } else {
            micWindowStart = start
        }
        for bin in micBins.indices {
            micBins[bin].real += levels.coherent[bin].real
            micBins[bin].imaginary += levels.coherent[bin].imaginary
        }
        micWindowFrames += frames
        guard micWindowFrames >= Int(rate * 0.5), let micWindowStart else { return }
        let amplitudes = micBins.map { 2 * hypot($0.real, $0.imaginary) / Double(micWindowFrames) }
        let ratio = amplitudes[0] / max(0.000_001, amplitudes[1], amplitudes[2])
        current.maxCoherent431 = max(current.maxCoherent431, amplitudes[0])
        current.maxCoherent431SNR = max(current.maxCoherent431SNR, 20 * log10(max(0.000_001, ratio)))
        if amplitudes[0] >= 0.000_12 && ratio >= 3 {
            current.coherent431Windows += 1
            taggedOverlap.add(micWindowStart..<interval.upperBound, source: .microphone)
            stats.taggedOverlapSeconds = taggedOverlap.seconds
        }
        micBins = probeBins.map { _ in ToneBin() }
        micWindowFrames = 0
        self.micWindowStart = nil
    }
}
