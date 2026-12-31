import AppKit
import AVFoundation
import CoreAudio
import Darwin
import ScreenCaptureKit
import SwiftUI

struct AppChoice: Identifiable, Equatable {
    let pid: pid_t
    let name: String
    let bundle: String
    let bundleURL: URL?
    let launchedAt: Date?
    let version: String?
    var id: pid_t { pid }

    static let brave = "com.brave.Browser"
    static let teams = ["com.microsoft.teams2", "com.microsoft.teams"]
    static let browsers = ["com.google.Chrome", "com.microsoft.edgemac", "com.apple.Safari",
                           "org.mozilla.firefox", brave, "com.vivaldi.Vivaldi",
                           "company.thebrowser.Browser", "com.operasoftware.Opera"]
    var isBrowser: Bool { Self.browsers.contains(bundle) }
    var isTeams: Bool { Self.teams.contains(bundle) }

    var title: String {
        [name, version, "PID \(pid)"].compactMap { $0 }.joined(separator: " · ")
    }

    func supports(_ mode: InputMode) -> Bool {
        switch mode {
        case .application: true
        case .system: false
        case .brave: isBrowser
        case .teamsDesktop: isTeams
        case .room: false
        }
    }

    func isSameInstallation(as other: Self) -> Bool {
        guard let bundleURL else { return false }
        return bundle == other.bundle && bundleURL == other.bundleURL
    }

    func isSameProcess(as other: Self) -> Bool {
        isSameInstallation(as: other) && pid == other.pid && launchedAt != nil && launchedAt == other.launchedAt
    }

    static func reconnectCandidates(for target: Self, in apps: [Self]) -> [Self] {
        apps.filter { $0.isSameInstallation(as: target) }
    }

    static func automaticReplacement(from candidates: [Self], knownPeers: [Self]) -> Self? {
        guard candidates.count == 1, let candidate = candidates.first,
              !knownPeers.contains(where: { $0.isSameProcess(as: candidate) }) else { return nil }
        return candidate
    }

    static func launchTime(of pid: pid_t) -> Date? {
        var info = proc_bsdinfo()
        let size = Int32(MemoryLayout<proc_bsdinfo>.size)
        guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size else { return nil }
        let time = Double(info.pbi_start_tvsec) + Double(info.pbi_start_tvusec) / 1_000_000
        return Date(timeIntervalSince1970: time)
    }

    init(pid: pid_t, name: String, bundle: String, bundleURL: URL?, launchedAt: Date?, version: String? = nil) {
        self.pid = pid
        self.name = name
        self.bundle = bundle
        self.bundleURL = bundleURL?.standardizedFileURL.resolvingSymlinksInPath()
        self.launchedAt = launchedAt
        self.version = version
    }
}

enum CaptureGapReason: String, Sendable {
    case appExited, audioProcessChanged, tapUnavailable, outputDeviceChanged
    case inputDeviceChanged, microphoneUnavailable
}

enum CaptureGapEvent: Sendable {
    // Host uptime in seconds. A consumer can map it to its session timeline.
    case began(source: AudioSource, at: TimeInterval, reason: CaptureGapReason)
    case ended(source: AudioSource, at: TimeInterval)
}

enum CaptureHealth {
    static func isStalled(_ stats: SourceStats, since openedAt: TimeInterval, now: TimeInterval,
                          expectsSamples: Bool) -> Bool {
        guard now - openedAt >= 3 else { return false }
        if let last = stats.lastArrival, last >= openedAt,
           now - last < 3, now - (stats.lastReadableArrival ?? openedAt) >= 3 {
            return true
        }
        return expectsSamples && now - max(openedAt, stats.lastReadableArrival ?? openedAt) >= 3
    }
}

@MainActor
final class CaptureModel: ObservableObject {
    enum Phase: String {
        case idle = "Sẵn sàng"
        case starting = "Đang kết nối"
        case running = "Đang theo dõi"
        case stopping = "Đang dừng"
        case stopped = "Đã dừng"

        var label: String {
            switch self {
            case .idle: ui("Ready", rawValue)
            case .starting: ui("Connecting", rawValue)
            case .running: ui("Listening", rawValue)
            case .stopping: ui("Stopping", rawValue)
            case .stopped: ui("Stopped", rawValue)
            }
        }
    }

