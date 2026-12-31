import AppKit
import Combine
import Foundation
import SwiftUI
import UniformTypeIdentifiers

// The reader returns mono PCM with timestamps in seconds from the start of the meeting.
typealias TranscriptArchiveReader = @Sendable (UUID, ASRBacklog) async throws -> [PCMChunk]

@MainActor
protocol MeetingCapture: AnyObject {
    var selectedApp: AppChoice? { get }
    var phase: CaptureModel.Phase { get }
    var notice: String? { get }

    func setMode(_ mode: InputMode)
    func canStart(_ mode: InputMode) -> Bool
    func startAudioOnly(diagnostic: Bool, microphoneOnly: Bool, preview: Bool, mutedSources: Set<AudioSource>,
                        speech: ((PCMChunk) -> Void)?, onGap: ((CaptureGapEvent) -> Void)?) async
    func setMuted(_ muted: Bool, source: AudioSource)
    func stop() async
}

extension CaptureModel: MeetingCapture {}

@MainActor
final class MeetingModel: ObservableObject {
    enum Phase {
        case idle, preparing, recording, paused, saving
    }

    typealias ArchiveFactory = (Meeting, @escaping @Sendable (String) -> Void) async throws -> any MeetingAudioArchive

    @Published var language = MeetingLanguageMode.automatic
    @Published var mode = InputMode.application
    @Published private(set) var microphoneLanguage = MeetingLanguageMode.automatic
    @Published private(set) var outputs: [MeetingLanguage] = []
    func sourceLanguage(_ source: AudioSource) -> MeetingLanguageMode {
        source == .microphone ? microphoneLanguage : language
    }

    func selectLanguage(_ value: MeetingLanguageMode, on source: AudioSource) {
        guard !isBusy, value != sourceLanguage(source) else { return }
        if source == .microphone { microphoneLanguage = value } else { language = value }
        defaults.set(value.rawValue, forKey: "asrLanguage.\(source.rawValue)")
        runner?.selectLanguage(value.fixedLanguage, on: source)
        if previews.contains(where: { $0.source == source }) {
            previews.removeAll { $0.source == source }
            refreshPreviewTranslations()
        }
    }

    func selectOutputs(_ value: [MeetingLanguage]) {
        if let runner, let id = activeMeeting { collect(runner, meetingID: id) }
        outputs = value
        refreshPreviewTranslations()
    }
    @Published var selectedMeeting: UUID? {
        didSet {
            if let oldValue, oldValue != selectedMeeting { playback.invalidate(meetingID: oldValue) }
        }
    }
    @Published private(set) var provider: TranslationProvider = .off
    @Published private(set) var hyMTInstalled: Bool
    @Published private(set) var hyMTDownload: Task<Void, Never>?
    @Published private(set) var hyMTDownloadError: String?
    @Published var autoScroll = true
    @Published var denoiseMicrophone = true {
        didSet {
            defaults.set(denoiseMicrophone, forKey: "denoiseMicrophone")
            audioInput?.setDenoising(denoiseMicrophone)
        }
    }

    var translationEnabled: Bool { provider != .off }

    func selectProvider(_ value: TranslationProvider) {
        guard !isShuttingDown, value != .hyMT || hyMTInstalled else { return }
        defaults.set(value.rawValue, forKey: "translationProvider")
        changeProvider(value)
    }

    func downloadHYMT(using download: @escaping @Sendable () async throws -> Void = { try await HYModel.download() }) {
        guard !isShuttingDown, !hyMTInstalled, hyMTDownload == nil else { return }
        let previous = provider
        hyMTDownloadError = nil
        hyMTDownload = Task { [weak self] in
            defer { self?.hyMTDownload = nil }
            do {
                try Task.checkCancellation()
                try await download()
                guard let self else { return }
                hyMTInstalled = true
                if !Task.isCancelled, provider == previous { selectProvider(.hyMT) }
            } catch {
                if !Task.isCancelled { self?.hyMTDownloadError = error.localizedDescription }
            }
        }
    }

    private func changeProvider(_ value: TranslationProvider) {
        guard value != provider else { return }
        cancelDraftRequest()
        draft.needsTarget = false
        invalidateTranslations()
        if provider == .hyMT { HYTranslation.shared.stop() }
        provider = value
        if translationEnabled { refreshPreviewTranslations() }
    }

    private func configuration() throws -> TranslationConfiguration {
        switch provider {
        case .hyMT: return .hyMT
        case .free: return .free
        case .cloud: return try TranslationConfiguration.read(configPath)
        case .off: throw CancellationError()
        }
    }

    func translateSample() async throws -> String {
        let current = provider
        let text = try await translator.translate("Can we start the meeting?", from: .english,
                                                  to: .vietnamese, using: configuration())
        guard current == provider, !isShuttingDown else { throw CancellationError() }
        return text
    }

    @Published private(set) var configPath: String?
    @Published private(set) var meetings: [Meeting] = []
    @Published private(set) var phase = Phase.idle {
        didSet { if phase != .recording { speakingSources = [] } }
    }
    @Published private(set) var speakingSources: Set<AudioSource> = []
    @Published private(set) var mutedSources: Set<AudioSource> = []

    var allSourcesMuted: Bool {
        mutedSources.contains(.microphone) && (!mode.needsAppAudio || mutedSources.contains(.desktop))
    }
    @Published private(set) var isBusy = false {
        didSet { updatePlaybackLock() }
    }
    @Published private(set) var isLoadingHistory = true
    @Published private(set) var isShuttingDown = false
    @Published private(set) var isRetryingSave = false
    @Published private(set) var saveFailure: String?
    @Published private(set) var notice: String?
    @Published private(set) var activeMeeting: UUID? {
        didSet { updatePlaybackLock() }
    }
    @Published private(set) var previews: [LiveUtterance] = []
    @Published private(set) var previewTranslations: [UUID: PreviewTranslation] = [:]
    @Published private(set) var transcriptionBacklog: [UUID: [ASRBacklog]] = [:]
    @Published private(set) var replyOverride: MeetingLanguage?
    @Published private(set) var automaticReplyTarget: MeetingLanguage?
    @Published private var pendingContextStart: Double?

    @Published var draft = ReplyDraft() {
        didSet {
            if draft.revision != oldValue.revision { cancelDraftRequest() }
        }
    }
    @Published private(set) var isTranslatingDraft = false
    let playback: MeetingPlayback
    @Published private var deletions: [UUID: HistoryDeletion] = [:]
    private var draftTask: Task<Void, Never>?
    private var draftRequestID: UUID?

    private struct HistoryDeletion {
        let token = UUID()
        let mark: Task<Void, Error>
        let completion: Task<Void, Never>
    }

    private let store: MeetingStore
    private let translator: CloudTranslator
    private let defaults: UserDefaults
    let modelDirectory: URL?
    @Published var showingSpeechModels = false
    @Published private(set) var enabledSpeech: [MeetingLanguage] = []
    enum VietnameseASR: String, CaseIterable {
        case automatic = "Auto"
        case tiny = "TinyASR"
        case gipformer = "Gipformer"
    }

    @Published private(set) var vietnameseASR: VietnameseASR = .automatic
    @Published private(set) var gipformerInstalled = false

    var automaticVietnameseASR: VietnameseASR { gipformerInstalled ? .gipformer : .tiny }

    var preferredVietnameseASR: VietnameseASR {
        vietnameseASR == .automatic ? automaticVietnameseASR : vietnameseASR
    }

    func selectVietnameseASR(_ choice: VietnameseASR) {
        guard phase == .idle, !isBusy, activeMeeting == nil,
              choice != .gipformer || gipformerInstalled else { return }
        vietnameseASR = choice
        defaults.set(choice.rawValue, forKey: "asrModel.vi")
    }

    private func selectedGipformer() -> Gipformer? {
        vietnameseASR == .tiny ? nil : Gipformer.bundled()
    }

