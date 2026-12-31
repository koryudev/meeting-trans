import AVFoundation
import Darwin
import SwiftUI

func playbackSlice(sentence: Range<Int64>, chunk: Range<Int64>) -> Range<Int64>? {
    guard !sentence.isEmpty, !chunk.isEmpty, sentence.overlaps(chunk) else { return nil }
    let overlap = sentence.clamped(to: chunk)
    return (overlap.lowerBound - chunk.lowerBound)..<(overlap.upperBound - chunk.lowerBound)
}

private func overlap(_ left: Range<Int64>, _ right: Range<Int64>) -> Range<Int64>? {
    let result = left.clamped(to: right)
    return result.isEmpty ? nil : result
}

struct PlaybackClip: Sendable {
    let record: AudioChunkRecord
    let interval: Range<Int64>

    fileprivate init(record: AudioChunkRecord, interval: Range<Int64>) {
        self.record = record
        self.interval = interval
    }

    var fileInterval: Range<Int64> {
        // The archive interval owns the file offset, even after gap trimming or seeking.
        playbackSlice(sentence: interval, chunk: record.startMS..<record.endMS)!
    }
}

struct PlaybackGap: Hashable, Sendable {
    let source: AudioSource
    let interval: Range<Int64>
}

struct MeetingPlaybackCatalog: Sendable {
    let meetingID: UUID
    let durationMS: Int64
    let hasArchiveMetadata: Bool
    let gaps: [PlaybackGap]
    private let clips: [PlaybackClip]

    init(meeting: Meeting, store: MeetingStore) throws {
        let records = try store.audioChunks(meetingID: meeting.id)
        let recordedGaps = try store.gaps(meetingID: meeting.id)
        let wallDuration = meeting.endedAt.flatMap {
            Int64(exactly: (max(0, $0.timeIntervalSince(meeting.startedAt)) * 1_000).rounded())
        } ?? 0
        let end = max(meeting.durationMS ?? wallDuration, records.map(\.endMS).max() ?? 0,
                      recordedGaps.map(\.endMS).max() ?? 0)
        let sources: [AudioSource] = meeting.mode == .room
            && !records.contains(where: { $0.source == .desktop })
            && !recordedGaps.contains(where: { $0.source == .desktop })
            ? [.microphone] : AudioSource.allCases
        meetingID = meeting.id
        durationMS = end
        hasArchiveMetadata = !records.isEmpty || !recordedGaps.isEmpty
        var playable: [PlaybackClip] = []
        var unavailable: [PlaybackGap] = []
        for source in sources {
            let exclusions = recordedGaps.filter { $0.source == source }.map { $0.startMS..<$0.endMS }
            var coveredUntil: Int64 = 0
            for record in records where record.source == source && record.state == .ready {
                try Task.checkCancellation()
                guard let readable = Self.readableInterval(record, store: store),
                      readable.upperBound > coveredUntil else { continue }
                var fragments = [max(readable.lowerBound, coveredUntil)..<readable.upperBound]
                for exclusion in exclusions where exclusion.overlaps(readable) {
                    fragments = fragments.flatMap { fragment -> [Range<Int64>] in
                        guard let excluded = overlap(fragment, exclusion) else { return [fragment] }
                        return [fragment.lowerBound..<excluded.lowerBound, excluded.upperBound..<fragment.upperBound]
                            .filter { !$0.isEmpty }
                    }
                }
                for fragment in fragments {
                    if coveredUntil < fragment.lowerBound {
                        unavailable.append(PlaybackGap(source: source, interval: coveredUntil..<fragment.lowerBound))
                    }
                    playable.append(PlaybackClip(record: record, interval: fragment))
                    coveredUntil = fragment.upperBound
                }
            }
            if coveredUntil < end {
                unavailable.append(PlaybackGap(source: source, interval: coveredUntil..<end))
            }
        }
        clips = playable.sorted { $0.interval.lowerBound < $1.interval.lowerBound }
        gaps = unavailable.sorted {
            ($0.interval.lowerBound, $0.source.rawValue) < ($1.interval.lowerBound, $1.source.rawValue)
        }
    }

    var hasAudio: Bool { !clips.isEmpty }

    func hasAudio(in interval: Range<Int64>, source: AudioSource) -> Bool {
        clips.contains { $0.record.source == source && $0.interval.overlaps(interval) }
    }

    func plan(_ interval: Range<Int64>, source: AudioSource? = nil) -> [PlaybackClip] {
        clips.compactMap { clip in
            guard source == nil || source == clip.record.source,
                  let interval = overlap(clip.interval, interval) else { return nil }
            return PlaybackClip(record: clip.record, interval: interval)
        }
    }

