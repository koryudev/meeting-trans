import Foundation

struct SessionClock: Sendable {
    let origin: Double
    private var pausedAt: Double?
    private var excluded: Double = 0

    init(origin: Double) { self.origin = origin }

    func seconds(at time: Double) -> Double {
        max(0, (pausedAt ?? time) - origin - excluded)
    }

    func milliseconds(at time: Double) -> Int64 {
        Int64((seconds(at: time) * 1000).rounded())
    }

    mutating func pause(at time: Double) {
        guard pausedAt == nil else { return }
        pausedAt = max(origin, time)
    }

    mutating func resume(at time: Double) {
        guard let pausedAt else { return }
        excluded += max(0, time - pausedAt)
        self.pausedAt = nil
    }
}

protocol MeetingAudioArchive: Sendable {
    /// Called from capture. Enqueue bounded writer work and return promptly.
    func receive(_ chunk: PCMChunk)
    func pause() async throws
    func finish() async throws
}

/// Serializes admission with pause/stop. No encoding or inference runs here.
final class SessionAudioInput: @unchecked Sendable {
    private struct Epoch {
        let id: UUID
        let start: Double
        let clock: SessionClock
        var sourceStarts: [AudioSource: Double]
        var end: Double?
    }

    private let lock = NSLock()
    private let deliver: @Sendable (PCMChunk) -> Void
    private var epoch: Epoch?
    private var lastSampleEnd = -Double.infinity
    private var acceptedSamples = false
    private var denoise: Bool
    private var microphone: MicrophoneFilter?

    func setDenoising(_ enabled: Bool) {
        lock.withLock {
            denoise = enabled
            microphone = nil
        }
    }

    func resetMicrophone() { lock.withLock { microphone = nil } }

    var receivedAudio: Bool { lock.withLock { acceptedSamples } }

    init(denoise: Bool = true, deliver: @escaping @Sendable (PCMChunk) -> Void) {
        self.denoise = denoise
        self.deliver = deliver
    }

    func open(id: UUID, at time: Double, clock: SessionClock, mutedSources: Set<AudioSource> = []) {
        lock.withLock {
            let start = max(time, lastSampleEnd)
            let sources = AudioSource.allCases.filter { !mutedSources.contains($0) }
            epoch = Epoch(id: id, start: start, clock: clock,
                          sourceStarts: Dictionary(uniqueKeysWithValues: sources.map { ($0, start) }))
        }
    }

    /// Reject queued callbacks while muted and trim delayed buffers across the unmute boundary.
    func setMuted(_ muted: Bool, source: AudioSource, at time: Double) {
        lock.withLock {
            guard let start = epoch?.start else { return }
            epoch?.sourceStarts[source] = muted ? nil : max(time, start)
            if source == .microphone { microphone = nil }
        }
    }

    /// Let a buffer already admitted before the button press end on its last sample.
    func freeze(at time: Double) -> Double {
        lock.withLock {
            let boundary = max(time, lastSampleEnd)
            epoch?.end = boundary
            return boundary
        }
    }

    func close() { lock.withLock { epoch = nil; microphone = nil } }

    func receive(_ chunk: PCMChunk, epochID: UUID) {
        lock.withLock {
            guard let epoch, epoch.id == epochID, let start = epoch.sourceStarts[chunk.source], chunk.pts.isFinite,
                  chunk.rate >= 8_000, chunk.rate <= 384_000, !chunk.samples.isEmpty else { return }
            let framesBeforeStart = max(0, ((start - chunk.pts) * chunk.rate).rounded(.up))
            guard framesBeforeStart < Double(chunk.samples.count) else { return }
            let first = Int(framesBeforeStart)
            let pts = max(start, chunk.pts + Double(first) / chunk.rate)
            var last = chunk.samples.count
            if let end = epoch.end {
                let frames = ((end - pts) * chunk.rate).rounded(.down)
                guard frames > 0 else { return }
                last = first + Int(min(frames, Double(last - first)))
            }
            var samples = first == 0 && last == chunk.samples.count
                ? chunk.samples : Array(chunk.samples[first..<last])
            lastSampleEnd = max(lastSampleEnd, pts + Double(samples.count) / chunk.rate)
            if denoise && chunk.source == .microphone {
                if microphone?.continues(rate: chunk.rate, at: pts) != true {
                    microphone = MicrophoneFilter(rate: chunk.rate)
                }
                if let microphone { samples = microphone.process(samples, at: pts) }
            }
            acceptedSamples = true
            deliver(PCMChunk(source: chunk.source, rate: chunk.rate, pts: epoch.clock.seconds(at: pts),
                             samples: samples))
        }
    }
}