    @Published var selection: pid_t?
    @Published private(set) var apps: [AppChoice] = []
    @Published private(set) var phase = Phase.idle
    @Published private(set) var stats = CaptureStats()
    @Published private(set) var notice: String?
    @Published private(set) var teamsStatus = ""
    @Published private(set) var mode = InputMode.application
    @Published private(set) var requiresReselection = false
    @Published private(set) var reconnectChoices: [AppChoice] = []
    @Published private(set) var missingSources: Set<AudioSource> = []
    @Published private(set) var isPreview = false
    @Published private(set) var canUseSystemPicker = false
    @Published private(set) var micOnly = false
    @Published private(set) var microphoneName = ui("Default device", "Thiết bị mặc định")
    private let evidenceURL: URL?
    private var stream: SCStream?
    private var metrics: AudioMetrics?
    private var refreshTask: Task<Void, Never>?
    private var attempt = 0
    private var startedAt: Date?
    private var activeTarget: AppChoice?
    private var pickerObserver: PickerObserver?
    private var microphoneEngine: AVAudioEngine?
    private var desktopTap: AppAudioTap?
    private var configurationObserver: NSObjectProtocol?
    private var microphoneChanged = false
    private var inputDevice: AudioObjectID?
    private var outputDevice: AudioObjectID?
    private var microphoneOpenedAt: TimeInterval = 0
    private var desktopOpenedAt: TimeInterval = 0
    private var gapBoundaries = CaptureGapBoundaries()
    private var onGap: ((CaptureGapEvent) -> Void)?
    private var sourceNotices: [AudioSource: String] = [:]
    private var mutedSources: Set<AudioSource> = []
    private var knownPeers: [AppChoice] = []

    init(arguments: [String] = ProcessInfo.processInfo.arguments) {
        if let index = arguments.firstIndex(of: "--test-evidence"), arguments.indices.contains(index + 1) {
            evidenceURL = URL(fileURLWithPath: arguments[index + 1])
        } else {
            evidenceURL = nil
        }
        if let index = arguments.firstIndex(of: "--meeting-mode"), arguments.indices.contains(index + 1),
           let requested = InputMode(rawValue: arguments[index + 1]) { mode = requested }
        refresh()
        chooseDefault()
        if let index = arguments.firstIndex(of: "--source-pid"),
           arguments.indices.contains(index + 1), let pid = pid_t(arguments[index + 1]),
           sourceChoices.contains(where: { $0.pid == pid }) {
            selection = pid
        }
    }

    var canChoose: Bool { phase == .idle || phase == .stopped }
    var selectedApp: AppChoice? { apps.first { $0.pid == selection } }
    var isTestMode: Bool { evidenceURL != nil }
    var sourceChoices: [AppChoice] { isTestMode ? apps : apps.filter { $0.supports(mode) } }
    func refresh() {
        refreshMicrophoneName()
        let previous = selectedApp
        apps = runningApps()
        if canChoose, let previous, selectedApp?.isSameProcess(as: previous) != true { selection = nil }
        let workspace = NSWorkspace.shared
        if apps.contains(where: \.isTeams) {
            teamsStatus = ui("Select the running Teams process.", "Chọn tiến trình Teams đang chạy.")
        } else if AppChoice.teams.contains(where: { workspace.urlForApplication(withBundleIdentifier: $0) != nil }) {
            teamsStatus = ui("Open Teams Desktop and refresh the list.", "Mở Teams Desktop rồi làm mới danh sách.")
        } else {
            teamsStatus = ui("Teams Desktop not found. Try Teams Web.", "Không tìm thấy Teams Desktop. Có thể chọn Teams Web.")
        }
    }

    private func refreshMicrophoneName() {
        let name = AVCaptureDevice.default(for: .audio)?.localizedName ?? ui("Default device", "Thiết bị mặc định")
        if name != microphoneName { microphoneName = name }
    }

    func setMode(_ mode: InputMode) {
        guard canChoose, self.mode != mode else { return }
        self.mode = mode
        selection = nil
        notice = nil
        refresh()
        chooseDefault()
    }

    /// Commit the exact menu choice, never a default process picked during a mode switch.
    func chooseApp(_ app: AppChoice, for input: InputMode = .application) {
        guard canChoose, input.requiresAppSelection, app.supports(input) else { return }
        setMode(input)
        refresh()
        guard apps.contains(where: { $0.isSameProcess(as: app) }) else {
            selection = nil
            notice = ui("That app closed or restarted. Choose it again.", "Ứng dụng đã đóng hoặc khởi động lại. Hãy chọn lại.")
            return
        }
        selection = app.pid
        notice = nil
    }