    func refreshSpeech() {
        guard let modelDirectory else { return }
        gipformerInstalled = Gipformer.bundled() != nil
        if vietnameseASR == .gipformer && !gipformerInstalled {
            vietnameseASR = .automatic
        }
        enabledSpeech = SpeechCatalog.shared.active(in: modelDirectory)
        for source in AudioSource.allCases {
            if let lang = sourceLanguage(source).fixedLanguage, !enabledSpeech.contains(lang) {
                if source == .microphone { microphoneLanguage = .automatic } else { language = .automatic }
            }
        }
    }

    private let now: () -> Double
    private let sleepNotifications: NotificationCenter
    private let makeArchive: ArchiveFactory?
    private var clock: SessionClock?
    private var sessionCapture: (any MeetingCapture)?
    private var captureIsOpen = false
    private var audioInput: SessionAudioInput?
    private var archive: (any MeetingAudioArchive)?
    private var sleepObserver: AnyCancellable?
    private var preparingID: UUID?
    private var sleepRequested = false
    private var sessionFailure: String?
    private var gapEpoch: UUID?
    private var gapTracker: SourceGapTracker?
    private var gapCutoff: Double?
    private let archiveReader: TranscriptArchiveReader
    private let archiveModels: @Sendable () async throws -> TranscriptModels
    private let translationClock: TranslationClock
    private var runner: TranscriptRunner?
    private var collectTask: Task<Void, Never>?
    private var previewRevisions: [UUID: Int] = [:]
    private var finalizedPreviewResults: [UUID: PreviewTranslation] = [:]
    private var firstReplyTarget: MeetingLanguage?

    private var rejectedConfiguration: (key: String, problem: TranslationProblem)?
    private var preparingFinals: [UUID: TranslationKey] = [:]
    private var backfillsInProgress: [UUID: Set<ASRBacklog>] = [:]
    private var archiveEdits: [UUID: Set<UUID>] = [:]
    private var historyTask: Task<Void, Never>?
    private var writeTail: Task<Void, Never>?
    private var failedSegments: [UUID: Set<UUID>] = [:]
    private var failedClosures = Set<UUID>()
    private var isBeginning = false
    private var isClosing = false

    private lazy var translationQueue = TranslationQueue(clock: translationClock, send: { [weak self, translator] input in
        try Task.checkCancellation()
        guard let self, translationEnabled, !isShuttingDown else { throw CancellationError() }
        let config = try configuration()
        if let rejectedConfiguration, rejectedConfiguration.key == config.apiKey {
            throw rejectedConfiguration.problem
        }
        do {
            let primary = try await translator.translate(input.text, from: input.source, to: input.target, using: config)
            guard !input.extra.isEmpty else { return primary }
            var lines = ["\(input.target.rawValue.uppercased())  \(primary)"]
            for language in input.extra {
                try Task.checkCancellation()
                guard translationEnabled, !isShuttingDown else { throw CancellationError() }
                let text = try await translator.translate(input.text, from: input.source, to: language, using: config)
                lines.append("\(language.rawValue.uppercased())  \(text)")
            }
            return lines.joined(separator: "\n")
        } catch let problem as TranslationProblem {
            try Task.checkCancellation()
            switch problem {
            case .http(400, _), .http(401, _), .http(403, _):
                if let key = config.apiKey { rejectedConfiguration = (key, problem) }
            default:
                break
            }
            throw problem
        }
    }, complete: { [weak self] key, input, result in
        guard let self else { return }
        if deletions[key.meeting] == nil {
            applyTranslation(key, input: input, result: result)
        } else {
            Task {
                if await self.translationCanWrite(meetingID: key.meeting) {
                    self.applyTranslation(key, input: input, result: result)
                }
            }
        }
    })

    init(store: MeetingStore = .local(), translator: CloudTranslator = .init(),
         defaults: UserDefaults = .standard, arguments: [String] = ProcessInfo.processInfo.arguments,
         initialProvider: TranslationProvider = .off,
         hyMTInstalled: Bool = HYModel.installed,
         playbackAudio: (any MeetingPlaybackRendering)? = nil,
         modelDirectory: URL? = SpeechCatalog.directory,
         now: @escaping () -> Double = AudioHostClock.now,
         sleepNotifications: NotificationCenter = NSWorkspace.shared.notificationCenter,
         makeArchive: ArchiveFactory? = nil,
         translationClock: TranslationClock = .continuous(),
         archiveReader: TranscriptArchiveReader? = nil,
         archiveModels: @escaping @Sendable () async throws -> TranscriptModels = { try await MeetingModel.loadTranscriptModels() }) {
        self.hyMTInstalled = hyMTInstalled
        provider = initialProvider == .hyMT && !hyMTInstalled ? .off : initialProvider
        self.store = store
        playback = MeetingPlayback(store: store, audio: playbackAudio)
        self.translator = translator
        self.defaults = defaults
        vietnameseASR = defaults.string(forKey: "asrModel.vi").flatMap(VietnameseASR.init(rawValue:)) ?? .automatic
        language = defaults.string(forKey: "asrLanguage.desktop").flatMap(MeetingLanguageMode.init(rawValue:)) ?? .automatic
        microphoneLanguage = defaults.string(forKey: "asrLanguage.microphone").flatMap(MeetingLanguageMode.init(rawValue:)) ?? .automatic
        denoiseMicrophone = defaults.object(forKey: "denoiseMicrophone") as? Bool ?? true
        self.modelDirectory = modelDirectory
        self.now = now
        self.sleepNotifications = sleepNotifications
        self.makeArchive = makeArchive
        self.translationClock = translationClock
        self.archiveReader = archiveReader ?? { try await TranscriptArchive.read(store: store, meetingID: $0, range: $1) }
        self.archiveModels = archiveModels
        if let index = arguments.firstIndex(of: "--meeting-language"), arguments.indices.contains(index + 1),
           let requested = MeetingLanguageMode(rawValue: arguments[index + 1]) { language = requested }
        if let index = arguments.firstIndex(of: "--meeting-mode"), arguments.indices.contains(index + 1),
           let requested = InputMode(rawValue: arguments[index + 1]) { mode = requested }
        configPath = defaults.string(forKey: "translationConfigurationPath")
        refreshSpeech()
    }

    func loadHistory() async {
        if historyTask == nil {
            historyTask = Task { [weak self, store] in
                defer { self?.isLoadingHistory = false }
                do {
                    let history = try await store.loadAsync()
                    guard let self else { return }
                    meetings = history.meetings
                    selectedMeeting = meetings.first?.id
                    var issues = history.recoveryIssues
                    if history.invalidCount > 0 {
                        issues.insert(ui("Could not read \(history.invalidCount) history files.", "Không đọc được \(history.invalidCount) tệp trong lịch sử."), at: 0)
                    }
                    if !issues.isEmpty { notice = issues.joined(separator: "\n") }
                } catch {
                    self?.notice = ui("Cannot open history. \(error.localizedDescription)", "Không mở được lịch sử. \(error.localizedDescription)")
                }
            }
        }
        await historyTask?.value
    }

    var showing: Meeting? { meetings.first { $0.id == selectedMeeting } }
    var elapsedMilliseconds: Int64 { clock?.milliseconds(at: now()) ?? 0 }
    var elapsedSeconds: TimeInterval { Double(elapsedMilliseconds) / 1_000 }

    var liveMeeting: Meeting? { meetings.first { $0.id == activeMeeting } }

    var recognitionMode: MeetingLanguageMode { mode == .room ? microphoneLanguage : language }

    var isPlaybackLocked: Bool { isShuttingDown || isBusy || activeMeeting != nil }

    private func updatePlaybackLock() {
        playback.setCaptureBlocked(isPlaybackLocked)
    }

    var needsFirstReplyTarget: Bool {
        showing.map { needsFirstReplyTarget(in: $0) } ?? false
    }

    func needsFirstReplyTarget(in meeting: Meeting) -> Bool {
        if meeting.segments.contains(where: {
            meeting.language(of: $0) == .vietnamese && $0.targetLanguage == nil
                && !waitsForReplyContext($0, in: meeting)
        }) { return true }
        guard outputs.isEmpty, meeting.id == activeMeeting, !previews.isEmpty else { return false }
        let context = replyContext(in: meeting)
        return previews.contains {
            !$0.languageIsUncertain && $0.language == .vietnamese && !$0.preview.isEmpty
                && target(for: .vietnamese, at: $0.start, override: replyOverride, context: context, in: meeting) == nil
        }
    }

