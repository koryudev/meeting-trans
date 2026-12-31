import AVFoundation
import Foundation
import os

protocol AudioArchiveEncoder {
    func write(_ samples: ArraySlice<Float>) throws
    func finish() throws
}

final class AudioArchive: MeetingAudioArchive {
    typealias EncoderFactory = @Sendable (URL, Double) throws -> any AudioArchiveEncoder
    typealias BeforeReady = @Sendable (AudioChunkRecord) throws -> Void

    private static let windowMS: Int64 = 30_000
    fileprivate static let windowSeconds = Double(windowMS) / 1_000
    private let writers: [AudioSource: TrackWriter]
    private let finished = OSAllocatedUnfairLock(initialState: false)

    static func open(meetingID: UUID, store: MeetingStore, mode: InputMode,
                     onFailure: @escaping @Sendable (String) -> Void) async throws -> AudioArchive {
        try await Task.detached(priority: .userInitiated) {
            // Exercise the encoder in each actual track directory before opening capture.
            for source in AudioSource.allCases where mode.needsAppAudio || source == .microphone {
                let chunk = AudioChunkRecord(meetingID: meetingID, source: source, sequence: 0,
                                             startMS: 0, endMS: 1, state: .writing)
                let directory = try store.audioURL(for: chunk).deletingLastPathComponent()
                try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
                                                        attributes: [.posixPermissions: 0o700])
                let probe = directory.appendingPathComponent(".probe-\(UUID()).m4a")
                defer { _ = unlink(probe.path) }
                let encoder = try makeEncoder(url: probe, rate: 48_000)
                try encoder.write(Array(repeating: Float.zero, count: 2048)[...])
                try encoder.finish()
            }
            return try AudioArchive(meetingID: meetingID, store: store, onFailure: onFailure)
        }.value
    }

    convenience init(meetingID: UUID, store: MeetingStore,
                     onFailure: @escaping @Sendable (String) -> Void) throws {
        try self.init(meetingID: meetingID, store: store, onFailure: onFailure,
                      makeEncoder: { try Self.makeEncoder(url: $0, rate: $1) })
    }

    init(meetingID: UUID, store: MeetingStore, onFailure: @escaping @Sendable (String) -> Void,
         makeEncoder: @escaping EncoderFactory, beforeReady: @escaping BeforeReady = { _ in }) throws {
        let previous = try store.audioChunks(meetingID: meetingID)
        let reported = OSAllocatedUnfairLock(initialState: false)
        writers = try Dictionary(uniqueKeysWithValues: AudioSource.allCases.map { source in
            let records = previous.filter { $0.source == source }
            let (next, overflow) = (records.map(\.sequence).max() ?? -1).addingReportingOverflow(1)
            guard !overflow else { throw AudioArchiveError.sequenceExhausted }
            let writer = TrackWriter(meetingID: meetingID, source: source, store: store,
                                     sequence: next, previousEndMS: records.map(\.endMS).max(),
                                     makeEncoder: makeEncoder, beforeReady: beforeReady) { error in
                let notify = reported.withLock { sent in
                    guard !sent else { return false }
                    sent = true
                    return true
                }
                if notify { onFailure(ui("Recording error (\(source.rawValue)) · \(error.localizedDescription)", "Lỗi ghi âm (\(source.rawValue)): \(error.localizedDescription)")) }
            }
            return (source, writer)
        })
    }

    static func chunkIndex(ms: Int64) -> Int64 { ms / windowMS }

    static var settings: [String: Any] {
        [
            AVFormatIDKey: kAudioFormatMPEG4AAC,
            AVSampleRateKey: 48_000,
            AVNumberOfChannelsKey: 1,
            AVEncoderBitRateKey: 64_000
        ]
    }

    static func makeEncoder(url: URL, rate: Double) throws -> any AudioArchiveEncoder {
        try AACEncoder(url: url, rate: rate)
    }

    func receive(_ chunk: PCMChunk) {
        guard let span = SampleSpan(chunk), let writer = writers[chunk.source] else { return }
        finished.withLock { closed in
            if !closed { writer.enqueue(chunk, span: span) }
        }
    }

    /// Synchronous input for offline producers. Capture calls receive instead.
    func append(_ chunk: PCMChunk) throws {
        guard !chunk.samples.isEmpty else { return }
        guard let span = SampleSpan(chunk), let writer = writers[chunk.source] else {
            throw AudioArchiveError.invalidPCM
        }
        var result: Result<Void, Error>?
        let work = DispatchWorkItem { result = Result { try writer.consume(chunk, span: span) } }
        try finished.withLock { closed in
            guard !closed else { throw AudioArchiveError.closed }
            writer.queue.async(execute: work)
        }
        work.wait()
        try result!.get()
    }

    // The capture owner closes ingress before pause and resumes only after it returns.
    func pause() async throws { try await drain() }

    func finish() async throws {
        finished.withLock { $0 = true }
        try await drain()
    }

    private func drain() async throws {
        // Keep draining the other source even when one source has failed.
        let failure = await withTaskGroup(of: AudioArchiveError?.self) { group in
            for writer in writers.values { group.addTask { await writer.drain() } }
            var first: AudioArchiveError?
            for await error in group { first = first ?? error }
            return first
        }
        if let failure { throw failure }
    }
}

