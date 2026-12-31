import AppKit
import SwiftUI
import AVFoundation
import Darwin
import Foundation

@main
struct MVPChecks {
    @MainActor
    private static func freeTranslationCheck(_ parent: MeetingStore) async throws {
        let suite = "FreeTranslationTests.\(UUID())"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = MeetingStore(folder: parent.folder.appendingPathComponent("free"))
        let translator = CloudTranslator { request in
            guard let url = request.url, url.host == "translate.googleapis.com",
                  request.httpMethod == "POST", request.value(forHTTPHeaderField: "x-goog-api-key") == nil,
                  url.query?.contains("q=") == false,
                  let body = request.httpBody.flatMap({ String(data: $0, encoding: .utf8) }),
                  !body.contains("+"), !body.contains("&"), body.hasPrefix("q=")
            else { throw Failure("Unexpected key, URL or form data") }
            let pair = url.query ?? ""
            let text = String(body.dropFirst(2)).removingPercentEncoding
            guard (text == "A+B & C" && pair.contains("sl=en&tl=vi")) ||
                  (text == "Tiếng Việt" && pair.contains("sl=vi&tl=ja")) ||
                  (text == "テスト" && (pair.contains("sl=ja&tl=en") || pair.contains("sl=ja&tl=vi"))) ||
                  (text == "你好" && pair.contains("sl=zh-CN&tl=ko")) ||
                  (text == "안녕하세요" && pair.contains("sl=ko&tl=zh-CN")) ||
                  (text == "Hẹn gặp" && pair.contains("sl=vi&tl=en")) ||
                  text == "Can we start the meeting?" else { throw Failure("Unexpected free input") }
            let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!
            return (Data(#"[[["Xin ","Hello"],["chào!","there"]],null,"en"]"#.utf8), response)
        }
        let model = MeetingModel(store: store, translator: translator, defaults: defaults,
                                 arguments: [], initialProvider: .free)
        let toKorean = try await translator.translate("你好", from: .chinese, to: .korean, using: .free)
        let toChinese = try await translator.translate("안녕하세요", from: .korean, to: .chinese, using: .free)
        try check(toKorean == "Xin chào!" && toChinese == toKorean, "Free Chinese and Korean request codes")
        let sample = try await model.translateSample()
        try check(sample == "Xin chào!", "Joined response chunks")
        let meeting = Meeting(startedAt: Date(), language: .automatic, mode: .room)
        try await model.begin(meeting)
        model.ingest(TranscriptBatch(segments: [Segment(source: .microphone, start: 0, end: 1,
                                                       text: "A+B & C", language: .english)]), meetingID: meeting.id)
        try await waitFor(.translated, in: model)
        model.draft.text = "Tiếng Việt"
        await model.translateDraft(target: .japanese)?.value
        try check(model.draft.result == sample, "Free typed draft")
        model.selectOutputs([.english, .vietnamese])
        model.ingest(TranscriptBatch(segments: [
            Segment(source: .microphone, start: 1, end: 2, text: "テスト", language: .japanese),
            Segment(source: .microphone, start: 2, end: 3, text: "Hẹn gặp", language: .vietnamese)
        ]), meetingID: meeting.id)
        try await waitFor(.translated, in: model, segmentIndex: 1)
        try await waitFor(.translated, in: model, segmentIndex: 2)
        model.selectOutputs([.vietnamese])
        model.ingest(TranscriptBatch(segments: [
            Segment(source: .microphone, start: 3, end: 4, text: "A+B & C", language: .english),
            Segment(source: .microphone, start: 4, end: 5, text: "Nguyên văn", language: .vietnamese)
        ]), meetingID: meeting.id)
        try await waitFor(.translated, in: model, segmentIndex: 3)
        let rows = model.showing!.segments
        try check(rows[1].translation == "EN  Xin chào!\nVI  Xin chào!" && rows[1].text == "テスト" &&
                  rows[2].text == "Hẹn gặp" && rows[2].targetLanguage == .english && rows[3].text == "A+B & C" &&
                  rows[4].text == "Nguyên văn" && !model.canRetryTranslation(rows[4], in: meeting), "Selectable output languages")
        model.selectProvider(.cloud)
        do {
            _ = try await model.translateSample()
            throw Failure("Cloud must not fall back to Free")
        } catch TranslationProblem.missingConfig {}
        model.selectProvider(.off)
        try check(!model.translationEnabled && model.translateDraft(target: .japanese) == nil, "Off stops drafts")
        try await model.close(meeting.id)
        let reopened = try store.load().meetings.first!.segments
        try check(reopened[1].outputs == [.english, .vietnamese] && reopened[3].outputs == [.vietnamese], "Persist display choices")
        print("PASS multilingual display, Free POST, escaping, speech, draft, multi-part responses, Cloud isolation and off")
    }

    @MainActor
    private static func roomRecognitionModeCheck(_ store: MeetingStore) async throws {
        let roomStore = MeetingStore(folder: store.folder.appendingPathComponent("room-recognition"))
        let model = MeetingModel(store: roomStore, arguments: ["--meeting-mode", "room", "--meeting-language", "ja"])
        try check(model.recognitionMode == .automatic, "A forced Japanese CLI mode cannot lock room audio")
        model.language = .english
        try check(model.recognitionMode == .automatic, "The online language preference does not lock room audio")
        model.mode = .brave
        try check(model.recognitionMode == .english, "Returning to online restores its language preference")
        model.mode = .room
        let room = Meeting(startedAt: Date(), language: model.recognitionMode, mode: .room)
        try await model.begin(room)
        model.setReplyOverride(.japanese)
        let reply = Segment(source: .microphone, start: 1, end: 2, text: "Chào bạn", language: .vietnamese)
        model.ingest(TranscriptBatch(segments: [reply], pendingStarts: [:]), meetingID: room.id)
        try check(model.showing?.segments.first?.targetLanguage == .japanese,
                  "Room speech translation target can still be locked")
        try await model.close(room.id)
        print("PASS room recognition stays automatic and its speech target stays adjustable")
    }

    @MainActor
    static func main() async throws {
        setbuf(stdout, nil)
        let arguments = CommandLine.arguments
        guard arguments.count == 3 else { throw Failure("Usage: mvp-checks engine|speech-inputs|gipformer|mac-live|cloud|reopen|playback|playback-fixture <test store>") }
        let store = MeetingStore(folder: URL(fileURLWithPath: arguments[2], isDirectory: true))
        switch arguments[1] {
        case "playback":
            try await PlaybackChecks.run(store: store)
        case "playback-fixture":
            _ = try PlaybackChecks.fixtures(store: store)
        case "mac-live":
            try await macLiveCheck(store)
        case "gipformer":
            try await gipformerCheck(store.folder)
        case "speech-inputs":
            let directory = URL(fileURLWithPath: "build/tinyasr/models")
            try await independentLanguages(store, resources: directory)
            let models = try TranscriptModels(mode: .automatic, directory: directory)
            try await microphoneLanguageCheck(models)
            try await endOfUtteranceCheck(models)
            try await briefSpeechCheck(models)
            try await noisyTurnCheck(models)
        case "speech-download":
            try await speechDownloadCheck(store.folder)
        case "engine":
            try await speechCatalogCheck(store)
            try await microphoneFilterCheck()
            try captureCheck()
            try captureGapCheck()
            try desktopReopenCheck()
            try await stereoSpeechCheck()
            try sessionClockCheck()
            try await lifecycleCheck(store)
            try await liveMuteCheck(store, resources: URL(fileURLWithPath: (ProcessInfo.processInfo.environment["MEETING_APP_PATH"] ?? "build/Meeting Trans.app") + "/Contents/Resources/TinyASR"))
            try await recordedLifecycleCheck(store)
            try floatingStyleCheck()
            try await floatingPanelCheck(store)
            try await floatingReadingPositionCheck(store)
            try transcriptOrderCheck()
            try await roomRecognitionModeCheck(store)
            try check(replyTarget(for: .vietnamese, override: nil, context: nil) == nil, "Ask first")
            try check(replyTarget(for: .english, override: .japanese, context: nil) == .vietnamese, "EN to VI")
            try check(replyTarget(for: .vietnamese, override: .japanese, context: .english) == .japanese, "Lock")
            try check(replyTarget(for: .vietnamese, override: nil, context: .english) == .english, "Auto")
            try previewCheck()
            try finalLanguageCheck()
            try await engineCheck()
            try await automaticCheck(store)
        case "cloud":
            try await providerSetupCheck(store)
            try transcriptExportCheck(store)
            try draftValueCheck()
            try draftKeyboardCheck()
            try await historyWhileLiveCheck(store)
            try await routingCheck(store)
            try await asyncStorageCheck(in: store.folder.appendingPathComponent("async-storage"))
            try await quitRecoveryCheck(in: store.folder.appendingPathComponent("quit-recovery"))
            try translationKeyCheck()
            try await freeTranslationCheck(store)
            try await cloudCheck(store)
            try await hybridCheck(store)
            try await retryScheduleCheck(store)
            try await firstPreviewTargetCheck(store)
            try await awaitedWriteCheck(store)
            try await configurationCheck(store)
        case "reopen":
            let history = try store.load()
            let row = history.meetings.first?.segments.first
            try check(history.invalidCount == 0 && history.meetings.count == 1, "Saved meeting count")
            try check(row?.translation == "Xin chào từ phép thử." && row?.translationState == .translated,
                      "Persisted translation")
            try check(row?.source == .microphone && row?.start == 1.25 && row?.end == 2.5
                      && row?.text == "Hello from the test.", "Persisted original and timestamps")
            let interrupted = history.meetings.first?.segments.last
            try check(interrupted?.translationState == .local && interrupted?.translation == nil,
                      "Interrupted translation reopens ready to retry")
            let db = try MeetingDatabase(url: store.databaseURL)
            try check(try db.query("PRAGMA integrity_check") { $0.string(0) } == ["ok"], "SQLite integrity")
            print("PASS fresh process loaded original, translation, source, timestamps and retryable interrupted segment")
        default:
            throw Failure("Unknown check")
        }
    }

    private static func finalLanguageCheck() throws {
        try check(FinalTranscriptLanguage.agrees("We received your message and will respond tomorrow.", with: .english),
                  "Clear English transcript corroboration")
        try check(FinalTranscriptLanguage.agrees("Chúng ta sẽ trao đổi thêm về kế hoạch vào sáng mai.", with: .vietnamese),
                  "Clear Vietnamese transcript corroboration")
        try check(FinalTranscriptLanguage.agrees("詳しい日程については明日の会議で確認しましょう。", with: .japanese),
                  "Clear Japanese transcript corroboration")
        try check(!FinalTranscriptLanguage.agrees("Pardon, je ne vous entends pas très bien.", with: .english),
                  "Unrestricted text classifier rejects a different language")
        try check(!FinalTranscriptLanguage.agrees("Yes.", with: .english)
                  && !FinalTranscriptLanguage.agrees("ありがとう", with: .japanese)
                  && !FinalTranscriptLanguage.agrees("hello hello hello hello hello", with: .english)
                  && !FinalTranscriptLanguage.agrees("Alex, 12. Alex, 12.", with: .english),
                  "Short, repetitive and name-number-only text cannot corroborate a label")
        print("PASS corroborating transcript distinguishes JA/EN/VI and rejects short, repetitive and foreign text")
    }

    private static func sessionClockCheck() throws {
        var clock = SessionClock(origin: 100)
        try check(clock.milliseconds(at: 99) == 0, "Pre-origin time clamps to zero")
        clock.pause(at: 102)
        clock.pause(at: 104)
        try check(clock.milliseconds(at: 107) == 2000, "Pause freezes time")
        clock.resume(at: 112)
        clock.resume(at: 113)
        try check(clock.milliseconds(at: 112.25) == 2250, "Resume offset")
        clock.pause(at: 113)
        clock.resume(at: 123)
        try check(clock.milliseconds(at: 123.75) == 3750, "Multiple pauses exclude each interval once")
        print("PASS session clock freezes and excludes repeated pauses")
    }

    @MainActor
    private static func lifecycleCheck(_ root: MeetingStore) async throws {
        let store = MeetingStore(folder: root.folder.appendingPathComponent("lifecycle"))
        let resources = URL(fileURLWithPath: (ProcessInfo.processInfo.environment["MEETING_APP_PATH"] ?? "build/Meeting Trans.app") + "/Contents/Resources/TinyASR")
        let capture = FakeMeetingCapture()
        let notifications = NotificationCenter()
        let time = TestHostClock()
        var archives: [TestArchive] = []
        var failures: [@Sendable (String) -> Void] = []
        let recorder = MeetingModel(store: store, arguments: ["--meeting-language", "en"],
                                    modelDirectory: resources, now: { time.value },
                                    sleepNotifications: notifications, makeArchive: { meeting, failure in
            let saved = try await store.loadAsync().meetings.contains { $0.id == meeting.id && $0.endedAt == nil }
            try check(saved && capture.canChoose, "Prepare the store and archive before capture")
            failures.append(failure)
            let archive = TestArchive()
            archives.append(archive)
            return archive
        })
        capture.failOpening = true
        await recorder.start(capture: capture)
        try check(recorder.phase == .idle && recorder.activeMeeting == nil
                  && recorder.notice == "Synthetic capture failure" && archives.first?.finishes == 1,
                  "Capture failure returns to idle")
        try check(try store.load().meetings.isEmpty, "Failed start removes the prepared meeting")
        capture.failOpening = false

        async let first: Void = recorder.start(capture: capture)
        async let duplicate: Void = recorder.start(capture: capture)
        _ = await (first, duplicate)
        guard let id = recorder.activeMeeting, let archive = archives.last,
              let firstStream = capture.callbacks.last else { throw Failure("Missing active meeting") }
        try check(recorder.phase == .recording && capture.starts == 2 && recorder.meetings.count == 1,
                  "Concurrent starts open one recording after the failed attempt")

        let silence = [Float](repeating: 0, count: 4000)
        firstStream(PCMChunk(source: .desktop, rate: 16_000, pts: 99.875, samples: silence))
        var speechPTS = 100.125
        try feedFixture(.english, frameCapacity: 4096) { samples, rate in
            firstStream(PCMChunk(source: .microphone, rate: rate, pts: speechPTS, samples: samples))
            speechPTS += Double(samples.count) / rate
        }
        time.value = speechPTS + 0.25
        let pauseAt = time.value
        capture.beforeStop = {
            firstStream(PCMChunk(source: .desktop, rate: 16_000, pts: pauseAt - 0.125, samples: silence))
        }
        await recorder.pause()
        let frozen = recorder.elapsedMilliseconds
        let beforeResume = archive.chunks
        try check(recorder.phase == .paused && capture.phase == .stopped && recorder.activeMeeting == id,
                  "Pause releases the sources while keeping the meeting")
        try check(archive.pauses == 1 && beforeResume.first?.pts == 0
                  && beforeResume.first?.samples.count == 2000 && beforeResume.dropFirst().first?.pts == 0.125,
                  "Pause flushes archive and both sources agree on the shared origin")
        try check(beforeResume.last?.source == .desktop && beforeResume.last?.samples.count == 2000,
                  "Pause drains buffered capture up to its timeline boundary")
        try check(recorder.showing?.segments.contains(where: { $0.text.lowercased().contains("tuesday") }) == true,
                  "Pause finalizes and saves an in-progress ASR turn")
        time.value = pauseAt + 10
        firstStream(PCMChunk(source: .desktop, rate: 16_000, pts: time.value, samples: silence))
        try check(recorder.elapsedMilliseconds == frozen && archive.chunks.count == beforeResume.count,
                  "Ten seconds of pause add no samples or playback time")

        await recorder.resume()
        try check(recorder.phase == .recording && recorder.activeMeeting == id && capture.starts == 3,
                  "Resume reopens capture with the same meeting and archive")
        guard let secondStream = capture.callbacks.last else { throw Failure("Missing resumed callback") }
        firstStream(PCMChunk(source: .microphone, rate: 16_000, pts: time.value, samples: silence))
        secondStream(PCMChunk(source: .desktop, rate: 16_000, pts: time.value, samples: silence))
        let latest = archive.chunks.last
        try check(archive.chunks.count == beforeResume.count + 1 && latest?.source == .desktop
                  && abs((latest?.pts ?? -1) - (pauseAt - 100)) < 0.000001,
                  "Resume rejects the stale callback and excludes ten seconds from archive PTS")

        time.value += 0.5
        notifications.post(name: NSWorkspace.willSleepNotification, object: nil)
        try await waitForLifecycle { recorder.phase == .paused && !recorder.isBusy }
        notifications.post(name: NSWorkspace.didWakeNotification, object: nil)
        await Task.yield()
        try check(recorder.phase == .paused && capture.phase == .stopped, "Wake requires explicit resume")
        capture.failOpening = true
        await recorder.resume()
        try check(recorder.phase == .paused && recorder.activeMeeting == id && archive.pauses == 2,
                  "A failed resume remains retryable or stoppable")
        capture.failOpening = false
        let duration = recorder.elapsedMilliseconds
        await recorder.stop()
        let saved = try store.load().meetings
        try check(archive.finishes == 1 && saved.count == 1 && saved.first?.endedAt != nil
                  && saved.first?.durationMS == duration && recorder.phase == .idle,
                  "Stop while paused finalizes and saves the compressed duration")

        await recorder.start(capture: capture)
        let nextID = recorder.activeMeeting
        failures[1]("Writer error from previous meeting")
        await Task.yield()
        try check(nextID != id && recorder.activeMeeting == nextID && recorder.phase == .recording,
                  "A new meeting ignores old writer errors")
        failures.last?("Synthetic disk full")
        try await waitForLifecycle { recorder.phase == .idle && !recorder.isBusy }
        let reopened = try store.load().meetings
        try check(recorder.notice == "Synthetic disk full" && capture.phase == .stopped
                  && recorder.activeMeeting == nil && recorder.meetings.map(\.id) == [id]
                  && recorder.selectedMeeting == id && reopened.map(\.id) == [id],
                  "A fatal writer error removes an empty failed session")

        await recorder.start(capture: capture)
        guard let audioOnlyID = recorder.activeMeeting, let stream = capture.callbacks.last else {
            throw Failure("Missing audio-only meeting")
        }
        stream(PCMChunk(source: .microphone, rate: 16_000, pts: time.value, samples: silence))
        time.value += 0.25
        failures.last?("Synthetic writer failure after PCM")
        try await waitForLifecycle { recorder.phase == .idle && !recorder.isBusy }
        let audioOnly = try store.load().meetings.first { $0.id == audioOnlyID }
        try check(audioOnly?.endedAt != nil && audioOnly?.state == .interrupted && audioOnly?.segments.isEmpty == true,
                  "A fatal writer error preserves audio-only sessions with admitted PCM")

        for resumeImmediately in [false, true] {
            await recorder.start(capture: capture)
            guard let pausedID = recorder.activeMeeting else { throw Failure("Missing meeting for paused failure") }
            await recorder.pause()
            let starts = capture.starts
            try check(recorder.phase == .paused && !recorder.isBusy, "Run the persistence failure with capture paused")

            let db = try MeetingDatabase(url: store.databaseURL)
            try db.execute("""
                CREATE TRIGGER fail_live_segment BEFORE INSERT ON segments
                WHEN (SELECT ended_at FROM meetings WHERE id = NEW.meeting_id) IS NULL
                BEGIN SELECT RAISE(ABORT, 'Synthetic paused SQLite failure'); END
                """)
            let segment = Segment(source: .desktop, start: 0, end: 0.25,
                                  text: "Incremental update while paused.", language: .english)
            recorder.ingest(TranscriptBatch(segments: [segment]), meetingID: pausedID)
            if resumeImmediately { await recorder.resume() }
            try await waitForLifecycle { recorder.phase == .idle && !recorder.isBusy }
            try db.execute("DROP TRIGGER fail_live_segment")
            try check(recorder.notice?.contains("Synthetic paused SQLite failure") == true,
                      "Incremental persistence failed while capture was paused")
            let finalized = try store.load().meetings.first { $0.id == pausedID }
            try check(capture.starts == starts && capture.phase == .stopped && recorder.activeMeeting == nil
                      && finalized?.endedAt != nil && finalized?.segments.map(\.id) == [segment.id],
                      "Paused persistence failure stops without reopening capture and salvages the transcript")
        }

        await recorder.start(capture: capture)
        guard let hardwareID = recorder.activeMeeting, let stream = capture.callbacks.last else {
            throw Failure("Missing meeting for unexpected capture stop")
        }
        stream(PCMChunk(source: .microphone, rate: 16_000, pts: time.value, samples: silence))
        time.value += 0.25
        await capture.stop()
        try await waitForLifecycle { recorder.phase == .idle && !recorder.isBusy }
        let hardwareFailure = try await store.loadAsync().meetings.first { $0.id == hardwareID }
        try check(hardwareFailure?.state == .interrupted && hardwareFailure?.endedAt != nil
                  && recorder.notice == ui("Audio capture stopped.", "Nguồn thu âm đã dừng."),
                  "Unexpected capture stop safely persists an interrupted audio session")

        let unusable = root.folder.appendingPathComponent("unusable-lifecycle-store")
        try Data().write(to: unusable)
        let badStore = MeetingStore(folder: unusable)
        let badRecorder = MeetingModel(store: badStore, arguments: ["--meeting-language", "en"],
                                       modelDirectory: resources)
        let neverOpened = FakeMeetingCapture()
        await badRecorder.start(capture: neverOpened)
        try check(badRecorder.phase == .idle && badRecorder.activeMeeting == nil && neverOpened.starts == 0,
                  "An unwritable store never opens capture")
        print("PASS lifecycle rollback, duplicate start, pause flush, compressed PCM, stale input, sleep and safe stop")
    }

    @MainActor
    private static func liveMuteCheck(_ root: MeetingStore, resources: URL) async throws {
        let store = MeetingStore(folder: root.folder.appendingPathComponent("live-mute"))
        let capture = FakeMeetingCapture()
        let time = TestHostClock()
        let archive = TestArchive()
        let model = MeetingModel(store: store, arguments: [], modelDirectory: resources,
                                 now: { time.value }, makeArchive: { _, _ in archive })
        model.toggleSource(.microphone)
        try check(model.mutedSources.isEmpty, "No mute outside a live session")
        await model.start(capture: capture)
        guard let send = capture.callbacks.last, let id = model.activeMeeting else {
            throw Failure("No live mute callback")
        }
        func chunk(_ source: AudioSource, _ pts: Double) -> PCMChunk {
            PCMChunk(source: source, rate: 16_000, pts: pts, samples: Array(repeating: 0, count: 4_000))
        }
        model.toggleSource(.microphone)
        let mutedSpeech = try fixtureChunks(.english, source: .microphone, pts: 100)
        for part in mutedSpeech { send(part) }
        send(chunk(.desktop, 100))
        try check(capture.mutedSources == [.microphone] && archive.chunks.map(\.source) == [.desktop],
                  "Muting mic keeps app audio only, even if the device continues delivering samples")
        time.value = 108
        model.toggleSource(.desktop)
        send(chunk(.desktop, 108))
        try check(model.allSourcesMuted && archive.chunks.count == 1 && model.elapsedMilliseconds == 8000,
                  "Silencing both sources keeps the clock running")
        model.toggleSource(.microphone)
        send(chunk(.desktop, 108.25))
        send(chunk(.microphone, 106))
        send(chunk(.microphone, 107.875))
        try check(archive.chunks.count == 2 && archive.chunks.last?.source == .microphone
                  && archive.chunks.last?.pts == 8 && archive.chunks.last?.samples.count == 2000
                  && capture.starts == 1 && capture.mutedSources == [.desktop],
                  "Mic returns independently, clipping delayed audio at the unmute boundary")
        time.value = 109
        await model.pause()
        try check(model.liveMeeting?.segments.isEmpty == true && model.mutedSources == [.desktop],
                  "Muted speech did not reach ASR and pause retained source choices")
        time.value = 119
        await model.resume()
        guard let resumed = capture.callbacks.last else { throw Failure("No resumed callback") }
        resumed(chunk(.desktop, 119))
        resumed(chunk(.microphone, 119))
        try check(model.phase == .recording && model.activeMeeting == id && capture.mutedSources == [.desktop]
                  && archive.chunks.count == 3 && archive.chunks.last?.pts == 9,
                  "Resume opens only enabled sources in the same session")
        time.value = 119.5
        model.toggleSource(.desktop)
        resumed(chunk(.desktop, 119.5))
        try check(archive.chunks.count == 4 && archive.chunks.last?.source == .desktop
                  && archive.chunks.last?.pts == 9.5, "App audio rejoins the shared timeline")
        model.toggleSource(.microphone)
        time.value = 120
        await model.stop()
        try check(model.mutedSources.isEmpty, "Stopping clears session mute choices")
        model.mode = .room
        await model.start(capture: capture)
        model.toggleSource(.desktop)
        try check(model.mutedSources.isEmpty && capture.mutedSources.isEmpty, "Room has no app toggle")
        model.toggleSource(.microphone)
        try check(model.allSourcesMuted && capture.mutedSources == [.microphone], "Room can silence its only input")
        await model.stop()
        print("PASS independent live mute, delayed PCM, ASR, pause/resume, clock, session reset and room mode")
    }

    @MainActor
    private static func recordedLifecycleCheck(_ root: MeetingStore) async throws {
        let store = MeetingStore(folder: root.folder.appendingPathComponent("recorded-lifecycle"))
        let resources = URL(fileURLWithPath: (ProcessInfo.processInfo.environment["MEETING_APP_PATH"] ?? "build/Meeting Trans.app") + "/Contents/Resources/TinyASR")
        let capture = FakeMeetingCapture()
        let time = TestHostClock()
        let model = MeetingModel(store: store, arguments: ["--meeting-language", "en"],
                                 modelDirectory: resources, now: { time.value }, makeArchive: { meeting, onFailure in
            try await AudioArchive.open(meetingID: meeting.id, store: store, mode: meeting.mode, onFailure: onFailure)
        })

        let blocked = root.folder.appendingPathComponent("blocked-archive")
        let blockedStore = MeetingStore(folder: blocked)
        let blockedMeeting = Meeting(startedAt: Date(), language: .automatic, mode: .room)
        try blockedStore.save(blockedMeeting)
        try Data([1]).write(to: blocked.appendingPathComponent("Audio"))
        do {
            _ = try await AudioArchive.open(meetingID: blockedMeeting.id, store: blockedStore, mode: .room) { _ in }
            throw Failure("Archive accepted an unusable track directory")
        } catch let failure as Failure { throw failure }
        catch { print("PASS unusable audio path rejected before capture") }

        func tone(_ source: AudioSource, at pts: Double) -> PCMChunk {
            let rate = source == .desktop ? 48_000.0 : 44_100.0
            let frequency = source == .desktop ? 997.0 : 431.0
            let samples = (0..<Int(rate / 2)).map { Float(0.2 * sin(2 * Double.pi * frequency * Double($0) / rate)) }
            return PCMChunk(source: source, rate: rate, pts: pts, samples: samples)
        }

        await model.start(capture: capture)
        guard let id = model.activeMeeting, let pcm = capture.callbacks.last, let gap = capture.gapCallbacks.last
        else { throw Failure("Missing integrated recording callbacks") }
        pcm(tone(.desktop, at: 100))
        pcm(tone(.microphone, at: 100.25))
        gap(.began(source: .desktop, at: 100.5, reason: .appExited))
        time.value = 101
        capture.beforeStop = { gap(.ended(source: .desktop, at: 101.25)) }
        await model.pause()
        let paused = try await store.loadAsync().meetings.first
        try check(paused?.id == id && paused?.state == .paused && paused?.durationMS == 1000,
                  "SQLite stores the pause state and exact cutoff")
        try check(try store.audioChunks(meetingID: id).filter { $0.state == .ready }.count == 2,
                  "Pause seals both encoders")

        time.value = 111
        await model.resume()
        try check(try await store.loadAsync().meetings.first?.state == .recording,
                  "SQLite stores the resumed state")
        guard let resumedPCM = capture.callbacks.last, let resumedGap = capture.gapCallbacks.last
        else { throw Failure("Missing resumed callbacks") }
        gap(.began(source: .desktop, at: 111, reason: .tapUnavailable))
        pcm(tone(.desktop, at: 111.75))
        resumedPCM(tone(.desktop, at: 111))
        resumedPCM(tone(.microphone, at: 111.25))
        resumedGap(.began(source: .microphone, at: 111.75, reason: .microphoneUnavailable))
        time.value = 112
        await model.stop()

        let reopened = MeetingStore(folder: store.folder)
        let history = try await reopened.loadAsync().meetings
        try check(history.count == 1 && history[0].id == id && history[0].state == .completed
                  && history[0].endedAt != nil && history[0].durationMS == 2000
                  && history[0].appBundle == AppChoice.brave, "Reopen the completed session and source metadata")
        let desktop = try reopened.audioChunks(meetingID: id, source: .desktop)
        let microphone = try reopened.audioChunks(meetingID: id, source: .microphone)
        try check(desktop.map(\.startMS) == [0, 1000] && desktop.map(\.endMS) == [500, 1500]
                  && microphone.map(\.startMS) == [250, 1250] && microphone.map(\.endMS) == [750, 1750],
                  "Resumed AAC files share the compressed source timeline")
        for row in desktop + microphone {
            let file = try AVAudioFile(forReading: reopened.audioURL(for: row))
            guard let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: 24_000)
            else { throw Failure("Cannot allocate AAC read buffer") }
            try file.read(into: buffer)
            try check(row.state == .ready && file.fileFormat.channelCount == 1
                      && file.fileFormat.sampleRate == 48_000 && abs(file.length - 24_000) < 100
                      && buffer.floatChannelData.map { channels in
                          (2000..<4000).contains { abs(channels[0][$0]) > 0.05 }
                      } == true,
                      "SQLite points to readable half-second AAC files with audio content")
        }
        let gaps = try reopened.gaps(meetingID: id).filter { $0.reason != "captureDiscontinuity" }
        try check(gaps.map(\.source) == [.desktop, .microphone] && gaps.map(\.startMS) == [500, 1750]
                  && gaps.map(\.endMS) == [1000, 2000]
                  && gaps.map(\.reason) == ["appExited", "microphoneUnavailable"],
                  "Capture loss persists against the right epoch, with pause clipping and stale event rejection")
        try check(history[0].mode == .application, "Default application capture persists")
        model.mode = .system
        time.value = 120
        await model.start(capture: capture)
        guard let systemID = model.activeMeeting, let systemPCM = capture.callbacks.last else {
            throw Failure("No system recording callback")
        }
        systemPCM(tone(.desktop, at: 120))
        systemPCM(tone(.microphone, at: 120))
        time.value = 121
        await model.stop()
        let systemMeeting = try await reopened.loadAsync().meetings.first { $0.id == systemID }
        let tracks = try reopened.audioChunks(meetingID: systemID)
        try check(systemMeeting?.mode == .system && systemMeeting?.appBundle == nil
                  && Set(tracks.map(\.source)) == [.desktop, .microphone], "System audio stores two tracks and no app binding")
        print("PASS application and system mode SQLite metadata and two separate AAC tracks")
        print("PASS integrated SQLite, compressed AAC timelines, source gaps and archive file reads")
    }

    @MainActor
    private static func waitForLifecycle(_ complete: () -> Bool) async throws {
        for _ in 0..<100 {
            if complete() { return }
            try await Task.sleep(for: .milliseconds(20))
        }
        throw Failure("Timed out waiting for a lifecycle transition")
    }

    private static func captureCheck() throws {
        let decoder = JSONDecoder()
        let encoder = JSONEncoder()
        let web = try decoder.decode(InputMode.self, from: Data(#""brave""#.utf8))
        let room = try decoder.decode(InputMode.self, from: Data(#""room""#.utf8))
        let desktop = try decoder.decode(InputMode.self, from: encoder.encode(InputMode.teamsDesktop))
        try check(web == .brave && room == .room && desktop == .teamsDesktop, "Stored modes")
        try check(web.needsAppAudio && desktop.needsAppAudio && !room.needsAppAudio, "Capture sources")

        let installed = URL(fileURLWithPath: "/Applications/Brave Browser.app")
        let otherCopy = URL(fileURLWithPath: "/tmp/Brave Browser.app")
        func app(_ pid: pid_t, bundle: String = AppChoice.brave, url: URL = installed,
                 launch: TimeInterval = 100) -> AppChoice {
            AppChoice(pid: pid, name: "Browser", bundle: bundle, bundleURL: url,
                      launchedAt: Date(timeIntervalSince1970: launch))
        }
        try check(InputMode.selectable == [.application, .system, .room] && InputMode.application.requiresAppSelection
                  && !InputMode.system.requiresAppSelection && InputMode.system.needsAppAudio, "Three capture choices")
        let custom = app(50, bundle: "example.meeting")
        try check(custom.supports(.application) && !custom.supports(.system), "Non-browser app eligibility")
        let one = try AppAudioTap.Scope.application([AppAudioProcess(object: 41, pid: 50, isRunningOutput: true)]).makeDescription()
        let all = try AppAudioTap.Scope.system.makeDescription()
        try check(!one.isExclusive && one.processes == [41] && all.isExclusive && all.processes.isEmpty, "Core Audio scope isolation")
        do {
            _ = try AppAudioTap.Scope.application([]).makeDescription()
            throw Failure("An empty application selection must never capture system audio")
        } catch is CaptureIssue {}
        print("PASS arbitrary app, explicit system mix and empty app rejection")
        let brave = app(10)
        let replacement = app(20)
        let second = app(30)
        let teams = app(40, bundle: AppChoice.teams[0])
        try check(brave.supports(.brave) && !brave.supports(.teamsDesktop) && !brave.supports(.room)
                  && teams.supports(.teamsDesktop) && !teams.supports(.brave), "Picker classification")
        try check(!brave.isSameProcess(as: app(10, launch: 200)), "PID reuse")
        try check(AppChoice.reconnectCandidates(for: brave, in: [teams, app(21, url: otherCopy)]) == [],
                  "Reconnect excludes other bundles and installations")
        try check(AppChoice.reconnectCandidates(for: brave, in: [teams, replacement]) == [replacement],
                  "Reconnect identifies one replacement")
        try check(AppChoice.reconnectCandidates(for: brave, in: [replacement, second]).count == 2,
                  "Ambiguous replacements are presented as separate choices")
        try check(AppChoice.automaticReplacement(from: [replacement, second], knownPeers: []) == nil
                  && AppChoice.automaticReplacement(from: [second], knownPeers: [second]) == nil
                  && AppChoice.automaticReplacement(from: [replacement], knownPeers: [second]) == replacement,
                  "Never silently switch to a known peer or ambiguous replacement")

        var silent = SourceStats()
        silent.lastArrival = 19
        silent.lastReadableArrival = 19
        try check(!CaptureHealth.isStalled(silent, since: 10, now: 20, expectsSamples: true), "Readable silence")
        try check(!CaptureHealth.isStalled(SourceStats(), since: 10, now: 20, expectsSamples: false),
                  "Idle app with no output")
        try check(CaptureHealth.isStalled(SourceStats(), since: 10, now: 20, expectsSamples: true),
                  "Active process without callbacks")
        silent.lastReadableArrival = 12
        try check(CaptureHealth.isStalled(silent, since: 10, now: 20, expectsSamples: false),
                  "Unreadable callbacks are not silence")
        print("PASS capture mode compatibility, safe process matching and silence versus stalled input")
    }

    private static func captureGapCheck() throws {
        var boundaries = CaptureGapBoundaries()
        var written: [SourceGap] = []
        var tracker = SourceGapTracker(milliseconds: { Int64(($0 - 100) * 1_000) },
                                       write: { written.append($0) })
        let desktop = AudioSource.desktop
        var input = SourceStats()
        input.lastReadableEnd = 102
        boundaries.observeIdle(desktop, at: 110)
        for event in boundaries.lose(desktop, reason: .appExited, stats: input, openedAt: 101, now: 112) {
            tracker.receive(event)
        }
        input.firstReadablePTS = 113
        input.lastReadableArrival = 114
        input.lastReadableEnd = 115
        for event in boundaries.lose(desktop, reason: .outputDeviceChanged, stats: input, openedAt: 113, now: 114) {
            tracker.receive(event)
        }
        try check(written == [SourceGap(source: desktop, startMS: 12_000, endMS: 13_000, reason: .appExited)],
                  "Healthy idle is excluded and recovery closes the first gap before the second loss")

        input.firstReadablePTS = 117
        input.lastReadableArrival = 118
        input.lastReadableEnd = 118
        for event in boundaries.stop(desktop, stats: input, openedAt: 117, now: 119) {
            tracker.receive(event)
        }
        try check(written.last == SourceGap(source: desktop, startMS: 15_000, endMS: 17_000, reason: .outputDeviceChanged),
                  "Stopping after rapid recovery uses first readable PCM, excluding recovered audio")

        let microphone = AudioSource.microphone
        var micInput = SourceStats()
        micInput.lastReadableEnd = 120
        for event in boundaries.lose(microphone, reason: .microphoneUnavailable, stats: micInput,
                                     openedAt: 119, now: 121) {
            tracker.receive(event)
        }
        micInput.lastReadableArrival = 120
        micInput.firstReadablePTS = 119
        for event in boundaries.stop(microphone, stats: micInput, openedAt: 122, now: 125) {
            tracker.receive(event)
        }
        try check(written.count == 3
                  && written.last == SourceGap(source: microphone, startMS: 20_000, endMS: 25_000,
                                              reason: .microphoneUnavailable),
                  "Stopping an unrecovered source ignores PCM from an old input")

        tracker.receive(.began(source: microphone, at: 126, reason: .inputDeviceChanged))
        tracker.receive(.began(source: microphone, at: 127, reason: .microphoneUnavailable))
        tracker.receive(.began(source: desktop, at: 127, reason: .tapUnavailable))
        tracker.receive(.ended(source: desktop, at: 127))
        tracker.receive(.ended(source: microphone, at: 128))
        tracker.receive(.ended(source: microphone, at: 129))
        try check(written.count == 4 && written.last == SourceGap(source: microphone, startMS: 26_000, endMS: 28_000,
                                                                 reason: .inputDeviceChanged),
                  "Tracker pairs sources independently, preserves the first reason and drops empty or duplicate gaps")

        var idleInput = SourceStats()
        idleInput.lastReadableEnd = 130
        boundaries.observeIdle(desktop, at: 141)
        for event in boundaries.lose(desktop, reason: .tapUnavailable, stats: idleInput, openedAt: 130, now: 142) {
            tracker.receive(event)
        }
        for event in boundaries.stop(desktop, stats: idleInput, openedAt: 130, now: 143) {
            tracker.receive(event)
        }
        try check(written.last == SourceGap(source: desktop, startMS: 42_000, endMS: 43_000, reason: .tapUnavailable),
                  "A tap failure after observed idle starts at detection")
        print("PASS gap tracker excludes healthy idle and closes rapid recovery before a second loss or stop")
    }

    @MainActor
    private static func microphoneFilterCheck() async throws {
        let archive = TestArchive()
        let input = SessionAudioInput(denoise: true) { archive.receive($0) }
        let epoch = UUID()
        input.open(id: epoch, at: 0, clock: SessionClock(origin: 0))
        for rate in [16_000.0, 44_100.0, 48_000.0] {
            let noise = (0..<Int(rate * 2)).map { Float(0.03 * sin(2 * Double.pi * 60 * Double($0) / rate)) }
            input.setDenoising(true)
            for source in [AudioSource.desktop, .microphone] {
                input.receive(PCMChunk(source: source, rate: rate, pts: 0, samples: noise), epochID: epoch)
            }
            let filtered = archive.chunks.last!
            let reference = archive.chunks.dropLast().last!
            try check(reference.samples == noise && filtered.samples.count == noise.count &&
                      filtered.pts == reference.pts && filtered.rate == rate, "Desktop unchanged and mic timeline intact")
            func power(_ samples: [Float]) -> Double {
                samples.suffix(Int(rate)).reduce(0.0) { $0 + Double($1 * $1) }
            }
            let delta = 10 * log10(power(filtered.samples) / power(noise))
            try check(delta.isFinite && delta < -5, "Reduce 60 Hz microphone hum")
            input.setDenoising(false)
            input.receive(PCMChunk(source: .microphone, rate: rate, pts: 2, samples: noise), epochID: epoch)
            try check(archive.chunks.last?.samples == noise, "Disabled mic is sample-identical")
            print("PASS mic only, bypass, timing, \(Int(rate)) Hz, hum \(delta) dB")
        }
    }

    @MainActor
    private static func independentLanguages(_ root: MeetingStore, resources: URL) async throws {
        let store = MeetingStore(folder: root.folder.appendingPathComponent("input-languages"))
        let suite = "MeetingTrans.Inputs.\(UUID())"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let capture = FakeMeetingCapture()
        let time = TestHostClock()
        let model = MeetingModel(store: store, defaults: defaults, arguments: ["--meeting-mode", "brave"],
                                 modelDirectory: resources, now: { time.value })
        model.selectLanguage(.english, on: .desktop)
        model.selectLanguage(.vietnamese, on: .microphone)
        try check(model.sourceSummary == "EN/VI", "Separate source choices")
        let restored = MeetingModel(store: store, defaults: defaults, arguments: [], modelDirectory: resources)
        try check(restored.sourceLanguage(.desktop) == .english && restored.sourceLanguage(.microphone) == .vietnamese,
                  "Restart restores each source independently")
        await model.start(capture: capture)
        guard let send = capture.callbacks.last else { throw Failure("No source callback") }
        let desktop = try fixtureChunks(.english, source: .desktop, pts: 100)
        let mic = try fixtureChunks(.vietnamese, source: .microphone, pts: 100)
        for chunk in (desktop + mic).sorted(by: { $0.pts < $1.pts }) { send(chunk) }
        time.value = 108
        model.selectLanguage(.japanese, on: .microphone)
        try check(model.sourceSummary == "EN/JA" && capture.starts == 1, "Switch only mic without restarting")
        let next = try fixtureChunks(.japanese, source: .microphone, pts: 108)
        let other = try fixtureChunks(.english, source: .desktop, pts: 108)
        for chunk in (next + other).sorted(by: { $0.pts < $1.pts }) { send(chunk) }
        time.value = 118
        await model.stop()
        let rows = try await store.loadAsync().meetings.first!.segments
        let appRows = rows.filter { $0.source == .desktop }
        let micRows = rows.filter { $0.source == .microphone }
        try check(appRows.count >= 2 && appRows.allSatisfy { $0.language == .english && $0.languageConfidence == 1 }
                  && micRows.first?.language == .vietnamese && micRows.last?.language == .japanese
                  && micRows.allSatisfy { $0.languageConfidence == 1 }, "Per-source fixed language and switch")
        model.selectLanguage(.automatic, on: .desktop)
        try check(model.sourceSummary == "Auto/JA", "Auto applies only to desktop")
        try check(MeetingModel(store: store, defaults: defaults, arguments: []).sourceSummary == "Auto/JA",
                  "Switching to Auto only resets the requested input")
        model.mode = .room
        try check(model.recognitionMode == .japanese && model.sourceSummary == "JA", "Room follows microphone")
        print("PASS separate EN/VI inputs, live mic switch to JA, independent auto and room mode")
    }

    private static func gipformerCheck(_ folder: URL) async throws {
        let app = ProcessInfo.processInfo.environment["MEETING_APP_PATH"] ?? "build/Meeting Trans.app"
        let resources = URL(fileURLWithPath: app + "/Contents/Resources")
        guard let gip = Gipformer(directory: resources.appendingPathComponent("Gipformer")) else {
            throw Failure("Gipformer missing from bundle")
        }
        gip.prepare()
        let models = try TranscriptModels(mode: .automatic, directory: resources.appendingPathComponent("TinyASR"))
        let mic = try fixtureChunks(.vietnamese, source: .microphone, pts: 0)
        let desktop = try fixtureChunks(.vietnamese, source: .desktop, pts: 0)
        let expected = "tôi sẽ gửi báo cáo vào sáng thứ sáu"
        let silence = [Float](repeating: 0, count: 16_000)
        try check(gip.submit(silence[...])?.result() == nil, "No filler on silence")
        let both = TranscriptRunner(models: models, origin: 0, fixedDesktopLanguage: .vietnamese, gipformer: gip)
        for chunk in (mic + desktop).sorted(by: { $0.pts < $1.pts }) { both.receive(chunk) }
        await both.finish()
        let batch = both.drain()
        try check(batch.segments.count == 2 && Set(batch.segments.map(\.source)).count == 2 &&
                  batch.segments.allSatisfy { $0.language == .vietnamese && $0.text == expected && $0.end > $0.start }
                  && batch.issue == nil && batch.previews.isEmpty,
                  "One preferred VI final per source in Auto and fixed mode. Got \(batch.segments.map(\.text))")
        let saved = batch.segments.first { $0.source == .microphone }!
        let replay = try await both.retranscribe(mic, in: ASRBacklog(source: .microphone, start: 0, end: 3),
                                                language: .vietnamese)
        try check(replay.segments.map(\.text) == [expected] && both.drain().segments.isEmpty,
                  "Archive recognition uses the same model without reposting the live line")
        let raw = mic.flatMap(\.samples)
        // Remove trailing synthetic silence before inserting controlled pauses.
        let phrase = Array(raw.prefix((raw.lastIndex { abs($0) > 0.004 } ?? raw.count - 1) + 1))
        for gapMS in [600, 800, 1_100] {
            let paused = TranscriptRunner(models: models, origin: 0, fixedMicrophoneLanguage: .vietnamese, gipformer: gip)
            let audio = phrase + [Float](repeating: 0, count: gapMS * 48) + phrase
            paused.receive(PCMChunk(source: .microphone, rate: 48_000, pts: 0, samples: audio))
            await paused.finish()
            let texts = paused.drain().segments.map(\.text)
            let wanted = gapMS < 1_000 ? [expected + " " + expected] : [expected, expected]
            try check(texts == wanted, "VI pause of \(gapMS) ms must preserve both onsets. Got \(texts)")
        }
        print("PASS VI resumes after 600/800 ms and splits after 1100 ms without moving the next word")
        let quiet = TranscriptRunner(models: models, origin: 0, fixedMicrophoneLanguage: .vietnamese, gipformer: gip)
        quiet.receive(PCMChunk(source: .microphone, rate: 48_000, pts: 0,
                               samples: silence + raw.prefix(10_800).map { $0 * 0.04 } + silence + silence))
        await quiet.finish()
        let short = quiet.drain().segments
        try check(short.count == 1 && short[0].text.lowercased().contains("tôi"), "Quiet syllable with Gipformer")
        print("PASS Gipformer VI mic + desktop, Auto, archive, silence and quiet speech")

        let long = TranscriptRunner(models: models, origin: 0, fixedMicrophoneLanguage: .vietnamese, gipformer: gip)
        // The current 2.69 s fixture needs more than seven repetitions to cross the 19 s limit.
        let repetitions = Int(21 * 48_000 / raw.count) + 1
        for i in 0..<repetitions {
            long.receive(PCMChunk(source: .microphone, rate: 48_000, pts: Double(i * raw.count) / 48_000,
                                  samples: raw))
        }
        await long.finish()
        let lines = long.drain().segments
        let words = lines.map(\.text).joined(separator: " ").lowercased()
        try check(lines.count >= 2 && zip(lines, lines.dropFirst()).allSatisfy { $0.end <= $1.start }
                  && words.components(separatedBy: "báo cáo").count == repetitions + 1
                  && words.components(separatedBy: "thứ sáu").count == repetitions + 1,
                  "Keep all \(repetitions) Vietnamese phrases across a bounded cut. Got \(lines.count) lines: \(words)")
        print("PASS Gipformer long VI turn, ordered timestamps and no duplicated or dropped phrases")

        func recognize(with engine: Gipformer?) async throws -> String {
            let runner = TranscriptRunner(models: models, origin: 0, fixedMicrophoneLanguage: .vietnamese,
                                          gipformer: engine)
            for chunk in mic { runner.receive(chunk) }
            await runner.finish()
            let output = runner.drain()
            try check(output.segments.count == 1 && output.issue == nil, "Single VI result on fallback")
            return output.segments[0].text
        }
        let tiny = try await recognize(with: nil)
        try check(!tiny.isEmpty && tiny != saved.text, "Fixture distinguishes TinyASR and Gipformer. Got \(tiny)")
        for (name, script) in [("failed", "exit 1"), ("hung", "exec /bin/sleep 5")] {
            let dir = folder.appendingPathComponent(name)
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let executable = dir.appendingPathComponent("meeting-gipformer")
            try ("#!/bin/sh\n" + script + "\n").write(to: executable, atomically: true, encoding: .utf8)
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: executable.path)
            guard let broken = Gipformer(directory: dir) else { throw Failure("Missing test helper") }
            let result = try await recognize(with: broken)
            try check(result == tiny, "Keep TinyASR when Gipformer is \(name)")
        }
        print("PASS Gipformer priority with TinyASR fallback on missing, failed and blocked helper")
    }

    private static func microphoneLanguageCheck(_ models: TranscriptModels) async throws {
        let vi = try fixtureChunks(.vietnamese, source: .microphone, pts: 0)
        let runner = TranscriptRunner(models: models, origin: 0, fixedDesktopLanguage: .english)
        for chunk in vi.prefix(20) { runner.receive(chunk) }
        var openID: UUID?
        for _ in 0..<250 {
            if let preview = runner.drain().previews.first {
                openID = preview.id
                break
            }
            try await Task.sleep(for: .milliseconds(20))
        }
        try check(openID != nil, "Auto has an open microphone turn")
        runner.selectLanguage(.vietnamese, on: .microphone)
        for chunk in vi.dropFirst(20) { runner.receive(chunk) }
        await runner.finish()
        let rows = runner.drain().segments
        try check(rows.count == 1 && rows[0].id == openID && rows[0].language == .vietnamese
                  && rows[0].languageConfidence == 1 && rows[0].text.lowercased().contains("báo cáo")
                  && rows[0].text.lowercased().contains("thứ sáu"), "Locking Auto to VI preserves the open sentence")
        let meeting = Meeting(startedAt: Date(), language: .english, mode: .application)
        var displayed = rows[0]
        displayed.selectOutputs([.english, .vietnamese])
        try check(transcriptPair(for: displayed, in: meeting) == "VI → EN", "The microphone ASR code comes first")
        let replay = ASRBacklog(source: .microphone, start: 0, end: 3, recognitionMode: .vietnamese)
        let replayed = try await TranscriptRunner(models: models, origin: 0, fixedMicrophoneLanguage: .english)
            .retranscribe(vi, in: replay)
        try check(replayed.segments.first?.language == .vietnamese && replayed.segments.first?.languageConfidence == 1,
                  "Backfill uses the source lock at capture time")

        let quiet = TranscriptRunner(models: models, origin: 0, fixedMicrophoneLanguage: .vietnamese)
        let input = SessionAudioInput(denoise: true) { quiet.receive($0) }
        let epoch = UUID()
        input.open(id: epoch, at: 0, clock: SessionClock(origin: 0))
        let silence = [Float](repeating: 0, count: 48_000)
        let syllable = vi.flatMap(\.samples).prefix(10_800).map { $0 * 0.04 }
        let click = [Float](repeating: 0.009, count: 960)
        let signal = silence + click + silence + syllable + silence
        input.receive(PCMChunk(source: .microphone, rate: 48_000, pts: 0, samples: signal), epochID: epoch)
        await quiet.finish()
        let short = quiet.drain().segments
        try check(short.count == 1 && short[0].start > 1.8 && short[0].language == .vietnamese
                  && short[0].text.lowercased().contains("tôi"), "Quiet mic syllable survives while an impulse is ignored")
        print("PASS microphone Auto to VI mid-sentence, quiet speech, display direction and source-specific recovery")
    }

    @MainActor
    private static func macLiveCheck(_ store: MeetingStore) async throws {
        _ = NSApplication.shared
        try await microphoneFilterCheck()
        let resources = Bundle.main.resourceURL!.appendingPathComponent("TinyASR")
        try await liveMuteCheck(store, resources: resources)
        try await independentLanguages(store, resources: resources)
        let model = MeetingModel(store: store, arguments: ["--meeting-mode", "room"],
                                 initialProvider: .hyMT, modelDirectory: resources)
        model.selectOutputs([.english, .vietnamese])
        let meeting = Meeting(startedAt: Date(), language: .automatic, mode: .room)
        try await model.begin(meeting)
        let main = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1000, height: 640),
                            styleMask: [.titled], backing: .buffered, defer: false)
        main.alphaValue = 0
        let testName = "MacLive-\(UUID())"
        let settings = UserDefaults(suiteName: testName)!
        defer { settings.removePersistentDomain(forName: testName) }
        let controller = FloatingPanelController(defaults: settings)
        controller.attachMainWindow(main)
        controller.configure(model: model, capture: CaptureModel(arguments: []),
                             controls: FloatingSessionControls(stop: {}), reopenMain: {})
        let panel = controller.panel!
        panel.alphaValue = 0
        main.orderFrontRegardless()
        for style in [FloatingStyle.subtitle, .conversation] {
            controller.selectStyle(style)
            controller.show()
            try check(!main.isVisible && panel.isVisible, "Opening panel hides main")
            controller.hide()
            try check(main.isVisible && !panel.isVisible && model.activeMeeting == meeting.id, "Restore main and session")
        }
        main.orderOut(nil)
        print("PASS AppKit show/hide, both styles, same session")
        let runner = TranscriptRunner(models: try TranscriptModels(mode: .automatic, directory: resources), origin: 0)
        let input = SessionAudioInput(denoise: true) { runner.receive($0) }
        let epoch = UUID()
        input.open(id: epoch, at: 0, clock: SessionClock(origin: 0))
        var pts = 0.0
        defer { HYTranslation.shared.stop() }
        for language in [MeetingLanguage.english, .vietnamese, .japanese, .chinese, .korean, .english] {
            if pts > 0 && language == .english {
                model.selectOutputs([.chinese, .korean, .vietnamese])
                runner.selectLanguage(.english, on: .microphone)
            }
            try feedFixture(language, frameCapacity: 1024) { samples, rate in
                var noisy = samples
                for i in noisy.indices {
                    let t = pts + Double(i) / rate
                    noisy[i] += Float(0.012 * sin(2 * Double.pi * 60 * t))
                }
                input.receive(PCMChunk(source: .microphone, rate: rate, pts: pts, samples: noisy), epochID: epoch)
                pts += Double(samples.count) / rate
            }
            await runner.flush()
            let batch = runner.drain()
            try check(!batch.segments.isEmpty && batch.segments.allSatisfy { $0.language == language }, "Filtered ASR \(language)")
            model.ingest(batch, meetingID: meeting.id)
            for _ in 0..<1200 {
                if model.showing!.segments.allSatisfy({ $0.translation != nil }) { break }
                try await Task.sleep(for: .milliseconds(100))
            }
            let row = model.showing!.segments.last!
            print("MAC", row.text, "=>", row.translation ?? row.translationError ?? "nil")
            try check(row.translation != nil && !row.text.isEmpty && row.outputs == model.outputs, "Local captions")
            if language == .english && model.outputs.contains(.chinese) {
                try check(["ZH  ", "KO  ", "VI  "].allSatisfy { row.translation!.contains($0) }, "Three local translations")
            }
            if language == .japanese {
                try check(row.translation!.contains("EN  ") && row.translation!.contains("VI  "), "Both local translations")
            }
        }
        await runner.finish()
        try await model.close(meeting.id)
        print("PASS Mac live ASR, HY-MT and one, two and three target languages")
    }

    private static func stereoSpeechCheck() async throws {
        let url = URL(fileURLWithPath: (ProcessInfo.processInfo.environment["MEETING_APP_PATH"] ?? "build/Meeting Trans.app") + "/Contents/Resources/TinyASR")
        let models = try TranscriptModels(mode: .automatic, directory: url)
        let file = try AVAudioFile(forReading: URL(fileURLWithPath: "build/tones/vi.wav"))
        let format = AVAudioFormat(standardFormatWithSampleRate: file.processingFormat.sampleRate, channels: 2)!
        for sign: Float in [1, -1] {
            let runner = TranscriptRunner(models: models, origin: 0)
            let metrics = AudioMetrics(testTones: false, speech: runner.receive)
            file.framePosition = 0
            while file.framePosition < file.length {
                let pts = Double(file.framePosition) / format.sampleRate
                let input = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: 1024)!
                try file.read(into: input)
                let stereo = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: input.frameLength)!
                stereo.frameLength = input.frameLength
                for i in 0..<Int(input.frameLength) {
                    let x = input.floatChannelData![0][i]
                    stereo.floatChannelData![0][i] = x
                    stereo.floatChannelData![1][i] = sign * x
                }
                metrics.microphoneInput(stereo, time: AVAudioTime(hostTime: AVAudioTime.hostTime(forSeconds: pts)))
            }
            let stats = metrics.snapshot()
            await runner.finish()
            try check(stats.microphone.nonSilentBuffers > 0 && runner.drain().segments.contains {
                $0.source == .microphone && $0.text.lowercased().contains("báo cáo")
            }, "Stereo microphone speech survives downmix")
        }
        print("PASS Vietnamese microphone speech with matching and inverted channel polarity")
    }