    func waitsForReplyContext(_ segment: Segment, in meeting: Meeting) -> Bool {
        meeting.id == activeMeeting && (pendingContextStart ?? .infinity) <= segment.start
    }

    func start(capture: any MeetingCapture) async {
        guard phase == .idle, !isBusy, !isBeginning, !isShuttingDown, activeMeeting == nil else { return }
        refreshSpeech()
        guard !enabledSpeech.isEmpty else { showingSpeechModels = true; return }
        let mode = self.mode
        capture.setMode(mode)
        guard capture.canStart(mode) else { return }
        phase = .preparing
        isBusy = true
        notice = nil
        let id = UUID()
        preparingID = id
        observeSleep(meetingID: id)
        defer { isBusy = false }
        var persisted = false
        do {
            await playback.waitUntilStopped()
            guard let modelDirectory else {
                throw CaptureIssue(ui("TinyASR model not found in the app.", "Không tìm thấy model TinyASR trong app."))
            }
            let language = recognitionMode
            await loadHistory()
            try checkPreparation()
            let models = try await Task.detached(priority: .userInitiated) {
                try TranscriptModels(mode: .automatic, directory: modelDirectory)
            }.value
            try checkPreparation()
            let meeting = Meeting(id: id, startedAt: Date(), language: language, mode: mode,
                                  appBundle: mode.requiresAppSelection ? capture.selectedApp?.bundle : nil,
                                  state: .recording)
            try await enqueueWrite { [store] in try await store.saveAsync(meeting) }.value
            persisted = true
            let archive = try await makeArchive?(meeting) { [weak self] message in
                Task { @MainActor in self?.failSession(message, meetingID: id) }
            }
            self.archive = archive
            try checkPreparation()
            let runner = TranscriptRunner(models: models, origin: 0,
                                          fixedDesktopLanguage: mode == .room ? nil : meeting.language.fixedLanguage,
                                          fixedMicrophoneLanguage: microphoneLanguage.fixedLanguage,
                                          gipformer: selectedGipformer())
            let audioInput = SessionAudioInput(denoise: denoiseMicrophone) { chunk in
                archive?.receive(chunk)
                runner.receive(chunk)
            }
            self.runner = runner
            self.audioInput = audioInput
            sessionCapture = capture
            let epoch = try await openCapture(capture, input: audioInput, mode: mode)
            try checkPreparation()
            let time = now()
            let clock = SessionClock(origin: time)
            self.clock = clock
            publish(meeting)
            preparingID = nil
            openEpoch(epoch, at: time, clock: clock, input: audioInput, meetingID: id)
            phase = .recording
            startCollecting(runner, meetingID: id)
        } catch {
            var problems = [error.localizedDescription]
            await shutCapture()
            if let archive {
                do { try await archive.finish() }
                catch { problems.append(error.localizedDescription) }
            }
            if persisted {
                do { try await enqueueWrite { [store] in try await store.deleteAsync(id) }.value }
                catch { problems.append(error.localizedDescription) }
            }
            resetSession()
            notice = problems.joined(separator: "\n")
        }
    }

    func toggleSource(_ source: AudioSource) {
        guard phase == .recording || phase == .paused, !isBusy, !isShuttingDown,
              let sessionCapture, let audioInput, let runner, let id = activeMeeting,
              source == .microphone || mode.needsAppAudio else { return }
        let mute = !mutedSources.contains(source)
        if mute { mutedSources.insert(source) } else { mutedSources.remove(source) }
        guard phase == .recording else { return }

        // Change admission before closing or reopening the device. The other lane keeps its clock.
        audioInput.setMuted(mute, source: source, at: now())
        if mute {
            runner.finishSource(source)
            collect(runner, meetingID: id)
        }
        sessionCapture.setMuted(mute, source: source)
    }

    func pause() async {
        guard phase == .recording, !isBusy, let runner, let id = activeMeeting else { return }
        isBusy = true
        freezeTimeline()
        phase = .paused
        await shutCapture()
        async let archivePaused: Void? = archive?.pause()
        await runner.flush()
        collect(runner, meetingID: id)
        do { _ = try await archivePaused }
        catch { if sessionFailure == nil { sessionFailure = error.localizedDescription } }
        if sessionFailure == nil { await saveCaptureState(.paused, meetingID: id) }
        isBusy = false
        if sessionFailure != nil { await stop() }
    }

    func resume() async {
        guard phase == .paused, !isBusy, let runner, let id = activeMeeting,
              let sessionCapture, let audioInput, var clock,
              let meeting = meetings.first(where: { $0.id == id }) else { return }
        phase = .preparing
        isBusy = true
        sleepRequested = false
        notice = nil
        do {
            await writeTail?.value
            try checkPreparation()
            let epoch = try await openCapture(sessionCapture, input: audioInput, mode: meeting.mode)
            try checkPreparation()
            await saveCaptureState(.recording, meetingID: id)
            try checkPreparation()
            let time = now()
            clock.resume(at: time)
            self.clock = clock
            openEpoch(epoch, at: time, clock: clock, input: audioInput, meetingID: id)
            phase = .recording
            startCollecting(runner, meetingID: id)
        } catch {
            await shutCapture()
            notice = error.localizedDescription
            phase = .paused
            if sessionFailure == nil, meetings.first(where: { $0.id == id })?.state == .recording {
                await saveCaptureState(.paused, meetingID: id)
            }
        }
        isBusy = false
        if sessionFailure != nil { await stop() }
    }

    func stop(capture _: (any MeetingCapture)? = nil) async {
        guard phase == .recording || phase == .paused, !isBusy, let runner, let id = activeMeeting else { return }
        isBusy = true
        freezeTimeline()
        phase = .saving
        clearDraft()
        await shutCapture()
        async let archiveFinished: Void? = archive?.finish()
        await runner.finish()
        collect(runner, meetingID: id)
        do { _ = try await archiveFinished }
        catch { if sessionFailure == nil { sessionFailure = error.localizedDescription } }
        await writeTail?.value
        let isEmpty = audioInput?.receivedAudio == false
            && meetings.first(where: { $0.id == id })?.segments.isEmpty == true
        if sessionFailure == nil || !isEmpty {
            do { try await close(id) }
            catch {
                let saveError = ui("Cannot save meeting. \(error.localizedDescription)", "Không lưu được cuộc họp. \(error.localizedDescription)")
                sessionFailure = [sessionFailure, saveError].compactMap { $0 }.joined(separator: "\n")
            }
        }
        if let failure = sessionFailure, isEmpty {
            do {
                try await enqueueWrite { [store] in try await store.deleteAsync(id) }.value
                meetings.removeAll { $0.id == id }
                failedClosures.remove(id)
                failedSegments[id] = nil
                if selectedMeeting == id { selectedMeeting = meetings.first?.id }
            } catch {
                sessionFailure = failure + "\n" + error.localizedDescription
            }
        }
        if let sessionFailure { notice = sessionFailure }
        resetSession()
        isBusy = false
    }

    private func openCapture(_ capture: any MeetingCapture, input: SessionAudioInput,
                             mode: InputMode) async throws -> UUID {
        capture.setMode(mode)
        guard mutedSources.contains(.desktop) || capture.canStart(mode) else {
            throw CaptureIssue(ui("Select an available audio source and try again.", "Chọn nguồn thu âm đang khả dụng rồi thử lại."))
        }
        let epoch = UUID()
        await capture.startAudioOnly(diagnostic: false, microphoneOnly: !mode.needsAppAudio, preview: false,
                                     mutedSources: mutedSources,
                                     speech: { chunk in input.receive(chunk, epochID: epoch) },
                                     onGap: { [weak self] event in self?.receiveGap(event, epoch: epoch) })
        guard capture.phase == .running else {
            throw CaptureIssue(capture.notice ?? ui("Cannot open audio source.", "Không mở được nguồn thu âm."))
        }
        captureIsOpen = true
        return epoch
    }