    private func chooseDefault() {
        let preferred = sourceChoices.filter { $0.bundle == (mode == .teamsDesktop ? AppChoice.teams[0] : AppChoice.brave) }
        if preferred.count == 1 { selection = preferred.first?.pid }
        else if sourceChoices.count == 1 { selection = sourceChoices.first?.pid }
    }

    func canStart(_ mode: InputMode) -> Bool {
        canChoose && self.mode == mode && (!mode.requiresAppSelection || selectedApp?.supports(mode) == true)
    }

    private func runningApps(bundle: String? = nil) -> [AppChoice] {
        let running = bundle.map(NSRunningApplication.runningApplications(withBundleIdentifier:))
            ?? NSWorkspace.shared.runningApplications
        return running.compactMap { app in
            guard app.activationPolicy == .regular, !app.isTerminated,
                  app.processIdentifier != ProcessInfo.processInfo.processIdentifier,
                  let bundle = app.bundleIdentifier, let name = app.localizedName else { return nil }
            let version = app.bundleURL.flatMap { Bundle(url: $0) }?
                .object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String
            return AppChoice(pid: app.processIdentifier, name: name, bundle: bundle,
                             bundleURL: app.bundleURL, launchedAt: AppChoice.launchTime(of: app.processIdentifier),
                             version: version)
        }.sorted { left, right in
            if left.isBrowser != right.isBrowser { return left.isBrowser }
            return left.name.localizedStandardCompare(right.name) == .orderedAscending
        }
    }

    func start(useSystemPicker: Bool = false) async {
        guard canChoose, let target = selectedApp else { return }
        phase = .starting
        notice = nil
        stats = CaptureStats()
        attempt += 1
        var stage = ui("Check microphone access", "Kiểm tra quyền micro")
        do {
            guard await microphoneAllowed() else {
                throw CaptureIssue(ui("Allow Meeting Trans in System Settings → Privacy & Security → Microphone and try again.", "Cho phép Meeting Trans trong Cài đặt hệ thống → Quyền riêng tư & Bảo mật → Micro, rồi thử lại."))
            }
            stage = useSystemPicker ? ui("Select an app in macOS", "Chọn ứng dụng qua macOS") : ui("List apps using ScreenCaptureKit", "Liệt kê ứng dụng qua ScreenCaptureKit")
            let filter = try await useSystemPicker ? systemFilter(for: target) : directFilter(for: target)
            let config = SCStreamConfiguration()
            config.capturesAudio = true
            config.captureMicrophone = true
            config.excludesCurrentProcessAudio = true
            config.sampleRate = 48_000
            config.channelCount = 2

            let metrics = AudioMetrics(testTones: isTestMode)
            let sequence = attempt
            metrics.onUnexpectedStop = { [weak self] error in
                Task { @MainActor in
                    guard let self, self.attempt == sequence, self.phase == .running else { return }
                    self.finish(reason: "interrupted")
                    self.notice = self.describe(error)
                }
            }
            let stream = SCStream(filter: filter, configuration: config, delegate: metrics)
            stage = ui("Attach ScreenCaptureKit input", "Gắn đầu vào ScreenCaptureKit")
            try stream.addStreamOutput(metrics, type: .audio, sampleHandlerQueue: metrics.queue)
            try stream.addStreamOutput(metrics, type: .microphone, sampleHandlerQueue: metrics.queue)
            stage = ui("Start the ScreenCaptureKit stream", "Khởi động luồng ScreenCaptureKit")
            try await stream.startCapture()
            self.stream = stream
            self.metrics = metrics
            startedAt = Date()
            activeTarget = target
            canUseSystemPicker = useSystemPicker
            monitor()
        } catch {
            finish(reason: "start error")
            let value = error as NSError
            if value.domain == SCStreamErrorDomain && [-3801, -3803].contains(value.code) {
                canUseSystemPicker = true
            }
            notice = "\(stage). \(describe(error))"
        }
    }