    private static func desktopReopenCheck() throws {
        var chunks: [PCMChunk] = []
        let metrics = AudioMetrics(testTones: false, speech: { chunks.append($0) })
        var gaps = CaptureGapBoundaries()
        var now = 110.0
        var stopped = false
        var snapshotAfterStop = false
        var beforeLoss = SourceStats()
        beforeLoss.lastReadableEnd = 101
        gaps.observeIdle(.desktop, at: 109)
        let started = gaps.loseDesktop(reason: .appExited, openedAt: 100, clock: { now }, stop: {
            now = 115
            stopped = true
        }, snapshot: {
            snapshotAfterStop = stopped
            return beforeLoss
        })
        guard case .began(.desktop, 110, .appExited)? = started.first else {
            throw Failure("Idle gap begins at detection before a slow teardown")
        }
        try check(snapshotAfterStop, "Loss reads the final PCM snapshot after teardown")

        let format = AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 1)!
        let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 48)!
        buffer.frameLength = 48
        let channel = buffer.floatChannelData![0]
        for index in 0..<48 { channel[index] = 0.1 }
        func deliver(_ input: AppAudioTapInput, at time: Double) {
            var stamp = AudioTimeStamp()
            stamp.mHostTime = AVAudioTime.hostTime(forSeconds: time)
            stamp.mFlags = .hostTimeValid
            metrics.queue.sync {
                input.receive(buffer.audioBufferList, time: stamp, format: format.streamDescription.pointee)
            }
        }

        let rejected = AppAudioTapInput(metrics: metrics)
        do {
            try rejected.start(startDevice: { deliver(rejected, at: 116) },
                               validate: {
                                   deliver(rejected, at: 116.5)
                                   throw Failure("PID changed")
                               })
            throw Failure("Rejected tap unexpectedly activated")
        } catch let failure as Failure where failure.errorDescription == "PID changed" {}
        deliver(rejected, at: 117)
        let rejectedStats = metrics.snapshot().desktop
        try check(rejectedStats.buffers == 0 && chunks.isEmpty, "Rejected PCM cannot reach metrics or speech")
        let retry = gaps.loseDesktop(reason: .tapUnavailable, openedAt: 115, clock: { now },
                                     stop: {}, snapshot: { rejectedStats })
        try check(retry.isEmpty, "Rejected reopen cannot split an active gap")

        let accepted = AppAudioTapInput(metrics: metrics)
        accepted.start(startDevice: { deliver(accepted, at: 118) }, validate: {})
        deliver(rejected, at: 119)
        deliver(accepted, at: 120)
        let acceptedStats = metrics.snapshot().desktop
        let recovered = gaps.recover(.desktop, stats: acceptedStats, openedAt: 115)
        guard case .ended(.desktop, let end)? = recovered else {
            throw Failure("Validated tap must close the active gap")
        }
        try check(abs(end - 120) < 0.001 && acceptedStats.buffers == 1 && chunks.count == 1,
                  "Only PCM from the accepted tap closes the original gap")
        print("PASS rejected desktop PCM is discarded and idle loss includes delayed teardown")
    }

    private static func floatingStyleCheck() throws {
        try check(FloatingStyle.allCases.count == 2, "Two panel modes")
        try check(FloatingStyle.subtitle.preferredWidth == 680, "Subtitle")
        try check(FloatingStyle.conversation.preferredWidth == 430, "Conversation")
        let app = Segment(source: .desktop, start: 1, end: 4, text: "Teams")
        let overlap = Segment(source: .microphone, start: 2, end: 5, text: "Micro")
        let next = Segment(source: .microphone, start: 4, end: 6, text: "Micro sau Teams")
        try check(floatingSubtitle(in: [overlap, app])?.id == app.id, "Teams wins overlapping speech")
        try check(floatingSubtitle(in: [next, app])?.id == next.id, "Newest non-overlapping turn wins")
        let remaining = NSRect(x: -1920, y: 30, width: 1920, height: 1050)
        let oversized = NSRect(x: 1900, y: -200, width: 2200, height: 330)
        let clamped = FloatingPanelController.clamped(oversized, in: remaining)
        try check(remaining.contains(clamped) && clamped.width == remaining.width && clamped.height == 330,
                  "Frames clamp to the surviving display, including a negative origin")
    }

    @MainActor
    private static func floatingPanelCheck(_ store: MeetingStore) async throws {
        _ = NSApplication.shared
        let defaultsName = "MeetingTrans.MVP.\(UUID())"
        guard let defaults = UserDefaults(suiteName: defaultsName) else { throw Failure("Panel defaults") }
        defer { defaults.removePersistentDomain(forName: defaultsName) }
        let model = MeetingModel(
            store: MeetingStore(folder: store.folder.appendingPathComponent("floating-panel")),
            arguments: []
        )
        let meeting = Meeting(startedAt: Date(), language: .automatic, mode: .room)
        try await model.begin(meeting)
        let controller = FloatingPanelController(defaults: defaults)
        var reopenCount = 0
        var composerOpened = 0
        var restoreFocus: (() -> Void)?
        controller.configure(model: model, capture: CaptureModel(arguments: []),
                             controls: FloatingSessionControls(stop: {}),
                             composer: FloatingComposer(content: AnyView(EmptyView()), open: { callback in
                                 composerOpened += 1
                                 restoreFocus = callback
                             }, collapse: {}),
                             reopenMain: { reopenCount += 1 })
        guard let panel = controller.panel else { throw Failure("Missing native panel") }
        try check(panel.styleMask.contains([.nonactivatingPanel, .resizable, .titled]), "Native panel style")
        try check(panel.collectionBehavior.contains([.canJoinAllSpaces, .fullScreenAuxiliary])
                  && panel.level == .floating && !panel.hidesOnDeactivate, "Native panel behavior")
        try check(!panel.canBecomeKey && !panel.canBecomeMain, "Passive panel cannot take keyboard focus")
        panel.setFrame(panel.frame.offsetBy(dx: -12, dy: 11), display: false)
        let subtitleFrame = panel.frame
        controller.selectStyle(.conversation)
        panel.setFrame(panel.frame.offsetBy(dx: -24, dy: -19), display: false)
        let conversationFrame = panel.frame
        for iteration in 0..<20 {
            let style: FloatingStyle = iteration.isMultiple(of: 2) ? .subtitle : .conversation
            controller.selectStyle(style)
            try check(controller.panel === panel && model.activeMeeting == meeting.id, "Panel and meeting identity")
            try check(panel.frame == (style == .subtitle ? subtitleFrame : conversationFrame), "Separate saved frames")
            try check(!panel.isVisible, "Hidden verification never orders the panel onscreen")
        }
        controller.openComposer()
        try check(panel.canBecomeKey && !panel.canBecomeMain && composerOpened == 1,
                  "Explicit composer open permits key status")
        controller.selectStyle(.subtitle)
        try check(panel.canBecomeKey && composerOpened == 1 && model.activeMeeting == meeting.id,
                  "Switching modes preserves the composer presentation and session")
        restoreFocus?()
        try check(!panel.canBecomeKey && panel.frame == subtitleFrame, "Composer dismissal restores passive frame")
        try check(controller.windowShouldClose(panel) == false && reopenCount == 1,
                  "Closing the last panel routes to the main window while recording")
        try await model.close(meeting.id)
        print("PASS native floating panel configuration, 20 switches, per-style frames and last-panel close routing")
    }

    @MainActor
    private static func floatingReadingPositionCheck(_ store: MeetingStore) async throws {
        let defaultsName = "MeetingTrans.MVP.\(UUID())"
        guard let defaults = UserDefaults(suiteName: defaultsName) else { throw Failure("Panel defaults") }
        defer { defaults.removePersistentDomain(forName: defaultsName) }
        let model = MeetingModel(
            store: MeetingStore(folder: store.folder.appendingPathComponent("floating-reader")),
            arguments: []
        )
        func turn(_ index: Int) -> Segment {
            Segment(source: .desktop, start: Double(index), end: Double(index) + 0.5,
                    text: "Original \(index)", language: .english,
                    translation: "Bản dịch \(index)", translationState: .translated)
        }
        let meeting = Meeting(startedAt: Date(), language: .automatic, mode: .brave,
                              segments: (10..<34).map(turn))
        try await model.begin(meeting)
        let controller = FloatingPanelController(defaults: defaults)
        controller.configure(model: model, capture: CaptureModel(arguments: []),
                             controls: FloatingSessionControls(stop: {}), reopenMain: {})
        guard let panel = controller.panel, let host = panel.contentView else { throw Failure("Missing panel host") }
        func scrollView(in view: NSView) -> NSScrollView? {
            (view as? NSScrollView) ?? view.subviews.lazy.compactMap { scrollView(in: $0) }.first
        }
        func settleLayout() {
            host.layoutSubtreeIfNeeded()
            RunLoop.current.run(until: Date().addingTimeInterval(0.18))
        }
        func wheel(_ delta: Int32, in scroll: NSScrollView) throws {
            guard let event = CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 1,
                                      wheel1: delta, wheel2: 0, wheel3: 0),
                  let scrollEvent = NSEvent(cgEvent: event) else { throw Failure("Missing local wheel event") }
            scroll.scrollWheel(with: scrollEvent)
            settleLayout()
        }
        controller.selectStyle(.conversation)
        settleLayout()
        guard let conversation = scrollView(in: host) else { throw Failure("Missing conversation scroll view") }
        let initial = conversation.documentVisibleRect.minY
        try wheel(740, in: conversation)
        let held = conversation.documentVisibleRect.minY
        try check(held < initial - 200, "Local wheel scroll moves away from the live edge")
        controller.selectStyle(.subtitle)
        settleLayout()
        model.ingest(TranscriptBatch(segments: (34..<39).map(turn), pendingStarts: [:]), meetingID: meeting.id)
        settleLayout()
        controller.selectStyle(.conversation)
        settleLayout()
        guard let restored = scrollView(in: host) else { throw Failure("Missing restored conversation scroll view") }
        let reopened = restored.documentVisibleRect.minY
        try check(abs(reopened - held) < 82, "Returning from subtitle restores the visible turn (\(held) → \(reopened))")

        let heightBeforeInsertion = restored.documentView?.frame.height ?? 0
        controller.selectStyle(.subtitle)
        settleLayout()
        model.ingest(TranscriptBatch(segments: (6..<10).map(turn), pendingStarts: [:]), meetingID: meeting.id)
        controller.selectStyle(.conversation)
        settleLayout()
        guard let shifted = scrollView(in: host), let shiftedDocument = shifted.documentView else {
            throw Failure("Missing conversation after earlier turns arrived")
        }
        let insertedHeight = shiftedDocument.frame.height - heightBeforeInsertion
        try check(insertedHeight > 240
                  && abs(shifted.documentVisibleRect.minY - reopened - insertedHeight) < 42,
                  "Restoration follows the turn ID when earlier turns shift its offset")

        try wheel(-2600, in: shifted)
        try check(shiftedDocument.bounds.maxY - shifted.documentVisibleRect.maxY < 32,
                  "Scrolling to the conversation live edge clears the hold")
        controller.selectStyle(.subtitle)
        settleLayout()
        model.ingest(TranscriptBatch(segments: (39..<42).map(turn), pendingStarts: [:]), meetingID: meeting.id)
        controller.selectStyle(.conversation)
        settleLayout()
        guard let live = scrollView(in: host), let liveDocument = live.documentView else {
            throw Failure("Missing conversation after returning live")
        }
        try check(liveDocument.bounds.maxY - live.documentVisibleRect.maxY < 32,
                  "Returning in live mode follows the newest turns")

        // A turn ID alone cannot distinguish the opening line from a line several screens down.
        try await model.close(meeting.id)
        let long = Segment(source: .desktop, start: 1, end: 8, text: "Long turn", language: .english,
                           translation: String(repeating: "Chúng ta sẽ gửi báo cáo vào thứ Sáu. ", count: 120),
                           translationState: .translated)
        let wrapped = Meeting(startedAt: Date(), language: .automatic, mode: .brave, segments: [long, turn(10)])
        try await model.begin(wrapped)
        settleLayout()
        guard let chat = scrollView(in: host) else { throw Failure("Missing wrapped conversation") }
        try wheel(420, in: chat)
        let offset = chat.documentVisibleRect.minY
        try check(offset > 200 && (chat.documentView?.bounds.maxY ?? 0) - chat.documentVisibleRect.maxY > 100,
                  "The reader is partway through a multi-screen turn")
        for index in 11...12 {
            controller.selectStyle(.subtitle)
            settleLayout()
            model.ingest(TranscriptBatch(segments: [turn(index)], pendingStarts: [:]), meetingID: wrapped.id)
            settleLayout()
            controller.selectStyle(.conversation)
            settleLayout()
            guard let returned = scrollView(in: host) else { throw Failure("Missing wrapped chat on return") }
            try check(abs(returned.documentVisibleRect.minY - offset) < 2,
                      "Keep the same line of a wrapped turn (\(offset) → \(returned.documentVisibleRect.minY))")
        }
        try await model.close(wrapped.id)
        try check(!panel.isVisible, "Reading regression does not show or activate the panel")
        print("PASS floating reading anchor across modes, wrapped lines, append, earlier arrivals and return to live")
    }

    private static func transcriptOrderCheck() throws {
        let mic = Segment(source: .microphone, start: 1, end: 2, text: "Việt")
        let app = Segment(source: .desktop, start: 1, end: 2, text: "English")
        let other = Segment(id: UUID(), source: .desktop, start: 1, end: 3, text: "日本語")
        let earlier = Segment(source: .microphone, start: 0, end: 1, text: "Trước")
        try check([mic, app].sorted(by: transcriptOrder).first?.id == app.id, "Desktop wins tied starts")
        let expected = [earlier.id] + [app.id, other.id].sorted { $0.uuidString < $1.uuidString } + [mic.id]
        try check([mic, other, earlier, app].sorted(by: transcriptOrder).map(\.id) == expected,
                  "Transcript order uses start, then source, then stable ID")
        print("PASS transcript ordering by start, source and stable ID")
    }

    @MainActor
    private static func historyWhileLiveCheck(_ parent: MeetingStore) async throws {
        let store = MeetingStore(folder: parent.folder.appendingPathComponent("history-while-live"))
        var archived = Meeting(startedAt: Date(timeIntervalSince1970: 1), language: .japanese, mode: .room)
        archived.endedAt = Date(timeIntervalSince1970: 3)
        archived.segments = [Segment(source: .microphone, start: 0, end: 1, text: "日本語")]
        try FileManager.default.createDirectory(at: store.legacyFolder, withIntermediateDirectories: true)
        let importedFile = store.legacyFolder.appendingPathComponent("legacy-room.json")
        try JSONEncoder().encode(archived).write(to: importedFile)
        let model = MeetingModel(store: store, arguments: [])
        await model.loadHistory()
        model.mode = .room
        model.language = .english
        try check(model.recognitionMode == .automatic && model.showing?.language == .japanese,
                  "New room recognition stays automatic and legacy room language is retained")
        let live = Meeting(startedAt: Date(), language: .automatic, mode: .room)
        try await model.begin(live)
        model.selectedMeeting = archived.id
        let turn = Segment(source: .microphone, start: 1, end: 2, text: "Live turn", language: .vietnamese)
        model.ingest(TranscriptBatch(segments: [turn]), meetingID: live.id)
        try check(model.showing?.id == archived.id && model.liveMeeting?.segments.map(\.id) == [turn.id],
                  "History selection leaves the active transcript independent")
        try check(!model.needsFirstReplyTarget && model.liveMeeting.map { model.needsFirstReplyTarget(in: $0) } == true,
                  "The panel requests the live target independently of history")
        model.chooseFirstReplyTarget(.english, meetingID: live.id)
        try check(model.liveMeeting?.segments.first?.targetLanguage == .english && model.selectedMeeting == archived.id,
                  "Choosing a live target keeps the archive selected")
        try check(!model.canDeleteMeeting(live), "The active meeting cannot be deleted")
        await model.deleteMeeting(live.id)
        await model.deleteMeeting(archived.id)
        try check(model.showing?.id == live.id && model.liveMeeting?.id == live.id,
                  "Deleting the selected archive returns to the active meeting")
        try check(!FileManager.default.fileExists(atPath: importedFile.path), "Imported legacy original was removed")
        try await model.close(live.id)
        await model.flushPersistence()
        let reopened = try await MeetingStore(folder: store.folder).loadAsync()
        try check(reopened.meetings.map(\.id) == [live.id]
                  && reopened.meetings.first?.segments.map(\.id) == [turn.id],
                  "SQLite deletion preserves the active meeting and live turns")
        print("PASS async history deletion while live, with independent selection and SQLite reopen")
    }

    @MainActor
    private static func providerSetupCheck(_ store: MeetingStore) async throws {
        let suite = "MeetingTrans.Provider.\(UUID())"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let model = MeetingModel(store: store, defaults: defaults, arguments: [],
                                 initialProvider: .hyMT, hyMTInstalled: false)
        try check(model.provider == .off && !model.translationEnabled && model.hyMTDownload == nil
                  && defaults.object(forKey: "translationProvider") == nil,
                  "Missing HY-MT starts in transcription mode without a download or a saved override")
        model.downloadHYMT { throw URLError(.notConnectedToInternet) }
        await model.hyMTDownload?.value
        try check(model.hyMTDownloadError != nil && model.provider == .off && !model.hyMTInstalled,
                  "Failed download leaves transcription available")
        model.downloadHYMT { try await Task.sleep(for: .seconds(5)) }
        let pending = model.hyMTDownload
        model.downloadHYMT {}
        try check(model.hyMTDownload == pending, "Only one download at a time")
        pending?.cancel()
        await pending?.value
        try check(model.hyMTDownload == nil && model.hyMTDownloadError == nil && !model.hyMTInstalled,
                  "Cancel permits a clean retry")
        model.downloadHYMT {}
        await model.hyMTDownload?.value
        try check(model.hyMTInstalled && model.provider == .hyMT, "Success selects the local provider")
        let other = MeetingModel(store: store, defaults: defaults, arguments: [],
                                 initialProvider: .free, hyMTInstalled: false)
        try check(other.provider == .free, "Missing HY-MT preserves an explicit Google selection")
        other.downloadHYMT {}
        other.selectProvider(.off)
        await other.hyMTDownload?.value
        try check(other.hyMTInstalled && other.provider == .off, "Finishing the download respects a later selection")
        print("PASS HY-MT optional setup, failure, cancellation, retry and provider selection")
    }

    private static func transcriptExportCheck(_ store: MeetingStore) throws {
        let folder = store.folder.appendingPathComponent("export-\(UUID())", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        var meeting = Meeting(startedAt: Date(), language: .english, mode: .system, state: .recording,
                              title: "Kế hoạch / 週次")
        let reply = Segment(source: .microphone, start: 3601.125, end: 3602.5, text: "Đồng ý.\nHẹn thứ Sáu.",
                            language: .vietnamese, targetLanguage: .english, translation: "Agreed. See you Friday.",
                            translationState: .translated)
        let speech = Segment(source: .desktop, start: 1, end: 2.25, text: "明日", language: .japanese,
                             targetLanguage: .english, translation: "EN  Tomorrow\nVI  Ngày mai",
                             translationState: .translated, outputs: [.english, .vietnamese])
        meeting.segments = [reply, speech]
        let snapshot = TranscriptExport(meeting: meeting)
        meeting.segments.append(Segment(source: .desktop, start: 3603, end: 3604, text: "Later line"))
        try check(snapshot.filename.hasSuffix(".txt") && !snapshot.filename.contains("/"), "Safe TXT name")
        let url = folder.appendingPathComponent(snapshot.filename)
        try snapshot.write(to: url, includeTranslations: true)
        let full = try String(contentsOf: url, encoding: .utf8)
        let appLine = "[00:00:01.000 – 00:00:02.250] \(meeting.mode.desktopLabel)\nJA  明日\nEN  Tomorrow\nVI  Ngày mai"
        let micLine = "[01:00:01.125 – 01:00:02.500] \(AudioSource.microphone.label)\nVI  Đồng ý.\nHẹn thứ Sáu.\nEN  Agreed."
        try check(full.hasPrefix("Kế hoạch / 週次") && full.contains(appLine + "\n\n" + micLine)
                  && !full.contains("Later line"), "UTF-8 export orders and freezes finalized bilingual lines")
        meeting.state = .completed
        try TranscriptExport(meeting: meeting).write(to: url, includeTranslations: false)
        let original = try String(contentsOf: url, encoding: .utf8)
        try check(original.contains("明日") && original.contains("Hẹn thứ Sáu.") && original.contains("Later line")
                  && !original.contains("Tomorrow") && !original.contains("Agreed."), "Original-only export")
        print("PASS live and history TXT export, UTF-8, timestamps, source labels and optional translations")
    }

    private static func draftValueCheck() throws {
        var draft = ReplyDraft()
        draft.text = "Tôi đồng ý"
        let revision = draft.revision
        draft.result = "I agree"
        draft.text = "Tôi cần thêm thời gian"
        try check(draft.revision != revision && draft.result == nil, "Editing invalidates the translation")
        draft.result = "I need more time"
        draft.clear()
        try check(draft.text.isEmpty && draft.result == nil, "Clearing removes the draft and translation")
    }

    @MainActor
    private static func draftKeyboardCheck() throws {
        _ = NSApplication.shared
        let editor = ReplyTextView(frame: NSRect(x: 0, y: 0, width: 320, height: 72))
        let presentation = ReplyComposerPresentation()
        var submits = 0
        var restores = 0
        editor.onTranslate = { submits += 1 }
        editor.onCollapse = { presentation.collapse() }
        presentation.open { restores += 1 }

        editor.insertText("Tôi đồng ý", replacementRange: NSRange(location: NSNotFound, length: 0))
        try check(submits == 0, "Native text insertion does not submit")
        editor.keyDown(with: try key(36, "\r", modifiers: .shift))
        try check(submits == 0 && editor.string == "Tôi đồng ý\n", "Shift+Enter inserts a newline")
        editor.keyDown(with: try key(36, "\r"))
        editor.keyDown(with: try key(36, "\r", repeated: true))
        try check(submits == 1, "Only the initial Enter submits")
        editor.setMarkedText("nháp", selectedRange: NSRange(location: 4, length: 0),
                             replacementRange: NSRange(location: NSNotFound, length: 0))
        try check(editor.hasMarkedText(), "AppKit set Vietnamese marked text")
        editor.keyDown(with: try key(36, "\r"))
        try check(submits == 1, "Enter reaches the input system while composing")
        if editor.hasMarkedText() { editor.unmarkText() }
        editor.keyDown(with: try key(53, "\u{1B}"))
        try check(!presentation.isExpanded && restores == 1, "Escape collapses and calls focus restoration once")
        print("PASS native editor Enter, Shift+Enter, Escape and marked-text routing")
    }

    private static func key(_ code: UInt16, _ characters: String, modifiers: NSEvent.ModifierFlags = [],
                            repeated: Bool = false) throws -> NSEvent {
        guard let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: modifiers,
                                          timestamp: 0, windowNumber: 0, context: nil,
                                          characters: characters, charactersIgnoringModifiers: characters,
                                          isARepeat: repeated, keyCode: code) else {
            throw Failure("Could not create editor test key")
        }
        return event
    }

    @MainActor
    private static func spokenFallbackDraftCheck(_ store: MeetingStore, defaults: UserDefaults) async throws {
        let store = MeetingStore(folder: store.folder.appendingPathComponent("spoken-fallback-draft"))
        let fake = FakeTranslation(pairs: [
            "Lời nói đầu tiên": (.vietnamese, .japanese),
            "Lời nói tiếp theo": (.vietnamese, .japanese),
            "Câu trả lời gõ": (.vietnamese, .english),
            "こんにちは": (.japanese, .vietnamese),
            "Câu trả lời có ngữ cảnh": (.vietnamese, .japanese)
        ])
        let model = MeetingModel(store: store, translator: CloudTranslator(send: { try await fake.send($0) }),
                                 defaults: defaults, arguments: [])
        let meeting = Meeting(startedAt: Date(), language: .automatic, mode: .brave)
        try await model.begin(meeting)
        model.selectProvider(.cloud)
        let first = Segment(source: .microphone, start: 1, end: 2, text: "Lời nói đầu tiên", language: .vietnamese)
        model.ingest(TranscriptBatch(segments: [first], pendingStarts: [:]), meetingID: meeting.id)
        try check(model.needsFirstReplyTarget, "First spoken reply asks for a target")
        model.chooseFirstReplyTarget(.japanese)
        try await waitFor(.translated, in: model)
        let second = Segment(source: .microphone, start: 3, end: 4,
                             text: "Lời nói tiếp theo", language: .vietnamese)
        model.ingest(TranscriptBatch(segments: [second], pendingStarts: [.desktop: 5]), meetingID: meeting.id)
        try await waitFor(.translated, in: model, segmentIndex: 1)
        try check(model.automaticReplyTarget == .japanese && model.replyOverride == nil,
                  "First spoken choice still routes the next spoken reply")

        model.draft.text = "Câu trả lời gõ"
        try check(model.draftReplyTarget == nil, "A spoken fallback and pending speech do not supply a typed target")
        try check(model.translateDraft() == nil && model.draft.needsTarget, "Typed reply asks for a target")
        let attemptsBeforeChoice = await fake.attempts
        try check(attemptsBeforeChoice == 2, "Typed reply sends nothing until a target is chosen")
        guard let chosen = model.translateDraft(target: .english) else { throw Failure("Expected chosen draft target") }
        await chosen.value
        try check(model.draft.resultTarget == .english && model.automaticReplyTarget == .japanese,
                  "Typed choice leaves the spoken fallback intact")

        let counterpart = Segment(source: .desktop, start: 5, end: 6, text: "こんにちは", language: .japanese)
        model.ingest(TranscriptBatch(segments: [counterpart], pendingStarts: [:]), meetingID: meeting.id)
        try await waitFor(.translated, in: model, segmentIndex: 2)
        model.draft.text = "Câu trả lời có ngữ cảnh"
        try check(model.draftReplyTarget == .english, "Manual selection survives a new counterpart language")
        model.setReplyOverride(nil)
        try check(model.draftReplyTarget == .japanese, "Auto resumes routing from the finalized counterpart")
        guard let automatic = model.translateDraft() else { throw Failure("Expected counterpart draft target") }
        await automatic.value
        let total = await fake.count
        try check(total == 5 && model.draft.resultTarget == .japanese, "Typed reply uses finalized counterpart")
        try await model.close(meeting.id)
        print("PASS temporary spoken fallback stays separate from typed reply routing")
    }

    @MainActor
    private static func typedReplyCheck(_ store: MeetingStore, defaults: UserDefaults) async throws {
        let store = MeetingStore(folder: store.folder.appendingPathComponent("typed-replies"))
        let fake = DeferredDraftTranslation()
        let model = MeetingModel(store: store, translator: CloudTranslator(send: { try await fake.send($0) }),
                                 defaults: defaults, arguments: [])
        let first = Meeting(startedAt: Date(), language: .automatic, mode: .brave)
        try await model.begin(first)
        let live = ReplyComposerPresentation()
        let floating = ReplyComposerPresentation()
        let nativeEditor = ReplyTextView(frame: NSRect(x: 0, y: 0, width: 320, height: 72))
        nativeEditor.onTextChange = { model.draft.text = $0 }
        var enterTask: Task<Void, Never>?
        nativeEditor.onTranslate = { enterTask = model.translateDraft() }
        var focusReturns = 0
        live.open { focusReturns += 1 }
        nativeEditor.insertText("  Tôi", replacementRange: NSRange(location: NSNotFound, length: 0))
        nativeEditor.insertText(" đồng ý\n", replacementRange: NSRange(location: NSNotFound, length: 0))
        live.collapse()
        floating.open()
        let typingCount = await fake.requests.count
        try check(typingCount == 0 && focusReturns == 1 && model.draft.text == "  Tôi đồng ý\n",
                  "Typing does not send and switching surfaces keeps the text")
        try check(model.translateDraft() == nil && model.draft.error != nil, "Disabled cloud blocks translation")
        let missingStore = MeetingStore(folder: store.folder.appendingPathComponent("missing-config"))
        guard let missingDefaults = UserDefaults(suiteName: "missing-draft-config.\(UUID())") else {
            throw Failure("Test defaults")
        }
        let missing = MeetingModel(store: missingStore, translator: CloudTranslator(send: { try await fake.send($0) }),
                                   defaults: missingDefaults, arguments: [])
        try await missing.begin(Meeting(startedAt: Date(), language: .automatic, mode: .brave))
        missing.selectProvider(.cloud)
        missing.draft.text = "Tôi đồng ý"
        try check(missing.translateDraft(target: .english) == nil && missing.draft.error != nil,
                  "Missing configuration blocks translation and keeps the draft")
        if let id = missing.activeMeeting { try await missing.close(id) }

        model.selectProvider(.cloud)
        model.draft.text = " \n "
        try check(model.translateDraft(target: .english) == nil, "Whitespace-only input blocks translation")
        model.draft.text = nativeEditor.string
        try check(model.translateDraft() == nil && model.draft.needsTarget, "Unknown context asks for JA or EN")
        model.setReplyOverride(.japanese)
        nativeEditor.keyDown(with: try key(36, "\r"))
        guard let old = enterTask else { throw Failure("Expected typed request from Enter") }
        try await fake.waitForRequests(1)
        let firstRequests = await fake.requests
        try check(firstRequests == [.init(text: "Tôi đồng ý", target: "ja")], "One request with trimmed VI text")
        try check(model.translateDraft(target: .japanese) == nil, "Repeated Enter while waiting does not resend")
        model.draft.text = "Tôi cần thời gian"
        model.setReplyOverride(.english)
        guard let newest = model.translateDraft() else { throw Failure("Expected request using lock") }
        try await fake.waitForRequests(2)
        model.setReplyOverride(.japanese)
        await fake.finish(1, text: "I need time")
        await newest.value
        await fake.finish(0, text: "古い結果")
        await old.value
        try check(model.draft.result == "I need time" && model.draft.resultTarget == .english,
                  "Out-of-order completion cannot overwrite the request target or newer result")

        model.draft.text = "Tôi sẽ thử lại"
        guard let offline = model.translateDraft(target: .english) else { throw Failure("Expected offline request") }
        try await fake.waitForRequests(3)
        let chosen = await fake.requests.last
        try check(chosen?.target == "en" && model.replyOverride == .english,
                  "An explicit draft choice updates the meeting language")
        await fake.finish(2)
        await offline.value
        try check(model.draft.error?.contains(ui("Lost connection", "Mất kết nối")) == true && model.draft.text == "Tôi sẽ thử lại",
                  "A network failure keeps the text available for retry")
        guard let disabled = model.translateDraft() else { throw Failure("Expected retry request") }
        try await fake.waitForRequests(4)
        model.selectProvider(.off)
        try check(model.translateDraft() == nil, "Disabled cloud blocks retry")
        model.selectProvider(.cloud)
        await fake.finish(3, text: "Disabled request")
        await disabled.value
        let disabledCount = await fake.requests.count
        try check(disabledCount == 4 && model.draft.result == nil, "Disabling cloud invalidates the in-flight reply")

        guard let cleared = model.translateDraft() else { throw Failure("Expected request before clear") }
        try await fake.waitForRequests(5)
        model.clearDraft()
        try check(model.draftReplyTarget == .english, "Clearing the draft preserves the meeting language")
        await fake.finish(4, text: "Cleared request")
        await cleared.value
        try check(model.draft.text.isEmpty && model.draft.result == nil, "Clear invalidates pending work")
        model.draft.text = "Phiên cũ"
        guard let staleSession = model.translateDraft() else { throw Failure("Expected request before stop") }
        try await fake.waitForRequests(6)
        let reused = await fake.requests.last
        try check(reused?.target == "en", "The next draft reuses the selected language")
        try await model.close(first.id)
        try check(model.draft.text.isEmpty && !model.isTranslatingDraft, "Ending the meeting clears the composer")
        let second = Meeting(startedAt: Date(), language: .automatic, mode: .brave)
        try await model.begin(second)
        try check(model.draftReplyTarget == nil && model.replyOverride == nil, "New meetings start in Auto")
        let context = Segment(source: .desktop, start: 0, end: 1, text: "Spoken context", language: .english)
        model.selectProvider(.off)
        model.ingest(TranscriptBatch(segments: [context], pendingStarts: [:]), meetingID: second.id)
        model.selectProvider(.cloud)
        model.draft.text = "Phiên mới"
        guard let automatic = model.translateDraft() else { throw Failure("Expected request using context") }
        try await fake.waitForRequests(7)
        await fake.finish(5, text: "Old session")
        await staleSession.value
        try check(model.draft.result == nil && model.isTranslatingDraft, "Old session cannot complete current request")
        await fake.finish(6, text: "New session")
        await automatic.value
        let lastRequest = await fake.requests.last
        try check(lastRequest == .init(text: "Phiên mới", target: "en") && model.draft.resultTarget == .english,
                  "Typed translation uses automatic speech context")
        try check(model.showing?.segments.map(\.text) == [context.text], "Only speech creates segments")
        try await model.close(second.id)
        let reopened = MeetingModel(store: store, defaults: defaults, arguments: [])
        try check(reopened.draft.text.isEmpty && reopened.draft.result == nil, "Draft is memory-only")
        let persisted = try await store.loadAsync().meetings
        try check(persisted.count == 2 && persisted.flatMap(\.segments).map(\.text) == [context.text]
                  && persisted.flatMap(\.segments).allSatisfy { $0.translation == nil },
                  "SQLite stores the spoken context alone, with no typed content or results")
        print("PASS private typed reply lifecycle, request counts, routing, late responses, and store")
    }

    @MainActor
    private static func routingCheck(_ store: MeetingStore) async throws {
        let store = MeetingStore(folder: store.folder.appendingPathComponent("routing"))
        let model = MeetingModel(store: store, arguments: [])
        let online = Meeting(startedAt: Date(), language: .automatic, mode: .brave)
        try await model.begin(online)

        func row(_ language: MeetingLanguage, _ source: AudioSource, _ start: Double,
                 _ end: Double, confidence: Float? = nil) -> Segment {
            Segment(source: source, start: start, end: end, text: language.label,
                    language: language, languageConfidence: confidence)
        }
        func ingest(_ segments: Segment..., pending: [AudioSource: Double] = [:]) {
            model.ingest(TranscriptBatch(segments: segments, pendingStarts: pending),
                         meetingID: model.activeMeeting!)
        }
        func target(_ segment: Segment) -> MeetingLanguage? {
            model.showing?.segments.first { $0.id == segment.id }?.targetLanguage
        }

        let first = row(.vietnamese, .microphone, 1, 2)
        let second = row(.vietnamese, .microphone, 3, 4)
        ingest(first, second)
        try check(model.needsFirstReplyTarget && target(first) == nil && target(second) == nil, "First speech asks")
        model.setReplyOverride(.japanese)
        try check(model.needsFirstReplyTarget && target(first) == nil && target(second) == nil,
                  "Persistent lock leaves completed first replies for the dedicated choice")
        model.chooseFirstReplyTarget(.english)
        try check(!model.needsFirstReplyTarget && model.replyOverride == .japanese
                  && target(first) == .english && target(second) == .english,
                  "Dedicated first choice assigns waiting replies without changing the persistent lock")
        await model.flushPersistence()
        let firstChoices = try await store.loadAsync().meetings.first?.segments
        try check(firstChoices?.map(\.targetLanguage) == [.english, .english],
                  "First choice persists previously written rows before session close")
        model.setReplyOverride(nil)
        let micJapanese = row(.japanese, .microphone, 4, 5)
        let temporaryReply = row(.vietnamese, .microphone, 5, 6)
        ingest(micJapanese, temporaryReply)
        try check(target(micJapanese) == .vietnamese && target(temporaryReply) == .english,
                  "Online excludes microphone context and keeps the temporary default")

        let japanese = row(.japanese, .desktop, 7, 8, confidence: 0.95)
        let japaneseReply = row(.vietnamese, .microphone, 8, 9)
        ingest(japaneseReply, japanese)
        try check(target(japanese) == .vietnamese && target(japaneseReply) == .japanese,
                  "First desktop context replaces temporary default at equal boundary")

        let overlappingEnglish = row(.english, .desktop, 10, 13)
        let overlapReply = row(.vietnamese, .microphone, 11, 12)
        ingest(overlapReply, pending: [.desktop: 9.9])
        try check(target(overlapReply) == nil && !model.needsFirstReplyTarget,
                  "Pending recognition defers the target and suppresses the first-speech prompt")
        ingest(overlappingEnglish)
        try check(target(overlapReply) == .japanese, "Overlapping desktop turn cannot replace earlier context")
        let englishReply = row(.vietnamese, .microphone, 14, 15)
        ingest(englishReply)
        try check(target(englishReply) == .english, "JA → VI → EN → VI")

        let earlierJapanese = row(.japanese, .desktop, 16, 17)
        let delayedReply = row(.vietnamese, .microphone, 18, 19)
        let laterEnglish = row(.english, .desktop, 20, 21)
        let uncertainJapanese = row(.japanese, .desktop, 22, 23, confidence: 0.4)
        ingest(delayedReply, laterEnglish, uncertainJapanese, pending: [.desktop: 15.9])
        try check(target(delayedReply) == nil, "A newer completion cannot decide a reply with pending earlier audio")
        ingest(earlierJapanese)
        try check(target(delayedReply) == .japanese && target(earlierJapanese) == .vietnamese
                  && model.automaticReplyTarget == .english, "Delayed audio is used for the earlier reply only")
        await model.flushPersistence()
        let persisted = try await store.loadAsync().meetings.first?.segments
        try check(persisted?.first(where: { $0.id == delayedReply.id })?.targetLanguage == .japanese
                  && persisted?.first(where: { $0.id == uncertainJapanese.id })?.languageConfidence == 0.4,
                  "Late routing updates existing rows and preserves TinyLID confidence")

        let waiting = row(.vietnamese, .microphone, 24, 25)
        ingest(waiting, pending: [.desktop: 23.1])
        model.setReplyOverride(.japanese)
        try check(target(waiting) == nil, "Persistent lock leaves completed replies awaiting earlier recognition")
        let lockedReply = row(.vietnamese, .microphone, 26, 27)
        ingest(lockedReply, pending: [.desktop: 23.1])
        try check(target(lockedReply) == .japanese && target(waiting) == nil,
                  "Lock applies to the next recognition result while the completed reply still waits")
        ingest()
        try check(target(waiting) == .english && target(lockedReply) == .japanese,
                  "Completed reply resolves automatically while the persistent lock is still active")
        model.setReplyOverride(nil)
        let automaticReply = row(.vietnamese, .microphone, 28, 29)
        ingest(automaticReply, pending: [.desktop: 30])
        try check(target(automaticReply) == .english && target(lockedReply) == .japanese,
                  "Automatic uses latest trusted context and leaves resolved targets intact")
        let waitingForEmpty = row(.vietnamese, .microphone, 30, 31)
        ingest(waitingForEmpty, pending: [.desktop: 29.5])
        try check(target(waitingForEmpty) == nil, "Earlier potential context holds the route")
        ingest()
        try check(target(waitingForEmpty) == .english, "Empty ASR result releases pending reply")

        model.setReplyOverride(.japanese)
        try await model.close(online.id)
        let room = Meeting(startedAt: Date(), language: .automatic, mode: .room)
        try await model.begin(room)
        let roomFirst = row(.vietnamese, .microphone, 1, 2)
        ingest(roomFirst)
        try check(model.replyOverride == nil && model.automaticReplyTarget == nil && model.needsFirstReplyTarget,
                  "New session resets the manual lock, temporary default, and context")
        model.chooseFirstReplyTarget(.japanese)
        let roomEnglish = row(.english, .microphone, 3, 4)
        let roomDesktop = row(.japanese, .desktop, 4, 5)
        let roomReply = row(.vietnamese, .microphone, 5, 6)
        ingest(roomEnglish, roomDesktop, roomReply, pending: [.desktop: 0])
        try check(target(roomFirst) == .japanese && target(roomReply) == .english, "Room only uses microphone context")

        var corroborated = row(.japanese, .microphone, 7, 8, confidence: 0.4)
        corroborated.languageCorroborated = true
        let nextReply = row(.vietnamese, .microphone, 9, 10)
        ingest(corroborated, nextReply)
        try check(target(nextReply) == .japanese && model.draftReplyTarget == .japanese,
                  "Acoustic and transcript confirmation updates both speech and draft targets")
        try await model.close(room.id)
        let reopened = MeetingModel(store: store, arguments: [])
        await reopened.loadHistory()
        reopened.selectedMeeting = room.id
        guard let saved = reopened.showing, let reply = saved.segments.first(where: { $0.id == roomReply.id })
        else { throw Failure("Missing durable Vietnamese reply") }
        let confirmed = saved.segments.first { $0.id == corroborated.id }
        try check(confirmed?.languageConfidence == 0.4 && confirmed?.languageIsUncertain == false,
                  "Stored corroboration preserves the original acoustic score")
        try check(reopened.canRetryTranslation(reply, in: saved) && reply.targetLanguage == .english,
                  "The final Vietnamese row can be retried using the stored target")
        print("PASS first speech, temporary default, locks, overlap, out-of-order ASR, confidence, new session and saved retry target")
    }

    @MainActor
    private static func asyncStorageCheck(in folder: URL) async throws {
        let files = FileManager.default
        try files.createDirectory(at: folder, withIntermediateDirectories: true)
        var legacy = Meeting(startedAt: Date(), language: .automatic, mode: .room, endedAt: Date())
        legacy.segments = [Segment(source: .microphone, start: 0, end: 1, text: "Hello",
                                   language: .english, targetLanguage: .vietnamese, languageConfidence: 0.42, languageCorroborated: true)]
        try JSONEncoder().encode(legacy).write(to: folder.appendingPathComponent("fixture.json"))
        let store = MeetingStore(folder: folder)
        let db = try MeetingDatabase(url: store.databaseURL)
        try db.execute("ALTER TABLE segments DROP COLUMN display_languages")
        try db.execute("ALTER TABLE segments DROP COLUMN language_corroborated")
        try db.execute("ALTER TABLE segments DROP COLUMN language_confidence")
        try db.execute("PRAGMA user_version = 1")
        let savedID = UUID()
        try db.execute("""
            INSERT INTO meetings(id,started_at,duration_ms,mode,language_mode,state)
            VALUES (?,1,1000,'room','en','completed')
            """, [.text(savedID.uuidString)])
        try db.execute("""
            INSERT INTO segments(id,meeting_id,source,start_ms,end_ms,source_lang,target_lang,text,translation_state)
            VALUES (?,?,'microphone',0,1000,'en','vi','from schema 1','local')
            """, [.text(UUID().uuidString), .text(savedID.uuidString)])
        try db.execute("BEGIN IMMEDIATE")
        let model = MeetingModel(store: store, arguments: [])
        let loading = Task { await model.loadHistory() }
        try await Task.sleep(for: .milliseconds(100))
        try check(model.isLoadingHistory && model.meetings.isEmpty, "MainActor remains available during startup migration")
        try db.execute("COMMIT")
        await loading.value
        try check(!model.isLoadingHistory && model.showing?.segments.first?.languageConfidence == 0.42
                  && model.showing?.segments.first?.languageIsUncertain == false
                  && model.showing?.segments.first?.targetLanguage == .vietnamese,
                  "Migration and legacy import retain routing metadata")
        let oldRow = model.meetings.first { $0.id == savedID }?.segments.first
        try check(oldRow?.languageConfidence == nil && oldRow?.targetLanguage == .vietnamese,
                  "Version 1 rows keep their target and receive a nullable confidence")

        let meeting = Meeting(startedAt: Date(), language: .automatic, mode: .room)
        try await model.begin(meeting)
        try db.execute("""
            CREATE TRIGGER abort_segment_write BEFORE INSERT ON segments
            BEGIN SELECT RAISE(ABORT, 'retry segment write'); END
            """)
        let first = Segment(source: .microphone, start: 0, end: 1, text: "Chào", language: .vietnamese)
        model.ingest(TranscriptBatch(segments: [first]), meetingID: meeting.id)
        await model.flushPersistence()
        try check(model.saveFailure?.contains("retry segment write") == true, "Failed incremental write is surfaced")
        try db.execute("DROP TRIGGER abort_segment_write")
        await model.flushPersistence()
        let retried = try await store.loadAsync().meetings.first { $0.id == meeting.id }
        try check(retried?.segments.first?.id == first.id, "Flush retries a failed live write")
        try db.execute("BEGIN IMMEDIATE")
        let reply = Segment(source: .microphone, start: 1, end: 2, text: "Xin chào", language: .vietnamese)
        let beforeWrite = ContinuousClock.now
        model.ingest(TranscriptBatch(segments: [reply]), meetingID: meeting.id)
        try await Task.sleep(for: .milliseconds(100))
        try check(model.needsFirstReplyTarget && beforeWrite.duration(to: .now) < .seconds(2),
                  "MainActor remains available while transcript write waits")
        model.chooseFirstReplyTarget(.japanese)
        let shutdown = Task { await model.shutdown(capture: nil) }
        try await Task.sleep(for: .milliseconds(100))
        try db.execute("COMMIT")
        let didSave = await shutdown.value
        let history = try await MeetingStore(folder: folder).loadAsync()
        let latest = history.meetings.first { $0.id == meeting.id }
        try check(didSave && latest?.state == .completed && latest?.segments.map(\.targetLanguage) == [.japanese, .japanese],
                  "Shutdown waits for ordered row updates and completed snapshot")
        print("PASS async startup migration and ordered shutdown under SQLite contention")
    }

    @MainActor
    private static func quitRecoveryCheck(in folder: URL) async throws {
        let store = MeetingStore(folder: folder)
        let model = MeetingModel(store: store, arguments: [])
        let meeting = Meeting(startedAt: Date(), language: .automatic, mode: .room)
        try await model.begin(meeting)
        let db = try MeetingDatabase(url: store.databaseURL)
        try db.execute("""
            CREATE TRIGGER block_segment_save BEFORE INSERT ON segments
            BEGIN SELECT RAISE(ABORT, 'storage unavailable'); END
            """)
        let reply = Segment(source: .microphone, start: 0, end: 1, text: "Còn trên máy", language: .vietnamese)
        model.ingest(TranscriptBatch(segments: [reply]), meetingID: meeting.id)
        model.selectProvider(.cloud)
        let firstQuit = await model.shutdown(capture: nil)
        try check(!firstQuit && model.translationEnabled && !model.isShuttingDown && model.saveFailure?.contains("storage unavailable") == true
                  && model.showing?.segments.first?.id == reply.id,
                  "Persistent failure vetoes quit and retains the unsaved transcript and a retryable error")
        model.selectProvider(.off)
        await model.retrySaving()
        try check(model.saveFailure != nil, "Retry with storage still unavailable leaves the error visible")
        try db.execute("DROP TRIGGER block_segment_save")
        await model.retrySaving()
        let saved = try await store.loadAsync().meetings.first
        try check(model.saveFailure == nil && saved?.state == .completed && saved?.segments.first?.id == reply.id,
                  "Retry commits the closed meeting and clears the saving error")

        try db.execute("""
            CREATE TRIGGER block_segment_save BEFORE INSERT ON segments
            BEGIN SELECT RAISE(ABORT, 'storage unavailable'); END
            """)
        model.chooseFirstReplyTarget(.japanese)
        let secondQuit = await model.shutdown(capture: nil)
        try check(!secondQuit && model.showing?.segments.first?.targetLanguage == .japanese,
                  "An unsaved edit to a closed meeting also vetoes quit")
        try db.execute("DROP TRIGGER block_segment_save")
        let finalQuit = await model.shutdown(capture: nil)
        let final = try await store.loadAsync().meetings.first?.segments.first
        try check(finalQuit && model.saveFailure == nil && final?.targetLanguage == .japanese,
                  "A later quit succeeds once every retained edit reaches storage")
        print("PASS failed saves veto quit and retry preserves the transcript and its edits")
    }

    private static func translationKeyCheck() throws {
        let temp = TranslationKey(meeting: UUID(), segment: UUID(), revision: 1,
                                  source: .english, target: .vietnamese, isFinal: false)
        var final = temp
        final.isFinal = true
        let changedTarget = TranslationKey(meeting: temp.meeting, segment: temp.segment, revision: 2,
                                           source: .english, target: .japanese, isFinal: false)
        try check(!accepts(temp, current: final), "Reject late preview")
        try check(!accepts(temp, current: changedTarget), "Reject obsolete target")
        try check(!accepts(final, current: nil), "Reject deleted session")
        try check(accepts(final, current: final), "Accept final")
    }

    private static func previewCheck() throws {
        var line = LiveUtterance()
        let key = line.id
        line.committed = ["Can "]
        line.open = ["we "]
        line.tail = ["go"]
        line.tail = ["test"]
        try check(line.id == key && line.preview == "Can we test", "Replace tail")

        func word(_ text: String, join: Bool = false) -> ASREvent.Word {
            .init(text: text, start: 0, end: 1, join: join)
        }
        var turn = LiveUtterance()
        turn.setLanguage(.english, uncertain: true)
        let id = turn.id
        turn.apply(ASREvent(type: "commit", words: [word("Can")]), language: .english)
        turn.apply(ASREvent(type: "partial", open: [word("we")], tail: [word("go")]), language: .english)
        try check(turn.preview == "Can we go", "Commit and partial share spacing")
        turn.apply(ASREvent(type: "partial", open: [word("we")], tail: [word("test")]), language: .english)
        try check(turn.preview == "Can we test" && turn.id == id, "Partial replaces provisional words")
        turn.apply(ASREvent(type: "commit", words: [word("we"), word("test"), word("?", join: true)]),
                   language: .english)
        turn.apply(ASREvent(type: "partial"), language: .english)
        try check(turn.preview == "Can we test?" && turn.open.isEmpty && turn.tail.isEmpty, "Final commit once")
        let revision = turn.revision
        turn.setLanguage(.japanese, uncertain: false)
        try check(turn.id == id && turn.preview.isEmpty && turn.revision > revision, "Language reset keeps identity")
        turn.apply(ASREvent(type: "partial", open: [word("会議")], tail: [word("です")]), language: .japanese)
        try check(turn.preview == "会議です", "Japanese preview has no added spaces")
    }

    @MainActor
    private static func speechCatalogCheck(_ store: MeetingStore) async throws {
        let catalog = SpeechCatalog.shared
        try check(catalog.languages.map(\.code) == MeetingLanguage.allCases.map(\.rawValue), "Shared catalog and language codes match")
        for language in MeetingLanguage.allCases {
            try check(MeetingLanguageMode(rawValue: language.rawValue)?.fixedLanguage == language &&
                      catalog.files[language.modelFilename] != nil, "Complete language entry")
        }
        let root = store.folder.appending(path: "empty-speech")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let model = MeetingModel(store: store, arguments: [], modelDirectory: root)
        model.selectOutputs([.german, .french])
        let capture = FakeMeetingCapture()
        await model.start(capture: capture)
        try check(model.showingSpeechModels && capture.callbacks.isEmpty && model.activeMeeting == nil &&
                  (try FileManager.default.contentsOfDirectory(atPath: root.path)).isEmpty,
                  "A clean launch, selecting translation targets and Start must not install speech")
        let invalid = root.appending(path: "bad.gz")
        try Data([1, 2, 3]).write(to: invalid)
        do {
            try catalog.verifyAndStore(invalid, name: "vi.tzf", gzip: true, in: root)
            throw Failure("Accepted an invalid download")
        } catch is URLError {}
        let old = URL(fileURLWithPath: "build/tinyasr/models")
        for name in SpeechCatalog.core + [MeetingLanguage.english.modelFilename] {
            try FileManager.default.copyItem(at: old.appending(path: name), to: root.appending(path: name))
        }
        try check(catalog.active(in: root).isEmpty, "Shared files cannot enable languages implicitly")
        try await catalog.install(.language(.spanish), in: root)
        try check(catalog.active(in: root) == [.spanish], "Spanish only")
        let models = try TranscriptModels(mode: .automatic, directory: root)
        try check(models.manualLanguage == .spanish, "Single installed language bypasses detection")
        _ = try models.model(for: .spanish)
        do {
            _ = try models.model(for: .english)
            throw Failure("Loaded an unselected language from a shared pack")
        } catch is CaptureIssue {}
        try await catalog.install(.language(.english), in: root)
        try catalog.select(.spanish, enabled: false, in: root)
        try check(catalog.active(in: root) == [.english], "Keep other users of the pack")
        print("PASS 34 speech languages, clean start, invalid file, explicit activation and shared model reuse")
    }

    // Explicit network integration check, isolated from the user's model directory.
    private static func speechDownloadCheck(_ root: URL) async throws {
        let catalog = SpeechCatalog.shared
        try await catalog.install(.language(.french), in: root)
        try check(catalog.active(in: root) == [.french] && catalog.missing(.language(.german), in: root).isEmpty,
                  "Download only French and reuse files for German")
        let models = try TranscriptModels(mode: .automatic, directory: root)
        let runner = TranscriptRunner(models: models, origin: 0)
        for chunk in try fixtureChunks(.french, source: .microphone, pts: 0) { runner.receive(chunk) }
        await runner.finish()
        let batch = runner.drain()
        if let issue = batch.issue { throw Failure(issue) }
        let text = batch.segments.map(\.text).joined(separator: " ")
        print("French test transcript", text)
        try check(text.localizedCaseInsensitiveContains("réunion") && batch.segments.allSatisfy { $0.language == .french },
                  "French audio recognized with a downloaded model")
        print("PASS speech download, SHA-256, gzip, French inference")
    }

    private static func engineCheck() async throws {
        try check(MeetingLanguage(rawValue: "vi") == .vietnamese, "Decode Vietnamese")
        let resources = URL(fileURLWithPath: (ProcessInfo.processInfo.environment["MEETING_APP_PATH"] ?? "build/Meeting Trans.app") + "/Contents/Resources/TinyASR")
        for language in [MeetingLanguage.english, .vietnamese, .chinese, .japanese, .korean] {
            let model = try TinyASRModel(language: language, directory: resources)
            let runner = TranscriptRunner(models: .manual(model), origin: 150)
            var pts = 150.0
            // Desktop and mic use different VAD windows. Measure the timestamp
            // shift against the same desktop audio with no input delay.
            let baseline = language == .japanese ? TranscriptRunner(models: .manual(model), origin: 150) : nil
            let sources: [AudioSource] = language == .english ? [.microphone] : [.microphone, .desktop]
            func push(_ samples: [Float], rate: Double = 48_000) {
                baseline?.receive(PCMChunk(source: .desktop, rate: rate, pts: pts, samples: samples))
                for source in sources {
                    runner.receive(PCMChunk(source: source, rate: rate,
                                            pts: pts + (source == .desktop ? 0.4 : 0), samples: samples))
                }
                pts += Double(samples.count) / rate
            }
            let silence = [Float](repeating: 0, count: 4800)
            for _ in 0..<10 { push(silence) }
            try feedFixture(language, frameCapacity: 16_384, push: push)
            for _ in 0..<22 { push(silence) }
            await runner.finish()
            let batch = runner.drain()
            if let issue = batch.issue { throw Failure(issue) }
            for source in sources {
                let segments = batch.segments.filter { $0.source == source }
                let text = segments.map(\.text).joined(separator: " ").lowercased()
                let referenceLabel = "TinyASR recognized reference keywords for \(language.rawValue)/\(source.rawValue)"
                switch language {
                case .chinese:
                    try check(text.contains("明天") || text.contains("会议"), referenceLabel + text)
                case .korean:
                    try check(text.contains("내일") || text.contains("회의"), referenceLabel + text)
                case .japanese:
                    try check(["会議", "田中", "火曜日"].allSatisfy { text.contains($0) }, referenceLabel)
                case .english:
                    try check(["alex", "tuesday"].allSatisfy { text.contains($0) }, referenceLabel)
                case .vietnamese:
                    try check(text.contains("báo cáo"), "Vietnamese reference words")
                default: throw Failure("No speech fixture for this language")
                }
                try check(segments.allSatisfy { $0.start >= 0 && $0.end >= $0.start }
                          && zip(segments, segments.dropFirst()).allSatisfy { $0.end <= $1.start },
                          "Monotonic source timestamps")
                print("PASS \(language.rawValue) \(source.rawValue) (\(language.modelFilename))")
                for segment in segments {
                    print(String(format: "  %.3f–%.3f s  %@", segment.start, segment.end, segment.text))
                }
            }
            if let baseline {
                await baseline.finish()
                guard let reference = baseline.drain().segments.first else { throw Failure("Missing desktop reference") }
                let mic = batch.segments.first { $0.source == .microphone }!
                let desktop = batch.segments.first { $0.source == .desktop }!
                try check(abs(desktop.start - reference.start - 0.4) < 0.01
                          && abs(mic.start - reference.start) < 0.05 && desktop.start < mic.end,
                          "Source timestamp offset and overlap")
            }
        }
    }

    private static func automaticCheck(_ store: MeetingStore) async throws {
        let resources = URL(fileURLWithPath: (ProcessInfo.processInfo.environment["MEETING_APP_PATH"] ?? "build/Meeting Trans.app") + "/Contents/Resources/TinyASR")
        let models = try TranscriptModels(mode: .automatic, directory: resources)
        let runner = TranscriptRunner(models: models, origin: 150)
        var pts = 150.0
        func push(_ samples: [Float], rate: Double) {
            runner.receive(PCMChunk(source: .desktop, rate: rate, pts: pts, samples: samples))
            pts += Double(samples.count) / rate
        }
        var previousEnd = 0.0
        for (language, keyword) in [(MeetingLanguage.japanese, "田中"), (.vietnamese, "báo cáo"),
                                    (.english, "tuesday")] {
            try feedFixture(language, frameCapacity: 2048, push: push)
            let silence = [Float](repeating: 0, count: 4800)
            for _ in 0..<10 { push(silence, rate: 48_000) }
            var segments: [Segment] = []
            for _ in 0..<150 {
                let batch = runner.drain()
                if let issue = batch.issue { throw Failure(issue) }
                segments.append(contentsOf: batch.segments)
                if segments.map(\.text).joined(separator: " ").lowercased().contains(keyword) { break }
                try await Task.sleep(for: .milliseconds(20))
            }
            let text = segments.map(\.text).joined(separator: " ").lowercased()
            try check(text.contains(keyword) && segments.allSatisfy { $0.language == language },
                      "Automatic \(language.rawValue) with \(keyword), got \(text)")
            if language == .japanese {
                try check(text.contains("会議"), "Replay retains the beginning of the Japanese fixture")
            }
            for segment in segments {
                try check(segment.start >= previousEnd && segment.end >= segment.start, "Automatic timestamps")
                previousEnd = segment.end
            }
            print("PASS automatic \(language.rawValue): \(text)")
        }
        await runner.finish()
        try await pendingTimingCheck(models, store: store)
        try await activityCheck(models)
        try await streamingCheck(models)
        try await longTurnCheck(models)
        try await endOfUtteranceCheck(models)
        try await briefSpeechCheck(models)
        try await microphoneLanguageCheck(models)
        try await noisyTurnCheck(models)
        try await archiveEditCheck(models, store: store)
    }

    @MainActor
    private static func pendingTimingCheck(_ models: TranscriptModels, store: MeetingStore) async throws {
        let store = MeetingStore(folder: store.folder.appendingPathComponent("pending-timing"))
        let model = MeetingModel(store: store, arguments: [])
        let meeting = Meeting(startedAt: Date(), language: .automatic, mode: .brave)
        try await model.begin(meeting)
        let origin = 150.0
        let runner = TranscriptRunner(models: models, origin: origin)
        var pts = origin
        func feed(_ samples: [Float], rate: Double, source: AudioSource) {
            runner.receive(PCMChunk(source: source, rate: rate, pts: pts, samples: samples))
            pts += Double(samples.count) / rate
        }
        try feedFixture(.japanese, frameCapacity: 2048) { feed($0, rate: $1, source: .desktop) }
        pts += 0.3
        try feedFixture(.vietnamese, frameCapacity: 2048) { feed($0, rate: $1, source: .microphone) }
        for _ in 0..<10 { feed([Float](repeating: 0, count: 4800), rate: 48_000, source: .microphone) }

        var vietnameseStart: Double?
        for _ in 0..<150 {
            let batch = runner.drain()
            if let issue = batch.issue { throw Failure(issue) }
            model.ingest(batch, meetingID: meeting.id)
            if let reply = batch.segments.first(where: { $0.language == .vietnamese }) {
                vietnameseStart = reply.start
                try check((batch.pendingStarts[.desktop] ?? .infinity) < reply.start,
                          "Earlier desktop audio is pending when the VI recognition completes")
                try check(model.showing?.segments.first(where: { $0.id == reply.id })?.targetLanguage == nil
                          && !model.needsFirstReplyTarget, "Real pending ASR holds the Vietnamese reply")
                break
            }
            try await Task.sleep(for: .milliseconds(20))
        }
        guard let vietnameseStart else { throw Failure("Missing Vietnamese result in pending timing test") }
        await runner.finish()
        let final = runner.drain()
        if let issue = final.issue { throw Failure(issue) }
        try check(final.pendingStarts.isEmpty
                  && final.segments.contains { $0.language == .japanese && $0.end <= vietnameseStart },
                  "Finishing the runner publishes earlier desktop recognition and clears pending timing")
        model.ingest(final, meetingID: meeting.id)
        try await model.close(meeting.id)
        let saved = try store.load().meetings.first
        try check(saved?.segments.first(where: { $0.language == .vietnamese })?.targetLanguage == .japanese,
                  "Real out-of-order recognition persists the earlier Japanese target")
        let confidence = final.segments.first(where: { $0.language == .japanese })?.languageConfidence ?? 0
        print(String(format: "PASS real out-of-order ASR timing and persisted route (Japanese TinyLID confidence %.3f)",
                     confidence))
    }

    private static func activityCheck(_ models: TranscriptModels) async throws {
        let runner = TranscriptRunner(models: models, origin: 0)
        let time = 2.3
        func speaking(_ source: AudioSource) -> Bool { runner.isSpeaking(source, at: time) }
        try check(!speaking(.desktop) && !speaking(.microphone), "Idle sources stay neutral")
        for source in [AudioSource.desktop, .microphone] {
            let chunks = try fixtureChunks(source == .desktop ? .english : .vietnamese, source: source, pts: 0)
            let pcm = chunks.flatMap(\.samples)
            runner.receive(PCMChunk(source: source, rate: 48_000, pts: 0,
                                    samples: Array(pcm.prefix(Int(time * 48_000)))))
            for _ in 0..<200 {
                if speaking(source) { break }
                try await Task.sleep(for: .milliseconds(20))
            }
            try check(speaking(.desktop) && speaking(.microphone) == (source == .microphone),
                      "Browser alone, then both overlapping voices")
        }
        try check(!runner.isSpeaking(.microphone, at: time + 0.6), "Stale speech expires without callbacks")
        runner.receive(PCMChunk(source: .desktop, rate: 48_000, pts: time, samples: Array(repeating: 0, count: 23_040)))
        for _ in 0..<200 {
            if !speaking(.desktop) { break }
            try await Task.sleep(for: .milliseconds(20))
        }
        try check(!speaking(.desktop) && speaking(.microphone), "Only mic remains after browser silence")
        runner.finishSource(.microphone)
        try check(!speaking(.microphone), "Lost microphone clears immediately")
        await runner.finish()
        print("PASS independent speech highlights for idle, browser, overlap, mic, silence and input loss")
    }

    private static func streamingCheck(_ models: TranscriptModels) async throws {
        let origin = 300.0
        let runner = TranscriptRunner(models: models, origin: origin, fixedDesktopLanguage: .english)
        let english = try fixtureChunks(.english, source: .desktop, pts: origin)
        let vietnamese = try fixtureChunks(.vietnamese, source: .microphone, pts: origin + 0.2)
        let clock = (english + vietnamese).sorted { $0.pts < $1.pts }
        let first = clock.filter { $0.pts < origin + 2.3 }
        for chunk in first { runner.receive(chunk) }
        var early: LiveUtterance?
        var earlyMic: LiveUtterance?
        for _ in 0..<250 {
            let batch = runner.drain()
            if let issue = batch.issue { throw Failure(issue) }
            try check(batch.segments.isEmpty, "Partial utterances stay out of history")
            early = batch.previews.first { $0.source == .desktop && !$0.preview.isEmpty }
            earlyMic = batch.previews.first { $0.source == .microphone && !$0.preview.isEmpty }
            if early != nil && earlyMic?.language == .vietnamese { break }
            try await Task.sleep(for: .milliseconds(20))
        }
        try check(early?.language == .english && earlyMic?.language == .vietnamese,
                  "Fixed desktop language with an independent automatic microphone preview before finish")
        try check(early?.id != earlyMic?.id && earlyMic!.start < early!.end && early!.start < earlyMic!.end,
                  "Sources have independent IDs and overlapping pending times")
        for chunk in clock.dropFirst(first.count) { runner.receive(chunk) }
        runner.finishSource(.desktop)
        let gap = runner.drain()
        try check(gap.previews.contains { $0.id == earlyMic?.id }, "Desktop gap preserves the independent microphone preview")
        await runner.finish()
        await runner.finish()
        let batch = runner.drain()
        if let issue = batch.issue { throw Failure(issue) }
        let finished = gap.segments + batch.segments
        try check(batch.previews.isEmpty && finished.count == 2, "Exactly one final segment per source")
        try check(Set(finished.map(\.id)) == Set([early!.id, earlyMic!.id]),
                  "Final segments retain provisional IDs")
        let mic = finished.first { $0.source == .microphone }!
        let corrected = try await runner.correct(mic, from: clock, language: .vietnamese)
        try check(corrected.id == mic.id && corrected.start == mic.start && corrected.end == mic.end
                  && corrected.text.lowercased().contains("báo cáo") && runner.drain().segments.isEmpty,
                  "Re-transcribe PCM from the selected source and preserve the row and time range")
        print("PASS overlapping previews, fixed desktop language, one final per source, and PCM correction")

        let overload = TranscriptRunner(models: models, origin: origin, fixedDesktopLanguage: .english,
                                        queueCapacity: 1)
        let samples = english.flatMap(\.samples)
        let earlyCount = 96_000
        let prefix = PCMChunk(source: .desktop, rate: 48_000, pts: origin, samples: Array(samples.prefix(earlyCount)))
        overload.receive(prefix)
        var previousPreview: UUID?
        for _ in 0..<250 {
            previousPreview = overload.drain().previews.first { !$0.preview.isEmpty }?.id
            if previousPreview != nil { break }
            try await Task.sleep(for: .milliseconds(20))
        }
        try check(previousPreview != nil, "A desktop preview is published before queue overflow")
        let busy = Array(samples.dropFirst(earlyCount)) + samples + samples
        overload.receive(PCMChunk(source: .desktop, rate: 48_000, pts: origin + 2, samples: busy))
        let complete = 2 + Double(busy.count) / 48_000
        let recoveryStart = complete + 0.2
        let recoveryAudio = try fixtureChunks(.english, source: .desktop, pts: origin + recoveryStart)
        for chunk in recoveryAudio { overload.receive(chunk) }
        let overloaded = overload.drain()
        try check(!overloaded.backlog.isEmpty && overloaded.issue != nil && overloaded.previews.isEmpty,
                  "Queue overflow immediately discards the existing preview while the runner is live")
        var completed = false
        for _ in 0..<250 {
            let batch = overload.drain()
            try check(batch.previews.isEmpty, "Completion of stale queued work cannot restore a discarded preview")
            if (batch.processedThrough[.desktop] ?? 0) >= complete - 0.001 {
                completed = true
                break
            }
            try await Task.sleep(for: .milliseconds(20))
        }
        try check(completed, "Stale queued work completed while the runner remained live")
        overload.receive(PCMChunk(source: .desktop, rate: 48_000, pts: origin, samples: [Float](samples.prefix(4_800))))
        var closedAfterOverlap = false
        for _ in 0..<250 {
            let batch = overload.drain()
            if let issue = batch.issue { throw Failure(issue) }
            try check(batch.previews.isEmpty, "A fully overlapped buffer cannot resurrect the stale preview")
            if batch.pendingStarts[.desktop] == nil {
                closedAfterOverlap = true
                break
            }
            try await Task.sleep(for: .milliseconds(20))
        }
        try check(closedAfterOverlap, "First accepted overlapping chunk closes the pre-overload turn")
        await overload.finish()
        let recoveryRange = ASRBacklog(source: .desktop, start: recoveryStart, end: recoveryStart + 4)
        let recovered = try await overload.retranscribe(recoveryAudio, in: recoveryRange)
        try check(recovered.segments.count == 1 && recovered.segments[0].start >= recoveryRange.start
                  && recovered.segments[0].end <= recoveryRange.end
                  && recovered.segments[0].text.lowercased().contains("tuesday"),
                  "Archive PCM stays within the original range. Got \(recovered.segments)")
        print("PASS overload interval and PCM replay")
    }

    private static func endOfUtteranceCheck(_ models: TranscriptModels) async throws {
        let prefix = ASREvent(type: "commit", words: [.init(text: "Complete.", start: 0, end: 0.7, join: nil)])
        let eou = ASREvent(type: "eou", at: 1, p: 0.95)
        let open = ASREvent(type: "partial", open: [.init(text: "Continuing", start: 0.8, end: 1, join: nil)])
        let empty = ASREvent(type: "partial", open: [], tail: [])
        try check(!ASREvent.completesUtterance([eou, prefix, open])
                  && !ASREvent.completesUtterance([prefix, empty])
                  && ASREvent.completesUtterance([eou, prefix, empty]),
                  "Stable-prefix commits and provisional EOU do not finalize open words")
        let origin = 450.0
        let runner = TranscriptRunner(models: models, origin: origin, fixedDesktopLanguage: .english)
        let speech = try fixtureChunks(.english, source: .desktop, pts: origin + 1).flatMap(\.samples)
        let lead = [Float](repeating: 0, count: 48_000)
        let samples = lead + speech + [Float](repeating: 0, count: 25_920)
        runner.receive(PCMChunk(source: .desktop, rate: 48_000, pts: origin, samples: samples))
        let resumeAt = Double(samples.count) / 48_000
        var pending: LiveUtterance?
        for _ in 0..<250 {
            let batch = runner.drain()
            if let issue = batch.issue { throw Failure(issue) }
            try check(batch.segments.isEmpty, "An EOU hint alone should not end a short breath")
            if (batch.processedThrough[.desktop] ?? 0) >= resumeAt - 0.001 {
                pending = batch.previews.first
                break
            }
            try await Task.sleep(for: .milliseconds(20))
        }
        try check(pending != nil, "Live words remain visible while waiting for speech to resume")
        runner.receive(PCMChunk(source: .desktop, rate: 48_000, pts: origin + resumeAt,
                                samples: [Float](repeating: 0, count: 14_400)))
        var finals: [Segment] = []
        for _ in 0..<250 {
            let batch = runner.drain()
            if let issue = batch.issue { throw Failure(issue) }
            finals += batch.segments
            if (batch.processedThrough[.desktop] ?? 0) >= resumeAt + 0.300 - 0.001 { break }
            try await Task.sleep(for: .milliseconds(20))
        }
        try check(finals.count == 1 && finals[0].id == pending?.id && finals[0].text.lowercased().contains("tuesday"),
                  "A sustained pause finalizes exactly the open line before explicit finish")
        await runner.finish()
        try check(runner.drain().segments.isEmpty, "EOU and explicit finish do not duplicate the completed turn")

        let resumed = TranscriptRunner(models: models, origin: origin, fixedDesktopLanguage: .english)
        let joined = samples + speech
        resumed.receive(PCMChunk(source: .desktop, rate: 48_000, pts: origin, samples: joined))
        await resumed.finish()
        let combined = resumed.drain().segments
        try check(combined.count == 1
                  && combined[0].text.lowercased().components(separatedBy: "tuesday").count == 3,
                  "Speech resuming during the early EOU pause preserves the same turn. Got \(combined)")
        print("PASS early EOU remains provisional until sustained silence or resumed speech")
    }

    private static func briefSpeechCheck(_ models: TranscriptModels) async throws {
        let source = AudioSource.desktop
        let samples = try fixtureChunks(.english, source: source, pts: 0).flatMap(\.samples)
        let brief = Array(samples.prefix(11_520))
        let duration = Double(brief.count) / 48_000
        let exactChunk = PCMChunk(source: source, rate: 48_000, pts: 0, samples: brief)
        let engine = TranscriptRunner(models: models, origin: 0)
        let original = Segment(source: source, start: 0, end: duration, text: "Old", language: .japanese)
        let corrected = try await engine.correct(original, from: [exactChunk], language: .english)
        try check(corrected.id == original.id && corrected.start == 0 && corrected.end == duration
                  && corrected.languageConfidence == 1 && !corrected.text.isEmpty,
                  "A fixed-language correction decodes an exact 240 ms window")

        let resumed = TranscriptRunner(models: models, origin: 0, fixedDesktopLanguage: .english)
        let pause = [Float](repeating: 0, count: 17_280) // 360 ms
        let onset = brief + pause
        let resumeAt = Double(onset.count) / 48_000
        resumed.receive(PCMChunk(source: source, rate: 48_000, pts: 0, samples: onset))
        var pending: LiveUtterance?
        for _ in 0..<250 {
            let batch = resumed.drain()
            if let issue = batch.issue { throw Failure(issue) }
            try check(batch.segments.isEmpty, "A brief onset stays open across a 360 ms pause")
            if (batch.processedThrough[source] ?? 0) >= resumeAt - 0.001 {
                pending = batch.previews.first
                break
            }
            try await Task.sleep(for: .milliseconds(20))
        }
        try check(pending != nil, "The brief onset remains pending before speech resumes")
        let continuation = Array(samples.dropFirst(brief.count))
        resumed.receive(PCMChunk(source: source, rate: 48_000, pts: resumeAt, samples: continuation))
        await resumed.finish()
        let joined = resumed.drain().segments
        try check(joined.count == 1 && joined[0].id == pending?.id && joined[0].start < duration
                  && joined[0].text.lowercased().contains("tuesday"),
                  "A decodable 240 ms onset and resumed speech remain one timed turn. Got \(joined)")

        let live = TranscriptRunner(models: models, origin: 0, fixedDesktopLanguage: .english)
        let silence = [Float](repeating: 0, count: 48_000)
        live.receive(PCMChunk(source: source, rate: 48_000, pts: 0, samples: brief + silence))
        live.receive(PCMChunk(source: .microphone, rate: 48_000, pts: 0, samples: brief + silence))
        var finals: [Segment] = []
        var uncertain: Set<UUID> = []
        for _ in 0..<250 {
            let batch = live.drain()
            if let issue = batch.issue { throw Failure(issue) }
            finals += batch.segments
            uncertain.formUnion(batch.uncertainSegments)
            if finals.count == 2 { break }
            try await Task.sleep(for: .milliseconds(20))
        }
        await live.finish()
        try check(finals.contains { $0.source == .desktop && $0.end <= duration + 0.02 }
                  && finals.contains { $0.source == .microphone && uncertain.contains($0.id) }
                  && live.drain().segments.isEmpty,
                  "Brief candidates finalize before stop without the 250 ms gate. Got \(finals)")
        print("PASS sub-250 ms exact correction and live speech")
    }

    private static func noisyTurnCheck(_ models: TranscriptModels) async throws {
        let origin = 500.0
        let runner = TranscriptRunner(models: models, origin: origin)
        let speech = try fixtureChunks(.vietnamese, source: .microphone, pts: origin).flatMap(\.samples)
        let gap = 48_000
        var seed: UInt32 = 42
        let noisy = (speech + [Float](repeating: 0, count: gap) + speech).map { sample in
            seed = seed &* 1_664_525 &+ 1_013_904_223
            let noise = Float(seed >> 16) / 32768 - 1
            return sample + 0.012 * noise
        }
        for start in stride(from: 0, to: noisy.count, by: 4_800) {
            let end = min(noisy.count, start + 4_800)
            runner.receive(PCMChunk(source: .microphone, rate: 48_000, pts: origin + Double(start) / 48_000,
                                    samples: Array(noisy[start..<end])))
        }
        runner.finishSource(.microphone)
        var finals: [Segment] = []
        for _ in 0..<250 {
            let batch = runner.drain()
            if let issue = batch.issue { throw Failure(issue) }
            finals += batch.segments
            if finals.count >= 2 { break }
            try await Task.sleep(for: .milliseconds(20))
        }
        try check(finals.count == 2 && finals[0].end < finals[1].start
                  && finals.allSatisfy { $0.language == .vietnamese && $0.text.lowercased().contains("báo cáo") },
                  "Silero separates speech with continuous audible background noise. Got \(finals)")
        let nextTime = origin + Double(noisy.count) / 48_000
        for chunk in try fixtureChunks(.vietnamese, source: .microphone, pts: nextTime) { runner.receive(chunk) }
        await runner.finish()
        let next = runner.drain().segments
        try check(next.count == 1 && next[0].start >= finals[1].end, "Gap flush leaves the source available to resume")
        print("PASS noise-separated turns and source-local flush/resume")
    }

    @MainActor
    private static func archiveEditCheck(_ models: TranscriptModels, store: MeetingStore) async throws {
        let folder = MeetingStore(folder: store.folder.appendingPathComponent("archive-edits"))
        let correction = ASRBacklog(source: .desktop, start: 0, end: 3.8)
        let replay = ASRBacklog(source: .desktop, start: 6, end: 6.1)
        let context = ASRBacklog(source: .desktop, start: 5, end: 8.8)
        let unavailable = ASRBacklog(source: .microphone, start: 10, end: 11)
        let model = MeetingModel(store: folder, arguments: [], archiveModels: { models })
        let meeting = Meeting(startedAt: Date(), language: .english, mode: .brave)
        try await model.begin(meeting)
        try writeSpeechArchive(in: folder, meeting: meeting.id, sequence: 0, startMS: 0)
        try writeSpeechArchive(in: folder, meeting: meeting.id, sequence: 1, startMS: 5_000)
        let original = Segment(source: .desktop, start: correction.start, end: correction.end, text: "Old transcript",
                               language: .japanese, targetLanguage: .vietnamese, translation: "Old translation",
                               translationState: .translated, translationError: "old error", revision: 4)
        let superseded = Segment(source: .desktop, start: 6, end: 7, text: "Old backfill row", language: .english)
        let otherSource = Segment(source: .microphone, start: 6, end: 7, text: "Concurrent microphone row",
                                  language: .vietnamese)
        model.ingest(TranscriptBatch(segments: [original, superseded, otherSource], backlog: [replay]),
                     meetingID: meeting.id)
        model.ingest(TranscriptBatch(backlog: [unavailable]), meetingID: meeting.id)
        try await model.close(meeting.id)
        try check(model.transcriptionBacklog[meeting.id] == [replay, unavailable], "Both drained backlog batches survive stop")
        let changed = try await model.correctTranscript(meeting: meeting.id, segment: original.id, language: .english)
        try check(changed.id == original.id && changed.revision == 5 && changed.start == original.start
                  && changed.end == original.end && changed.language == .english && changed.languageConfidence == 1
                  && changed.translation == nil && changed.translationError == nil && changed.translationState == .local
                  && changed.text.lowercased().contains("tuesday"), "PCM correction advances revision and clears old translation")
        var failedRead = false
        do { _ = try await model.backfillTranscription(meeting: meeting.id, range: unavailable) }
        catch { failedRead = true }
        try check(failedRead && model.transcriptionBacklog[meeting.id] == [replay, unavailable],
                  "Missing archive audio retains the backlog for retry")
        let filled = try await model.backfillTranscription(meeting: meeting.id, range: replay, using: context)
        let retried = try await model.backfillTranscription(meeting: meeting.id, range: replay)
        let saved = try folder.load().meetings.first?.segments
        try check(filled.count == 1 && filled[0].text.lowercased().contains("tuesday") && retried.isEmpty
                  && model.transcriptionBacklog[meeting.id] == [unavailable]
                  && saved?.map(\.id) == [original.id, filled[0].id, otherSource.id] && saved?.first?.revision == 5,
                  "Backfill replaces overlapping rows from the selected source and can be retried safely")
        print("PASS persisted correction and archive backfill with retained failed ranges")
    }

    private static func writeSpeechArchive(in store: MeetingStore, meeting: UUID, sequence: Int64,
                                           startMS: Int64) throws {
        let fixture = try AVAudioFile(forReading: URL(fileURLWithPath: "build/tones/en.wav"))
        let format = fixture.processingFormat
        let duration = Int64((Double(fixture.length) * 1_000 / format.sampleRate).rounded(.down))
        let row = AudioChunkRecord(meetingID: meeting, source: .desktop, sequence: sequence,
                                   startMS: startMS, endMS: startMS + duration, state: .ready)
        let url = try store.audioURL(for: row)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 4_096) else {
            throw Failure("AAC fixture buffer")
        }
        do {
            let output = try AVAudioFile(forWriting: url, settings: [
                AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: format.sampleRate,
                AVNumberOfChannelsKey: format.channelCount, AVEncoderBitRateKey: 64_000
            ])
            while fixture.framePosition < fixture.length {
                try fixture.read(into: buffer)
                guard buffer.frameLength > 0 else { break }
                try output.write(from: buffer)
            }
        }
        try store.saveAudioChunk(row)
    }

    private static func fixtureChunks(_ language: MeetingLanguage, source: AudioSource, pts: Double) throws -> [PCMChunk] {
        var chunks: [PCMChunk] = []
        var time = pts
        try feedFixture(language, frameCapacity: 4096) { samples, rate in
            chunks.append(PCMChunk(source: source, rate: rate, pts: time, samples: samples))
            time += Double(samples.count) / rate
        }
        return chunks
    }

    private static func longTurnCheck(_ models: TranscriptModels) async throws {
        let origin = 400.0
        let runner = TranscriptRunner(models: models, origin: origin)
        let speech = try fixtureChunks(.english, source: .desktop, pts: origin).flatMap(\.samples)
        let repeated = Array(repeating: speech, count: 6).flatMap { $0 }
        var start = 0
        var all: [Segment] = []
        var sawEarlyText = false
        while start < repeated.count {
            let end = min(start + 96_000, repeated.count)
            runner.receive(PCMChunk(source: .desktop, rate: 48_000, pts: origin + Double(start) / 48_000,
                                    samples: Array(repeated[start..<end])))
            start = end
            for _ in 0..<250 {
                let batch = runner.drain()
                if let issue = batch.issue { throw Failure(issue) }
                all += batch.segments
                if start <= 192_000 && batch.previews.contains(where: { !$0.preview.isEmpty }) { sawEarlyText = true }
                if (batch.processedThrough[.desktop] ?? 0) >= Double(end) / 48_000 - 0.001 { break }
                try await Task.sleep(for: .milliseconds(20))
            }
        }
        try check(sawEarlyText && !all.isEmpty, "Long speech previews early and finalizes a bounded prefix")
        await runner.finish()
        all += runner.drain().segments
        let words = all.map(\.text).joined(separator: " ").lowercased()
        try check(all.count == 2 && all[0].end >= 13.5 && all[0].end <= 19 && all[1].start >= all[0].end,
                  "Long turn splits near 15 seconds and preserves monotonic source times. Got \(all)")
        try check(words.components(separatedBy: "tuesday").count == 7,
                  "Long turn keeps each repeated sentence through the split")
        print("PASS early automatic preview and bounded English turn at \(all[0].end) s")
    }

    private static func feedFixture(_ language: MeetingLanguage, frameCapacity: AVAudioFrameCount,
                                    push: ([Float], Double) -> Void) throws {
        let fixture = URL(fileURLWithPath: "build/tones/\(language.rawValue).wav")
        let file = try AVAudioFile(forReading: fixture)
        let format = file.processingFormat
        guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frameCapacity) else {
            throw Failure("Could not allocate speech buffer")
        }
        while file.framePosition < file.length {
            try file.read(into: buffer)
            guard let channel = buffer.floatChannelData?[0], buffer.frameLength > 0 else { break }
            push(Array(UnsafeBufferPointer(start: channel, count: Int(buffer.frameLength))), format.sampleRate)
        }
    }

    @MainActor
    private static func cloudCheck(_ store: MeetingStore) async throws {
        try legacyStorageCheck(in: store.folder.appendingPathComponent("legacy", isDirectory: true))
        try symlinkedLegacyRootCheck(in: store.folder.appendingPathComponent("linked-legacy", isDirectory: true))
        try singlePathLegacyRootCheck(in: store.folder.appendingPathComponent("linked-single-path", isDirectory: true))
        try aliasedLegacyParentCheck(in: store.folder.appendingPathComponent("aliased-legacy-parent", isDirectory: true))
        try archiveStorageCheck(in: store.folder.appendingPathComponent("archive-storage", isDirectory: true))
        let pairs: [(MeetingLanguage, MeetingLanguage, String, String)] = [
            (.japanese, .vietnamese, "こんにちは", "Xin chào"),
            (.english, .vietnamese, "Thank you", "Cảm ơn"),
            (.vietnamese, .japanese, "Vâng", "はい"),
            (.vietnamese, .english, "Tạm biệt", "Goodbye")
        ]
        let key = "synthetic-key-for-local-test"
        for (source, target, original, expected) in pairs {
            let probe = FakeTranslation(pairs: [original: (source, target)], translatedText: expected)
            let translator = CloudTranslator(send: { try await probe.send($0) })
            let actual = try await translator.translate(original, from: source, to: target,
                                                        using: TranslationConfiguration(apiKey: key))
            try check(actual == expected, "\(source.rawValue) → \(target.rawValue)")
        }
        for (status, header) in [(429, "120"), (503, "Wed, 21 Oct 2015 07:28:00 GMT")] {
            let probe = FakeTranslation(pairs: ["Hello": (.english, .vietnamese)],
                                        results: [.success(status)], headers: ["Retry-After": header])
            let translator = CloudTranslator(send: { try await probe.send($0) })
            do {
                _ = try await translator.translate("Hello", from: .english, using: TranslationConfiguration(apiKey: key))
                throw Failure("Expected HTTP \(status)")
            } catch let problem as TranslationProblem {
                try check(problem == .http(status, retryAfter: header), "Preserved status and Retry-After")
            }
        }
        print("PASS four Google language pairs, exact payload, default target and Retry-After")

        var meeting = Meeting(startedAt: Date(), language: .english, mode: .room)
        meeting.endedAt = Date()
        meeting.segments = [Segment(source: .microphone, start: 1.25, end: 2.5,
                                    text: "Hello from the test.")]
        try store.save(meeting)
        let group = "local.meetingtrans.check.\(UUID())"
        guard let defaults = UserDefaults(suiteName: group) else { throw Failure("Test defaults") }
        defer { defaults.removePersistentDomain(forName: group) }
        let fake = FakeTranslation(pairs: [
            "Hello from the test.": (.english, .vietnamese),
            "会議を始めます。": (.japanese, .vietnamese),
            "Let's begin.": (.english, .vietnamese)
        ], results: [.success(403)])
        let translator = CloudTranslator(send: { try await fake.send($0) })
        let missing = MeetingModel(store: store, translator: translator, defaults: defaults, arguments: [])
        await missing.loadHistory()
        try check(!missing.translationEnabled, "Cloud defaults off")
        missing.retryTranslation(meeting: meeting.id)
        let count = await fake.count
        try check(count == 0, "Cloud-disabled history did not send")
        missing.selectProvider(.cloud)
        missing.retryTranslation(meeting: meeting.id)
        try await waitFor(.missingConfig, in: missing)
        let missingAttempts = await fake.attempts
        try check(missingAttempts == 0, "Missing configuration did not send")
        let config = store.folder.appendingPathComponent("test-key.txt")
        try Data(#"{"apiKey":"synthetic-key-for-local-test"}"#.utf8).write(to: config)
        defer { try? FileManager.default.removeItem(at: config) }
        defaults.set(config.path, forKey: "translationConfigurationPath")
        let configured = MeetingModel(store: store, translator: translator, defaults: defaults, arguments: [])
        await configured.loadHistory()
        configured.selectProvider(.cloud)
        configured.retryTranslation(meeting: meeting.id)
        try await waitFor(.failed, in: configured, detail: "API key")
        try Data(#"{"apiKey":"repaired-synthetic-key-for-local-test"}"#.utf8).write(to: config)
        configured.retryTranslation(meeting: meeting.id)
        try await waitFor(.translated, in: configured)
        let total = await fake.count
        try check(total == 2 && configured.showing?.segments.first?.translation == "Xin chào từ phép thử.",
                  "POST payload, retry and saved Vietnamese response")
        guard var saved = configured.showing else { throw Failure("Missing saved history") }
        var interrupted = Segment(source: .microphone, start: 3, end: 4, text: "Interrupted request.")
        interrupted.translationState = .pending
        saved.segments.append(interrupted)
        try store.save(saved)
        print("PASS default off, missing configuration, HTTP 403, explicit retry and Vietnamese text saved")

        let automaticStore = MeetingStore(folder: store.folder.appendingPathComponent("automatic", isDirectory: true))
        var automatic = Meeting(startedAt: Date(), language: .automatic, mode: .brave)
        automatic.segments = [
            Segment(source: .desktop, start: 1, end: 2, text: "会議を始めます。", language: .japanese),
            Segment(source: .desktop, start: 3, end: 4, text: "Let's begin.", language: .english)
        ]
        try automaticStore.save(automatic)
        let mixed = MeetingModel(store: automaticStore, translator: translator, defaults: defaults, arguments: [])
        await mixed.loadHistory()
        try check(mixed.language == .automatic, "Automatic is the default for new meetings")
        mixed.selectProvider(.cloud)
        mixed.retryTranslation(meeting: automatic.id)
        try await waitFor(.translated, in: mixed, segmentIndex: 1)
        let savedMixed = try automaticStore.load().meetings.first
        try check(savedMixed?.segments.map(\.language) == [.japanese, .english]
                  && savedMixed?.segments.allSatisfy { $0.translationState == .translated } == true,
                  "Mixed-language history retained both languages and translations")
        print("PASS one meeting sends Japanese and English separately and reopens with both labels")
        try await replyCloudCheck(store, defaults: defaults)
        try await saveFailureCloudCheck(store, defaults: defaults)

        try await spokenFallbackDraftCheck(store, defaults: defaults)
        try await typedReplyCheck(store, defaults: defaults)

        let quitStore = MeetingStore(folder: store.folder.appendingPathComponent("quit-while-translating"))
        let quitModel = MeetingModel(store: quitStore, translator: CloudTranslator(send: { _ in
            await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                DispatchQueue.global().asyncAfter(deadline: .now() + .seconds(4)) { continuation.resume() }
            }
            throw Failure("Translation outlived shutdown")
        }), defaults: defaults, arguments: [])
        let quitting = Meeting(startedAt: Date(), language: .english, mode: .room)
        try await quitModel.begin(quitting)
        quitModel.selectProvider(.cloud)
        let speech = Segment(source: .microphone, start: 0, end: 1, text: "Shutdown in flight")
        quitModel.ingest(TranscriptBatch(segments: [speech]), meetingID: quitting.id)
        try await waitFor(.pending, in: quitModel)
        let beforeShutdown = ContinuousClock.now
        let didSave = await quitModel.shutdown(capture: nil)
        let quitRow = try await quitStore.loadAsync().meetings.first
        try check(didSave && quitRow?.state == .completed && quitRow?.segments.first?.translationState == .local
                  && beforeShutdown.duration(to: .now) < .seconds(2),
                  "Shutdown durably resets pending state without waiting for a cloud response")

    }

    @MainActor
    private static func replyCloudCheck(_ store: MeetingStore, defaults: UserDefaults) async throws {
        let store = MeetingStore(folder: store.folder.appendingPathComponent("replies"))
        let clock = ManualTranslationClock()
        let fake = FakeTranslation(pairs: [
            "Tôi xin trả lời.": (.vietnamese, .japanese),
            "はい。": (.japanese, .vietnamese),
            "Tôi gửi ngày mai.": (.vietnamese, .japanese),
            "Hẹn gặp lại.": (.vietnamese, .english)
        ], results: [.success(200), .success(200), .success(429), .success(429), .success(429)],
           translatedText: "Translated fixture")
        let translator = CloudTranslator(send: { try await fake.send($0) })
        let model = MeetingModel(store: store, translator: translator, defaults: defaults, arguments: [], translationClock: clock.value)
        model.selectProvider(.cloud)
        let meeting = Meeting(startedAt: Date(), language: .automatic, mode: .brave)
        try await model.begin(meeting)

        func ingest(_ segments: [Segment], pending: [AudioSource: Double] = [:]) {
            model.ingest(TranscriptBatch(segments: segments, pendingStarts: pending), meetingID: meeting.id)
        }

        let first = Segment(source: .microphone, start: 1, end: 2, text: "Tôi xin trả lời.", language: .vietnamese)
        ingest([first])
        await Task.yield()
        let untargetedAttempts = await fake.attempts
        try check(untargetedAttempts == 0 && model.showing?.segments.first?.text == first.text
                  && model.showing?.segments.first?.translationState == .local, "An untargeted VI segment stays local")
        model.chooseFirstReplyTarget(.japanese)
        try await waitFor(.translated, in: model)

        let context = Segment(source: .desktop, start: 3, end: 4, text: "はい。", language: .japanese)
        let reply = Segment(source: .microphone, start: 5, end: 6, text: "Tôi gửi ngày mai.", language: .vietnamese)
        ingest([context, reply], pending: [.desktop: 4.5])
        try await waitFor(.translated, in: model, segmentIndex: 1)
        try check(model.showing?.segments.dropFirst(2).first?.targetLanguage == nil, "Pending context holds the reply")
        ingest([])
        try await eventually("First throttle retry armed") { clock.deadlines.contains(.seconds(1)) }
        clock.advance(to: 1_000)
        try await eventually("Second throttle retry armed") { clock.deadlines.contains(.seconds(3)) }
        clock.advance(to: 3_000)
        try await waitFor(.failed, in: model, detail: "429", segmentIndex: 2)
        let failed = try store.load().meetings.first?.segments.dropFirst(2).first
        try check(failed?.text == reply.text && failed?.targetLanguage == .japanese && failed?.translation == nil,
                  "HTTP 429 preserves original and saved target")

        let locked = Segment(source: .microphone, start: 7, end: 8, text: "Hẹn gặp lại.", language: .vietnamese)
        model.setReplyOverride(.english)
        ingest([locked], pending: [.desktop: 6.5])
        try await waitFor(.translated, in: model, segmentIndex: 3)
        try await model.close(meeting.id)

        let reopened = MeetingModel(store: store, translator: translator, defaults: defaults, arguments: [])
        try await reopened.begin(Meeting(startedAt: Date(), language: .automatic, mode: .room))
        reopened.setReplyOverride(.english)
        reopened.selectProvider(.cloud)
        reopened.selectedMeeting = meeting.id
        let beforeRetry = await fake.attempts
        try check(beforeRetry == 6, "Reopening and enabling Google sends no history")
        reopened.retryTranslation(meeting: meeting.id)
        try await waitFor(.translated, in: reopened, segmentIndex: 2)
        let saved = try store.load().meetings.first { $0.id == meeting.id }
        let attempts = await fake.attempts
        try check(attempts == 7 && saved?.segments.map(\.targetLanguage) == [.japanese, .vietnamese, .japanese, .english]
                  && saved?.segments.allSatisfy { $0.translationState == .translated } == true,
                  "First send and reopened retry use each saved target exactly once per attempt")
        print("PASS first choice, deferred context and manual lock send saved targets, with VI retry after reopening")
    }


    @MainActor
    private static func saveFailureCloudCheck(_ root: MeetingStore, defaults: UserDefaults) async throws {
        let store = MeetingStore(folder: root.folder.appendingPathComponent("save-failure"))
        let fake = FakeTranslation(pairs: [
            "Hello from unsaved history.": (.english, .vietnamese),
            "Tôi trả lời sau.": (.vietnamese, .japanese)
        ], verifySavedIn: store)
        let translator = CloudTranslator(send: { try await fake.send($0) })
        let model = MeetingModel(store: store, translator: translator, defaults: defaults, arguments: [])
        model.selectProvider(.cloud)

        func blockSaves(_ db: MeetingDatabase, condition: String = "1") throws {
            try db.execute("""
                CREATE TRIGGER reject_final BEFORE INSERT ON segments WHEN \(condition)
                BEGIN SELECT RAISE(ABORT, 'reject final'); END
                """)
        }

        func checkBlocked(_ label: String, segment: Segment, target: MeetingLanguage, attempts: Int) async throws {
            await model.flushPersistence()
            let observedAttempts = await fake.attempts
            let row = model.showing?.segments.first
            try check(observedAttempts == attempts && row?.text == segment.text && row?.targetLanguage == target
                      && row?.translationState == .local && model.notice?.contains(ui("Cannot save", "Không lưu được")) == true, label)
        }

        let incoming = Meeting(startedAt: Date(), language: .automatic, mode: .room)
        let english = Segment(source: .microphone, start: 1, end: 2,
                              text: "Hello from unsaved history.", language: .english)
        try await model.begin(incoming)
        let db = try MeetingDatabase(url: store.databaseURL)
        try blockSaves(db)
        model.ingest(TranscriptBatch(segments: [english], pendingStarts: [:]), meetingID: incoming.id)
        try await checkBlocked("Failed final segment save blocks initial send", segment: english, target: .vietnamese, attempts: 0)
        let storedIncoming = try store.load().meetings.first { $0.id == incoming.id }
        try check(storedIncoming?.segments.isEmpty == true, "The final segment has no durable row")
        model.retryTranslation(meeting: incoming.id)
        try await checkBlocked("Failed final segment save blocks manual retry", segment: english, target: .vietnamese, attempts: 0)
        try db.execute("DROP TRIGGER reject_final")
        model.retryTranslation(meeting: incoming.id)
        try await waitFor(.translated, in: model)
        try await model.close(incoming.id)

        let replyMeeting = Meeting(startedAt: Date(), language: .automatic, mode: .room)
        let reply = Segment(source: .microphone, start: 1, end: 2,
                            text: "Tôi trả lời sau.", language: .vietnamese)
        try await model.begin(replyMeeting)
        model.ingest(TranscriptBatch(segments: [reply], pendingStarts: [:]), meetingID: replyMeeting.id)
        await model.flushPersistence()
        try blockSaves(db, condition: "NEW.target_lang IS NOT NULL")
        model.chooseFirstReplyTarget(.japanese)
        try await checkBlocked("Failed target save blocks initial send", segment: reply, target: .japanese, attempts: 1)
        let savedReply = try store.load().meetings.first { $0.id == replyMeeting.id }?.segments.first
        try check(savedReply?.text == reply.text && savedReply?.targetLanguage == nil, "The chosen target is unsaved")
        model.retryTranslation(meeting: replyMeeting.id)
        try await checkBlocked("Failed target save blocks manual retry", segment: reply, target: .japanese, attempts: 1)
        try db.execute("DROP TRIGGER reject_final")
        model.retryTranslation(meeting: replyMeeting.id)
        try await waitFor(.translated, in: model)
        let attempts = await fake.attempts
        try check(attempts == 2, "Recovered segments sent once each after durable save")
        print("PASS failed final segment and target saves block cloud until manual retry persists them")
    }

    @MainActor
    private static func hybridCheck(_ parent: MeetingStore) async throws {
        let store = MeetingStore(folder: parent.folder.appendingPathComponent("hybrid"))
        let clock = ManualTranslationClock()
        let fake = HeldTranslation()
        let defaults = try translationTestDefaults(parent, suffix: "hybrid")
        let model = MeetingModel(store: store, translator: .init(send: { try await fake.send($0) }),
                                 defaults: defaults, arguments: [], translationClock: clock.value)
        let meeting = Meeting(startedAt: Date(), language: .automatic, mode: .brave)
        try await model.begin(meeting)
        var live = LiveUtterance()
        live.setLanguage(.english, uncertain: false)
        live.open = ["First preview"]
        live.revision += 1
        live.start = 1
        live.end = 2

        func ingest(_ open: [LiveUtterance] = [], finals: [Segment] = []) {
            model.ingest(TranscriptBatch(segments: finals, previews: open), meetingID: meeting.id)
        }
        func request(_ index: Int, _ text: String, _ target: String) async throws {
            try await eventually("Request \(index + 1) did not start") { await fake.requests.count > index }
            let requests = await fake.requests
            try check(requests[index].text == text && requests[index].target == target, "Unexpected text or target")
        }
        func noMoreRequests(_ expected: Int, _ label: String) async throws {
            try await Task.sleep(for: .milliseconds(20))
            let total = await fake.requests.count
            try check(total == expected, label)
        }

        ingest([live])
        clock.advance(to: 1000)
        try await noMoreRequests(0, "Google off sends no preview")
        model.selectProvider(.cloud)
        clock.advance(to: 1399)
        try await noMoreRequests(0, "Preview debounce at 399 ms")
        clock.advance(to: 1400)
        try await request(0, "First preview", "vi")
        let previewOnly = try store.load().meetings.first
        try check(previewOnly?.segments.isEmpty == true, "Preview never creates a SQLite row")

        live.open = ["Superseded"]
        live.revision += 1
        ingest([live])
        live.open = ["Latest"]
        live.revision += 1
        clock.advance(to: 1500)
        ingest([live])
        clock.advance(to: 2599)
        try await noMoreRequests(1, "Source throttle at 1599 ms")
        clock.advance(to: 2600)
        try await request(1, "Latest", "vi")
        await fake.reply(1, "Reusable")
        try await eventually("Preview result not published") { model.previewTranslations[live.id]?.text == "Reusable" }
        let result = model.previewTranslations[live.id]!
        try check(result.translatedPrefix(for: .init(text: "Latest update", source: .english, target: .vietnamese)) == "Reusable"
                  && result.translatedPrefix(for: .init(text: "Different", source: .english, target: .vietnamese)) == nil
                  && result.translatedPrefix(for: .init(text: "Latest", source: .english, target: .japanese)) == nil,
                  "Display prefix survives extension only for the same language pair")
        let exact = Segment(id: live.id, source: .desktop, start: 1, end: 2, text: "Latest", language: .english)
        ingest(finals: [exact])
        await model.flushPersistence()
        let reused = try store.load().meetings.first?.segments.first
        try check(reused?.translation == "Reusable" && reused?.translationState == .translated
                  && model.previewTranslations.isEmpty, "Exact preview becomes a persisted final")
        await fake.reply(0, "Late replaced preview")
        try await noMoreRequests(2, "Cache reuse makes no second request")

        var reply = LiveUtterance()
        reply.source = .microphone
        reply.setLanguage(.vietnamese, uncertain: false)
        reply.open = ["Chào bạn"]
        reply.revision += 1
        reply.start = 3
        reply.end = 4
        ingest([reply])
        clock.advance(to: 3000)
        try await request(2, "Chào bạn", "en")
        let previous = model.previewTranslations[reply.id]?.key
        model.setReplyOverride(.japanese)
        let changed = model.previewTranslations[reply.id]?.key
        try check(changed?.target == .japanese && (changed?.revision ?? 0) > (previous?.revision ?? 0),
                  "Changing the target replaces the preview key")
        await fake.reply(2, "Wrong target")
        try await noMoreRequests(3, "Target change obeys per-source throttling")
        try check(model.previewTranslations[reply.id]?.text == nil, "Old target response is discarded")
        clock.advance(to: 4200)
        try await request(3, "Chào bạn", "ja")

        let final = Segment(id: reply.id, source: .microphone, start: 3, end: 4,
                            text: "Chào bạn.", language: .vietnamese)
        ingest(finals: [final])
        try await model.close(meeting.id)
        try await request(4, "Chào bạn.", "ja")
        let beforeResponse = try store.load().meetings.first
        try check(beforeResponse?.endedAt != nil && beforeResponse?.segments.last?.text == final.text
                  && beforeResponse?.segments.last?.targetLanguage == .japanese
                  && beforeResponse?.segments.last?.translationState == .pending,
                  "Final row and stop are persisted while network is held")
        await fake.reply(4, "Final result")
        try await waitFor(.translated, in: model, segmentIndex: 1)
        await fake.reply(3, "Late preview result")
        try await noMoreRequests(5, "Final and late preview completed independently")
        let finalSaved = try store.load().meetings.first?.segments.last
        try check(finalSaved?.translation == "Final result", "Late preview cannot overwrite a final")

        let second = Meeting(startedAt: Date(), language: .automatic, mode: .room)
        try await model.begin(second)
        let old = Segment(source: .microphone, start: 0, end: 1, text: "Cần sửa", language: .english)
        model.ingest(TranscriptBatch(segments: [old]), meetingID: second.id)
        try await request(5, "Cần sửa", "vi")
        let oldRevision = try store.load().meetings.first?.segments.first?.revision ?? 0
        model.selectProvider(.off)
        await fake.reply(5, "Disabled response")
        model.retryTranslation(meeting: second.id)
        try await noMoreRequests(6, "Disabling cancels the queue and blocks retries")
        let disabled = try store.load().meetings.first?.segments.first
        try check(disabled?.translation == nil && disabled?.translationState == .local, "Disable clears pending")
        model.selectProvider(.cloud)
        try await noMoreRequests(6, "Enabling does not resend finalized rows")
        model.retryTranslation(meeting: second.id)
        try await request(6, "Cần sửa", "vi")
        let newRevision = try store.load().meetings.first?.segments.first?.revision ?? 0
        try check(newRevision > oldRevision, "Re-enable plus explicit retry uses a fresh revision")

        model.invalidateTranslations(meeting: second.id, segment: old.id)
        var corrected = old
        corrected.language = .vietnamese
        corrected.targetLanguage = .japanese
        corrected.revision = newRevision + 1
        await model.flushPersistence()
        try store.saveSegments([corrected], meetingID: second.id)
        await fake.reply(6, "Obsolete language")
        try await noMoreRequests(7, "Invalidating a correction cancels its older job")
        let correctedSaved = try store.load().meetings.first?.segments.first
        try check(correctedSaved?.language == .vietnamese && correctedSaved?.translation == nil,
                  "A response for the old language cannot overwrite the correction")

        let deletedRow = Segment(source: .microphone, start: 2, end: 3, text: "Delete me", language: .english)
        model.ingest(TranscriptBatch(segments: [deletedRow]), meetingID: second.id)
        try await request(7, "Delete me", "vi")
        try await model.close(second.id)
        model.invalidateTranslations(meeting: second.id)
        await model.flushPersistence()
        try store.markDeleting(second.id)
        try store.delete(second.id)
        await fake.reply(7, "Deleted response")
        try await noMoreRequests(8, "No request restarts after deletion")
        let deleted = try store.load().meetings.contains { $0.id == second.id }
        try check(!deleted && model.showing?.segments.last?.translation == nil, "Deleted session rejects late result")

        let unavailable = Meeting(startedAt: Date(), language: .automatic, mode: .room)
        try await model.begin(unavailable)
        try store.markDeleting(unavailable.id)
        let unsaved = Segment(source: .microphone, start: 0, end: 1, text: "Cannot persist", language: .english)
        model.ingest(TranscriptBatch(segments: [unsaved]), meetingID: unavailable.id)
        await model.flushPersistence()
        try await noMoreRequests(8, "A failed SQLite write must prevent dispatch")
        try check(model.notice != nil && model.showing?.segments.first?.translationState == .local,
                  "A failed final save surfaces a notice without marking the row pending")
        print("PASS hybrid timing, cache, target change, SQLite dispatch gate, close, disable, correction and deletion")
    }

    @MainActor
    private static func retryScheduleCheck(_ parent: MeetingStore) async throws {
        let defaults = try translationTestDefaults(parent, suffix: "retry")
        let baseDate = Date(timeIntervalSince1970: 1_440_000_000)
        let dateRetry = TranslationProblem.http(503, retryAfter: "Wed, 21 Oct 2015 07:28:00 GMT")
            .retryDelay(after: 0, now: Date(timeIntervalSince1970: 1_445_412_470))
        try check(dateRetry == .seconds(10), "HTTP-date Retry-After")
        try check(TranslationProblem.http(429, retryAfter: "invalid").retryDelay(after: 1, now: baseDate) == .seconds(2),
                  "Malformed Retry-After falls back to backoff")
        typealias Attempt = (result: Result<Int, URLError>, headers: [String: String]?)
        let failures: [Attempt] = [(.success(503), nil), (.success(503), nil), (.success(503), nil)]
        let recovery: [Attempt] = [(.success(503), nil), (.success(200), nil)]
        let throttled: [Attempt] = [(.success(429), ["Retry-After": "4"]),
                                    (.failure(URLError(.notConnectedToInternet)), nil), (.success(200), nil)]

        for (name, attempts, deadlines, state) in [
            ("persistent-503", failures, [1000, 3000], TranslationState.failed),
            ("recovering-503", recovery, [1000], .translated),
            ("throttled-offline", throttled, [4000, 6000], .translated)
        ] {
            let store = MeetingStore(folder: parent.folder.appendingPathComponent(name))
            let clock = ManualTranslationClock()
            let fake = HeldTranslation()
            let model = MeetingModel(store: store, translator: .init(send: { try await fake.send($0) }),
                                     defaults: defaults, arguments: [], translationClock: clock.value)
            let meeting = Meeting(startedAt: Date(), language: .automatic, mode: .room)
            try await model.begin(meeting)
            model.selectProvider(.cloud)
            let row = Segment(source: .microphone, start: 0, end: 1, text: "Retry this", language: .english)
            model.ingest(TranscriptBatch(segments: [row]), meetingID: meeting.id)
            try await model.close(meeting.id)

            for (index, attempt) in attempts.enumerated() {
                try await eventually("\(name) attempt \(index + 1)") { await fake.requests.count == index + 1 }
                await fake.reply(index, "Recovered", result: attempt.result, headers: attempt.headers)
                guard index < deadlines.count else { continue }
                let deadline = deadlines[index]
                try await eventually("\(name) did not arm a retry") { clock.deadlines.contains(.milliseconds(deadline)) }
                model.retryTranslation(meeting: meeting.id)
                clock.advance(to: deadline - 1)
                try await Task.sleep(for: .milliseconds(20))
                let count = await fake.requests.count
                try check(count == index + 1, "\(name) retried too early")
                clock.advance(to: deadline)
            }
            try await waitFor(state, in: model, detail: state == .failed ? "503" : nil)
            clock.advance(to: 60_000)
            try await Task.sleep(for: .milliseconds(20))
            let count = await fake.requests.count
            let saved = try store.load().meetings.first?.segments.first
            try check(count == attempts.count && saved?.targetLanguage == .vietnamese
                      && saved?.translation == (state == .translated ? "Recovered" : nil),
                      "\(name) attempt cap and retry result")
        }
        print("PASS persistent 503 exhausts retries, 503 recovery stops early, and 429 Retry-After plus offline backoff")
    }

    @MainActor
    private static func firstPreviewTargetCheck(_ parent: MeetingStore) async throws {
        let store = MeetingStore(folder: parent.folder.appendingPathComponent("first-preview"))
        let clock = ManualTranslationClock()
        let fake = HeldTranslation()
        let defaults = try translationTestDefaults(parent, suffix: "first-preview")
        let model = MeetingModel(store: store, translator: .init(send: { try await fake.send($0) }),
                                 defaults: defaults, arguments: [], translationClock: clock.value)
        let meeting = Meeting(startedAt: Date(), language: .automatic, mode: .brave)
        try await model.begin(meeting)
        model.selectProvider(.cloud)
        var preview = LiveUtterance()
        preview.source = .microphone
        preview.setLanguage(.vietnamese, uncertain: false)
        preview.start = 1
        preview.end = 2
        preview.open = ["Bắt đầu"]
        model.ingest(TranscriptBatch(previews: [preview]), meetingID: meeting.id)
        clock.advance(to: 400)
        let untargeted = await fake.requests.isEmpty
        try check(untargeted && model.needsFirstReplyTarget, "Open first Vietnamese turn asks for a target")
        model.chooseFirstReplyTarget(.japanese)
        clock.advance(to: 800)
        try await eventually("First reply translation starts") { await fake.requests.count == 1 }
        let first = await fake.requests.first
        try check(first?.target == "ja", "First choice applies to the open utterance")
        model.setReplyOverride(.english)
        clock.advance(to: 2_000)
        try await eventually("Manual reply translation starts") { await fake.requests.count == 2 }
        let changed = await fake.requests.last
        try check(changed?.target == "en", "Manual lock changes the open utterance target")
        let final = Segment(id: preview.id, source: .microphone, start: 1, end: 2,
                            text: "Bắt đầu.", language: .vietnamese)
        model.ingest(TranscriptBatch(segments: [final]), meetingID: meeting.id)
        try await eventually("Manually routed final starts") { await fake.requests.count == 3 }
        let finalRequest = await fake.requests.last
        try check(finalRequest?.target == "en", "Manual lock persists on finalization")
        await fake.reply(0, "Old first target")
        await fake.reply(1, "Old preview")
        await fake.reply(2, "Final English")
        try await waitFor(.translated, in: model)
        try check(model.previews.isEmpty && model.showing?.segments.first?.translation == "Final English",
                  "Both canceled previews stay discarded")
        try await model.close(meeting.id)
        print("PASS first Vietnamese preview target, manual lock, final target and late responses")
    }

    @MainActor
    private static func awaitedWriteCheck(_ parent: MeetingStore) async throws {
        let store = MeetingStore(folder: parent.folder.appendingPathComponent("awaited-write"))
        let fake = HeldTranslation()
        let defaults = try translationTestDefaults(parent, suffix: "awaited-write")
        let model = MeetingModel(store: store, translator: .init(send: { try await fake.send($0) }),
                                 defaults: defaults, arguments: [])
        for deleting in [false, true] {
            let meeting = Meeting(startedAt: Date(), language: .automatic, mode: .room)
            try await model.begin(meeting)
            model.selectProvider(.cloud)
            let db = try MeetingDatabase(url: store.databaseURL)
            try db.execute("BEGIN IMMEDIATE")
            let row = Segment(source: .microphone, start: 0, end: 1, text: "Blocked final", language: .english)
            model.ingest(TranscriptBatch(segments: [row]), meetingID: meeting.id)
            try await Task.sleep(for: .milliseconds(75))
            let preCommit = await fake.requests.count
            try check(preCommit == 0, "SQLite contention holds final transport")
            if deleting {
                model.invalidateTranslations(meeting: meeting.id)
            } else {
                model.selectProvider(.off)
                model.selectProvider(.cloud)
            }
            try db.execute("COMMIT")
            await model.flushPersistence()
            try await model.close(meeting.id)
            if deleting {
                try store.delete(meeting.id)
            }
            try await Task.sleep(for: .milliseconds(30))
            let requests = await fake.requests.count
            try check(requests == 0, "Canceled reservation cannot send after SQLite commits")
        }

        let meeting = Meeting(startedAt: Date(), language: .automatic, mode: .room)
        try await model.begin(meeting)
        let row = Segment(source: .microphone, start: 0, end: 1, text: "Save the result", language: .english)
        model.ingest(TranscriptBatch(segments: [row]), meetingID: meeting.id)
        try await eventually("Completion test transport starts") { await fake.requests.count == 1 }
        let db = try MeetingDatabase(url: store.databaseURL)
        try db.execute("""
            CREATE TRIGGER reject_result BEFORE INSERT ON segments WHEN NEW.translation IS NOT NULL
            BEGIN SELECT RAISE(ABORT, 'reject translation result'); END
            """)
        await fake.reply(0, "First result")
        try await waitFor(.failed, in: model, detail: ui("Cannot save", "Không lưu"))
        try db.execute("DROP TRIGGER reject_result")
        model.retryTranslation(meeting: meeting.id, segment: row.id)
        try await eventually("Completion write failure remains retryable") { await fake.requests.count == 2 }
        await fake.reply(1, "Saved result")
        try await waitFor(.translated, in: model)
        let saved = try await store.loadAsync().meetings.first { $0.id == meeting.id }?.segments.first
        try check(saved?.translation == "Saved result", "Retried completion is durable")
        try await model.close(meeting.id)
        print("PASS disable/re-enable and deletion during awaited save, and retry after completion write failure")
    }

    @MainActor
    private static func configurationCheck(_ parent: MeetingStore) async throws {
        let store = MeetingStore(folder: parent.folder.appendingPathComponent("config-rejection"))
        let clock = ManualTranslationClock()
        let fake = HeldTranslation()
        let defaults = try translationTestDefaults(parent, suffix: "config-rejection")
        let model = MeetingModel(store: store, translator: .init(send: { try await fake.send($0) }),
                                 defaults: defaults, arguments: [], translationClock: clock.value)
        let meeting = Meeting(startedAt: Date(), language: .automatic, mode: .room)
        try await model.begin(meeting)
        model.selectProvider(.cloud)
        var preview = LiveUtterance()
        preview.setLanguage(.english, uncertain: false)
        preview.open = ["First input"]
        model.ingest(TranscriptBatch(previews: [preview]), meetingID: meeting.id)
        clock.advance(to: 400)
        try await eventually("Original key reaches mock transport") { await fake.requests.count == 1 }
        await fake.reply(0, "", result: .success(403))
        try await eventually("Rejection published") { model.previewTranslations[preview.id]?.state == .failed }
        preview.open = ["Changed input"]
        preview.revision += 1
        model.ingest(TranscriptBatch(previews: [preview]), meetingID: meeting.id)
        clock.advance(to: 1600)
        try await eventually("Rejected config fails changed input locally") {
            model.previewTranslations[preview.id]?.state == .failed
        }
        let rejected = await fake.requests.count
        try check(rejected == 1, "Changed text cannot resend with the rejected configuration")
        guard let path = model.configPath else { throw Failure("Missing test config") }
        try Data(#"{"apiKey":"repaired-synthetic-key-for-local-test"}"#.utf8).write(to: URL(fileURLWithPath: path))
        preview.open = ["Repaired input"]
        preview.revision += 1
        model.ingest(TranscriptBatch(previews: [preview]), meetingID: meeting.id)
        clock.advance(to: 2_800)
        try await eventually("Changed key resumes transport") { await fake.requests.count == 2 }
        await fake.reply(1, "Recovered preview")
        try await eventually("Repaired result published") {
            model.previewTranslations[preview.id]?.text == "Recovered preview"
        }
        try await model.close(meeting.id)
        print("PASS API rejection suppresses changed input until configuration is repaired")
    }

    private static func translationTestDefaults(_ store: MeetingStore, suffix: String) throws -> UserDefaults {
        let suite = "local.meetingtrans.\(suffix).\(UUID())"
        guard let defaults = UserDefaults(suiteName: suite) else { throw Failure("Test defaults") }
        let file = store.folder.appendingPathComponent("\(suffix)-test-key.txt")
        try Data(#"{"apiKey":"synthetic-key-for-local-test"}"#.utf8).write(to: file)
        defaults.setVolatileDomain(["translationConfigurationPath": file.path], forName: UserDefaults.registrationDomain)
        return defaults
    }

    @MainActor
    private static func eventually(_ label: String, _ condition: () async -> Bool) async throws {
        for _ in 0..<200 {
            if await condition() { return }
            try await Task.sleep(for: .milliseconds(5))
        }
        throw Failure(label)
    }

    private static func legacyStorageCheck(in folder: URL) throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let original = folder.appendingPathComponent("old.json")
        var legacy = Meeting(startedAt: Date(timeIntervalSince1970: 1_700_000_000.123),
                             language: .english, mode: .brave)
        legacy.segments = [
            Segment(source: .desktop, start: 1.25, end: 2.5, text: "Hi"),
            Segment(source: .microphone, start: 2.5, end: 3.5, text: "Retry", translationState: .pending)
        ]
        let encoded = try JSONEncoder().encode(legacy)
        guard var object = try JSONSerialization.jsonObject(with: encoded) as? [String: Any],
              var segments = object["segments"] as? [[String: Any]] else { throw Failure("Legacy fixture") }
        for index in segments.indices { segments[index].removeValue(forKey: "revision") }
        segments[0].removeValue(forKey: "translationState")
        object["segments"] = segments
        let oldData = try JSONSerialization.data(withJSONObject: object)
        try oldData.write(to: original)
        try Data("{".utf8).write(to: folder.appendingPathComponent("bad.json"))

        let db = try MeetingDatabase(url: folder.appendingPathComponent("history.sqlite"))
        try db.execute("""
            CREATE TRIGGER abort_legacy_import AFTER INSERT ON legacy_imports
            BEGIN SELECT RAISE(ABORT, 'test interruption before commit'); END
            """)
        do {
            _ = try MeetingStore(folder: folder).load()
            throw Failure("Import should fail before commit")
        } catch MeetingStorageError.sqlite(let message) {
            try check(message.contains("test interruption before commit"), "Injected SQLite failure")
        }
        for table in ["meetings", "segments", "legacy_imports"] {
            try check(try db.query("SELECT COUNT(*) FROM \(table)") { $0.int(0) } == [0],
                      "Import rollback cleared \(table)")
        }
        try db.execute("DROP TRIGGER abort_legacy_import")

        for _ in 0..<2 {
            let history = try MeetingStore(folder: folder).load()
            let meeting = history.meetings.first
            let segment = meeting?.segments.first
            try check(history.meetings.count == 1 && history.invalidCount == 1 && meeting?.id == legacy.id
                      && meeting?.startedAt == legacy.startedAt && meeting?.mode == .brave
                      && segment?.id == legacy.segments.first?.id && segment?.start == 1.25
                      && segment?.end == 2.5 && segment?.language == .english
                      && segment?.targetLanguage == .vietnamese && segment?.revision == 0
                      && meeting?.segments.last?.translationState == .local,
                      "Legacy import preserves IDs and infers languages")
        }
        try check(FileManager.default.fileExists(atPath: original.path), "Original JSON retained")
        try check(try db.query("PRAGMA user_version") { $0.int(0) } == [4], "Schema version")
        try check(try db.query("PRAGMA journal_mode") { $0.string(0) } == ["wal"], "WAL enabled")
        try check(try db.query("PRAGMA foreign_keys") { $0.int(0) } == [1], "Foreign keys enabled")

        let store = MeetingStore(folder: folder)
        guard var updated = try store.load().meetings.first?.segments.first else { throw Failure("Imported segment") }
        let stale = updated
        updated.revision = 1
        updated.translation = "Xin chào \u{0} Ghi chú"
        updated.translationState = .translated
        try store.saveSegments([updated], meetingID: legacy.id)
        try store.saveSegments([stale], meetingID: legacy.id)
        let rows = try store.load().meetings.first?.segments
        try check(rows?.count == 2 && rows?.first?.revision == 1
                  && rows?.first?.translation == updated.translation, "Stale write leaves latest revision and sibling intact")

        let duplicate = folder.appendingPathComponent("duplicate.json")
        try oldData.write(to: duplicate)
        try store.markDeleting(legacy.id)
        try check(try store.load().meetings.isEmpty, "Deleting meeting hidden immediately")
        let files = FileManager.default
        let staging = folder.appendingPathComponent(".meeting-trans-delete-\(legacy.id.uuidString)", isDirectory: true)
        try files.createDirectory(at: staging, withIntermediateDirectories: false)
        try files.moveItem(at: duplicate, to: staging.appendingPathComponent(duplicate.lastPathComponent))
        try files.removeItem(at: original)
        try files.createDirectory(at: original, withIntermediateDirectories: false)
        let sentinel = original.appendingPathComponent("preserve.txt")
        try Data("directory replacement".utf8).write(to: sentinel)
        let blocked = MeetingStore(folder: folder)
        try check(try blocked.load().meetings.isEmpty && !blocked.recoveryIssues.isEmpty
                  && files.fileExists(atPath: sentinel.path)
                  && !files.fileExists(atPath: staging.path),
                  "Deletion preserves a directory under the recorded filename and reports unresolved cleanup")
        try files.removeItem(at: original)
        let replacement = Meeting(startedAt: Date(), language: .japanese, mode: .room)
        let differentData = try JSONEncoder().encode(replacement)
        try files.createDirectory(at: staging, withIntermediateDirectories: false)
        try differentData.write(to: staging.appendingPathComponent(original.lastPathComponent))
        let replaced = MeetingStore(folder: folder)
        try check(try replaced.load().meetings.map(\.id) == [replacement.id]
                  && !replaced.recoveryIssues.isEmpty && Data(contentsOf: original) == differentData,
                  "A replacement JSON with a different UUID is preserved and imported")
        try files.removeItem(at: original)
        let undecodable = Data("{".utf8)
        try undecodable.write(to: original)
        let corrupt = MeetingStore(folder: folder)
        _ = try corrupt.load()
        try check(try Data(contentsOf: original) == undecodable && !corrupt.recoveryIssues.isEmpty,
                  "Unverifiable JSON is preserved")
        try oldData.write(to: original, options: .atomic)
        let reopened = MeetingStore(folder: folder)
        try check(try reopened.load().meetings.map(\.id) == [replacement.id] && reopened.recoveryIssues.isEmpty,
                  "Reopen finishes verified deletion")
        try check(!FileManager.default.fileExists(atPath: original.path)
                  && !FileManager.default.fileExists(atPath: duplicate.path), "All originals for deleted UUID removed")
        try oldData.write(to: original)
        try check(try reopened.load().meetings.map(\.id) == [replacement.id], "Deleted JSON cannot reimport")
        try reopened.delete(legacy.id)
        try check(try db.query("SELECT COUNT(*) FROM segments") { $0.int(0) } == [0], "Segment delete cascaded")
        try check(try db.query("PRAGMA foreign_key_check") { $0.int(0) }.isEmpty, "Foreign key integrity")
        print("PASS legacy JSON rollback, reopen, retry, revision ordering and deletion tombstone")
    }

    private static func symlinkedLegacyRootCheck(in folder: URL) throws {
        let files = FileManager.default
        let legacy = folder.appendingPathComponent("Meetings", isDirectory: true)
        let moved = folder.appendingPathComponent("original-meetings", isDirectory: true)
        let external = folder.appendingPathComponent("unrelated", isDirectory: true)
        try files.createDirectory(at: legacy, withIntermediateDirectories: true)
        let store = MeetingStore(folder: folder, legacyFolder: legacy)
        let meeting = Meeting(startedAt: Date(), language: .english, mode: .room, endedAt: Date())
        try store.save(meeting)
        try store.markDeleting(meeting.id)

        let staged = external.appendingPathComponent(".meeting-trans-delete-\(meeting.id.uuidString)", isDirectory: true)
        try files.createDirectory(at: staged, withIntermediateDirectories: true)
        let stagedJSON = staged.appendingPathComponent("owned-uuid.json")
        let matchingJSON = try JSONEncoder().encode(meeting)
        try matchingJSON.write(to: stagedJSON)
        try files.moveItem(at: legacy, to: moved)
        try files.createSymbolicLink(at: legacy, withDestinationURL: external)
        do {
            try store.delete(meeting.id)
            throw Failure("Direct deletion must reject a replacement legacy root symlink")
        } catch MeetingStorageError.unsafePath(let url) {
            try check(url == legacy, "Deletion identifies the replacement legacy root")
        }
        try check(try Data(contentsOf: stagedJSON) == matchingJSON, "Deletion preserves staged JSON across the symlink")

        let reopened = MeetingStore(folder: folder, legacyFolder: legacy)
        do {
            _ = try reopened.load()
            throw Failure("A linked legacy root must be rejected")
        } catch MeetingStorageError.unsafePath(let url) {
            try check(url == legacy, "Legacy root itself is rejected")
        }
        try check(try Data(contentsOf: stagedJSON) == matchingJSON && reopened.recoveryIssues.count == 1,
                  "Staged recovery cannot traverse the legacy root symlink")
        try files.removeItem(at: legacy)
        try files.moveItem(at: moved, to: legacy)
        try reopened.delete(meeting.id)
        try check(try reopened.load().meetings.isEmpty && reopened.recoveryIssues.isEmpty
                  && files.fileExists(atPath: stagedJSON.path), "Safe retry leaves the external staged file alone")
        print("PASS symlinked legacy root is rejected before staged recovery")
    }

    private static func singlePathLegacyRootCheck(in folder: URL) throws {
        let files = FileManager.default
        let target = folder.appendingPathComponent("target", isDirectory: true)
        let configured = folder.appendingPathComponent("configured", isDirectory: true)
        try files.createDirectory(at: target, withIntermediateDirectories: true)
        let meeting = Meeting(startedAt: Date(), language: .english, mode: .room, endedAt: Date())
        let store = MeetingStore(folder: target)
        try store.save(meeting)
        try store.markDeleting(meeting.id)
        let staging = target.appendingPathComponent(".meeting-trans-delete-\(meeting.id.uuidString)", isDirectory: true)
        try files.createDirectory(at: staging, withIntermediateDirectories: false)
        let original = target.appendingPathComponent("original.json")
        let staged = staging.appendingPathComponent("duplicate.json")
        let json = try JSONEncoder().encode(meeting)
        try json.write(to: original)
        try json.write(to: staged)
        try files.createSymbolicLink(at: configured, withDestinationURL: target)

        let linked = MeetingStore(folder: configured)
        do {
            _ = try linked.load()
            throw Failure("A configured single-path legacy symlink must be rejected")
        } catch MeetingStorageError.unsafePath(let url) {
            try check(url.path == configured.path, "Rejection identifies the configured path")
        }
        do {
            try linked.delete(meeting.id)
            throw Failure("Direct deletion must also reject the configured single-path symlink")
        } catch MeetingStorageError.unsafePath(let url) {
            try check(url.path == configured.path, "Deletion identifies the configured path")
        }
        let database = try MeetingDatabase(url: store.databaseURL)
        try check(try Data(contentsOf: original) == json && Data(contentsOf: staged) == json
                  && linked.recoveryIssues.count == 1
                  && database.query("SELECT state FROM meetings") { $0.string(0) } == ["deleting"],
                  "Blocked removal preserves both JSON files and remains retryable")

        let reopened = MeetingStore(folder: target)
        try check(try reopened.load().meetings.isEmpty && reopened.recoveryIssues.isEmpty
                  && !files.fileExists(atPath: original.path) && !files.fileExists(atPath: staged.path)
                  && database.query("SELECT state FROM meetings") { $0.string(0) }.isEmpty,
                  "Recovery finishes from the real directory")
        print("PASS configured single-path legacy symlink blocks deletion and recovery")
    }

    private static func aliasedLegacyParentCheck(in folder: URL) throws {
        let files = FileManager.default
        let parent = folder.appendingPathComponent("real-parent", isDirectory: true)
        let alias = folder.appendingPathComponent("parent-alias", isDirectory: true)
        try files.createDirectory(at: parent, withIntermediateDirectories: true)
        try files.createSymbolicLink(at: alias, withDestinationURL: parent)
        let configured = alias.appendingPathComponent("legacy", isDirectory: true)
        try files.createDirectory(at: configured, withIntermediateDirectories: false)
        let meeting = Meeting(startedAt: Date(), language: .english, mode: .room, endedAt: Date())
        let json = try JSONEncoder().encode(meeting)
        let hidden = configured.appendingPathComponent("hidden.json")
        try json.write(to: hidden)
        guard chflags(hidden.path, UInt32(UF_HIDDEN)) == 0 else { throw Failure("Mark legacy fixture hidden") }
        let store = MeetingStore(folder: configured)
        try check(try store.load().meetings.isEmpty, "A macOS-hidden JSON is skipped during import")

        let original = configured.appendingPathComponent("cuộc họp 日本語.json")
        try json.write(to: original)
        try check(try store.load().meetings.map(\.id) == [meeting.id], "An aliased ancestor permits import")
        try store.delete(meeting.id)
        try check(try store.load().meetings.isEmpty && !files.fileExists(atPath: original.path),
                  "An aliased ancestor permits deletion")
        try check(try Data(contentsOf: hidden) == json, "A macOS-hidden JSON is preserved during deletion")
        print("PASS legacy path accepts aliased ancestors")
    }

    private static func archiveStorageCheck(in folder: URL) throws {
        let legacyFolder = folder.appendingPathComponent("Meetings", isDirectory: true)
        let store = MeetingStore(folder: folder, legacyFolder: legacyFolder)
        try check(try store.load().meetings.isEmpty, "Separate legacy directory may be absent")
        try check(store.audioFolder.deletingLastPathComponent() == store.databaseURL.deletingLastPathComponent(),
                  "Database and audio share the storage root")
        let meeting = Meeting(startedAt: Date(), language: .automatic, mode: .room)
        let other = Meeting(startedAt: Date(), language: .english, mode: .room)
        try store.save(meeting)
        try store.save(other)
        let specs: [(AudioSource, Int64, Int64, Int64)] = [
            (.microphone, 0, 0, 200), (.microphone, 1, 200, 500), (.desktop, 0, 0, 200)
        ]
        let chunks = specs.map { source, sequence, start, end in
            AudioChunkRecord(meetingID: meeting.id, source: source, sequence: sequence,
                             startMS: start, endMS: end, state: .writing)
        }
        for chunk in chunks { try store.saveAudioChunk(chunk) }
        let final = try store.audioURL(for: chunks[0])
        let temporary = try store.audioURL(for: chunks[2], temporary: true)
        try writeAudioFixture(final)
        try writeAudioFixture(temporary)
        try Data("damaged".utf8).write(to: store.audioURL(for: chunks[1], temporary: true))

        let reopened = MeetingStore(folder: folder, legacyFolder: legacyFolder)
        let history = try reopened.load()
        let repaired = try reopened.audioChunks(meetingID: meeting.id)
        try check(history.meetings.first(where: { $0.id == meeting.id })?.state == .interrupted
                  && repaired.map(\.state) == [.ready, .ready, .missing], "Recover final and temporary audio")
        let gaps = try reopened.gaps(meetingID: meeting.id, source: .microphone)
        try check(gaps.count == 1 && gaps.first?.startMS == 200 && gaps.first?.endMS == 500, "Corrupt audio gap")
        let overlap = try reopened.audioChunks(meetingID: meeting.id, source: .microphone, overlapping: 199..<200)
        try check(overlap.count == 1 && overlap.first?.sequence == 0, "Half-open overlap on one track")
        try check(try MeetingStore(folder: folder).gaps(meetingID: meeting.id) == gaps, "Recovery remains idempotent")

        let protected = folder.appendingPathComponent("protected", isDirectory: true)
        try FileManager.default.createDirectory(at: protected, withIntermediateDirectories: true)
        let link = reopened.audioFolder.appendingPathComponent(other.id.uuidString)
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: protected)
        do {
            try reopened.delete(other.id)
            throw Failure("A linked archive must not be deleted")
        } catch MeetingStorageError.unsafePath {}
        let failedReopen = MeetingStore(folder: folder)
        try check(try failedReopen.load().meetings.map(\.id) == [meeting.id], "Failed delete stays hidden")
        try check(failedReopen.recoveryIssues.count == 1, "Delete failure reported on reopen")
        try FileManager.default.removeItem(at: link)
        try check(try MeetingStore(folder: folder).load().meetings.map(\.id) == [meeting.id], "Retry deletes only target")

        let files = FileManager.default
        let untracked = final.deletingLastPathComponent().appendingPathComponent("99.m4a")
        let untrackedData = Data("unrelated audio".utf8)
        try untrackedData.write(to: untracked)
        let unrelatedFolder = final.deletingLastPathComponent().appendingPathComponent("keep", isDirectory: true)
        try files.createDirectory(at: unrelatedFolder, withIntermediateDirectories: false)
        let unrelatedFile = unrelatedFolder.appendingPathComponent("notes.txt")
        try untrackedData.write(to: unrelatedFile)
        let directoryAtFinal = try reopened.audioURL(for: chunks[1])
        let fileInDirectory = directoryAtFinal.appendingPathComponent("preserve.txt")
        try files.createDirectory(at: directoryAtFinal, withIntermediateDirectories: false)
        try untrackedData.write(to: fileInDirectory)
        do {
            try reopened.delete(meeting.id)
            throw Failure("A directory at an owned chunk path must be preserved")
        } catch MeetingStorageError.unsafePath {}
        try check(files.fileExists(atPath: fileInDirectory.path), "Deletion never recurses into a chunk path")
        try files.removeItem(at: directoryAtFinal)
        let ownedTemporary = try reopened.audioURL(for: chunks[1], temporary: true)
        try files.removeItem(at: ownedTemporary)
        try files.createSymbolicLink(at: ownedTemporary, withDestinationURL: unrelatedFile)
        do {
            try reopened.delete(meeting.id)
            throw Failure("A link at an owned chunk path must be preserved")
        } catch MeetingStorageError.unsafePath {}
        try check(files.fileExists(atPath: unrelatedFile.path), "Deletion never follows a chunk symlink")
        try files.removeItem(at: ownedTemporary)
        try untrackedData.write(to: ownedTemporary)
        try reopened.delete(meeting.id)
        try check(try reopened.audioChunks(meetingID: meeting.id).isEmpty
                  && reopened.gaps(meetingID: meeting.id).isEmpty, "Archive deletion cascades")
        try check(!files.fileExists(atPath: final.path) && !files.fileExists(atPath: ownedTemporary.path)
                  && files.fileExists(atPath: protected.path)
                  && Data(contentsOf: untracked) == untrackedData && Data(contentsOf: unrelatedFile) == untrackedData,
                  "Only tracked final and temporary audio files are removed")

        let interrupted = Meeting(startedAt: Date(), language: .english, mode: .room)
        try reopened.save(interrupted)
        let blockedChunk = AudioChunkRecord(meetingID: interrupted.id, source: .microphone, sequence: 0,
                                            startMS: 0, endMS: 200, state: .writing)
        try reopened.saveAudioChunk(blockedChunk)
        let blockedFinal = try reopened.audioURL(for: blockedChunk)
        let validTemporary = try reopened.audioURL(for: blockedChunk, temporary: true)
        try writeAudioFixture(validTemporary)
        try files.createDirectory(at: blockedFinal, withIntermediateDirectories: false)
        let preserved = blockedFinal.appendingPathComponent("preserve.txt")
        try untrackedData.write(to: preserved)
        let recovery = MeetingStore(folder: folder, legacyFolder: legacyFolder)
        _ = try recovery.load()
        try check(try recovery.audioChunks(meetingID: interrupted.id).first?.state == .writing
                  && recovery.recoveryIssues.count == 1 && files.fileExists(atPath: preserved.path)
                  && files.fileExists(atPath: validTemporary.path),
                  "Interrupted audio recovery preserves a directory blocking the final path")
        print("PASS final and temporary audio recovery, missing gaps and safe deletion retry")
    }

    private static func writeAudioFixture(_ url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let settings: [String: Any] = [
            AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: 48_000,
            AVNumberOfChannelsKey: 1, AVEncoderBitRateKey: 64_000
        ]
        let file = try AVAudioFile(forWriting: url, settings: settings)
        guard let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: 9_600),
              let channel = buffer.floatChannelData?[0] else { throw Failure("Archive test buffer") }
        buffer.frameLength = buffer.frameCapacity
        for index in 0..<Int(buffer.frameLength) { channel[index] = 0 }
        try file.write(from: buffer)
    }

    @MainActor
    private static func waitFor(_ state: TranslationState, in model: MeetingModel,
                                detail: String? = nil, segmentIndex: Int = 0) async throws {
        for _ in 0..<100 {
            let row = model.showing?.segments.dropFirst(segmentIndex).first
            let detailMatches = detail.map { row?.translationError?.contains($0) == true } ?? true
            if row?.translationState == state && detailMatches {
                return
            }
            try await Task.sleep(for: .milliseconds(35))
        }
        throw Failure("Translation did not reach \(state.rawValue)")
    }

    private static func check(_ condition: Bool, _ label: String) throws {
        if !condition { throw Failure(label) }
    }
}