    private static func readableInterval(_ record: AudioChunkRecord, store: MeetingStore) -> Range<Int64>? {
        guard let path = try? store.audioURL(for: record),
              let file = try? AVAudioFile(forReading: path),
              let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: 1),
              (try? file.read(into: buffer)) != nil, buffer.frameLength == 1,
              let decodedMS = Int64(exactly: (Double(file.length) / file.processingFormat.sampleRate * 1_000)
                .rounded(.down)) else { return nil }
        let length = min(decodedMS, record.endMS - record.startMS)
        guard length > 0 else { return nil }
        return record.startMS..<(record.startMS + length)
    }
}

/// Both nodes use the same player-relative time origin. Files can have different
/// decoded rates, so file frames and timeline frames are calculated independently.
final class MeetingPlaybackGraph {
    let engine = AVAudioEngine()
    private let nodes: [AudioSource: AVAudioPlayerNode]
    private let format = AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 1)!

    init() {
        nodes = Dictionary(uniqueKeysWithValues: AudioSource.allCases.map { ($0, AVAudioPlayerNode()) })
        for node in nodes.values {
            engine.attach(node)
            engine.connect(node, to: engine.mainMixerNode, format: format)
        }
    }

    func schedule(_ clip: PlaybackClip, originMS: Int64, store: MeetingStore) throws {
        let url = try store.audioURL(for: clip.record)
        let file = try AVAudioFile(forReading: url)
        let rate = file.processingFormat.sampleRate
        let offset = clip.fileInterval
        guard let start = frame(offset.lowerBound, rate: rate),
              let end = frame(offset.upperBound, rate: rate),
              let count = AVAudioFrameCount(exactly: min(file.length, end) - start), count > 0,
              let time = frame(clip.interval.lowerBound - originMS, rate: format.sampleRate),
              time >= 0 else { throw PlaybackIssue.unreadable }
        nodes[clip.record.source]?.scheduleSegment(file, startingFrame: start, frameCount: count,
            at: AVAudioTime(sampleTime: time, atRate: format.sampleRate), completionHandler: nil)
    }

    func play(at time: AVAudioTime? = nil) {
        for node in nodes.values { node.play(at: time) }
    }

    var elapsedMS: Int64? {
        guard let node = nodes[.microphone], let rendered = node.lastRenderTime,
              let time = node.playerTime(forNodeTime: rendered), time.isSampleTimeValid else { return nil }
        return Int64(exactly: (Double(time.sampleTime) / time.sampleRate * 1_000).rounded(.down))
    }

    func stop() {
        for node in nodes.values { node.stop() }
        engine.stop()
    }

    private func frame(_ ms: Int64, rate: Double) -> AVAudioFramePosition? {
        AVAudioFramePosition(exactly: (Double(ms) * rate / 1_000).rounded())
    }
}

private enum PlaybackIssue: LocalizedError {
    case unreadable, disconnected

    var errorDescription: String? {
        switch self {
        case .unreadable: ui("Some audio is unreadable. The transcript is still available.", "Không đọc được một phần âm thanh. Lời thoại vẫn có thể xem.")
        case .disconnected: ui("Playback interrupted by audio device.", "Thiết bị âm thanh đã ngắt phát lại.")
        }
    }
}

struct MeetingPlaybackSchedule {
    let clips: [PlaybackClip]
    let interval: Range<Int64>
    let lookAheadMS: Int64
    private var next = 0

    init(clips: [PlaybackClip], interval: Range<Int64>, lookAheadMS: Int64 = 5_000) {
        self.clips = clips
        self.interval = interval
        self.lookAheadMS = lookAheadMS
    }

    /// Returns whether any scheduled files failed to open. Later clips keep their original timestamps.
    mutating func refill(at positionMS: Int64, graph: MeetingPlaybackGraph, store: MeetingStore) -> Bool {
        let horizon = positionMS + min(lookAheadMS, interval.upperBound - positionMS)
        var missingAudio = false
        while !Task.isCancelled, next < clips.count, clips[next].interval.lowerBound <= horizon {
            do { try graph.schedule(clips[next], originMS: interval.lowerBound, store: store) }
            catch { missingAudio = true }
            next += 1
        }
        return missingAudio
    }
}

protocol MeetingPlaybackRendering: Sendable {
    func start(catalog: MeetingPlaybackCatalog, interval: Range<Int64>, source: AudioSource?) async throws -> Bool
    func tick() async throws -> MeetingPlaybackProgress?
    func stop() async
}