private enum AudioArchiveError: LocalizedError {
    case invalidPCM, closed, sequenceExhausted, overloaded, conversion, writer(String)

    var errorDescription: String? {
        switch self {
        case .invalidPCM: ui("Invalid PCM data.", "Dữ liệu PCM không hợp lệ.")
        case .closed: ui("The recording has already closed.", "Bản ghi âm đã đóng.")
        case .sequenceExhausted: ui("Recording file sequence limit reached.", "Đã hết số thứ tự tệp ghi âm.")
        case .overloaded: ui("The recorder cannot keep up with incoming audio.", "Bộ ghi âm không theo kịp nguồn.")
        case .conversion: ui("Cannot convert PCM audio.", "Không thể chuyển đổi dữ liệu PCM.")
        case .writer(let message): message
        }
    }
}

private struct SampleSpan: Sendable {
    let start: Double
    let end: Double

    init?(_ chunk: PCMChunk) {
        guard chunk.rate >= 8_000, chunk.rate <= 384_000, !chunk.samples.isEmpty,
              chunk.pts.isFinite, chunk.pts >= 0 else { return nil }
        let end = chunk.pts + Double(chunk.samples.count) / chunk.rate
        guard end > chunk.pts, end < Double(Int64.max / 1_001) else { return nil }
        self.start = chunk.pts
        self.end = end
    }
}

private final class TrackWriter: @unchecked Sendable {
    // Queue reservations include the work currently being processed. Coalesce
    // rejected buffers into one queued interval without retaining their samples.
    private struct Pending {
        var seconds = 0.0
        var count = 0
        var loss: Loss?
    }

    private struct Loss {
        var start: Double
        var end: Double
        var seconds: Double
    }

    private struct OpenFile {
        var record: AudioChunkRecord
        let rate: Double
        let temporary: URL
        let final: URL
        let encoder: any AudioArchiveEncoder
    }

    private static let capacitySeconds = 4.0
    private static let capacityBuffers = 512
    private static let fatalLossSeconds = 2.0
    private static let timestampTolerance = 0.001
    private let pending = OSAllocatedUnfairLock(initialState: Pending())
    private let clock = SessionClock(origin: 0)
    private let meetingID: UUID
    private let source: AudioSource
    private let store: MeetingStore
    private let makeEncoder: AudioArchive.EncoderFactory
    private let beforeReady: AudioArchive.BeforeReady
    private let onFailure: @Sendable (Error) -> Void
    let queue: DispatchQueue

    // Accessed only on queue, including file handles and error state.
    private var sequence: Int64
    private var sampleEnd: Double
    private var file: OpenFile?
    private var failure: AudioArchiveError?

    init(meetingID: UUID, source: AudioSource, store: MeetingStore, sequence: Int64,
         previousEndMS: Int64?, makeEncoder: @escaping AudioArchive.EncoderFactory,
         beforeReady: @escaping AudioArchive.BeforeReady, onFailure: @escaping @Sendable (Error) -> Void) {
        self.meetingID = meetingID
        self.source = source
        self.store = store
        self.sequence = sequence
        sampleEnd = Double(previousEndMS ?? 0) / 1_000
        self.makeEncoder = makeEncoder
        self.beforeReady = beforeReady
        self.onFailure = onFailure
        queue = DispatchQueue(label: "MeetingTrans.archive.\(source.rawValue)", qos: .userInitiated)
    }

    func enqueue(_ chunk: PCMChunk, span: SampleSpan) {
        let duration = Double(chunk.samples.count) / chunk.rate
        let mustStop = pending.withLock { state -> Bool in
            guard state.loss == nil, state.seconds + duration <= Self.capacitySeconds,
                  state.count < Self.capacityBuffers else {
                let previousLoss = state.loss?.seconds ?? 0
                if let loss = state.loss {
                    state.loss = Loss(start: min(loss.start, span.start), end: max(loss.end, span.end),
                                      seconds: loss.seconds + duration)
                } else {
                    state.loss = Loss(start: span.start, end: span.end, seconds: duration)
                    queue.async { [self] in
                        let lost = pending.withLock { state in
                            let loss = state.loss
                            state.loss = nil
                            return loss
                        }
                        if let lost { recordLoss(lost) }
                    }
                }
                return previousLoss < Self.fatalLossSeconds
                    && previousLoss + duration >= Self.fatalLossSeconds
            }
            state.seconds += duration
            state.count += 1
            queue.async { [self] in
                defer {
                    pending.withLock {
                        $0.seconds = max(0, $0.seconds - duration)
                        $0.count -= 1
                    }
                }
                _ = try? consume(chunk, span: span)
            }
            return false
        }
        if mustStop {
            // Keep notification independent of the encoder and persistence queue.
            // The queued loss handler still seals prior audio and records the gap.
            DispatchQueue.global(qos: .userInitiated).async { [onFailure] in
                onFailure(AudioArchiveError.overloaded)
            }
        }
    }