private struct Failure: LocalizedError {
    let errorDescription: String?
    init(_ description: String) { errorDescription = description }
}

@MainActor
private final class TestHostClock {
    var value = 100.0
}

@MainActor
private final class FakeMeetingCapture: MeetingCapture {
    let selectedApp: AppChoice? = AppChoice(pid: 123, name: "Brave", bundle: AppChoice.brave,
                                            bundleURL: nil, launchedAt: nil)
    private(set) var phase = CaptureModel.Phase.idle
    private(set) var notice: String?
    private(set) var callbacks: [(PCMChunk) -> Void] = []
    private(set) var gapCallbacks: [(CaptureGapEvent) -> Void] = []
    private(set) var mutedSources: Set<AudioSource> = []
    private(set) var starts = 0
    var failOpening = false
    var beforeStop: (() -> Void)?
    var canChoose: Bool { phase == .idle || phase == .stopped }

    func setMode(_ mode: InputMode) {}

    func canStart(_ mode: InputMode) -> Bool {
        canChoose && (!mode.requiresAppSelection || selectedApp?.supports(mode) == true)
    }

    func setMuted(_ muted: Bool, source: AudioSource) {
        if muted { mutedSources.insert(source) } else { mutedSources.remove(source) }
    }

    func startAudioOnly(diagnostic: Bool, microphoneOnly: Bool, preview: Bool, mutedSources: Set<AudioSource>,
                        speech: ((PCMChunk) -> Void)?, onGap: ((CaptureGapEvent) -> Void)?) async {
        self.mutedSources = mutedSources
        starts += 1
        phase = .starting
        await Task.yield()
        if failOpening {
            notice = "Synthetic capture failure"
            phase = .stopped
        } else {
            notice = nil
            if let speech { callbacks.append(speech) }
            if let onGap { gapCallbacks.append(onGap) }
            phase = .running
        }
    }

