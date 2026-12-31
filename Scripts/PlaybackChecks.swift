import AVFoundation
import Foundation

enum PlaybackChecks {
    @MainActor
    static func run(store: MeetingStore) async throws {
        let sentence: Range<Int64> = 29_800..<30_300
        try require(playbackSlice(sentence: sentence, chunk: 0..<30_000) == 29_800..<30_000, "First part")
        try require(playbackSlice(sentence: sentence, chunk: 30_000..<60_000) == 0..<300, "Second part")
        try require(playbackSlice(sentence: sentence, chunk: 60_000..<90_000) == nil, "Disjoint")
        try require(playbackSlice(sentence: sentence, chunk: 30_300..<31_000) == nil, "Touching bound")
        try require(playbackSlice(sentence: sentence, chunk: 30_000..<30_000) == nil, "Empty chunk")

        let target = try fixtures(store: store)
        let catalog = try MeetingPlaybackCatalog(meeting: target, store: store)
        let mic = catalog.plan(sentence, source: .microphone)
        try require(mic.map(\.fileInterval) == [800..<1_000, 0..<300], "Per-file offsets across boundary")
        try require(mic.allSatisfy { $0.record.meetingID == target.id && $0.record.source == .microphone },
                    "Correct meeting and source")
        let mixedInterval: Range<Int64> = 29_800..<31_200
        let mixed = catalog.plan(mixedInterval)
        try require(catalog.durationMS == 31_200, "Shared meeting duration")
        try require(catalog.gaps.contains(PlaybackGap(source: .desktop, interval: 30_500..<30_650)),
                    "Declared gap masks even a readable file")
        try require(catalog.gaps.contains(PlaybackGap(source: .microphone, interval: 30_350..<30_900)),
                    "Corrupt and missing files become a gap")
        try require(catalog.gaps.contains(PlaybackGap(source: .microphone, interval: 31_000..<31_200)),
                    "File shorter than metadata leaves a gap")
        let samples = try await Task.detached { try render(mixed, over: mixedInterval, store: store) }.value
        try require(tone(431, in: 40..<80, samples) > 0.06 && tone(997, in: 40..<80, samples) < 0.01,
                    "Only first microphone file plays before desktop enters")
        try require(tone(431, in: 125..<175, samples) > 0.06 && tone(997, in: 125..<175, samples) > 0.06,
                    "Both nodes overlap on one clock")
        try require(tone(659, in: 230..<290, samples) > 0.06 && tone(997, in: 230..<290, samples) > 0.06,
                    "Correct second file across boundary")
        try require(tone(877, in: 385..<465, samples) > 0.06 && peak(in: 580..<620, samples) < 0.002,
                    "Nonzero file offset and silence in missing-source interval")
        try require(tone(997, in: 665..<690, samples) > 0.06 && peak(in: 740..<810, samples) < 0.002,
                    "Declared gap preserves silence and resumes the same file")
        try require(tone(997, in: 875..<980, samples) > 0.06 && tone(431, in: 1_130..<1_170, samples) > 0.06,
                    "Late scheduling keeps the shared timeline")
        try require(peak(in: 1_240..<1_360, samples) < 0.002, "Trailing gap keeps its original timestamp")
        let solo = try await Task.detached { try render(mic, over: sentence, store: store) }.value
        try require(tone(659, in: 240..<305, solo) > 0.06 && tone(997, in: 240..<305, solo) < 0.01,
                    "Sentence across the edge plays only its own source")
        let seek: Range<Int64> = 30_220..<30_300
        let sought = try await Task.detached {
            try render(catalog.plan(seek, source: .microphone), over: seek, store: store)
        }.value
        try require(tone(877, in: 15..<65, sought) > 0.06 && tone(659, in: 15..<65, sought) < 0.01,
                    "Seek plays the requested decoded frames")
        print("PASS rendered AAC sentence, seek, overlapping sources, missing files, gaps and late scheduling")
        let playback = MeetingPlayback(store: store)
        await playback.prepare(target)
        try require(playback.catalog?.meetingID == target.id, "Selected meeting has a playback catalog")
        playback.setCaptureBlocked(true)
        playback.playMeeting(target.id)
        playback.playSentence(target.segments[0], meetingID: target.id)
        playback.seek(to: 30_000, meetingID: target.id)
        try require(!playback.isPlaying && playback.positionMS == 0, "Capture blocks all playback entry points")
        playback.setCaptureBlocked(false)
        playback.seek(to: 30_000, meetingID: target.id)
        try require(playback.positionMS == 30_000, "Seeking returns after capture ends")
        playback.invalidate(meetingID: target.id)
        try require(playback.catalog == nil && playback.positionMS == 0, "Deletion clears selected playback")
        print("PASS transport lock while capturing and invalidation when deleting")
        try deletionCheck(target: target, store: store)
        try await modelDeletionCheck(root: store.folder.appendingPathComponent("model-deletion"))
        try await activeTeardownCheck(root: store.folder.appendingPathComponent("active-teardown"))
    }