    func drain() async -> AudioArchiveError? {
        await withCheckedContinuation { continuation in
            queue.async { [self] in
                do { try seal() }
                catch { fail(error) }
                continuation.resume(returning: failure)
            }
        }
    }

    func consume(_ chunk: PCMChunk, span: SampleSpan) throws {
        if let failure {
            try? skip(until: span.end, reason: "writerFailure")
            throw failure
        }
        do { try write(chunk) }
        catch {
            fail(error)
            try? skip(until: span.end, reason: "writerFailure")
            throw error
        }
    }

    private func write(_ chunk: PCMChunk) throws {
        let offset = chunk.pts - sampleEnd
        var start = chunk.pts
        var first = 0
        if abs(offset) <= Self.timestampTolerance {
            start = sampleEnd
        } else if offset < 0 {
            let frames = (-offset * chunk.rate).rounded(.up)
            guard frames < Double(chunk.samples.count) else { return }
            first = Int(frames)
            start += frames / chunk.rate
        } else {
            try seal()
            try skip(until: start, reason: "captureDiscontinuity")
        }

        if let file, file.rate != chunk.rate { try seal() }
        while first < chunk.samples.count {
            let window = AudioArchive.windowSeconds
            // Use the sample grid for splitting. Millisecond rounding is for
            // persistence only and could otherwise rotate up to 0.5 ms early.
            let nearestBoundary = (start / window).rounded() * window
            if abs(start - nearestBoundary) < 1e-9 { start = nearestBoundary }
            let boundary = ((start / window).rounded(.down) + 1) * window
            let framesToBoundary = max(1, ((boundary - start) * chunk.rate - 1e-6).rounded(.up))
            let count = Int(min(Double(chunk.samples.count - first), framesToBoundary))
            let end = start + Double(count) / chunk.rate
            let rotates = count == Int(framesToBoundary)
            try write(chunk.samples[first..<(first + count)], rate: chunk.rate,
                      start: start, end: rotates ? boundary : end)
            sampleEnd = end
            first += count
            start = end
            if rotates { try seal() }
        }
    }

    private func write(_ samples: ArraySlice<Float>, rate: Double, start: Double, end: Double) throws {
        let endMS = clock.milliseconds(at: end)
        if file == nil {
            guard sequence < Int64.max else { throw AudioArchiveError.sequenceExhausted }
            let record = AudioChunkRecord(meetingID: meetingID, source: source, sequence: sequence,
                                          startMS: clock.milliseconds(at: start), endMS: endMS, state: .writing)
            let temporary = try store.audioURL(for: record, temporary: true)
            let final = try store.audioURL(for: record)
            try store.saveAudioChunk(record)
            sequence += 1
            do {
                try FileManager.default.createDirectory(at: temporary.deletingLastPathComponent(),
                                                         withIntermediateDirectories: true,
                                                         attributes: [.posixPermissions: 0o700])
                let encoder = try makeEncoder(temporary, rate)
                file = OpenFile(record: record, rate: rate, temporary: temporary, final: final, encoder: encoder)
            } catch {
                fail(error)
                reconcileFailure(record)
                sampleEnd = end
                throw error
            }
        }
        var active = file!
        do {
            if active.record.endMS != endMS {
                active.record.endMS = endMS
                try store.saveAudioChunk(active.record)
                file = active
            }
        } catch {
            // Leave the prior checkpoint and its readable prefix for startup recovery.
            try? active.encoder.finish()
            file = nil
            throw error
        }
        do { try active.encoder.write(samples) }
        catch {
            fail(error)
            try? active.encoder.finish()
            file = nil
            reconcileFailure(active.record)
            sampleEnd = end
            throw error
        }
    }

    private func seal() throws {
        guard var active = file else { return }
        file = nil
        do { try active.encoder.finish() }
        catch {
            fail(error)
            reconcileFailure(active.record)
            throw error
        }
        // Either filename remains recoverable if the rename or SQLite commit fails.
        try FileManager.default.moveItem(at: active.temporary, to: active.final)
        try beforeReady(active.record)
        active.record.state = .ready
        try store.saveAudioChunk(active.record)
    }