    func stop() async {
        beforeStop?()
        beforeStop = nil
        phase = .stopped
    }
}

private final class TestArchive: MeetingAudioArchive, @unchecked Sendable {
    private let lock = NSLock()
    private var samples: [PCMChunk] = []
    private var pauseCount = 0
    private var finishCount = 0

    var chunks: [PCMChunk] { lock.withLock { samples } }
    var pauses: Int { lock.withLock { pauseCount } }
    var finishes: Int { lock.withLock { finishCount } }

    func receive(_ chunk: PCMChunk) { lock.withLock { samples.append(chunk) } }
    func pause() async throws { lock.withLock { pauseCount += 1 } }
    func finish() async throws { lock.withLock { finishCount += 1 } }
}

private actor DeferredDraftTranslation {
    struct Request: Equatable {
        let text: String
        let target: String
    }

    private(set) var requests: [Request] = []
    private var pending: [Int: CheckedContinuation<String, Error>] = [:]

    func send(_ request: URLRequest) async throws -> (Data, URLResponse) {
        guard let body = request.httpBody,
              let json = try JSONSerialization.jsonObject(with: body) as? [String: Any],
              json["source"] as? String == "vi",
              let query = (json["q"] as? [String])?.first,
              let target = json["target"] as? String, let url = request.url else {
            throw Failure("Unexpected typed request")
        }
        let index = requests.count
        requests.append(Request(text: query, target: target))
        let text = try await withCheckedThrowingContinuation { pending[index] = $0 }
        let data = try JSONSerialization.data(withJSONObject: ["data": ["translations": [["translatedText": text]]]])
        return (data, HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!)
    }

    func finish(_ index: Int, text: String? = nil) {
        guard let continuation = pending.removeValue(forKey: index) else { return }
        if let text { continuation.resume(returning: text) }
        else { continuation.resume(throwing: URLError(.notConnectedToInternet)) }
    }

    func waitForRequests(_ count: Int) async throws {
        for _ in 0..<100 {
            if requests.count >= count { return }
            try await Task.sleep(for: .milliseconds(20))
        }
        throw Failure("Typed translation did not send")
    }
}