    @MainActor
    static func fixtures(store: MeetingStore) throws -> Meeting {
        let start = Date(timeIntervalSince1970: 1_700_000_100)
        let segment = Segment(source: .microphone, start: 29.8, end: 30.3, text: "Crossing a file boundary")
        let second = Segment(source: .desktop, start: 30.45, end: 31.0, text: "Desktop across a gap")
        let target = Meeting(startedAt: start, language: .english, mode: .brave, endedAt: start + 31.2,
                             segments: [segment, second], durationMS: 31_200, title: "Playback check")
        let other = Meeting(startedAt: start - 100, language: .english, mode: .room, endedAt: start - 68,
                            title: "Unrelated archive")
        try FileManager.default.createDirectory(at: store.legacyFolder, withIntermediateDirectories: true)
        try JSONEncoder().encode(target).write(to: store.legacyFolder.appendingPathComponent("imported.json"))
        try store.save(other)
        _ = try store.load()
        try archive(store, target, .microphone, 0, 29_000..<30_000, rate: 44_100) { t in t < 0.7 ? 293 : 431 }
        try archive(store, target, .microphone, 1, 30_000..<30_350, rate: 48_000) { t in t < 0.17 ? 659 : 877 }
        try archive(store, target, .desktop, 0, 29_900..<30_150, rate: 48_000) { _ in 997 }
        try archive(store, target, .desktop, 1, 30_450..<31_000, rate: 44_100) { _ in 997 }
        try archive(store, target, .microphone, 4, 30_900..<31_100, rate: 48_000, recordedMS: 100) { _ in 431 }
        try archive(store, other, .microphone, 0, 29_900..<30_800, rate: 48_000) { _ in 301 }
        let corrupt = AudioChunkRecord(meetingID: target.id, source: .microphone, sequence: 2,
                                       startMS: 30_350, endMS: 30_600, state: .ready)
        try Data("broken".utf8).write(to: store.audioURL(for: corrupt))
        try store.saveAudioChunk(corrupt)
        try store.saveAudioChunk(AudioChunkRecord(meetingID: target.id, source: .microphone, sequence: 3,
                                                  startMS: 30_600, endMS: 30_900, state: .ready))
        try store.saveGap(AudioGapRecord(meetingID: target.id, source: .desktop,
                                         startMS: 30_500, endMS: 30_650, reason: "fixture"))
        let legacy = Meeting(startedAt: start - 200, language: .english, mode: .room, endedAt: start - 165,
                             segments: [Segment(source: .microphone, start: 0, end: 1, text: "Legacy text")],
                             title: "Legacy transcript")
        try JSONEncoder().encode(legacy).write(to: store.legacyFolder.appendingPathComponent("legacy-only.json"))
        let history = try store.load()
        guard let imported = history.meetings.first(where: { $0.id == legacy.id }) else {
            throw PlaybackCheckFailure(message: "Legacy text fixture missing")
        }
        let empty = try MeetingPlaybackCatalog(meeting: imported, store: store)
        try require(!empty.hasAudio && !empty.hasArchiveMetadata && imported.segments.first?.text == "Legacy text",
                    "JSON-only transcript stays readable")
        return target
    }