struct MeetingPlaybackProgress: Sendable {
    let positionMS: Int64
    let reachedEnd: Bool
    let missingAudio: Bool
}

private actor MeetingPlaybackAudio: MeetingPlaybackRendering {
    nonisolated private let executor = DispatchSerialQueue(label: "MeetingTrans.playback", qos: .userInitiated)
    nonisolated var unownedExecutor: UnownedSerialExecutor { executor.asUnownedSerialExecutor() }

    private let store: MeetingStore
    private var graph: MeetingPlaybackGraph?
    private var schedule: MeetingPlaybackSchedule?

    init(store: MeetingStore) { self.store = store }

    func start(catalog: MeetingPlaybackCatalog, interval: Range<Int64>, source: AudioSource?) throws -> Bool {
        try Task.checkCancellation()
        let clips = catalog.plan(interval, source: source)
        guard source == nil || !clips.isEmpty else { throw PlaybackIssue.unreadable }
        let graph = MeetingPlaybackGraph()
        do {
            try graph.engine.start()
            var schedule = MeetingPlaybackSchedule(clips: clips, interval: interval)
            let missingAudio = schedule.refill(at: interval.lowerBound, graph: graph, store: store)
            try Task.checkCancellation()
            graph.play(at: AVAudioTime(hostTime: mach_absolute_time() + AVAudioTime.hostTime(forSeconds: 0.1)))
            self.graph = graph
            self.schedule = schedule
            return missingAudio
        } catch {
            graph.stop()
            throw error
        }
    }

    func tick() throws -> MeetingPlaybackProgress? {
        try Task.checkCancellation()
        guard let graph, let interval = schedule?.interval, graph.engine.isRunning else {
            throw PlaybackIssue.disconnected
        }
        guard let elapsed = graph.elapsedMS, elapsed >= 0 else { return nil }
        let duration = interval.upperBound - interval.lowerBound
        let position = interval.lowerBound + min(duration, elapsed)
        let reachedEnd = elapsed >= duration
        let missingAudio = !reachedEnd && schedule?.refill(at: position, graph: graph, store: store) == true
        return MeetingPlaybackProgress(positionMS: position, reachedEnd: reachedEnd, missingAudio: missingAudio)
    }

    func stop() {
        graph?.stop()
        graph = nil
        schedule = nil
    }
}

@MainActor
final class MeetingPlayback: ObservableObject {
    @Published private(set) var catalog: MeetingPlaybackCatalog?
    @Published private(set) var positionMS: Int64 = 0
    @Published private(set) var isPlaying = false
    @Published private(set) var activeSegmentID: UUID?
    @Published private(set) var notice: String?

    private let store: MeetingStore
    private let audio: any MeetingPlaybackRendering
    private var renders: [UUID: (meetingID: UUID, work: Task<Void, Never>)] = [:]
    private var latestRender: UUID?
    private var activeRender: UUID?
    private var loads: [UUID: (meetingID: UUID, work: Task<MeetingPlaybackCatalog, Error>)] = [:]
    private var isBlocked = false
    private var request = UUID()

    init(store: MeetingStore, audio: (any MeetingPlaybackRendering)? = nil) {
        self.store = store
        self.audio = audio ?? MeetingPlaybackAudio(store: store)
    }

    func prepare(_ meeting: Meeting) async {
        guard !Task.isCancelled else { return }
        clear()
        let token = request
        let store = self.store
        let loader = Task.detached(priority: .utility) {
            try MeetingPlaybackCatalog(meeting: meeting, store: store)
        }
        loads[token] = (meeting.id, loader)
        defer { loads.removeValue(forKey: token) }
        do {
            let loaded = try await withTaskCancellationHandler(operation: { try await loader.value },
                                                               onCancel: { loader.cancel() })
            guard request == token, !Task.isCancelled else { return }
            catalog = loaded
        } catch {
            guard request == token, !Task.isCancelled else { return }
            notice = ui("Cannot open audio. \(error.localizedDescription)", "Không mở được âm thanh. \(error.localizedDescription)")
        }
    }

    func setCaptureBlocked(_ blocked: Bool) {
        isBlocked = blocked
        if blocked { stop() }
    }

    func clear() {
        stop()
        loads[request]?.work.cancel()
        request = UUID()
        catalog = nil
        positionMS = 0
        notice = nil
    }

    func invalidate(meetingID: UUID) {
        if catalog?.meetingID == meetingID || loads[request]?.meetingID == meetingID { clear() }
    }