private actor FakeTranslation {
    private(set) var count = 0
    private(set) var attempts = 0
    private let pairs: [String: (source: MeetingLanguage, target: MeetingLanguage)]
    private let results: [Result<Int, URLError>]
    private let translatedText: String
    private let verifySavedIn: MeetingStore?
    private let headers: [String: String]?

    init(pairs: [String: (MeetingLanguage, MeetingLanguage)] = [:],
         results: [Result<Int, URLError>] = [], headers: [String: String]? = nil,
         translatedText: String = "Xin chào từ phép thử.", verifySavedIn: MeetingStore? = nil) {
        self.pairs = pairs
        self.results = results
        self.headers = headers
        self.verifySavedIn = verifySavedIn
        self.translatedText = translatedText
    }

    func send(_ request: URLRequest) async throws -> (Data, URLResponse) {
        attempts += 1
        guard let body = request.httpBody,
              let json = try JSONSerialization.jsonObject(with: body) as? [String: Any],
              Set(json.keys) == ["q", "source", "target", "format"],
              let queries = json["q"] as? [String], queries.count == 1,
              let pair = pairs[queries[0]],
              request.httpMethod == "POST",
              request.url?.absoluteString == "https://translation.googleapis.com/language/translate/v2",
              request.timeoutInterval == 15,
              request.value(forHTTPHeaderField: "Content-Type") == "application/json; charset=utf-8",
              ["synthetic-key-for-local-test", "repaired-synthetic-key-for-local-test"].contains(
                  request.value(forHTTPHeaderField: "x-goog-api-key") ?? ""),
              json["source"] as? String == pair.source.rawValue,
              json["target"] as? String == pair.target.rawValue, json["format"] as? String == "text" else {
            throw Failure("Unexpected Cloud Translation request")
        }
        if let verifySavedIn {
            let rows = try await verifySavedIn.loadAsync().meetings.flatMap(\.segments)
            guard rows.contains(where: {
                $0.text == queries[0] && $0.targetLanguage == pair.target && $0.translationState == .pending
            }) else { throw Failure("Final transport started before commit") }
        }
        let index = count
        count += 1
        let status = try results.indices.contains(index) ? results[index].get() : 200
        let response = HTTPURLResponse(url: request.url!, statusCode: status,
                                       httpVersion: nil, headerFields: headers)!
        let data = try JSONSerialization.data(withJSONObject: [
            "data": ["translations": [["translatedText": translatedText]]]
        ])
        return (data, response)
    }
}