    private func checkPreparation() throws {
        try Task.checkCancellation()
        if isShuttingDown { throw CancellationError() }
        if sleepRequested { throw CaptureIssue(ui("Your Mac is going to sleep. Try again when it wakes.", "Máy sắp ngủ. Hãy thử lại sau khi máy thức.")) }
        if let sessionFailure { throw CaptureIssue(sessionFailure) }
    }

    private func observeSleep(meetingID: UUID) {
        sleepObserver = sleepNotifications.publisher(for: NSWorkspace.willSleepNotification)
            .sink { [weak self] _ in
                Task { @MainActor in
                    guard let self, self.activeMeeting == meetingID || self.preparingID == meetingID else { return }
                    if self.phase == .preparing { self.sleepRequested = true }
                    if self.phase == .recording { await self.pause() }
                }
            }
    }

    private func failSession(_ message: String, meetingID: UUID) {
        guard sessionFailure == nil,
              meetingID == activeMeeting || meetingID == preparingID else { return }
        sessionFailure = message
        scheduleStop(meetingID: meetingID)
    }

    private func scheduleStop(meetingID: UUID) {
        Task { [weak self] in
            guard let self, self.activeMeeting == meetingID else { return }
            await self.stop()
        }
    }

    private func startCollecting(_ runner: TranscriptRunner, meetingID: UUID) {
        collectTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(250))
                guard let self, !Task.isCancelled, self.activeMeeting == meetingID,
                      self.phase == .recording, let clock = self.clock else { return }
                runner.finalizeInactive(at: clock.seconds(at: self.now()))
                self.collect(runner, meetingID: meetingID)
                if self.sessionCapture?.phase == .stopped {
                    self.failSession(self.sessionCapture?.notice ?? ui("Audio capture stopped.", "Nguồn thu âm đã dừng."), meetingID: meetingID)
                    return
                }
            }
        }
    }

    private func freezeTimeline() {
        if gapEpoch != nil, let boundary = audioInput?.freeze(at: now()) {
            gapCutoff = boundary
            clock?.pause(at: boundary)
        }
        collectTask?.cancel()
        collectTask = nil
    }

    private func shutCapture() async {
        defer {
            if let gapCutoff { gapTracker?.finish(at: gapCutoff) }
            gapTracker = nil
            gapEpoch = nil
            gapCutoff = nil
            audioInput?.close()
        }
        guard captureIsOpen else { return }
        captureIsOpen = false
        await sessionCapture?.stop()
    }

    private func openEpoch(_ epoch: UUID, at time: Double, clock: SessionClock,
                           input: SessionAudioInput, meetingID: UUID) {
        gapEpoch = epoch
        gapTracker = SourceGapTracker(milliseconds: { [weak self] hostTime in
            // Idle and teardown timestamps can extend outside the admitted epoch.
            clock.milliseconds(at: min(max(time, hostTime), self?.gapCutoff ?? .infinity))
        }, write: { [weak self] gap in self?.persistGap(gap, meetingID: meetingID) })
        input.open(id: epoch, at: time, clock: clock, mutedSources: mutedSources)
    }

    private func receiveGap(_ event: CaptureGapEvent, epoch: UUID) {
        guard gapEpoch == epoch else { return }
        switch event {
        case .began(let source, let time, _):
            guard time.isFinite else { return }
            if source == .microphone { audioInput?.resetMicrophone() }
            runner?.finishSource(source)
        case .ended(_, let time):
            guard time.isFinite else { return }
        }
        gapTracker?.receive(event)
    }

    private func persistGap(_ gap: SourceGap, meetingID: UUID) {
        let row = AudioGapRecord(meetingID: meetingID, source: gap.source, startMS: gap.startMS,
                                 endMS: gap.endMS, reason: gap.reason.rawValue)
        enqueueWrite { [self] in
            do { try await store.saveGapAsync(row) }
            catch { failSession(ui("Cannot save audio gap. \(error.localizedDescription)", "Không lưu được khoảng mất âm. \(error.localizedDescription)"), meetingID: meetingID) }
        }
    }

    private func saveCaptureState(_ state: MeetingState, meetingID: UUID) async {
        guard let index = meetings.firstIndex(where: { $0.id == meetingID }) else { return }
        meetings[index].state = state
        meetings[index].durationMS = elapsedMilliseconds
        let snapshot = meetings[index]
        do {
            try await enqueueWrite { [store] in try await store.saveSessionStateAsync(snapshot) }.value
        } catch {
            failSession(ui("Cannot save meeting state. \(error.localizedDescription)", "Không lưu được trạng thái cuộc họp. \(error.localizedDescription)"), meetingID: meetingID)
        }
    }

    private func resetSession() {
        sleepObserver = nil
        preparingID = nil
        sleepRequested = false
        sessionFailure = nil
        sessionCapture = nil
        audioInput = nil
        mutedSources = []
        archive = nil
        runner = nil
        clock = nil
        activeMeeting = nil
        phase = .idle
    }

    func begin(_ meeting: Meeting) async throws {
        guard phase == .idle, activeMeeting == nil, !isBeginning else { return }
        isBeginning = true
        defer { isBeginning = false }
        await loadHistory()
        guard !isShuttingDown else { throw CancellationError() }
        try await enqueueWrite { [store] in try await store.saveAsync(meeting) }.value
        publish(meeting)
        phase = .recording
    }

    private func publish(_ meeting: Meeting) {
        clearDraft()
        replyOverride = nil
        automaticReplyTarget = nil
        firstReplyTarget = nil
        pendingContextStart = nil
        previews = []
        meetings.insert(meeting, at: 0)
        selectedMeeting = meeting.id
        activeMeeting = meeting.id
    }

    nonisolated static func loadTranscriptModels() async throws -> TranscriptModels {
        let directory = SpeechCatalog.directory
        return try await Task.detached(priority: .userInitiated) {
            try TranscriptModels(mode: .automatic, directory: directory)
        }.value
    }

    func setReplyOverride(_ target: MeetingLanguage?) {
        guard target != .vietnamese, let id = activeMeeting else { return }
        // Collect committed rows under the previous selection before applying
        // the new lock to recognition results from open and future turns.
        if let runner { collect(runner, meetingID: id) }
        replyOverride = target
        refreshPreviewTranslations()
    }

    func chooseFirstReplyTarget(_ target: MeetingLanguage, meetingID: UUID? = nil) {
        guard !isShuttingDown, target != .vietnamese, let id = meetingID ?? selectedMeeting, deletions[id] == nil else { return }
        if id == activeMeeting, let runner { collect(runner, meetingID: id) }
        guard let index = meetings.firstIndex(where: { $0.id == id }),
              needsFirstReplyTarget(in: meetings[index]) else { return }
        var meeting = meetings[index]
        if id == activeMeeting { firstReplyTarget = target }
        let waiting = meeting.segments.indices.filter {
            let segment = meeting.segments[$0]
            return meeting.language(of: segment) == .vietnamese && segment.targetLanguage == nil
                && !waitsForReplyContext(segment, in: meeting)
                && archiveEdits[id]?.contains(segment.id) != true
        }
        for row in waiting {
            meeting.segments[row].targetLanguage = target
            meeting.segments[row].revision += 1
        }
        if id == activeMeeting && automaticReplyTarget == nil { automaticReplyTarget = target }
        meetings[index] = meeting
        persistAndTranslate(waiting, meetingIndex: index)
        refreshPreviewTranslations()
    }

    func canRetryTranslation(_ segment: Segment, in meeting: Meeting) -> Bool {
        guard deletions[meeting.id] == nil, archiveEdits[meeting.id]?.contains(segment.id) != true,
              segment.translation == nil, let source = meeting.language(of: segment),
              let target = meeting.translationTarget(of: segment),
              !segment.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return false }
        return source != target
    }

    func retryTranslation(meeting id: UUID, segment: UUID? = nil) {
        guard translationEnabled, !isShuttingDown, let index = meetings.firstIndex(where: { $0.id == id }) else { return }
        let meeting = meetings[index]
        let rows = meeting.segments.indices.filter {
            let row = meeting.segments[$0]
            return (segment == nil || row.id == segment) && canRetryTranslation(row, in: meeting)
                && preparingFinals[row.id] == nil
                && !translationQueue.containsFinal(meeting: id, segment: row.id, revision: row.revision)
        }
        persistAndTranslate(rows, meetingIndex: index)
    }

    func close(_ id: UUID) async throws {
        guard !isClosing, id == activeMeeting, let index = meetings.firstIndex(where: { $0.id == id }) else { return }
        isClosing = true
        clearDraft()
        defer {
            activeMeeting = nil
            pendingContextStart = nil
            isClosing = false
            if phase != .saving { phase = .idle }
        }
        previews = []
        invalidateTranslations(meeting: id, isFinal: false)
        meetings[index].endedAt = Date()
        if clock != nil { meetings[index].durationMS = elapsedMilliseconds }
        meetings[index].state = sessionFailure == nil ? .completed : .interrupted
        try await saveClosed(id).value
    }

    private func collect(_ runner: TranscriptRunner, meetingID: UUID) {
        if phase == .recording, activeMeeting == meetingID, let clock {
            let time = clock.seconds(at: now())
            let sources = Set(AudioSource.allCases.filter { runner.isSpeaking($0, at: time) })
            if sources != speakingSources { speakingSources = sources }
        }
        ingest(runner.drain(), meetingID: meetingID)
    }

    func ingest(_ batch: TranscriptBatch, meetingID: UUID) {
        guard !isClosing, meetingID == activeMeeting,
              let index = meetings.firstIndex(where: { $0.id == meetingID }) else { return }
        if let issue = batch.issue { notice = issue }
        if !batch.backlog.isEmpty {
            transcriptionBacklog[meetingID, default: []].append(contentsOf: batch.backlog)
        }
        var meeting = meetings[index]
        var known: Set<UUID> = batch.segments.isEmpty && batch.previews.isEmpty ? [] : Set(meeting.segments.map(\.id))
        let finals = batch.segments.filter { known.insert($0.id).inserted }
        let newIDs = Set(finals.map(\.id))
        for final in finals {
            let id = final.id
            if let result = previewTranslations[id], result.key.meeting == meetingID, result.displayText != nil,
               final.text.hasPrefix(result.input.text) {
                finalizedPreviewResults[id] = result
            }
            previewRevisions.removeValue(forKey: id)
            previewTranslations.removeValue(forKey: id)
            translationQueue.cancel(meeting: meetingID, segment: id, isFinal: false)
        }
        let open = batch.previews.filter { !known.contains($0.id) }
        if previews != open { previews = open }
        defer { refreshPreviewTranslations() }
        let pendingStart = batch.pendingStarts[contextSource(in: meeting)]
        let pendingChanged = pendingContextStart != pendingStart
        if pendingChanged { pendingContextStart = pendingStart }
        guard pendingChanged || !finals.isEmpty else { return }

        meeting.segments.append(contentsOf: finals)
        sortSegments(&meeting)
        let resolved = resolveTargets(in: &meeting, newlyRecognized: newIDs)
        guard !resolved.isEmpty || !finals.isEmpty else { return }
        let changedIDs = newIDs.union(resolved)
        meetings[index] = meeting
        persistAndTranslate(meeting.segments.indices.filter { changedIDs.contains(meeting.segments[$0].id) },
                            meetingIndex: index)
    }

    @discardableResult
    func correctTranscript(meeting id: UUID, segment segmentID: UUID, language: MeetingLanguage) async throws -> Segment {
        guard let meeting = meetings.first(where: { $0.id == id }),
              let original = meeting.segments.first(where: { $0.id == segmentID }),
              original.revision < Int.max else {
            throw CaptureIssue(ui("Cannot find this section to transcribe again.", "Không tìm thấy đoạn cần chép lại."))
        }
        let range = ASRBacklog(source: original.source, start: original.start, end: original.end)
        let (engine, chunks) = try await archivedAudio(for: meeting, range: range)
        var corrected = try await engine.correct(original, from: chunks, language: language)
        try Task.checkCancellation()
        guard let index = meetings.firstIndex(where: { $0.id == id }),
              let row = meetings[index].segments.firstIndex(where: { $0.id == segmentID }),
              meetings[index].segments[row].revision == original.revision else {
            throw CaptureIssue(ui("This line changed during transcription.", "Đoạn nói đã thay đổi trong khi chép lại."))
        }
        corrected.revision = original.revision + 1
        var updated = meetings[index]
        if let selected = updated.segments[row].outputs {
            corrected.selectOutputs(selected)
        } else if language == updated.language(of: updated.segments[row]) {
            corrected.targetLanguage = updated.segments[row].targetLanguage
        } else if language != .vietnamese {
            corrected.targetLanguage = .vietnamese
        }
        updated.segments[row] = corrected
        try await saveArchiveEdit(meetingID: id, replacement: [corrected], removing: [], expected: [original])
        guard let row = meetings.first(where: { $0.id == id })?.segments.first(where: { $0.id == segmentID })
        else { throw CaptureIssue(ui("Retranscribed line not found.", "Không tìm thấy đoạn đã chép lại.")) }
        return row
    }

    @discardableResult
    func backfillTranscription(meeting id: UUID, range: ASRBacklog, using context: ASRBacklog? = nil) async throws -> [Segment] {
        guard let meeting = meetings.first(where: { $0.id == id }),
              transcriptionBacklog[id]?.contains(range) == true,
              backfillsInProgress[id, default: []].insert(range).inserted else { return [] }
        defer {
            backfillsInProgress[id]?.remove(range)
            if backfillsInProgress[id]?.isEmpty == true { backfillsInProgress[id] = nil }
        }
        var window = context ?? range
        window.recognitionMode = range.recognitionMode
        guard window.source == range.source, window.start <= range.start, window.end >= range.end else {
            throw CaptureIssue(ui("Include the entire missed audio range from the same source.", "Khoảng chép bù phải bao gồm toàn bộ phần âm thanh bị bỏ qua của đúng nguồn."))
        }
        let (engine, chunks) = try await archivedAudio(for: meeting, range: window)
        let recovered = try await engine.retranscribe(chunks, in: window).segments
        try Task.checkCancellation()
        if recovered.isEmpty && window.end - window.start < 0.5 {
            throw CaptureIssue(ui("Include adjacent audio to transcribe this short section.", "Cần thêm âm thanh liền kề để chép bù đoạn ngắn."))
        }
        guard let index = meetings.firstIndex(where: { $0.id == id }),
              transcriptionBacklog[id]?.contains(range) == true else { return [] }
        if !recovered.isEmpty {
            let overlap = meetings[index].segments.filter { segment in
                segment.source == range.source &&
                    recovered.contains { $0.start < segment.end && segment.start < $0.end }
            }
            guard overlap.allSatisfy({ $0.start >= window.start && $0.end <= window.end }) else {
                throw CaptureIssue(ui("The selected range overlaps a line outside the recorded interval.", "Đoạn cần chép bù giao với một câu bên ngoài khoảng đã ghi nhận."))
            }
            let originalRevisions = Dictionary(meeting.segments.map { ($0.id, $0.revision) }, uniquingKeysWith: max)
            guard overlap.allSatisfy({ originalRevisions[$0.id] == $0.revision }) else {
                throw CaptureIssue(ui("A line changed while transcribing missed audio.", "Một câu đã thay đổi trong khi chép bù."))
            }
            try await saveArchiveEdit(meetingID: id, replacement: recovered, removing: Set(overlap.map(\.id)),
                                      expected: overlap)
        }
        transcriptionBacklog[id]?.removeAll { $0 == range }
        if transcriptionBacklog[id]?.isEmpty == true { transcriptionBacklog[id] = nil }
        let ids = Set(recovered.map(\.id))
        return meetings.first(where: { $0.id == id })?.segments.filter { ids.contains($0.id) } ?? []
    }

    private func archivedAudio(for meeting: Meeting, range: ASRBacklog) async throws -> (TranscriptRunner, [PCMChunk]) {
        guard range.start.isFinite, range.end.isFinite, range.end > range.start else {
            throw CaptureIssue(ui("Invalid transcription time range.", "Khoảng thời gian chép lại không hợp lệ."))
        }
        let chunks = try await archiveReader(meeting.id, range)
        var covered = range.start
        for chunk in chunks.sorted(by: { $0.pts < $1.pts }) where chunk.source == range.source {
            guard chunk.pts.isFinite, (8_000...384_000).contains(chunk.rate), !chunk.samples.isEmpty else { continue }
            guard chunk.pts <= covered + 0.002 else { break }
            covered = max(covered, chunk.pts + Double(chunk.samples.count) / chunk.rate)
            if covered >= range.end - 0.002 { break }
        }
        guard covered > range.start, covered >= range.end - 0.002 else {
            throw CaptureIssue(ui("Not enough recorded audio for the requested interval.", "Âm thanh lưu trữ chưa đủ cho khoảng cần chép lại."))
        }
        let models = try await archiveModels()
        let fixed = meeting.language.fixedLanguage
        return (TranscriptRunner(models: models, origin: 0,
                                 fixedDesktopLanguage: meeting.mode == .room ? nil : fixed,
                                 fixedMicrophoneLanguage: meeting.mode == .room ? fixed : nil,
                                 gipformer: selectedGipformer()), chunks)
    }

    private func saveArchiveEdit(meetingID id: UUID, replacement: [Segment], removing: Set<UUID>,
                                 expected: [Segment]) async throws {
        guard deletions[id] == nil, !isShuttingDown, !(id == activeMeeting && isClosing), archiveEdits[id] == nil,
              let index = meetings.firstIndex(where: { $0.id == id }) else {
            throw CaptureIssue(ui("The session is being saved or has changed.", "Phiên đang được lưu hoặc đã thay đổi."))
        }
        let current = meetings[index]
        let revisions = Dictionary(uniqueKeysWithValues: current.segments.map { ($0.id, $0.revision) })
        guard expected.allSatisfy({ revisions[$0.id] == $0.revision }) else {
            throw CaptureIssue(ui("This line changed during transcription.", "Đoạn nói đã thay đổi trong khi chép lại."))
        }
        let touched = Set(expected.map(\.id)).union(replacement.map(\.id))
        archiveEdits[id] = touched
        defer { archiveEdits[id] = nil }
        for row in expected {
            invalidateTranslations(meeting: id, segment: row.id)
        }

        var projected = current
        projected.segments.removeAll { touched.contains($0.id) }
        projected.segments.append(contentsOf: replacement)
        let context = replyContext(in: projected)
        let replacement = replacement.map { row in
            var row = row
            if row.targetLanguage == nil, let source = current.language(of: row) {
                let earlier = context.last { $0.end <= row.start }
                // Archive rows describe past audio, so a live manual lock does not apply to them.
                row.targetLanguage = replyTarget(for: source, override: nil,
                                                context: earlier.flatMap { current.language(of: $0) })
            }
            return row
        }
        try await enqueueWrite { [self] in
            try await store.replaceSegmentsAsync(replacement, removing: removing, meetingID: id)
            guard let index = meetings.firstIndex(where: { $0.id == id }) else { return }
            var meeting = meetings[index]
            meeting.segments.removeAll { touched.contains($0.id) }
            meeting.segments.append(contentsOf: replacement)
            sortSegments(&meeting)
            failedSegments[id]?.subtract(touched)
            if failedSegments[id]?.isEmpty == true { failedSegments[id] = nil }
            clearSaveFailureIfSaved()
            if id == activeMeeting, !isClosing {
                let resolved = resolveTargets(in: &meeting, newlyRecognized: [])
                meetings[index] = meeting
                persistAndTranslate(meeting.segments.indices.filter { resolved.contains(meeting.segments[$0].id) },
                                    meetingIndex: index)
                refreshPreviewTranslations()
            } else {
                meetings[index] = meeting
            }
        }.value
    }

    private func sortSegments(_ meeting: inout Meeting) {
        meeting.segments.sort { left, right in
            if left.start != right.start { return left.start < right.start }
            if left.source != right.source { return left.source.rawValue < right.source.rawValue }
            return left.id.uuidString < right.id.uuidString
        }
    }

    private func contextSource(in meeting: Meeting) -> AudioSource {
        meeting.mode == .room ? .microphone : .desktop
    }

    private func replyContext(in meeting: Meeting) -> [Segment] {
        let contextSource = contextSource(in: meeting)
        return meeting.segments.filter { segment in
            let sourceLanguage = meeting.language(of: segment)
            return segment.source == contextSource
                && sourceLanguage != nil && sourceLanguage != .vietnamese
                && !segment.languageIsUncertain
        }.sorted { left, right in
            if left.end != right.end { return left.end < right.end }
            if left.start != right.start { return left.start < right.start }
            return left.id.uuidString < right.id.uuidString
        }
    }

    private func target(for source: MeetingLanguage, at start: Double, override: MeetingLanguage?,
                        context: [Segment], in meeting: Meeting) -> MeetingLanguage? {
        let earlier = source == .vietnamese ? context.last { $0.end <= start } : nil
        return replyTarget(for: source, override: override,
                           context: earlier.flatMap { meeting.language(of: $0) } ?? firstReplyTarget)
    }

    private func resolveTargets(in meeting: inout Meeting, newlyRecognized: Set<UUID>) -> Set<UUID> {
        let context = replyContext(in: meeting)
        let automatic = context.last.flatMap { meeting.language(of: $0) } ?? firstReplyTarget
        if automaticReplyTarget != automatic { automaticReplyTarget = automatic }
        var resolved = Set<UUID>()
        for index in meeting.segments.indices where meeting.segments[index].targetLanguage == nil {
            guard archiveEdits[meeting.id]?.contains(meeting.segments[index].id) != true else { continue }
            let segment = meeting.segments[index]
            guard let language = meeting.language(of: segment) else { continue }
            if !outputs.isEmpty && newlyRecognized.contains(segment.id) {
                meeting.segments[index].selectOutputs(outputs)
                meeting.segments[index].revision += 1
                resolved.insert(segment.id)
                continue
            }
            let override = newlyRecognized.contains(segment.id) ? replyOverride : nil
            if language == .vietnamese, override == nil, waitsForReplyContext(segment, in: meeting) { continue }
            guard let target = target(for: language, at: segment.start, override: override,
                                      context: context, in: meeting) else { continue }
            meeting.segments[index].targetLanguage = target
            meeting.segments[index].revision += 1
            resolved.insert(segment.id)
        }
        return resolved
    }


    private func refreshPreviewTranslations() {
        guard translationEnabled, !previews.isEmpty || !previewTranslations.isEmpty, let id = activeMeeting,
              let meeting = meetings.first(where: { $0.id == id }) else { return }
        let context = previews.isEmpty ? [] : replyContext(in: meeting)
        var eligible = Set<UUID>()
        for preview in previews {
            let original = preview.preview
            guard !preview.languageIsUncertain, let source = preview.language,
                  !original.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  let target = outputs.isEmpty ? target(for: source, at: preview.start, override: replyOverride, context: context, in: meeting) : outputs.first(where: { $0 != source })
            else { continue }
            eligible.insert(preview.id)
            let input = TranslationInput(text: original, source: source, target: target, extra: outputs.filter { $0 != source && $0 != target })
            if previewRevisions[preview.id] == preview.revision,
               previewTranslations[preview.id]?.input == input { continue }
            translationQueue.cancel(meeting: id, segment: preview.id, isFinal: false)
            let key = TranslationKey(meeting: id, segment: preview.id, revision: translationQueue.nextRevision(),
                                     source: source, target: target, isFinal: false)
            previewRevisions[preview.id] = preview.revision
            let prefix = previewTranslations[preview.id]?.translatedPrefix(for: input)
            previewTranslations[preview.id] = PreviewTranslation(key: key, input: input, state: .pending,
                                                                  displayedPrefix: prefix)
            translationQueue.enqueue(key, input: input, audioSource: preview.source)
        }
        for obsolete in Set(previewTranslations.keys).subtracting(eligible) {
            previewTranslations.removeValue(forKey: obsolete)
            previewRevisions.removeValue(forKey: obsolete)
            translationQueue.cancel(meeting: id, segment: obsolete, isFinal: false)
        }
    }

    /// Invalidate before replacing a corrected row or deleting a meeting.
    /// The caller owns the row replacement or deletion and its persistence.
    func invalidateTranslations(meeting: UUID? = nil, segment: UUID? = nil, isFinal: Bool? = nil) {
        translationQueue.cancel(meeting: meeting, segment: segment, isFinal: isFinal)
        if isFinal != false {
            resetPendingTranslations(meeting: meeting, segment: segment)
        }
        guard isFinal != true else { return }
        func matches(_ result: PreviewTranslation) -> Bool {
            (meeting == nil || result.key.meeting == meeting) && (segment == nil || result.key.segment == segment)
        }
        for id in previewTranslations.values.filter(matches).map({ $0.key.segment }) {
            previewTranslations.removeValue(forKey: id)
            previewRevisions.removeValue(forKey: id)
        }
        finalizedPreviewResults = finalizedPreviewResults.filter { !matches($0.value) }
    }

    // A pending row may show its translated prefix, but the stored segment never contains it.
    func displaySegment(_ row: Segment, in meeting: Meeting) -> Segment {
        guard meeting.id == activeMeeting, row.translation == nil,
              row.translationState == .pending || preparingFinals[row.id] != nil,
              let prefix = finalizedPreviewResults[row.id], prefix.key.meeting == meeting.id,
              prefix.key.source == meeting.language(of: row),
              prefix.input.extra == row.extraTargets, prefix.key.target == meeting.translationTarget(of: row) else { return row }
        var display = row
        display.translation = prefix.displayText
        display.translationState = .pending
        return display
    }

    private func persistAndTranslate(_ rows: [Int], meetingIndex: Int) {
        guard !rows.isEmpty else { return }
        var meeting = meetings[meetingIndex]
        var snapshots: [Segment] = []
        var preparations: [TranslationKey] = []
        for row in rows {
            var segment = meeting.segments[row]
            let id = segment.id
            if translationEnabled, !isShuttingDown, preparingFinals[id] == nil,
               canRetryTranslation(segment, in: meeting),
               let source = meeting.language(of: segment), let target = meeting.translationTarget(of: segment) {
                segment.revision = translationQueue.nextRevision(after: segment.revision)
                segment.targetLanguage = target
                meeting.segments[row] = segment
                let key = TranslationKey(meeting: meeting.id, segment: id, revision: segment.revision,
                                         source: source, target: target, isFinal: true)
                preparingFinals[id] = key
                preparations.append(key)
                let input = TranslationInput(text: segment.text, source: source, target: target, extra: segment.extraTargets)
                segment.translationError = nil
                if let cached = finalizedPreviewResults[id], cached.key.meeting == meeting.id,
                   cached.input == input, let text = cached.text {
                    segment.translation = text
                    segment.translationState = .translated
                } else {
                    segment.translationState = .pending
                }
            }
            snapshots.append(segment)
        }
        meetings[meetingIndex] = meeting
        let writtenRows = snapshots
        let keys = preparations
        let meetingID = meeting.id
        enqueueWrite { [self] in
            let saved = await saveRows(writtenRows, meetingID: meetingID, requireApplied: !keys.isEmpty)
            let written = Dictionary(uniqueKeysWithValues: writtenRows.map { ($0.id, $0) })
            for key in keys where accepts(key, current: preparingFinals[key.segment]) {
                preparingFinals.removeValue(forKey: key.segment)
                guard saved, translationEnabled, !isShuttingDown, let segment = written[key.segment],
                      let index = meetings.firstIndex(where: { $0.id == key.meeting }),
                      let row = meetings[index].segments.firstIndex(where: {
                          $0.id == key.segment && $0.revision == key.revision && $0.targetLanguage == key.target
                              && $0.text.utf8.elementsEqual(segment.text.utf8) && $0.translation == nil
                      }), meetings[index].language(of: meetings[index].segments[row]) == key.source else { continue }
                meetings[index].segments[row] = segment
                if segment.translationState != .pending {
                    finalizedPreviewResults.removeValue(forKey: key.segment)
                } else {
                    let input = TranslationInput(text: segment.text, source: key.source, target: key.target, extra: segment.extraTargets)
                    translationQueue.enqueue(key, input: input, audioSource: segment.source)
                }
            }
        }
    }

    private func resetPendingTranslations(meeting: UUID?, segment: UUID?) {
        for index in meetings.indices where meeting == nil || meetings[index].id == meeting {
            var reset: [Segment] = []
            for row in meetings[index].segments.indices {
                let current = meetings[index].segments[row]
                guard segment == nil || current.id == segment else { continue }
                let preparing = preparingFinals.removeValue(forKey: current.id) != nil
                guard preparing || current.translationState == .pending else { continue }
                meetings[index].segments[row].translationState = .local
                meetings[index].segments[row].translationError = nil
                reset.append(meetings[index].segments[row])
            }
            persist(reset, meetingID: meetings[index].id)
        }
    }

    private func applyTranslation(_ key: TranslationKey, input: TranslationInput,
                                  result: Result<String, TranslationProblem>) {
        guard translationEnabled else { return }
        let state: TranslationState
        let text: String?
        let error: String?
        switch result {
        case .success(let translation):
            state = .translated
            text = translation
            error = nil
        case .failure(let problem):
            state = problem == .missingConfig ? .missingConfig : .failed
            text = nil
            error = problem.localizedDescription
        }
        if !key.isFinal {
            guard key.meeting == activeMeeting, accepts(key, current: previewTranslations[key.segment]?.key) else { return }
            previewTranslations[key.segment] = PreviewTranslation(key: key, input: input, state: state,
                                                                  text: text, error: error)
            return
        }
        guard let index = meetings.firstIndex(where: { $0.id == key.meeting }),
              let row = meetings[index].segments.firstIndex(where: { $0.id == key.segment }) else { return }
        let meeting = meetings[index]
        var segment = meeting.segments[row]
        guard segment.revision == key.revision, segment.translationState == .pending,
              meeting.language(of: segment) == key.source, segment.targetLanguage == key.target,
              segment.text.utf8.elementsEqual(input.text.utf8) else { return }
        segment.translationState = state
        segment.translation = text
        segment.translationError = error
        let resultRow = segment
        preparingFinals[key.segment] = key
        enqueueWrite { [self] in
            guard accepts(key, current: preparingFinals[key.segment]) else { return }
            let saved = await saveRows([resultRow], meetingID: key.meeting, requireApplied: true)
            guard accepts(key, current: preparingFinals[key.segment]) else { return }
            preparingFinals.removeValue(forKey: key.segment)
            guard let index = meetings.firstIndex(where: { $0.id == key.meeting }),
                  let row = meetings[index].segments.firstIndex(where: {
                      $0.id == key.segment && $0.revision == key.revision && $0.translationState == .pending
                  }) else { return }
            finalizedPreviewResults.removeValue(forKey: key.segment)
            if saved {
                meetings[index].segments[row] = resultRow
            } else {
                meetings[index].segments[row].translationState = .failed
                meetings[index].segments[row].translationError = ui("Cannot save translation. Try translating again.", "Không lưu được kết quả dịch. Hãy thử dịch lại.")
            }
        }
    }

    // Enqueue on MainActor to capture mutation order. SQLite runs on the storage
    // queue and never blocks the actor while a job waits its turn or commits.
    @discardableResult
    private func enqueueWrite(_ write: @escaping @MainActor () async throws -> Void) -> Task<Void, Error> {
        let previous = writeTail
        let task = Task {
            await previous?.value
            try await write()
        }
        writeTail = Task { _ = await task.result }
        return task
    }

    private func saveClosed(_ id: UUID) -> Task<Void, Error> {
        enqueueWrite { [self] in
            guard let meeting = meetings.first(where: { $0.id == id }) else { return }
            do {
                try await store.saveAsync(meeting)
                failedClosures.remove(meeting.id)
                failedSegments.removeValue(forKey: meeting.id)
                clearSaveFailureIfSaved()
            } catch {
                failedClosures.insert(meeting.id)
                saveFailure = error.localizedDescription
                notice = ui("Cannot save meeting. \(error.localizedDescription)", "Không lưu được cuộc họp. \(error.localizedDescription)")
                throw error
            }
        }
    }

    private func persist(_ segments: [Segment], meetingID: UUID) {
        guard !segments.isEmpty else { return }
        // Only await a mark already ahead of us in the ordered chain.
        let priorMark = deletions[meetingID]?.mark
        enqueueWrite { [self] in
            if let priorMark, case .success = await priorMark.result { return }
            _ = await saveRows(segments, meetingID: meetingID)
        }
    }

    /// Call inside the ordered write chain.
    private func saveRows(_ segments: [Segment], meetingID: UUID, requireApplied: Bool = false) async -> Bool {
        let ids = Set(segments.map(\.id))
        do {
            try await store.saveSegmentsAsync(segments, meetingID: meetingID, requireApplied: requireApplied)
            failedSegments[meetingID]?.subtract(ids)
            if failedSegments[meetingID]?.isEmpty == true { failedSegments.removeValue(forKey: meetingID) }
            clearSaveFailureIfSaved()
            return true
        } catch {
            failedSegments[meetingID, default: []].formUnion(ids)
            saveFailure = error.localizedDescription
            if runner != nil { failSession(error.localizedDescription, meetingID: meetingID) }
            notice = ui("Cannot save meeting. \(error.localizedDescription)", "Không lưu được cuộc họp. \(error.localizedDescription)")
            return false
        }
    }

    var hasFailedWrites: Bool { !failedClosures.isEmpty || !failedSegments.isEmpty }

    private func clearSaveFailureIfSaved() {
        if !hasFailedWrites {
            saveFailure = nil
            if notice?.hasPrefix(ui("Cannot save meeting.", "Không lưu được cuộc họp.")) == true { notice = nil }
        }
    }

    @discardableResult
    func flushPersistence() async -> Bool {
        await writeTail?.value
        for meeting in meetings where deletions[meeting.id] == nil {
            if failedClosures.contains(meeting.id) {
                _ = saveClosed(meeting.id)
            } else if let ids = failedSegments[meeting.id] {
                persist(meeting.segments.filter {
                    ids.contains($0.id) && preparingFinals[$0.id] == nil
                }, meetingID: meeting.id)
            }
        }
        await writeTail?.value
        return !hasFailedWrites
    }

    func retrySaving() async {
        guard !isRetryingSave, !isShuttingDown else { return }
        isRetryingSave = true
        defer { isRetryingSave = false }
        await flushPersistence()
    }

    @discardableResult
    func shutdown(capture: CaptureModel?) async -> Bool {
        guard !isShuttingDown else { return false }
        isShuttingDown = true
        hyMTDownload?.cancel()
        updatePlaybackLock()
        clearDraft()
        let previousProvider = provider
        changeProvider(.off)
        await historyTask?.value
        while isBusy || isBeginning || isClosing {
            try? await Task.sleep(for: .milliseconds(50))
        }
        await stop(capture: capture)
        await playback.waitUntilStopped()
        for deletion in Array(deletions.values) { await deletion.completion.value }
        if let id = activeMeeting { try? await close(id) }
        for index in meetings.indices {
            var reset: [Segment] = []
            for row in meetings[index].segments.indices where meetings[index].segments[row].translationState == .pending {
                meetings[index].segments[row].translationState = .local
                reset.append(meetings[index].segments[row])
            }
            persist(reset, meetingID: meetings[index].id)
        }
        let saved = await flushPersistence()
        if !saved {
            isShuttingDown = false
            updatePlaybackLock()
            changeProvider(previousProvider)
        }
        return saved
    }
}