    func startAudioOnly(diagnostic: Bool = false, microphoneOnly: Bool = false,
                        preview: Bool = false, mutedSources: Set<AudioSource> = [],
                        speech: ((PCMChunk) -> Void)? = nil,
                        onGap: ((CaptureGapEvent) -> Void)? = nil) async {
        guard canChoose, !diagnostic || isTestMode else { return }
        let micOnly = diagnostic || microphoneOnly
        let systemAudio = !micOnly && mode == .system
        let target = micOnly || systemAudio ? nil : selectedApp
        let receiveDesktop = !micOnly && !mutedSources.contains(.desktop)
        let receiveMic = !mutedSources.contains(.microphone)
        guard !receiveDesktop || systemAudio || (target != nil && (isTestMode || target?.supports(mode) == true)) else {
            notice = ui("Choose a running app before starting.", "Chọn một ứng dụng đang chạy trước khi bắt đầu.")
            return
        }
        phase = .starting
        notice = nil
        stats = CaptureStats()
        attempt += 1
        if receiveMic, await !microphoneAllowed() {
            phase = .stopped
            notice = ui("Grant microphone access in Permissions and try again.", "Cho phép Meeting Trans trong Cài đặt quyền → Micro, rồi thử lại.")
            return
        }
        let metrics = AudioMetrics(testTones: isTestMode, speech: preview ? nil : speech)
        do {
            if receiveDesktop && systemAudio {
                try openSystemAudio(metrics: metrics)
            } else if receiveDesktop, let target {
                guard isRunning(target) else {
                    refresh()
                    throw CaptureIssue(ui("The app process changed. Select the app again.", "Ứng dụng đã chọn đã đổi tiến trình. Hãy chọn lại ứng dụng."))
                }
                try openDesktop(for: target, metrics: metrics)
                rememberPeers(of: target)
            }
            if receiveMic { try openMicrophone(metrics: metrics) }
            self.mutedSources = mutedSources
            self.metrics = metrics
            self.onGap = preview ? nil : onGap
            self.isPreview = preview
            self.micOnly = micOnly
            startedAt = Date()
            activeTarget = target
            monitor()
        } catch {
            closeMicrophone()
            desktopTap?.stop()
            desktopTap = nil
            _ = metrics.freeze()
            phase = .stopped
            notice = describe(error)
        }
    }

    private func openSystemAudio(metrics: AudioMetrics) throws {
        guard mode == .system else { throw CaptureIssue(ui("Select system audio first.", "Hãy chọn Toàn hệ thống trước.")) }
        let tap = AppAudioTap()
        let openedAt = AudioHostClock.now()
        let device = AppAudioTap.defaultDevice(kAudioHardwarePropertyDefaultOutputDevice)
        metrics.beginInput(.desktop)
        try tap.start(scope: .system, metrics: metrics, validate: {})
        desktopOpenedAt = openedAt
        desktopTap = tap
        outputDevice = device
    }

    private func openDesktop(for target: AppChoice, metrics: AudioMetrics) throws {
        guard isRunning(target) else { throw CaptureIssue(ui("The selected app has closed.", "Ứng dụng đã chọn đã đóng.")) }
        let processes = try AppAudioTap.audioProcesses(of: target.pid)
        guard isRunning(target) else { throw CaptureIssue(ui("The selected app process changed.", "Ứng dụng đã chọn đã đổi tiến trình.")) }
        let tap = AppAudioTap()
        let openedAt = AudioHostClock.now()
        let device = AppAudioTap.defaultDevice(kAudioHardwarePropertyDefaultOutputDevice)
        metrics.beginInput(.desktop)
        try tap.start(processes: processes, metrics: metrics) {
            guard isRunning(target) else { throw CaptureIssue(ui("The selected app process changed.", "Ứng dụng đã chọn đã đổi tiến trình.")) }
        }
        desktopOpenedAt = openedAt
        desktopTap = tap
        outputDevice = device
    }

    private func isRunning(_ target: AppChoice) -> Bool {
        guard let app = NSRunningApplication(processIdentifier: target.pid), !app.isTerminated,
              let launchDate = target.launchedAt else { return false }
        return app.bundleIdentifier == target.bundle && AppChoice.launchTime(of: target.pid) == launchDate
            && app.bundleURL?.standardizedFileURL.resolvingSymlinksInPath() == target.bundleURL
    }