@MainActor
private final class ManualTranslationClock {
    private var now = Duration.zero
    private var sleepers: [(Duration, CheckedContinuation<Void, Never>)] = []
    var deadlines: [Duration] { sleepers.map { $0.0 } }

    var value: TranslationClock {
        TranslationClock(now: { self.now }, wallNow: { Date(timeIntervalSince1970: 1_440_000_000) }, sleep: { deadline in
            if self.now < deadline {
                await withCheckedContinuation { self.sleepers.append((deadline, $0)) }
            }
            try Task.checkCancellation()
        })
    }

    func advance(to milliseconds: Int) {
        now = .milliseconds(milliseconds)
        let ready = sleepers.filter { $0.0 <= now }
        sleepers.removeAll { $0.0 <= now }
        for (_, continuation) in ready { continuation.resume() }
    }
}

private actor HeldTranslation {
    struct Request {
        let text: String
        let target: String
    }

    private(set) var requests: [Request] = []
    private var held: [Int: (URL, CheckedContinuation<(Data, URLResponse), Error>)] = [:]

    func send(_ request: URLRequest) async throws -> (Data, URLResponse) {
        guard let url = request.url, let body = request.httpBody,
              let json = try JSONSerialization.jsonObject(with: body) as? [String: Any],
              let text = (json["q"] as? [String])?.first, let target = json["target"] as? String else {
            throw Failure("Bad hybrid request payload")
        }
        return try await withCheckedThrowingContinuation { continuation in
            held[requests.count] = (url, continuation)
            requests.append(Request(text: text, target: target))
        }
    }

    func reply(_ index: Int, _ translation: String, result: Result<Int, URLError> = .success(200),
               headers: [String: String]? = nil) {
        guard let (url, continuation) = held.removeValue(forKey: index) else { return }
        continuation.resume(with: Result {
            let status = try result.get()
            let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: headers)!
            let body = try JSONSerialization.data(withJSONObject: [
                "data": ["translations": [["translatedText": translation]]]
            ])
            return (body, response)
        })
    }
}