extension MeetingModel {
    var draftReplyTarget: MeetingLanguage? {
        replyTarget(for: .vietnamese, override: replyOverride, context: liveMeeting.flatMap { meeting in
            replyContext(in: meeting).last.flatMap { meeting.language(of: $0) }
        })
    }

    @discardableResult
    func translateDraft(target explicitTarget: MeetingLanguage? = nil) -> Task<Void, Never>? {
        let text = draft.text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let meetingID = activeMeeting, !isBusy, !isTranslatingDraft,
              !text.isEmpty, explicitTarget != .vietnamese else { return nil }
        if let explicitTarget { setReplyOverride(explicitTarget) }
        draft.needsTarget = false
        draft.error = nil
        guard translationEnabled else {
            draft.error = ui("Choose a translation provider for your reply.", "Chọn bộ dịch để dịch câu trả lời.")
            return nil
        }
        let config: TranslationConfiguration
        do {
            config = try configuration()
        } catch {
            draft.error = error.localizedDescription
            return nil
        }
        guard let target = draftReplyTarget else {
            draft.needsTarget = true
            return nil
        }

        let requestID = UUID()
        let revision = draft.revision
        draft.result = nil
        draft.resultTarget = nil
        draftRequestID = requestID
        isTranslatingDraft = true
        let translator = self.translator
        let task = Task { [weak self] in
            let result: Result<String, Error>
            do {
                try Task.checkCancellation()
                result = .success(try await translator.translate(text, from: .vietnamese, to: target, using: config))
            } catch {
                result = .failure(error)
            }
            guard !Task.isCancelled, let self, self.translationEnabled, self.activeMeeting == meetingID,
                  self.draftRequestID == requestID, self.draft.revision == revision else { return }
            self.finishDraftRequest()
            switch result {
            case .success(let text):
                self.draft.resultTarget = target
                self.draft.result = text
            case .failure(let error):
                if (error as? TranslationProblem) == .transport {
                    self.draft.error = ui("Lost connection to Google. Press Enter when you're online again.", "Mất kết nối với Google. Khi có mạng, nhấn Enter để thử lại.")
                } else {
                    self.draft.error = error.localizedDescription
                }
            }
        }
        draftTask = task
        return task
    }