    private func recordLoss(_ loss: Loss) {
        do {
            try seal()
            // If part of this interval was already written, record only the unseen tail.
            try skip(until: loss.end, reason: "archiveOverflow", start: loss.start)
            if loss.seconds >= Self.fatalLossSeconds { fail(AudioArchiveError.overloaded) }
        } catch {
            try? skip(until: loss.end, reason: "archiveOverflow", start: loss.start)
            fail(error)
        }
    }

    private func skip(until end: Double, reason: String, start: Double? = nil) throws {
        if let start, start > sampleEnd {
            try saveGap(startMS: clock.milliseconds(at: sampleEnd), endMS: clock.milliseconds(at: start),
                        reason: "captureDiscontinuity")
        }
        let next = max(sampleEnd, end)
        try saveGap(startMS: clock.milliseconds(at: max(sampleEnd, start ?? sampleEnd)),
                    endMS: clock.milliseconds(at: next), reason: reason)
        sampleEnd = next
    }

    private func saveGap(startMS: Int64, endMS: Int64, reason: String) throws {
        guard startMS < endMS else { return }
        try store.saveGap(AudioGapRecord(meetingID: meetingID, source: source, startMS: startMS,
                                        endMS: endMS, reason: reason))
    }

    private func reconcileFailure(_ record: AudioChunkRecord) {
        // If SQLite is also unavailable, the writing row and any readable file
        // remain eligible for startup reconciliation.
        try? store.reconcileFailedAudioChunk(record)
    }

    private func fail(_ error: Error) {
        guard failure == nil else { return }
        failure = .writer(error.localizedDescription)
        onFailure(error)
    }
}

private final class AACEncoder: AudioArchiveEncoder {
    private let url: URL
    private let inputFormat: AVAudioFormat
    private let converter: AVAudioConverter?
    private var file: AVAudioFile?

    init(url: URL, rate: Double) throws {
        guard let input = AVAudioFormat(standardFormatWithSampleRate: rate, channels: 1) else {
            throw AudioArchiveError.invalidPCM
        }
        let output = try AVAudioFile(forWriting: url, settings: AudioArchive.settings,
                                     commonFormat: .pcmFormatFloat32, interleaved: false)
        self.url = url
        inputFormat = input
        if input == output.processingFormat {
            converter = nil
        } else {
            guard let converter = AVAudioConverter(from: input, to: output.processingFormat) else {
                throw AudioArchiveError.conversion
            }
            self.converter = converter
        }
        file = output
    }

    func write(_ samples: ArraySlice<Float>) throws {
        guard let file else { throw AudioArchiveError.closed }
        var first = samples.startIndex
        while first < samples.endIndex {
            let last = min(first + 8_192, samples.endIndex)
            let frames = AVAudioFrameCount(last - first)
            guard let buffer = AVAudioPCMBuffer(pcmFormat: inputFormat, frameCapacity: frames),
                  let destination = buffer.floatChannelData?[0] else { throw AudioArchiveError.conversion }
            buffer.frameLength = frames
            samples[first..<last].withUnsafeBufferPointer { source in
                destination.update(from: source.baseAddress!, count: Int(frames))
            }
            if let converter { try convert(converter, input: buffer, file: file) }
            else { try file.write(from: buffer) }
            first = last
        }
    }

    func finish() throws {
        guard let file else { return }
        self.file = nil
        do {
            if let converter { try convert(converter, input: nil, file: file) }
        } catch {
            file.close()
            throw error
        }
        file.close()
        // AVAudioFile.close() has no error return. Check that the finalized
        // container can be reopened before marking its SQLite row ready.
        let sealed = try AVAudioFile(forReading: url)
        guard sealed.length > 0 else { throw AudioArchiveError.conversion }
    }

    private func convert(_ converter: AVAudioConverter, input: AVAudioPCMBuffer?, file: AVAudioFile) throws {
        let ratio = file.processingFormat.sampleRate / inputFormat.sampleRate
        let capacity = AVAudioFrameCount((Double(input?.frameLength ?? 0) * ratio).rounded(.up) + 1_024)
        guard let output = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: capacity) else {
            throw AudioArchiveError.conversion
        }
        var pendingInput = input
        repeat {
            output.frameLength = 0
            var conversionError: NSError?
            let status = converter.convert(to: output, error: &conversionError) { _, status in
                if let next = pendingInput {
                    pendingInput = nil
                    status.pointee = .haveData
                    return next
                }
                status.pointee = input == nil ? .endOfStream : .noDataNow
                return nil
            }
            if status == .error {
                if let conversionError { throw conversionError }
                throw AudioArchiveError.conversion
            }
            if output.frameLength > 0 { try file.write(from: output) }
            if status != .haveData { return }
        } while true
    }
}