    private func openMicrophone(metrics: AudioMetrics) throws {
        guard AVCaptureDevice.authorizationStatus(for: .audio) == .authorized else {
            throw CaptureIssue(ui("Grant microphone access in Permissions and try again.", "Cho phép Meeting Trans trong Cài đặt quyền → Micro, rồi thử lại."))
        }
        let unavailable = CaptureIssue(ui("Choose an input device in System Settings → Sound → Input.", "Chọn một thiết bị thu trong Cài đặt hệ thống → Âm thanh → Đầu vào."))
        guard let device = AppAudioTap.defaultDevice(kAudioHardwarePropertyDefaultInputDevice) else {
            throw unavailable
        }
        let engine = AVAudioEngine()
        let input = engine.inputNode
        let format = input.outputFormat(forBus: 0)
        guard format.channelCount > 0, format.sampleRate > 0 else {
            throw unavailable
        }
        let openedAt = AudioHostClock.now()
        microphoneOpenedAt = openedAt
        metrics.beginInput(.microphone)
        // Use the input node's current format if the route changes during setup.
        input.installTap(onBus: 0, bufferSize: 2048, format: nil) { buffer, time in
            metrics.microphoneInput(buffer, time: time)
        }
        do {
            try engine.start()
        } catch {
            input.removeTap(onBus: 0)
            throw error
        }
        microphoneEngine = engine
        inputDevice = device
        microphoneChanged = false
        refreshMicrophoneName()
        let engineID = ObjectIdentifier(engine)
        configurationObserver = NotificationCenter.default.addObserver(
            forName: .AVAudioEngineConfigurationChange, object: engine, queue: nil
        ) { [weak self] _ in
            Task { @MainActor in
                guard let self, let engine = self.microphoneEngine, ObjectIdentifier(engine) == engineID else { return }
                self.microphoneChanged = true
            }
        }
    }

    private func closeMicrophone() {
        if let configurationObserver {
            NotificationCenter.default.removeObserver(configurationObserver)
            self.configurationObserver = nil
        }
        if let microphoneEngine {
            microphoneEngine.stop()
            microphoneEngine.inputNode.removeTap(onBus: 0)
            self.microphoneEngine = nil
        }
    }

    func setMuted(_ muted: Bool, source: AudioSource) {
        guard phase == .running, !isPreview, stream == nil, let metrics,
              source == .microphone || !micOnly, mutedSources.contains(source) != muted else { return }
        let now = AudioHostClock.now()
        if muted {
            mutedSources.insert(source)
            if source == .microphone {
                closeMicrophone()
            } else {
                desktopTap?.stop()
                desktopTap = nil
            }
            // Close any actual device failure before the intentional silence.
            let snapshot = metrics.snapshot()
            let events = gapBoundaries.stop(source, stats: source == .microphone ? snapshot.microphone : snapshot.desktop,
                                            openedAt: source == .microphone ? microphoneOpenedAt : desktopOpenedAt, now: now)
            for event in events { emitGap(event) }
            setSourceNotice(source, nil)
            metrics.clearInput(source)
        } else {
            mutedSources.remove(source)
            if source == .microphone {
                do { try openMicrophone(metrics: metrics) }
                catch {
                    let events = gapBoundaries.lose(.microphone, reason: .microphoneUnavailable,
                                                    stats: metrics.snapshot().microphone, openedAt: now, now: now)
                    for event in events { emitGap(event) }
                    setSourceNotice(.microphone, describe(error))
                }
            } else {
                checkDesktop(metrics: metrics, now: now)
                if desktopTap == nil && !missingSources.contains(.desktop) {
                    let events = gapBoundaries.lose(.desktop, reason: .tapUnavailable,
                                                    stats: metrics.snapshot().desktop, openedAt: now, now: now)
                    for event in events { emitGap(event) }
                    if sourceNotices[.desktop] == nil {
                        setSourceNotice(.desktop, ui("App unavailable. Pause to choose another app.",
                                                     "Ứng dụng không khả dụng. Tạm dừng để chọn ứng dụng khác."))
                    }
                }
            }
        }
        stats = metrics.snapshot()
    }