    func clearDraft() {
        draft.clear()
    }

    private func cancelDraftRequest() {
        draftTask?.cancel()
        finishDraftRequest()
    }

    private func finishDraftRequest() {
        draftTask = nil
        draftRequestID = nil
        if isTranslatingDraft { isTranslatingDraft = false }
    }
}

extension MeetingModel {
    func canDeleteMeeting(_ meeting: Meeting) -> Bool {
        guard archiveEdits[meeting.id] == nil, meeting.id != activeMeeting, deletions[meeting.id] == nil, !isShuttingDown else { return false }
        switch meeting.state {
        case .completed, .interrupted: return true
        case nil: return meeting.endedAt != nil
        case .recording, .paused, .deleting: return false
        }
    }

    func deleteMeeting(_ id: UUID) async {
        guard let meeting = meetings.first(where: { $0.id == id }), canDeleteMeeting(meeting) else { return }
        let mark = enqueueWrite { [store] in try await store.markDeletingAsync(id) }
        let completion = Task {
            defer { deletions.removeValue(forKey: id) }
            do { try await mark.value }
            catch {
                notice = ui("Cannot mark meeting for deletion. \(error.localizedDescription)", "Không thể đánh dấu xóa cuộc họp. \(error.localizedDescription)")
                return
            }
            playback.invalidate(meetingID: id)
            meetings.removeAll { $0.id == id }
            if selectedMeeting == id { selectedMeeting = activeMeeting ?? meetings.first?.id }
            failedSegments.removeValue(forKey: id)
            failedClosures.remove(id)
            invalidateTranslations(meeting: id)
            transcriptionBacklog[id] = nil
            clearSaveFailureIfSaved()
            await playback.waitForTeardown(meetingID: id)
            do {
                try await store.deleteAsync(id)
            } catch {
                notice = ui("Could not finish deleting “\(historyMeetingName(meeting))”. Will retry on launch. ", "Chưa xóa xong “\(historyMeetingName(meeting))”. Sẽ thử lại khi mở ứng dụng. ")
                    + error.localizedDescription
            }
        }
        deletions[id] = HistoryDeletion(mark: mark, completion: completion)
        await completion.value
    }

    private func translationCanWrite(meetingID: UUID) async -> Bool {
        // Hold responses while SQLite decides the deletion intent. A failed
        // mark keeps the meeting and permits the pending response to apply.
        while let deletion = deletions[meetingID] {
            if case .success = await deletion.mark.result { return false }
            if deletions[meetingID]?.token == deletion.token { break }
        }
        return meetings.contains { $0.id == meetingID }
    }
}