    private static func archive(_ store: MeetingStore, _ meeting: Meeting, _ source: AudioSource,
                                _ sequence: Int64, _ interval: Range<Int64>, rate: Double,
                                recordedMS: Int64? = nil, frequency: (Double) -> Double) throws {
        let record = AudioChunkRecord(meetingID: meeting.id, source: source, sequence: sequence,
                                      startMS: interval.lowerBound, endMS: interval.upperBound, state: .ready)
        let url = try store.audioURL(for: record)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let settings: [String: Any] = [AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: rate,
                                       AVNumberOfChannelsKey: 1, AVEncoderBitRateKey: 64_000]
        let frameCount = AVAudioFrameCount(Double(recordedMS ?? Int64(interval.count)) * rate / 1_000)
        do {
            let file = try AVAudioFile(forWriting: url, settings: settings)
            let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: frameCount)!
            buffer.frameLength = buffer.frameCapacity
            let channel = buffer.floatChannelData![0]
            for frame in 0..<Int(frameCount) {
                let time = Double(frame) / rate
                channel[frame] = Float(0.25 * sin(2 * .pi * frequency(time) * time))
            }
            try file.write(from: buffer)
        }
        try store.saveAudioChunk(record)
    }

    private static func render(_ clips: [PlaybackClip], over interval: Range<Int64>,
                               store: MeetingStore) throws -> [Float] {
        try require(!Thread.isMainThread, "Graph fixture opens and refills files off the main thread")
        let graph = MeetingPlaybackGraph()
        let format = AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 1)!
        let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 512)!
        try graph.engine.enableManualRenderingMode(.offline, format: format, maximumFrameCount: buffer.frameCapacity)
        try graph.engine.start()
        defer { graph.stop() }
        var schedule = MeetingPlaybackSchedule(clips: clips, interval: interval, lookAheadMS: 400)
        try require(!schedule.refill(at: interval.lowerBound, graph: graph, store: store), "Initial clips opened")
        graph.play()
        var samples: [Float] = []
        let frameCount = interval.count * 48
        while samples.count < frameCount {
            try require(!schedule.refill(at: interval.lowerBound + Int64(samples.count / 48),
                                         graph: graph, store: store), "Refill clips opened")
            let count = AVAudioFrameCount(min(Int(buffer.frameCapacity), frameCount - samples.count))
            let status = try graph.engine.renderOffline(count, to: buffer)
            try require(status == .success && buffer.frameLength == count, "AVAudioEngine rendered requested frames")
            samples.append(contentsOf: UnsafeBufferPointer(start: buffer.floatChannelData![0], count: Int(count)))
            // A running player decodes newly scheduled file segments asynchronously.
            // Match device cadence so offline rendering does not race its decoder.
            Thread.sleep(forTimeInterval: Double(count) / format.sampleRate)
        }
        let elapsed = graph.elapsedMS ?? -1
        try require(abs(elapsed - Int64(interval.count)) <= 11, "Player clock advances across scheduled silence")
        return samples
    }

    @MainActor
    private static func modelDeletionCheck(root: URL) async throws {
        let store = MeetingStore(folder: root)
        let target = try fixtures(store: store)
        let history = try store.load().meetings
        guard let survivor = history.first(where: { $0.title == "Unrelated archive" }) else {
            throw PlaybackCheckFailure(message: "Surviving meeting missing")
        }
        let survivorRow = Segment(source: .microphone, start: 0, end: 1, text: "Unrelated request")
        try store.saveSegments([survivorRow], meetingID: survivor.id)
        let config = root.appendingPathComponent("test-cloud.config")
        try Data(#"{"apiKey":"test-only"}"#.utf8).write(to: config)
        let suite = "MeetingTrans.PlaybackChecks.\(UUID())"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(config.path, forKey: "translationConfigurationPath")
        let transport = PendingPlaybackTranslation()
        defer { Task { await transport.release() } }
        let model = MeetingModel(store: store, translator: CloudTranslator(send: transport.send),
                                 defaults: defaults, arguments: [])
        await model.loadHistory()
        await model.playback.prepare(target)
        model.selectProvider(.cloud)
        model.retryTranslation(meeting: target.id)
        model.retryTranslation(meeting: survivor.id)
        try await waitUntil("Target translation is in flight") { await transport.waiting }
        try require(model.showing?.segments.first?.translationState == .pending, "Model has a pending translation")
        let lock = try MeetingDatabase(url: store.databaseURL)
        try lock.execute("BEGIN IMMEDIATE")
        var locked = true
        defer { if locked { _ = try? lock.execute("ROLLBACK") } }
        let deletion = Task { await model.deleteMeeting(target.id) }
        try await waitUntil("Marking deletion keeps the main actor responsive") { !model.canDeleteMeeting(target) }
        try await Task.sleep(for: .milliseconds(100))
        try require(model.canDeleteMeeting(target) == false && model.playback.catalog?.meetingID == target.id,
                    "Playback stays valid while deletion intent waits for SQLite")
        let canceledBeforeMark = await transport.canceled
        try require(!canceledBeforeMark, "Cloud request stays active until the mark commits")
        try lock.execute("ROLLBACK")
        locked = false
        await deletion.value
        try await waitUntil("Deleting cancels the in-flight cloud request") { await transport.canceled }
        try require(model.playback.catalog == nil && model.meetings.allSatisfy { $0.id != target.id },
                    "Deleting invalidates playback and removes the selected meeting")
        let targetAudio = store.audioFolder.appendingPathComponent(target.id.uuidString)
        try require(!FileManager.default.fileExists(atPath: targetAudio.path), "Model deletion removes audio")
        await transport.release()
        try await waitUntil("An unrelated queued translation resumes after the late response") {
            model.meetings.first(where: { $0.id == survivor.id })?.segments.first?.translation == "Fixture translation"
        }
        await model.flushPersistence()
        let saved = try await store.loadAsync().meetings
        try require(saved.allSatisfy { $0.id != target.id } && model.notice == nil,
                    "The stale reply does not resurrect a meeting or attempt a post-delete save")
        let seen = await transport.texts
        try require(seen == [target.segments[0].text, survivorRow.text], "Only the target's queued work is discarded")
        print("PASS model deletion waits off the main actor, cancels pending translation and rejects a late response")

        let retryRow = Segment(source: .microphone, start: 1, end: 2, text: "Response during mark")
        try store.saveSegments([retryRow], meetingID: survivor.id)
        try await failedMarkCheck(store: store, target: survivor, row: retryRow, defaults: defaults)
    }

    @MainActor
    private static func failedMarkCheck(store: MeetingStore, target: Meeting, row: Segment,
                                        defaults: UserDefaults) async throws {
        let database = try MeetingDatabase(url: store.databaseURL)
        try database.execute("""
            CREATE TRIGGER reject_deletion BEFORE UPDATE OF state ON meetings
            WHEN NEW.state = 'deleting'
            BEGIN
                SELECT RAISE(ABORT, 'fixture failed mark');
            END
            """)
        defer { _ = try? database.execute("DROP TRIGGER reject_deletion") }
        let transport = PendingPlaybackTranslation()
        defer { Task { await transport.release() } }
        let model = MeetingModel(store: store, translator: CloudTranslator(send: transport.send),
                                 defaults: defaults, arguments: [])
        await model.loadHistory()
        await model.playback.prepare(target)
        model.selectProvider(.cloud)
        model.retryTranslation(meeting: target.id)
        try await waitUntil("Second request is in flight") { await transport.waiting }
        try database.execute("BEGIN IMMEDIATE")
        var locked = true
        defer { if locked { _ = try? database.execute("ROLLBACK") } }
        let deletion = Task { await model.deleteMeeting(target.id) }
        try await waitUntil("Marking starts before the response") { !model.canDeleteMeeting(target) }
        await transport.release()
        try await Task.sleep(for: .milliseconds(100))
        func translationState() -> TranslationState? {
            model.meetings.first(where: { $0.id == target.id })?.segments.first(where: { $0.id == row.id })?
                .translationState
        }
        try require(translationState() == .pending, "A response waits for the deletion mark")
        try database.execute("ROLLBACK")
        locked = false
        await deletion.value
        try await waitUntil("A failed mark releases the deferred response") { translationState() == .translated }
        let canceled = await transport.canceled
        try require(!canceled && model.canDeleteMeeting(target) && model.playback.catalog?.meetingID == target.id,
                    "A failed mark preserves playback and translation")
        try require(model.notice?.contains(ui("Cannot mark", "Không thể đánh dấu")) == true, "The model surfaces a failed mark")
        print("PASS failed deletion mark preserves playback and releases the deferred translation response")
    }

    @MainActor
    private static func activeTeardownCheck(root: URL) async throws {
        let store = MeetingStore(folder: root)
        let meeting = try fixtures(store: store)
        let renderer = HeldPlaybackRenderer()
        defer { Task { await renderer.release() } }
        let config = root.appendingPathComponent("fake.config")
        try Data(#"{"apiKey":"test-only"}"#.utf8).write(to: config)
        let suite = "MeetingTrans.Teardown.\(UUID())"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(config.path, forKey: "translationConfigurationPath")
        let transport = PendingPlaybackTranslation()
        defer { Task { await transport.release() } }
        let model = MeetingModel(store: store, translator: CloudTranslator(send: transport.send),
                                 defaults: defaults, arguments: [], playbackAudio: renderer)
        await model.loadHistory()
        model.selectProvider(.cloud)
        model.retryTranslation(meeting: meeting.id)
        try await waitUntil("Translation pending before deletion and shutdown") { await transport.waiting }
        await model.playback.prepare(meeting)
        model.playback.playSentence(meeting.segments[0], meetingID: meeting.id)
        try await waitUntil("Playback started before deletion") { await renderer.started }
        try require(model.playback.isPlaying, "The controller has an active render")

        let db = try MeetingDatabase(url: store.databaseURL)
        try db.execute("BEGIN IMMEDIATE")
        var locked = true
        defer { if locked { _ = try? db.execute("ROLLBACK") } }
        let deletion = Task { await model.deleteMeeting(meeting.id) }
        try await waitUntil("Deletion is waiting on the SQLite mark") { !model.canDeleteMeeting(meeting) }
        var shutdownFinished = false
        let shutdown = Task {
            let saved = await model.shutdown(capture: nil)
            shutdownFinished = true
            return saved
        }
        try await waitUntil("Shutdown waits for the active renderer to stop") { await renderer.stopping }
        try require(!shutdownFinished && model.meetings.contains { $0.id == meeting.id },
                    "Shutdown does not race the outstanding deletion mark")
        try db.execute("ROLLBACK")
        locked = false
        try await waitUntil("The committed mark invalidates playback before teardown") { model.playback.catalog == nil }

        let audio = store.audioFolder.appendingPathComponent(meeting.id.uuidString)
        try await Task.sleep(for: .milliseconds(100))
        try require(FileManager.default.fileExists(atPath: audio.path) && !shutdownFinished,
                    "Deletion keeps files until the active renderer releases them")
        await renderer.release()
        await deletion.value
        let saved = await shutdown.value
        try require(saved && !FileManager.default.fileExists(atPath: audio.path),
                    "Shutdown waits for teardown and completed file deletion")
        print("PASS shutdown waits for the SQLite deletion mark and active playback teardown")
    }

    @MainActor
    private static func waitUntil(_ message: String, _ ready: () async -> Bool) async throws {
        let clock = ContinuousClock()
        let deadline = clock.now + .seconds(2)
        while !(await ready()) {
            guard clock.now < deadline else { throw PlaybackCheckFailure(message: message) }
            try await Task.sleep(for: .milliseconds(10))
        }
    }

    private static func tone(_ hz: Double, in window: Range<Int>, _ samples: [Float]) -> Double {
        let frames = (window.lowerBound * 48)..<(window.upperBound * 48)
        var real = 0.0
        var imaginary = 0.0
        for frame in frames {
            let phase = 2 * Double.pi * hz * Double(frame) / 48_000
            real += Double(samples[frame]) * cos(phase)
            imaginary += Double(samples[frame]) * sin(phase)
        }
        return hypot(real, imaginary) * 2 / Double(frames.count)
    }

    private static func peak(in window: Range<Int>, _ samples: [Float]) -> Float {
        samples[(window.lowerBound * 48)..<(window.upperBound * 48)].map { abs($0) }.max() ?? 0
    }

    @MainActor
    private static func deletionCheck(target: Meeting, store: MeetingStore) throws {
        let fm = FileManager.default
        let targetAudio = store.audioFolder.appendingPathComponent(target.id.uuidString)
        let legacy = store.legacyFolder.appendingPathComponent("imported.json")
        let original = try Data(contentsOf: legacy)
        let before = try store.load().meetings
        try store.markDeleting(target.id)
        let afterIntent = try store.load().meetings
        try require(afterIntent.map(\.id) == before.filter { $0.id != target.id }.map(\.id)
                    && fm.fileExists(atPath: legacy.path), "Deletion intent hides the meeting before file removal")
        // Simulate a crash after audio removal, before JSON and database removal.
        try fm.removeItem(at: targetAudio)
        let reopened = MeetingStore(folder: store.folder, legacyFolder: store.legacyFolder)
        let recovered = try reopened.load().meetings
        try require(recovered.map(\.id) == afterIntent.map(\.id) && !fm.fileExists(atPath: legacy.path),
                    "Reopen resumes deletion after audio removal")
        let database = try MeetingDatabase(url: reopened.databaseURL)
        for table in ["meetings", "segments", "audio_chunks", "gaps"] {
            let column = table == "meetings" ? "id" : "meeting_id"
            let rows = try database.query("SELECT COUNT(*) FROM \(table) WHERE \(column) = ?",
                                          [.text(target.id.uuidString)]) { $0.int(0) }
            try require(rows == [0], "Deletion cascade for \(table)")
        }
        let surviving = try fm.contentsOfDirectory(atPath: store.audioFolder.path)
        try require(surviving.count == 1 && surviving.first != target.id.uuidString, "Unrelated audio survives")
        try original.write(to: legacy)
        let thirdOpen = MeetingStore(folder: store.folder, legacyFolder: store.legacyFolder)
        let afterRestore = try thirdOpen.load().meetings
        try require(afterRestore.map(\.id) == recovered.map(\.id), "Tombstone blocks reimport")
        try thirdOpen.delete(target.id)
        try require(!fm.fileExists(atPath: legacy.path), "Repeated delete removes restored matching JSON")

        for phase in ["intent", "json-removed"] {
            let meeting = Meeting(startedAt: .now, language: .english, mode: .room, endedAt: .now)
            let file = store.legacyFolder.appendingPathComponent("\(phase).json")
            try JSONEncoder().encode(meeting).write(to: file)
            _ = try thirdOpen.load()
            try archive(thirdOpen, meeting, .microphone, 0, 0..<100, rate: 48_000) { _ in 431 }
            try thirdOpen.markDeleting(meeting.id)
            let audio = store.audioFolder.appendingPathComponent(meeting.id.uuidString)
            if phase == "json-removed" {
                try fm.removeItem(at: audio)
                try fm.removeItem(at: file)
            }
            let restarted = MeetingStore(folder: store.folder, legacyFolder: store.legacyFolder)
            let meetings = try restarted.load().meetings
            try require(!meetings.contains { $0.id == meeting.id }
                        && !fm.fileExists(atPath: audio.path) && !fm.fileExists(atPath: file.path),
                        "Resume interrupted deletion after \(phase)")
        }
        print("PASS deletion intent, partial deletion recovery, cascade, unrelated audio and tombstone")
    }

    private static func require(_ condition: @autoclosure () -> Bool, _ message: String) throws {
        guard condition() else { throw PlaybackCheckFailure(message: message) }
    }
}

private actor PendingPlaybackTranslation {
    private(set) var texts: [String] = []
    private(set) var canceled = false
    private var response: CheckedContinuation<Void, Never>?
    var waiting: Bool { response != nil }

    func send(_ request: URLRequest) async throws -> (Data, URLResponse) {
        struct RequestBody: Decodable { let q: [String] }
        let body = try JSONDecoder().decode(RequestBody.self, from: request.httpBody ?? Data())
        texts.append(contentsOf: body.q)
        if texts.count == 1 {
            await withTaskCancellationHandler {
                await withCheckedContinuation { response = $0 }
            } onCancel: {
                Task { await self.recordCancellation() }
            }
        }
        let data = Data(#"{"data":{"translations":[{"translatedText":"Fixture translation"}]}}"#.utf8)
        let http = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
        return (data, http)
    }

    func release() {
        response?.resume()
        response = nil
    }

    private func recordCancellation() { canceled = true }
}

private struct PlaybackCheckFailure: LocalizedError {
    let message: String
    var errorDescription: String? { message }
}

private actor HeldPlaybackRenderer: MeetingPlaybackRendering {
    private(set) var started = false
    private(set) var stopping = false
    private var released = false
    private var stopWaiter: CheckedContinuation<Void, Never>?

    func start(catalog: MeetingPlaybackCatalog, interval: Range<Int64>, source: AudioSource?) -> Bool {
        started = true
        return false
    }

    func tick() -> MeetingPlaybackProgress? { nil }

    func stop() async {
        stopping = true
        if !released { await withCheckedContinuation { stopWaiter = $0 } }
    }

    func release() {
        released = true
        stopWaiter?.resume()
        stopWaiter = nil
    }
}