    private func monitor() {
        phase = .running
        refreshTask = Task { [weak self] in
            var nextHealthCheck: TimeInterval = 0
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(200))
                guard let self, let metrics = self.metrics, !Task.isCancelled else { return }
                self.stats = metrics.snapshot()
                guard self.stream == nil else { continue }
                if let event = self.gapBoundaries.recover(.desktop, stats: self.stats.desktop,
                                                          openedAt: self.desktopOpenedAt) {
                    self.emitGap(event)
                }
                if let event = self.gapBoundaries.recover(.microphone, stats: self.stats.microphone,
                                                          openedAt: self.microphoneOpenedAt) {
                    self.emitGap(event)
                }
                let now = AudioHostClock.now()
                guard now >= nextHealthCheck else { continue }
                nextHealthCheck = now + 1
                if !self.mutedSources.contains(.desktop) { self.checkDesktop(metrics: metrics, now: now) }
                if !self.mutedSources.contains(.microphone) { self.checkMicrophone(metrics: metrics, now: now) }
                self.stats = metrics.snapshot()
            }
        }
    }

    private func checkDesktop(metrics: AudioMetrics, now: TimeInterval) {
        if mode == .system && !micOnly {
            if let tap = desktopTap {
                let playing = (try? AppAudioTap.audioProcesses(of: nil).contains(where: \.isRunningOutput)) ?? false
                if outputDevice != AppAudioTap.defaultDevice(kAudioHardwarePropertyDefaultOutputDevice) {
                    loseDesktop(.outputDeviceChanged, metrics: metrics)
                } else if !tap.isAlive || CaptureHealth.isStalled(stats.desktop, since: desktopOpenedAt, now: now, expectsSamples: playing) {
                    loseDesktop(.tapUnavailable, metrics: metrics)
                } else {
                    if !playing { gapBoundaries.observeIdle(.desktop, at: now) }
                    return
                }
            }
            do { try openSystemAudio(metrics: metrics) }
            catch { setSourceNotice(.desktop, describe(error)) }
            return
        }
        guard let target = activeTarget else { return }
        do {
            let targetIsRunning = isRunning(target)
            if targetIsRunning && !requiresReselection { rememberPeers(of: target) }
            if let tap = desktopTap {
                if !targetIsRunning {
                    loseDesktop(.appExited, metrics: metrics)
                } else {
                    let processes = try AppAudioTap.audioProcesses(of: target.pid)
                    let listed = Dictionary(uniqueKeysWithValues: processes.map { ($0.object, $0.pid) })
                    let playing = processes.filter(\.isRunningOutput)
                    if tap.processIDs.contains(where: { listed[$0.key] != $0.value })
                        || playing.contains(where: { tap.processIDs[$0.object] != $0.pid }) {
                        loseDesktop(.audioProcessChanged, metrics: metrics)
                    } else if outputDevice != AppAudioTap.defaultDevice(kAudioHardwarePropertyDefaultOutputDevice) {
                        loseDesktop(.outputDeviceChanged, metrics: metrics)
                    } else if !tap.isAlive || CaptureHealth.isStalled(
                        stats.desktop, since: desktopOpenedAt, now: now, expectsSamples: !playing.isEmpty
                    ) {
                        loseDesktop(.tapUnavailable, metrics: metrics)
                    } else {
                        if playing.isEmpty { gapBoundaries.observeIdle(.desktop, at: now) }
                        return
                    }
                }
            }

            let candidate: AppChoice
            if targetIsRunning, !requiresReselection {
                candidate = target
            } else {
                let candidates = AppChoice.reconnectCandidates(for: target, in: runningApps(bundle: target.bundle))
                let replacement = AppChoice.automaticReplacement(from: candidates, knownPeers: knownPeers)
                if requiresReselection || (!candidates.isEmpty && replacement == nil) {
                    requiresReselection = true
                    if reconnectChoices != candidates { reconnectChoices = candidates }
                    setSourceNotice(.desktop, ui("Reselect \(target.name).", "Chọn lại tiến trình của \(target.name)."))
                    return
                }
                guard let unique = replacement else { return }
                candidate = unique
            }
            try openDesktop(for: candidate, metrics: metrics)
            activeTarget = candidate
            updateActiveSelection(candidate)
        } catch {
            loseDesktop(.tapUnavailable, metrics: metrics)
            setSourceNotice(.desktop, describe(error))
        }
    }

    private func rememberPeers(of target: AppChoice) {
        let peers = AppChoice.reconnectCandidates(for: target, in: runningApps(bundle: target.bundle))
        for peer in peers where !peer.isSameProcess(as: target) {
            if !knownPeers.contains(where: { $0.isSameProcess(as: peer) }) { knownPeers.append(peer) }
        }
    }

    func reconnect(to choice: AppChoice) {
        guard phase == .running, !mutedSources.contains(.desktop), requiresReselection, let target = activeTarget,
              choice.isSameInstallation(as: target), isRunning(choice) else { return }
        requiresReselection = false
        reconnectChoices = []
        activeTarget = choice
        updateActiveSelection(choice)
    }

    private func updateActiveSelection(_ target: AppChoice) {
        guard selectedApp?.isSameProcess(as: target) != true else { return }
        apps = runningApps()
        selection = target.pid
    }

    private func loseDesktop(_ reason: CaptureGapReason, metrics: AudioMetrics) {
        let tap = desktopTap
        let events = gapBoundaries.loseDesktop(reason: reason, openedAt: desktopOpenedAt,
                                               clock: { AudioHostClock.now() },
                                               stop: { tap?.stop() }, snapshot: { metrics.snapshot().desktop })
        desktopTap = nil
        for event in events { emitGap(event) }
        metrics.beginInput(.desktop)
        setSourceNotice(.desktop, mode == .system ? ui("Reconnecting system audio.", "Đang kết nối lại âm thanh hệ thống.") : ui("Reconnecting app audio.", "Đang kết nối lại tiếng ứng dụng đã chọn."))
    }

    private func checkMicrophone(metrics: AudioMetrics, now: TimeInterval) {
        let routeChanged = microphoneChanged
            || inputDevice != AppAudioTap.defaultDevice(kAudioHardwarePropertyDefaultInputDevice)
        if let microphoneEngine, !routeChanged, microphoneEngine.isRunning,
           !CaptureHealth.isStalled(stats.microphone, since: microphoneOpenedAt, now: now, expectsSamples: true) {
            return
        }
        closeMicrophone()
        let events = gapBoundaries.lose(.microphone, reason: routeChanged ? .inputDeviceChanged : .microphoneUnavailable,
                                        stats: metrics.snapshot().microphone, openedAt: microphoneOpenedAt,
                                        now: AudioHostClock.now())
        for event in events { emitGap(event) }
        metrics.beginInput(.microphone)
        setSourceNotice(.microphone, ui("Reconnecting microphone.", "Đang kết nối lại micro."))
        do { try openMicrophone(metrics: metrics) }
        catch { setSourceNotice(.microphone, ui("Microphone disconnected. \(describe(error))", "Mất micro. \(describe(error))")) }
    }

    private func emitGap(_ event: CaptureGapEvent) {
        switch event {
        case .began(let source, _, _):
            missingSources.insert(source)
        case .ended(let source, _):
            missingSources.remove(source)
            setSourceNotice(source, nil)
        }
        onGap?(event)
    }

    private func setSourceNotice(_ source: AudioSource, _ message: String?) {
        sourceNotices[source] = message
        let messages = AudioSource.allCases.compactMap { sourceNotices[$0] }
        let combined = messages.isEmpty ? nil : messages.joined(separator: " ")
        if notice != combined { notice = combined }
    }

    private func directFilter(for target: AppChoice) async throws -> SCContentFilter {
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: false)
        guard let application = content.applications.first(where: {
            $0.processID == target.pid && $0.bundleIdentifier == target.bundle
        }) else {
            throw CaptureIssue(ui("ScreenCaptureKit cannot find \(target.name). Open an app window and refresh.", "ScreenCaptureKit chưa thấy \(target.name). Mở một cửa sổ của ứng dụng rồi làm mới danh sách."))
        }
        let window = content.windows.first { $0.isOnScreen && $0.owningApplication?.processID == target.pid }
        let display = window.flatMap { window in
            content.displays.max { a, b in
                intersectionArea(a.frame, window.frame) < intersectionArea(b.frame, window.frame)
            }
        } ?? content.displays.first(where: { $0.displayID == CGMainDisplayID() }) ?? content.displays.first
        guard let display else { throw CaptureIssue(ui("Connect or wake a display and try again.", "Không có màn hình khả dụng. Kết nối hoặc đánh thức màn hình rồi thử lại.")) }
        return SCContentFilter(display: display, including: [application], exceptingWindows: [])
    }

    private func systemFilter(for target: AppChoice) async throws -> SCContentFilter {
        let picker = SCContentSharingPicker.shared
        var config = SCContentSharingPickerConfiguration()
        config.allowedPickerModes = .singleApplication
        config.allowsChangingSelectedContent = false
        config.excludedBundleIDs = [Bundle.main.bundleIdentifier].compactMap { $0 }
        picker.defaultConfiguration = config
        picker.isActive = true
        let filter: SCContentFilter = try await withCheckedThrowingContinuation { continuation in
            let observer = PickerObserver { result in continuation.resume(with: result) }
            pickerObserver = observer
            picker.add(observer)
            picker.present(using: .application)
        }
        if #available(macOS 15.2, *),
           !filter.includedApplications.contains(where: { $0.processID == target.pid }) {
            throw CaptureIssue(ui("Choose \(target.name) in the macOS picker to match Meeting Trans.", "Trong bộ chọn macOS, hãy chọn đúng \(target.name) đã chọn trong Meeting Trans."))
        }
        return filter
    }

    func stop() async {
        guard phase == .running else { return }
        phase = .stopping
        if metrics != nil && stream == nil {
            desktopTap?.stop()
            closeMicrophone()
            finish(reason: "stopped")
            return
        }
        do {
            try await stream?.stopCapture()
            finish(reason: "stopped")
        } catch {
            finish(reason: "stop error")
            notice = describe(error)
        }
    }

    private func finish(reason: String) {
        refreshTask?.cancel()
        refreshTask = nil
        if let metrics { stats = metrics.freeze() }
        let stoppedAt = AudioHostClock.now()
        let desktopEvents = gapBoundaries.stop(.desktop, stats: stats.desktop, openedAt: desktopOpenedAt, now: stoppedAt)
        let micEvents = gapBoundaries.stop(.microphone, stats: stats.microphone,
                                           openedAt: microphoneOpenedAt, now: stoppedAt)
        for event in desktopEvents + micEvents { emitGap(event) }
        if let evidenceURL, let startedAt, !isPreview {
            do {
                let event = Evidence(run: attempt, startedAt: startedAt, endedAt: Date(),
                                     mode: micOnly ? "microphone-diagnostic" : stream == nil ? "coreaudio-tap" : "screencapturekit",
                                     target: activeTarget?.bundle, pid: activeTarget?.pid,
                                     reason: reason, stats: stats)
                let encoder = JSONEncoder()
                encoder.dateEncodingStrategy = .iso8601
                encoder.outputFormatting = .sortedKeys
                let line = try encoder.encode(event) + Data([10])
                if !FileManager.default.fileExists(atPath: evidenceURL.path) {
                    try line.write(to: evidenceURL, options: .atomic)
                } else {
                    let handle = try FileHandle(forWritingTo: evidenceURL)
                    defer { try? handle.close() }
                    try handle.seekToEnd()
                    try handle.write(contentsOf: line)
                }
            } catch {
                notice = "Could not write test metrics. \(error.localizedDescription)"
            }
        }
        stream = nil
        desktopTap = nil
        metrics = nil
        if let pickerObserver {
            let picker = SCContentSharingPicker.shared
            picker.remove(pickerObserver)
            picker.isActive = false
            self.pickerObserver = nil
        }
        startedAt = nil
        activeTarget = nil
        mutedSources = []
        knownPeers = []
        requiresReselection = false
        reconnectChoices = []
        onGap = nil
        if isPreview { stats = CaptureStats() }
        isPreview = false
        micOnly = false
        phase = .stopped
    }

    private func microphoneAllowed() async -> Bool {
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized: true
        case .notDetermined: await AVCaptureDevice.requestAccess(for: .audio)
        default: false
        }
    }

    private func describe(_ error: Error) -> String {
        let value = error as NSError
        let details = "\(value.localizedDescription) (\(value.domain) \(value.code))."
        if value.domain == SCStreamErrorDomain {
            switch value.code {
            case -3801, -3803:
                return ui("Use the macOS app picker or grant Screen & System Audio Recording access in System Settings. Reopen the app if asked. \(details)", "Chọn ứng dụng qua macOS hoặc cấp quyền Screen & System Audio Recording cho Meeting Trans trong Cài đặt hệ thống. Mở lại app nếu được yêu cầu. \(details)")
            case -3820:
                return "Check Microphone permissions and select an input in System Settings → Sound → Input. \(details)"
            default:
                return "Check that the selected app and its window are open, then refresh and retry. \(details)"
            }
        }
        return error is CaptureIssue ? error.localizedDescription : details
    }

    private func intersectionArea(_ a: CGRect, _ b: CGRect) -> CGFloat {
        let intersection = a.intersection(b)
        return intersection.isNull ? 0 : intersection.width * intersection.height
    }
}

private final class PickerObserver: NSObject, SCContentSharingPickerObserver {
    private let lock = NSLock()
    private var callback: ((Result<SCContentFilter, Error>) -> Void)?

    init(callback: @escaping (Result<SCContentFilter, Error>) -> Void) {
        self.callback = callback
    }

    func contentSharingPicker(_ picker: SCContentSharingPicker, didCancelFor stream: SCStream?) {
        complete(.failure(CaptureIssue(ui("App selection canceled.", "Đã hủy chọn ứng dụng trong macOS."))))
    }

    func contentSharingPicker(_ picker: SCContentSharingPicker, didUpdateWith filter: SCContentFilter,
                              for stream: SCStream?) {
        complete(.success(filter))
    }

    func contentSharingPickerStartDidFailWithError(_ error: Error) {
        complete(.failure(error))
    }

    private func complete(_ result: Result<SCContentFilter, Error>) {
        lock.lock()
        let action = callback
        callback = nil
        lock.unlock()
        action?(result)
    }
}

struct CaptureIssue: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}

private struct Evidence: Encodable {
    let run: Int
    let startedAt: Date
    let endedAt: Date
    let mode: String
    let target: String?
    let pid: pid_t?
    let reason: String
    let stats: CaptureStats
}