    func stop() {
        if let activeRender { renders[activeRender]?.work.cancel() }
        activeRender = nil
        isPlaying = false
        activeSegmentID = nil
    }

    /// After blocking new playback, drain scheduled audio before opening capture inputs or quitting.
    func waitUntilStopped() async {
        if let latestRender { await renders[latestRender]?.work.value }
    }

    /// After invalidating this meeting, drain its file readers before removing the archive.
    func waitForTeardown(meetingID: UUID) async {
        let pendingLoads = loads.values.filter { $0.meetingID == meetingID }
        let pendingRenders = renders.values.filter { $0.meetingID == meetingID }
        for load in pendingLoads { _ = await load.work.result }
        for render in pendingRenders { await render.work.value }
    }

    func playMeeting(_ meetingID: UUID) {
        guard let catalog, catalog.meetingID == meetingID else { return }
        start((positionMS < catalog.durationMS ? positionMS : 0)..<catalog.durationMS)
    }

    func seek(to ms: Int64, meetingID: UUID) {
        guard !isBlocked, let catalog, catalog.meetingID == meetingID else { return }
        let resume = isPlaying
        stop()
        positionMS = min(max(0, ms), catalog.durationMS)
        if resume && positionMS < catalog.durationMS {
            start(positionMS..<catalog.durationMS)
        }
    }

    func playSentence(_ segment: Segment, meetingID: UUID) {
        guard !isBlocked, catalog?.meetingID == meetingID else { return }
        stop()
        guard let interval = Self.interval(for: segment) else { return }
        start(interval, source: segment.source, segmentID: segment.id)
    }

    func toggleSentence(_ segment: Segment, meetingID: UUID) {
        guard catalog?.meetingID == meetingID else { return }
        if activeSegmentID == segment.id { stop() }
        else { playSentence(segment, meetingID: meetingID) }
    }

    func canPlaySentence(_ segment: Segment, meetingID: UUID) -> Bool {
        guard let catalog, catalog.meetingID == meetingID,
              let interval = Self.interval(for: segment) else { return false }
        return catalog.hasAudio(in: interval, source: segment.source)
    }

    private static func interval(for segment: Segment) -> Range<Int64>? {
        guard let start = Int64(exactly: (segment.start * 1_000).rounded()),
              let end = Int64(exactly: (segment.end * 1_000).rounded()), start >= 0, start < end else { return nil }
        return start..<end
    }

    private func start(_ interval: Range<Int64>, source: AudioSource? = nil, segmentID: UUID? = nil) {
        guard !isBlocked, let catalog else { return }
        stop()
        notice = nil
        guard catalog.hasAudio, !interval.isEmpty else {
            notice = PlaybackIssue.unreadable.localizedDescription
            return
        }
        let token = UUID()
        let predecessor = latestRender.flatMap { renders[$0]?.work }
        latestRender = token
        activeRender = token
        positionMS = interval.lowerBound
        isPlaying = true
        activeSegmentID = segmentID
        let task = Task { [weak self, audio] in
            // A seek or new sentence starts only after the previous graph releases its files.
            await predecessor?.value
            var failure: String?
            if !Task.isCancelled {
                do {
                    let missingAudio = try await audio.start(catalog: catalog, interval: interval, source: source)
                    if missingAudio, self?.activeRender == token {
                        self?.notice = PlaybackIssue.unreadable.localizedDescription
                    }
                    while !Task.isCancelled, self != nil {
                        try await Task.sleep(for: .milliseconds(100))
                        guard let progress = try await audio.tick() else { continue }
                        guard self?.activeRender == token else { break }
                        self?.positionMS = progress.positionMS
                        if progress.missingAudio { self?.notice = PlaybackIssue.unreadable.localizedDescription }
                        if progress.reachedEnd { break }
                    }
                } catch is CancellationError {
                    // The next playback waits for teardown below.
                } catch let issue as PlaybackIssue {
                    failure = issue.localizedDescription
                } catch {
                    failure = ui("Cannot start playback. \(error.localizedDescription)", "Không khởi động được phát lại. \(error.localizedDescription)")
                }
                await audio.stop()
            }
            self?.finishRender(token, failure: failure)
        }
        renders[token] = (catalog.meetingID, task)
    }

    private func finishRender(_ token: UUID, failure: String?) {
        renders.removeValue(forKey: token)
        if latestRender == token { latestRender = nil }
        guard activeRender == token else { return }
        activeRender = nil
        isPlaying = false
        activeSegmentID = nil
        if let failure { notice = failure }
    }
}
