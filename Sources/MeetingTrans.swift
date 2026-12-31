import SwiftUI

@main
struct MeetingTrans: App {
    @NSApplicationDelegateAdaptor(MonitorAppDelegate.self) private var appDelegate
    @StateObject private var model = CaptureModel()
    @StateObject private var meetings = Self.makeMeetingModel()
    @StateObject private var floating = FloatingPanelController()
    @StateObject private var panelComposer = ReplyComposerPresentation()
    @StateObject private var transcriptEdits = TranscriptEditPresentation()

    var body: some Scene {
        Window("Meeting Trans", id: "monitor") {
            Group {
                if model.isTestMode {
                    DiagnosticView(model: model)
                } else {
                    MeetingWindowContent(capture: model, meetings: meetings, floating: floating,
                                         panelComposer: panelComposer, transcriptEdits: transcriptEdits)
                        .preferredColorScheme(.light)
                }
            }
            .frame(minWidth: model.isTestMode ? 600 : 1000, minHeight: model.isTestMode ? 520 : 640)
            .task { await meetings.loadHistory() }
            .onAppear {
                appDelegate.prepareToQuit = finishCapture
                appDelegate.hasPendingMeeting = { [weak meetings] in
                    guard let meetings else { return false }
                    return meetings.phase != .idle || meetings.isBusy
                }
                appDelegate.reopenMain = { [weak floating] in floating?.showMain() }
                appDelegate.quitStateChanged = { [weak floating] pending in
                    floating?.quitPending = pending
                }
            }
        }
        .defaultSize(width: model.isTestMode ? 760 : 1160, height: 760)
        .windowResizability(.contentMinSize)
        .commands {
            if !model.isTestMode {
                CommandGroup(after: .windowArrangement) {
                    Button(ui("Open main window", "Mở cửa sổ chính"), action: floating.showMain)
                    Button(ui("Open floating captions", "Mở cửa sổ nổi"), action: floating.show)
                        .disabled(meetings.activeMeeting == nil)
                }
            }
        }
    }

    @MainActor
    private func finishCapture() async -> Bool {
        if model.isTestMode || model.isPreview {
            await model.stop()
        }
        return await meetings.shutdown(capture: model.isTestMode ? nil : model)
    }

    @MainActor
    private static func makeMeetingModel() -> MeetingModel {
        let store = meetingStore()
        let saved = UserDefaults.standard.string(forKey: "translationProvider")
        let provider = saved.flatMap(TranslationProvider.init(rawValue:)).flatMap { $0 == .cloud ? nil : $0 } ?? .hyMT
        let model = MeetingModel(store: store, initialProvider: provider, makeArchive: { meeting, onFailure in
            try await AudioArchive.open(meetingID: meeting.id, store: store, mode: meeting.mode, onFailure: onFailure)
        })
        model.selectOutputs([.english, .vietnamese])
        return model
    }

    private static func meetingStore() -> MeetingStore {
        let args = ProcessInfo.processInfo.arguments
        if let index = args.firstIndex(of: "--meeting-store"), args.indices.contains(index + 1) {
            return MeetingStore(folder: URL(fileURLWithPath: args[index + 1], isDirectory: true))
        }
        return .local()
    }
}

struct CaptureReselectionMenu: View {
    @ObservedObject var capture: CaptureModel

    var body: some View {
        Menu(ui("Reselect process", "Chọn lại tiến trình")) { CaptureReselectionActions(capture: capture) }
            .disabled(capture.reconnectChoices.isEmpty)
            .fixedSize()
    }
}

@MainActor
private final class MonitorAppDelegate: NSObject, NSApplicationDelegate {
    var prepareToQuit: (@MainActor () async -> Bool)?
    var hasPendingMeeting: () -> Bool = { false }
    var reopenMain: (() -> Void)?
    var quitStateChanged: (Bool) -> Void = { _ in }
    private var quitPending = false

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        !hasPendingMeeting()
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
        guard let reopenMain else { return true }
        reopenMain()
        return false
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard !quitPending else { return .terminateLater }
        guard let prepareToQuit else { return .terminateNow }
        quitPending = true
        quitStateChanged(true)
        Task { @MainActor in
            if hasPendingMeeting() {
                let alert = NSAlert()
                alert.messageText = ui("Stop and save the meeting before quitting?", "Dừng và lưu cuộc họp trước khi thoát?")
                alert.informativeText = ui("Meeting Trans will wait for local changes to finish saving.", "Meeting Trans sẽ đợi lưu dữ liệu trên máy trước khi thoát.")
                alert.addButton(withTitle: ui("Stop, save and quit", "Dừng, lưu và thoát"))
                alert.addButton(withTitle: ui("Return to meeting", "Quay lại cuộc họp"))
                alert.buttons[0].keyEquivalent = ""
                alert.buttons[1].keyEquivalent = "\r"
                guard alert.runModal() == .alertFirstButtonReturn else {
                    finishQuit(sender, allow: false)
                    return
                }
            }
            let saved = await prepareToQuit()
            finishQuit(sender, allow: saved)
            if !saved {
                reopenMain?()
                sender.activate()
            }
        }
        return .terminateLater
    }

    private func finishQuit(_ sender: NSApplication, allow: Bool) {
        guard quitPending else { return }
        quitPending = false
        quitStateChanged(false)
        sender.reply(toApplicationShouldTerminate: allow)
    }
}

private struct MeetingWindowContent: View {
    @AppStorage(InterfaceLanguage.key) private var interfaceLanguage = InterfaceLanguage.english
    @Environment(\.openWindow) private var openWindow
    @ObservedObject var capture: CaptureModel
    @ObservedObject var meetings: MeetingModel
    @ObservedObject var floating: FloatingPanelController
    let panelComposer: ReplyComposerPresentation
    let transcriptEdits: TranscriptEditPresentation

    var body: some View {
        MainMeetingView(capture: capture, meetings: meetings, playback: meetings.playback,
                        transcriptEdits: transcriptEdits, showFloating: floating.show)
            .environment(\.locale, interfaceLanguage.locale)
            .id(interfaceLanguage)
            .onChange(of: meetings.mode, initial: true) { _, mode in capture.setMode(mode) }
            .background {
                MainWindowAttachment { window in
                    floating.attachMainWindow(window)
                    let reopen = openWindow
                    floating.configure(
                        model: meetings, capture: capture,
                        controls: FloatingSessionControls(
                            pauseTitle: { [weak meetings] in meetings?.pauseTitle },
                            togglePause: { [weak meetings] in await meetings?.togglePause() },
                            stop: { [weak meetings] in await meetings?.stop() }
                        ),
                        composer: FloatingComposer(
                            content: AnyView(ReplyComposer(model: meetings, presentation: panelComposer, appearance: .dark)),
                            open: { panelComposer.open(returnFocus: $0) },
                            collapse: { panelComposer.collapse(restoreFocus: false) }
                        ),
                        transcriptEdits: transcriptEdits,
                        reopenMain: { reopen(id: "monitor") }
                    )
                }
            }
    }
}

private struct MainWindowAttachment: NSViewRepresentable {
    let attach: (NSWindow) -> Void

    final class Probe: NSView {
        var attach: ((NSWindow) -> Void)?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if let window { attach?(window) }
        }
    }

    func makeNSView(context: Context) -> Probe {
        let view = Probe()
        view.attach = attach
        return view
    }

    func updateNSView(_ view: Probe, context: Context) { view.attach = attach }
}

private struct MeterView: View {
    let title: String
    let tint: Color
    let stats: SourceStats
    let running: Bool
    let detailed: Bool
    var source: AudioSource = .microphone
    var checkingLevel = false
    var speechDetected = false
    var unavailable = false
    var deviceName: String?

    var body: some View {
        TimelineView(.periodic(from: .now, by: 0.2)) { _ in
            let recent = ProcessInfo.processInfo.systemUptime - (stats.lastArrival ?? -.infinity) < 0.8
            let db = running && recent ? max(-60, 20 * log10(max(stats.rms, 0.001))) : -60
            let level = db > -60 ? String(format: "%.1f dBFS", db) : "≤ −60 dBFS"
            let speaking = running && recent && !checkingLevel && !unavailable && speechDetected
            let status: String = {
                if unavailable { return ui("Offline", "Mất nguồn") }
                if !running { return ui("Inactive", "Chưa thu") }
                if !recent { return source == .desktop ? ui("Silent", "Im lặng") : ui("Waiting", "Chờ tín hiệu") }
                if checkingLevel { return db > -60 ? level : ui("Silent", "Im lặng") }
                if speaking { return ui("Speaking", "Có lời nói") }
                return db > -60 ? ui("No speech", "Chưa rõ lời") : ui("Silent", "Im lặng")
            }()
            let bar = ProgressView(value: min(1, (db + 60) / 60))
                .tint(tint)
                .accessibilityLabel(ui("\(title) level", "Mức \(title)"))
            if !detailed {
                HStack(spacing: 7) {
                    Text(title).fontWeight(.medium).lineLimit(1)
                        .foregroundStyle(speaking ? tint : MeetingPalette.muted)
                    if checkingLevel || speaking {
                        bar.controlSize(.small).frame(width: 30)
                    } else {
                        Capsule().fill(.quaternary).frame(width: 30, height: 4)
                    }
                    Text(status)
                        .monospacedDigit()
                        .foregroundStyle(unavailable ? Color.orange : speaking ? tint : .secondary)
                        .frame(width: 76, alignment: .leading)
                }
                .font(.system(size: 12))
                .fixedSize()
                .background {
                    RoundedRectangle(cornerRadius: 6)
                        .fill(tint.opacity(speaking ? 0.13 : 0))
                        .padding(.horizontal, -3).padding(.vertical, -5)
                }
                .animation(.easeOut(duration: 0.12), value: speaking)
                .accessibilityElement(children: .combine)
                .help([deviceName, running && recent ? level : nil, status].compactMap { $0 }.joined(separator: " · "))
            } else {
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text(title).fontWeight(.medium)
                        Spacer()
                        Text(level).monospacedDigit().foregroundStyle(.secondary)
                    }
                    bar
                    HStack(spacing: 10) {
                        Text("\(stats.buffers) buffers")
                        Text("\(stats.frames) khung")
                        Text(ui("\(stats.nonSilentBuffers) with signal", "\(stats.nonSilentBuffers) có tín hiệu"))
                        if stats.unreadableBuffers > 0 { Text(ui("\(stats.unreadableBuffers) unreadable", "\(stats.unreadableBuffers) không đọc được")) }
                        Spacer()
                        if let first = stats.firstPTS, let last = stats.lastPTS {
                            Text(String(format: "PTS %.2f s", last - first))
                                .accessibilityLabel(String(format: "Presentation timestamp span %.2f seconds", last - first))
                        }
                    }
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
                    if running && !recent {
                        Text(stats.buffers == 0 ? ui("Waiting for audio", "Đang chờ mẫu âm thanh") : ui("No new samples", "Không nhận được mẫu mới"))
                            .font(.caption).foregroundStyle(.orange)
                    } else if running && db == -60 {
                        Text(ui("Silent", "Im lặng")).font(.caption).foregroundStyle(.secondary)
                    }
                }
                .padding(12)
                .background(.quaternary.opacity(0.35), in: RoundedRectangle(cornerRadius: 9))
            }
        }
    }
}

private struct MainMeetingView: View {
    @ObservedObject var capture: CaptureModel
    @ObservedObject var meetings: MeetingModel
    @ObservedObject var playback: MeetingPlayback
    @ObservedObject var transcriptEdits: TranscriptEditPresentation
    let showFloating: () -> Void
    @StateObject private var composer = ReplyComposerPresentation()
    @State private var pendingDeletion: Meeting?
    @State private var startingPreview = false
    @State private var testingTranslation = false
    @State private var modelReady = HYModel.installed
    @State private var download: Task<Void, Never>?
    @State private var downloadError: String?
    private var needsModel: Bool { meetings.provider == .hyMT && !modelReady }
    @State private var sampleResult: String?

    private var isLivePage: Bool { meetings.selectedMeeting == meetings.activeMeeting }
    private var hasLiveMeeting: Bool { meetings.activeMeeting != nil }
    private var isPlaybackLocked: Bool { meetings.isPlaybackLocked || startingPreview || capture.isPreview }
    private var canEdit: Bool {
        capture.canChoose && meetings.phase == .idle && !meetings.isBusy
            && !meetings.isShuttingDown && !meetings.isLoadingHistory && !startingPreview
    }
    private var canStart: Bool { canEdit && capture.canStart(meetings.mode) }

    var body: some View {
        HStack(spacing: 0) {
            MeetingSidebar(
                history: meetings.meetings.filter { $0.id != meetings.activeMeeting },
                selection: meetings.selectedMeeting,
                liveID: meetings.activeMeeting,
                mode: $meetings.mode,
                capture: capture,
                canChooseSource: canEdit || (meetings.phase == .paused && meetings.mode.requiresAppSelection
                    && capture.canChoose && !meetings.isBusy && !meetings.isShuttingDown),
                select: { meetings.selectedMeeting = $0 }
            )
            VStack(spacing: 0) {
                MeetingHeader(title: title, subtitle: subtitle, status: headerActions)
                if isLivePage { liveSetup }
                if needsModel {
                    MeetingNotice(message: downloadError ?? (download == nil
                        ? ui("Offline translation needs HY-MT from Tencent via Hugging Face (1.13 GB). Review the terms before downloading.", "Dịch ngoại tuyến cần tải HY-MT từ Tencent qua Hugging Face (1,13 GB). Xem điều khoản trước khi tải.")
                        : ui("Downloading and verifying HY-MT (1.13 GB)…", "Đang tải và kiểm tra HY-MT (1,13 GB)…"))) {
                        if let download {
                            ProgressView().controlSize(.small)
                            Button(ui("Cancel", "Hủy")) { download.cancel() }
                        } else {
                            Link(ui("Terms", "Điều khoản"), destination: HYModel.license)
                            Button(ui("Download HY-MT", "Tải HY-MT")) { downloadModel() }
                            Button(ui("Transcribe only", "Chỉ chép lời")) { meetings.selectProvider(.off) }
                        }
                    }.padding(.horizontal, 30)
                }
                notices
                firstReplyTarget
                if let meeting = meetings.showing {
                    HStack {
                        if isLivePage {
                            Toggle(ui("Auto-scroll", "Tự động cuộn"), isOn: $meetings.autoScroll)
                                .toggleStyle(.switch).controlSize(.small)
                                .fixedSize()
                        }
                        translationRetry
                        backlogMenu
                        TranscriptEditFeedback(edits: transcriptEdits, meetingID: meeting.id)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 30)
                }
                if isLivePage && capture.isPreview {
                    Text(ui("Checking audio levels. Background noise can move the meter. Click Start to record and transcribe.", "Đang thử mức âm. Thanh đo phản ứng cả với tiếng nền. Bấm Bắt đầu để ghi và chép lời."))
                        .foregroundStyle(MeetingPalette.muted)
                        .padding(.horizontal, 44).padding(.top, 14)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                } else {
                    TranscriptView(model: meetings, edits: transcriptEdits, rowAction: transcriptAction)
                }
                if isLivePage && hasLiveMeeting {
                    ReplyComposer(model: meetings, presentation: composer)
                        .padding(.horizontal, 24)
                } else if let meeting = meetings.showing {
                    MeetingHistoryPlaybackControls(
                        playback: playback, meeting: meeting, isCaptureLocked: isPlaybackLocked,
                        isSelectedMeetingActive: false
                    )
                    .id(meeting.id)
                    .padding(.horizontal, 24)
                    .padding(.vertical, 8)
                }
                MeetingBottomBar { footer }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Color.white)
        }
        .alert(ui("Test translation · English → Vietnamese", "Dịch thử · Anh → Việt"), isPresented: Binding(
            get: { sampleResult != nil }, set: { if !$0 { sampleResult = nil } }
        )) { Button(ui("Close", "Đóng")) { sampleResult = nil } }
        message: { Text(sampleResult ?? "") }
        .alert(ui("Delete meeting?", "Xóa cuộc họp?"), isPresented: Binding(
            get: { pendingDeletion != nil }, set: { if !$0 { pendingDeletion = nil } }
        ), presenting: pendingDeletion) { meeting in
            Button(ui("Delete", "Xóa"), role: .destructive) {
                Task { await meetings.deleteMeeting(meeting.id) }
            }
            Button(ui("Cancel", "Hủy"), role: .cancel) {}
        } message: { meeting in
            Text(ui("Delete “\(meeting.displayTitle)” and its audio, transcript and translations?", "Xóa “\(meeting.displayTitle)” cùng âm thanh, lời thoại và bản dịch đã lưu?"))
        }
        .onChange(of: meetings.selectedMeeting) { _, id in
            if id != meetings.activeMeeting { composer.collapse(restoreFocus: false) }
        }
        .onChange(of: meetings.activeMeeting) { _, id in
            if id == nil { composer.collapse(restoreFocus: false) }
        }
    }

    private var headerActions: some View {
        HStack(spacing: 8) {
            sessionStatus
            if hasLiveMeeting {
                Button(action: showFloating) {
                    Label(ui("Float", "Mở nổi"), systemImage: "macwindow.on.rectangle")
                }
                .buttonStyle(MeetingButtonStyle(tone: .accent))
            }
        }
    }

    private func transcriptAction(_ meeting: Meeting, _ segment: Segment) -> TranscriptRow.Action? {
        guard meeting.id != meetings.activeMeeting, !isPlaybackLocked,
              playback.canPlaySentence(segment, meetingID: meeting.id) else { return nil }
        let playing = playback.activeSegmentID == segment.id
        return TranscriptRow.Action(
            title: playing ? ui("Stop playback", "Dừng phát") : ui("Replay", "Nghe lại"),
            symbol: playing ? "stop.circle.fill" : "play.circle",
            highlighted: playing
        ) {
            playback.toggleSentence(segment, meetingID: meeting.id)
        }
    }

    private var title: String {
        if isLivePage { return hasLiveMeeting ? ui("Live meeting", "Cuộc họp đang diễn ra") : ui("New meeting", "Cuộc họp mới") }
        return meetings.showing?.displayTitle ?? ui("History", "Lịch sử")
    }

    private var subtitle: String {
        if isLivePage || meetings.showing == nil {
            let mode = meetings.showing?.mode ?? meetings.mode
            let app = mode.requiresAppSelection ? capture.selectedApp?.name : nil
            return meetings.sourceDescription(appName: app)
        }
        return ui("Transcript · Saved locally", "Bản ghi lời thoại · Lưu trên máy")
    }

    private var sessionStatus: some View {
        TimelineView(.periodic(from: .now, by: 1)) { _ in
            let status: MeetingSessionStatus = if let meeting = meetings.showing, !isLivePage {
                .neutral(meeting.archivedDuration.map(meetingClock) ?? ui("History", "Lịch sử"))
            } else if meetings.phase == .recording {
                .recording(meetings.elapsedSeconds)
            } else if startingPreview {
                .neutral(ui("Preparing audio check", "Đang chuẩn bị thử mức âm"))
            } else if capture.isPreview {
                .neutral(ui("Checking audio", "Đang thử mức âm"))
            } else if meetings.phase == .paused {
                .neutral(ui("Paused  \(meetingClock(meetings.elapsedSeconds))", "Tạm dừng  \(meetingClock(meetings.elapsedSeconds))"))
            } else {
                .neutral(meetings.phase.label)
            }
            MeetingStatusBadge(status: status)
        }
    }

    private var liveSetup: some View {
        VStack(alignment: .leading, spacing: 10) {
            if meetings.mode == .system && (!hasLiveMeeting || meetings.phase == .paused) {
                Label(ui("Records your mic and all system audio, including notifications and other apps.",
                         "Thu micro và toàn bộ âm thanh máy, kể cả thông báo và các ứng dụng khác."),
                      systemImage: "speaker.wave.2")
                    .font(.system(size: 12)).foregroundStyle(MeetingPalette.muted)
                    .fixedSize(horizontal: false, vertical: true)
            } else if meetings.mode.requiresAppSelection && (!hasLiveMeeting || meetings.phase == .paused) {
                if capture.selectedApp == nil {
                    Text(ui("Choose a running app under Audio source in the sidebar.",
                            "Chọn ứng dụng đang chạy trong mục Nguồn âm thanh ở thanh bên."))
                        .font(.system(size: 12)).foregroundStyle(MeetingPalette.muted)
                } else if capture.selectedApp?.isBrowser == true {
                    Text(ui("Audio from all tabs in this browser may be recorded.",
                            "Có thể thu âm thanh từ mọi tab trong trình duyệt này."))
                        .font(.system(size: 12)).foregroundStyle(MeetingPalette.muted)
                }
            }
            HStack(spacing: 8) {
                if meetings.mode.needsAppAudio {
                    compactMeter(meetings.mode.desktopLabel,
                                 source: .desktop, tint: MeetingPalette.accent, stats: capture.stats.desktop)
                }
                compactMeter(ui("Mic", "Micro"), source: .microphone, tint: MeetingPalette.reply,
                             stats: capture.stats.microphone)
                    .accessibilityHint(capture.microphoneName)
                Toggle(isOn: $meetings.denoiseMicrophone) {
                    Label(ui("Mic filter", "Lọc mic"), systemImage: meetings.denoiseMicrophone ? "checkmark.circle.fill" : "circle")
                }
                .toggleStyle(.button)
                .controlSize(.small)
                .fixedSize()
                .accessibilityLabel(ui("Microphone noise reduction", "Khử nhiễu mic"))
                .help(meetings.denoiseMicrophone ? ui("Microphone noise reduction is on. Click to turn off.", "Đang khử nhiễu mic · Bấm để tắt") : ui("Enable microphone noise reduction", "Bật khử nhiễu mic"))
                Spacer(minLength: 0)
                CaptionPicker(model: meetings)
                translationMenu.layoutPriority(1)
            }
        }
        .padding(.horizontal, 30)
        .padding(.bottom, 6)
    }

    private func compactMeter(_ title: String, source: AudioSource, tint: Color, stats: SourceStats) -> some View {
        MeterView(title: title, tint: tint, stats: stats,
                  running: capture.phase == .running && !capture.missingSources.contains(source), detailed: false,
                  source: source, checkingLevel: capture.isPreview,
                  speechDetected: meetings.speakingSources.contains(source),
                  unavailable: capture.phase == .running && capture.missingSources.contains(source),
                  deviceName: source == .microphone ? capture.microphoneName : capture.selectedApp?.title)
    }

    private var translationMenu: some View {
        let label = meetings.provider.title
        return Menu {
            TranslationOptions(model: meetings)
            if meetings.translationEnabled {
                Button(ui("Translate a sample", "Dịch thử một câu")) { testTranslation() }.disabled(testingTranslation || needsModel)
            }
        } label: {
            HStack(spacing: 5) {
                Image(systemName: "slider.horizontal.3")
                Text(meetings.provider == .hyMT ? "HY-MT" : meetings.provider == .free ? "Google" :
                     ui("Translation off", "Tắt dịch"))
            }
            .font(.system(size: 12, weight: .medium))
            .foregroundStyle(MeetingPalette.original)
            .padding(.horizontal, 9).frame(height: 28)
            .background(MeetingPalette.muted.opacity(0.09), in: RoundedRectangle(cornerRadius: 8))
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .help(ui("Translator · \(label)", "Bộ dịch · \(label)"))
        .accessibilityLabel(ui("Translator · \(label)", "Bộ dịch · \(label)"))
    }

    private func downloadModel() {
        guard download == nil else { return }
        downloadError = nil
        download = Task {
            defer { download = nil }
            do {
                try await HYModel.download()
                modelReady = HYModel.installed
            } catch {
                if !Task.isCancelled { downloadError = ui("Cannot download HY-MT. ", "Không tải được HY-MT. ") + error.localizedDescription }
            }
        }
    }

    private func testTranslation() {
        testingTranslation = true
        Task {
            defer { testingTranslation = false }
            do {
                let translated = try await meetings.translateSample()
                sampleResult = "Can we start the meeting?\n\n" + translated
            } catch is CancellationError {
                return
            } catch { sampleResult = error.localizedDescription }
        }
    }

    @ViewBuilder private var notices: some View {
        if let failure = meetings.saveFailure {
            MeetingNotice(message: ui("Could not save all changes. \(failure) Check free space and write permissions.", "Cuộc họp chưa được lưu đầy đủ. \(failure) Kiểm tra dung lượng trống và quyền ghi.")) {
                Button(ui("Retry save", "Thử lưu lại")) { Task { await meetings.retrySaving() } }
                    .disabled(meetings.isRetryingSave || meetings.isShuttingDown)
            }
        } else if let notice = meetings.notice {
            MeetingNotice(message: notice) {
                if isLivePage && canStart { Button(ui("Retry", "Thử lại"), action: start) }
            }
        }
        if isLivePage, let notice = capture.notice {
            MeetingNotice(message: notice) {
                if canStart {
                    Button(ui("Retry", "Thử lại"), action: start)
                } else if canEdit {
                    Button(ui("Refresh sources", "Làm mới nguồn"), action: capture.refresh)
                }
                permissionMenu
            }
        }
        if isLivePage && capture.requiresReselection {
            MeetingNotice(message: ui("Reselect the process to resume app audio.", "Chọn lại tiến trình để tiếp tục thu tiếng ứng dụng.")) {
                CaptureReselectionMenu(capture: capture)
            }
        }
    }

    @ViewBuilder private var firstReplyTarget: some View {
        if meetings.needsFirstReplyTarget {
            HStack {
                Text(ui("Choose a language for pending Vietnamese replies", "Chọn đích cho lời Việt đang chờ"))
                Button(ui("Japanese", "Tiếng Nhật")) { meetings.chooseFirstReplyTarget(.japanese) }
                Button(MeetingLanguage.chinese.label) { meetings.chooseFirstReplyTarget(.chinese) }
                Button(MeetingLanguage.korean.label) { meetings.chooseFirstReplyTarget(.korean) }
                Button(ui("English", "Tiếng Anh")) { meetings.chooseFirstReplyTarget(.english) }
            }
            .font(.system(size: 13))
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 30)
            .padding(.bottom, 10)
        }
    }

    @ViewBuilder private var footer: some View {
        if isLivePage {
            if hasLiveMeeting {
                replyMenu
                if !composer.isExpanded {
                    Button { composer.open() } label: {
                        Label(ui("Draft reply", "Soạn câu trả lời"), systemImage: "keyboard")
                    }
                    .buttonStyle(MeetingButtonStyle(tone: .accent))
                }
            } else {
                permissionMenu
                if meetings.translationEnabled {
                    Button(testingTranslation ? ui("Translating…", "Đang dịch…") : ui("Test translation", "Dịch thử")) { testTranslation() }
                        .disabled(testingTranslation || needsModel)
                }
                Button(capture.isPreview ? ui("End check", "Kết thúc thử") : ui("Check audio", "Thử mức âm")) {
                    Task { await togglePreview() }
                }
                .disabled(!canStart && !(capture.isPreview && capture.phase == .running))
            }
            Spacer(minLength: 8)
            if hasLiveMeeting {
                if let title = meetings.pauseTitle {
                    Button(title) { Task { await meetings.togglePause() } }
                        .buttonStyle(MeetingButtonStyle(tone: .accent))
                        .disabled(!meetings.canControlCapture)
                }
                Button {
                    Task { await meetings.stop() }
                } label: {
                    Label(ui("Stop", "Dừng"), systemImage: "stop.fill")
                }
                .buttonStyle(MeetingButtonStyle(tone: .primary))
                .disabled(!meetings.canControlCapture)
            } else {
                Button(action: start) { Label(ui("Start", "Bắt đầu"), systemImage: "play.fill") }
                    .buttonStyle(MeetingButtonStyle(tone: .primary))
                    .keyboardShortcut(.defaultAction)
                    .disabled(needsModel || (!canStart && !(capture.isPreview && capture.phase == .running && !meetings.isShuttingDown)))
            }
        } else if let meeting = meetings.showing {
            translationMenu
            Spacer(minLength: 8)
            Button(ui("Delete meeting…", "Xóa cuộc họp…")) { pendingDeletion = meeting }
                .buttonStyle(MeetingButtonStyle(tone: .plain))
            .disabled(!meetings.canDeleteMeeting(meeting) || transcriptEdits.isWorking)
            Button(hasLiveMeeting ? ui("Back to meeting", "Trở lại cuộc họp") : ui("New meeting", "Cuộc họp mới")) {
                meetings.selectedMeeting = meetings.activeMeeting
            }
            .buttonStyle(MeetingButtonStyle(tone: .accent))
        }
    }

    private var replyMenu: some View {
        let auto = meetings.automaticReplyTarget.map { ui("Auto · \($0.label)", "Tự động · \($0.label)") } ?? ui("Auto", "Tự động")
        return HStack(spacing: 9) {
            Text(ui("Reply", "Trả lời")).fixedSize()
            Menu {
                Picker(ui("Translate my reply to", "Dịch lời tôi sang"), selection: Binding(
                    get: { meetings.replyOverride }, set: meetings.setReplyOverride
                )) {
                    Text(auto).tag(nil as MeetingLanguage?)
                    Text(ui("Japanese", "Tiếng Nhật")).tag(Optional(MeetingLanguage.japanese))
                    Text(MeetingLanguage.chinese.label).tag(Optional(MeetingLanguage.chinese))
                    Text(MeetingLanguage.korean.label).tag(Optional(MeetingLanguage.korean))
                    Text(ui("English", "Tiếng Anh")).tag(Optional(MeetingLanguage.english))
                }
                if meetings.mode.needsAppAudio {
                    Divider()
                    Text(ui("Mute your meeting mic before rehearsing", "Tắt mic trong ứng dụng họp trước khi nói nháp"))
                }
            } label: {
                Text(meetings.replyOverride?.label ?? auto)
            }
            .menuStyle(.borderlessButton)
            .foregroundStyle(MeetingPalette.accent)
            .padding(.horizontal, 10).padding(.vertical, 7)
            .background(MeetingPalette.accentBackground, in: RoundedRectangle(cornerRadius: 8))
            .fixedSize()
        }
    }

    @ViewBuilder private var translationRetry: some View {
        if let meeting = meetings.showing,
           meeting.segments.contains(where: { meetings.canRetryTranslation($0, in: meeting) && $0.translationState != .pending }) {
            Button(ui("Retry translation", "Thử dịch lại")) { meetings.retryTranslation(meeting: meeting.id) }
                .buttonStyle(MeetingButtonStyle(tone: .plain))
                .disabled(!meetings.translationEnabled)
        }
    }

    @ViewBuilder private var backlogMenu: some View {
        if let meeting = meetings.showing, !(meetings.transcriptionBacklog[meeting.id] ?? []).isEmpty {
            Menu(ui("Recover speech", "Chép bù")) {
                TranscriptBacklogActions(model: meetings, edits: transcriptEdits, meeting: meeting)
            }
            .fixedSize()
        }
    }

    private var permissionMenu: some View {
        Menu(ui("Permissions", "Cài đặt quyền")) { PermissionSettingsLinks(includesAppAudio: meetings.mode.needsAppAudio) }
            .menuStyle(.borderlessButton)
            .fixedSize()
    }

    private func start() {
        Task {
            if capture.isPreview {
                guard capture.phase == .running else { return }
                await capture.stop()
            }
            guard canStart else { return }
            await meetings.start(capture: capture)
        }
    }

    private func togglePreview() async {
        if capture.isPreview {
            await capture.stop()
            return
        }
        guard canStart else { return }
        startingPreview = true
        defer { startingPreview = false }
        playback.stop()
        await playback.waitUntilStopped()
        guard !meetings.isShuttingDown, canStart else { return }
        await capture.startAudioOnly(microphoneOnly: !meetings.mode.needsAppAudio, preview: true)
    }
}

private extension Meeting {
    var displayTitle: String {
        if let title, !title.isEmpty { return title }
        let locale = InterfaceLanguage.current.locale
        let date = startedAt.formatted(.dateTime.day().month(.abbreviated).year().locale(locale))
        let time = startedAt.formatted(.dateTime.hour().minute().locale(locale))
        return "\(date) · \(time)"
    }

    var archivedDuration: TimeInterval? {
        if let durationMS { return Double(durationMS) / 1_000 }
        return endedAt?.timeIntervalSince(startedAt) ?? segments.map(\.end).filter(\.isFinite).max()
    }
}

private struct MeetingSidebar: View {
    @AppStorage(InterfaceLanguage.key) private var interfaceLanguage = InterfaceLanguage.english
    let history: [Meeting]
    let selection: UUID?
    let liveID: UUID?
    @Binding var mode: InputMode
    @ObservedObject var capture: CaptureModel
    let canChooseSource: Bool
    let select: (UUID?) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 12) {
                Image(nsImage: NSApp.applicationIconImage)
                    .resizable().scaledToFit().frame(width: 40, height: 40)
                    .accessibilityHidden(true)
                Text("Meeting Trans").font(.system(size: 18, weight: .semibold)).fixedSize()
            }
            .padding(.horizontal, 8)
            .padding(.top, 6)
            .padding(.bottom, 30)

            sidebarButton(id: liveID) {
                Label(liveID == nil ? ui("New meeting", "Cuộc họp mới") : ui("Live", "Đang họp"),
                      systemImage: liveID == nil ? "plus" : "circle.fill")
                    .labelStyle(.titleAndIcon)
            }

            sidebarHeading(ui("HISTORY", "LỊCH SỬ")).padding(.top, 18)
            ScrollView {
                LazyVStack(spacing: 6) {
                    ForEach(history) { meeting in
                        sidebarButton(id: meeting.id) {
                            VStack(alignment: .leading, spacing: 6) {
                                Text(meeting.displayTitle)
                                Text(historyDetail(meeting))
                                    .font(.system(size: 12, weight: .regular))
                                    .foregroundStyle(MeetingPalette.sidebarMuted)
                            }
                        }
                    }
                }
            }
            .scrollIndicators(.automatic)

            Picker(selection: $interfaceLanguage) {
                Text("English").tag(InterfaceLanguage.english)
                Text("Tiếng Việt").tag(InterfaceLanguage.vietnamese)
            } label: {
                Image(systemName: "globe").accessibilityLabel(ui("App language", "Ngôn ngữ ứng dụng"))
            }
            .help(ui("App language", "Ngôn ngữ ứng dụng"))
            sidebarHeading(ui("AUDIO SOURCE", "NGUỒN ÂM THANH")).padding(.top, 22)
            Menu {
                if liveID == nil {
                    Button {
                        capture.setMode(.room)
                        mode = .room
                    } label: {
                        Label(ui("Mic only", "Chỉ micro"), systemImage: mode == .room ? "checkmark" : "mic")
                    }
                    Button {
                        capture.setMode(.system)
                        mode = .system
                    } label: {
                        Label(sourceLabel(.system), systemImage: mode == .system ? "checkmark" : "speaker.wave.2")
                    }
                }
                Section(ui("App + mic", "Ứng dụng + micro")) {
                    ForEach(availableApps) { app in
                        Button {
                            let input: InputMode = liveID == nil ? .application : mode
                            capture.chooseApp(app, for: input)
                            mode = capture.mode
                        } label: {
                            Label(appTitle(app), systemImage: mode.requiresAppSelection && capture.selection == app.pid
                                  ? "checkmark" : app.isBrowser ? "globe" : "macwindow")
                        }
                    }
                    if availableApps.isEmpty { Text(ui("No running apps", "Không có ứng dụng đang chạy")) }
                }
            } label: {
                Text(currentSource).lineLimit(1).truncationMode(.middle)
            }
            .menuStyle(.borderlessButton)
            .padding(.vertical, 9)
            .padding(.horizontal, 12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(MeetingPalette.sidebarControl, in: RoundedRectangle(cornerRadius: 9))
            .disabled(!canChooseSource)
            .accessibilityLabel(ui("Audio source · \(currentSource)", "Nguồn âm thanh · \(currentSource)"))
            .help(currentSource)
            .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didLaunchApplicationNotification)) { _ in
                if canChooseSource { capture.refresh() }
            }
            .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didTerminateApplicationNotification)) { _ in
                if canChooseSource { capture.refresh() }
            }
            .onChange(of: canChooseSource) { _, available in
                if available { capture.refresh() }
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 23)
        .frame(width: 231)
        .frame(maxHeight: .infinity, alignment: .topLeading)
        .foregroundStyle(MeetingPalette.sidebarText)
        .background(MeetingPalette.sidebar)
        .environment(\.colorScheme, .dark)
    }

    private func sidebarHeading(_ title: String) -> some View {
        Text(title).font(.system(size: 11, weight: .semibold)).tracking(1.45)
            .foregroundStyle(MeetingPalette.sidebarMuted)
            .padding(.horizontal, 12)
            .padding(.bottom, 4)
            .accessibilityAddTraits(.isHeader)
    }

    private func sidebarButton<Content: View>(id: UUID?, @ViewBuilder content: () -> Content) -> some View {
        Button { select(id) } label: {
            content()
                .font(.system(size: 14, weight: .medium))
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(13)
                .background(selection == id ? MeetingPalette.sidebarSelection : .clear,
                            in: RoundedRectangle(cornerRadius: 9))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selection == id ? .isSelected : [])
    }

    private var availableApps: [AppChoice] {
        liveID == nil ? capture.apps : capture.sourceChoices
    }

    private func appTitle(_ app: AppChoice) -> String {
        availableApps.contains { $0.pid != app.pid && $0.name == app.name }
            ? "\(app.name) · \(app.pid)" : app.name
    }

    private var currentSource: String {
        if mode == .room { return ui("Mic only", "Chỉ micro") }
        if mode == .system { return sourceLabel(.system) }
        guard let app = capture.selectedApp else { return ui("Choose source", "Chọn nguồn") }
        return appTitle(app) + ui(" + mic", " + micro")
    }

    private func historyDetail(_ meeting: Meeting) -> String {
        let duration = meeting.archivedDuration.map(meetingClock)
        let state = meeting.state == .interrupted ? ui("Interrupted", "Bị gián đoạn") : nil
        return [sourceLabel(meeting.mode), duration, state].compactMap { $0 }.joined(separator: " · ")
    }

    private func sourceLabel(_ mode: InputMode) -> String {
        mode.needsAppAudio ? mode.label + ui(" + mic", " + micro") : mode.label
    }
}

private struct MeetingHeader<Status: View>: View {
    let title: String
    let subtitle: String
    let status: Status

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            VStack(alignment: .leading, spacing: 6) {
                Text(title).font(.system(size: 23, weight: .semibold)).tracking(-0.65)
                    .foregroundStyle(MeetingPalette.ink).accessibilityAddTraits(.isHeader)
                Text(subtitle).font(.system(size: 13)).foregroundStyle(MeetingPalette.muted)
            }
            Spacer(minLength: 0)
            status
        }
        .padding(.horizontal, 30)
        .padding(.vertical, 22)
    }
}

enum MeetingSessionStatus {
    case neutral(String)
    case recording(TimeInterval)
}

struct MeetingStatusBadge: View {
    let status: MeetingSessionStatus

    var body: some View {
        let presentation: (String, String?, Color, Color) = switch status {
        case .neutral(let text):
            (text, nil, MeetingPalette.original, MeetingPalette.divider)
        case .recording(let seconds):
            ("REC  \(meetingClock(seconds))", "circle.fill", MeetingPalette.color(0xb83d50), MeetingPalette.color(0xfff0f2))
        }
        HStack(spacing: 6) {
            if let symbol = presentation.1 {
                Image(systemName: symbol).font(.system(size: 9)).accessibilityHidden(true)
            }
            Text(presentation.0).monospacedDigit()
        }
        .font(.system(size: 13, weight: .semibold))
        .padding(.horizontal, 12).padding(.vertical, 8)
        .foregroundStyle(presentation.2)
        .background(presentation.3, in: Capsule())
        .fixedSize()
    }
}

private struct MeetingBottomBar<Content: View>: View {
    @ViewBuilder var content: Content

    var body: some View {
        HStack(spacing: 12) { content }
            .font(.system(size: 13))
            .foregroundStyle(MeetingPalette.muted)
            .padding(.horizontal, 30)
            .padding(.vertical, 17)
            .frame(minHeight: 72)
            .background(MeetingPalette.footer)
            .overlay(alignment: .top) {
                Rectangle().fill(MeetingPalette.divider).frame(height: 1)
            }
    }
}

private struct MeetingNotice<Actions: View>: View {
    let message: String
    @ViewBuilder var actions: Actions

    var body: some View {
        HStack {
            Label(message, systemImage: "exclamationmark.circle")
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
            actions
        }
        .font(.system(size: 13))
        .foregroundStyle(MeetingPalette.ink)
        .padding(10)
        .background(MeetingPalette.color(0xfff4db), in: RoundedRectangle(cornerRadius: 8))
        .padding(.horizontal, 30)
        .padding(.bottom, 10)
    }
}

private struct PermissionSettingsLinks: View {
    var includesAppAudio = true

    var body: some View {
        settingsLink(ui("Mic", "Micro"), pane: "Privacy_Microphone")
        if includesAppAudio {
            settingsLink(ui("Screen & System Audio Recording", "Ghi màn hình và âm thanh hệ thống"), pane: "Privacy_ScreenCapture")
        }
    }

    private func settingsLink(_ label: String, pane: String) -> some View {
        Button(label) {
            if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?\(pane)") {
                NSWorkspace.shared.open(url)
            }
        }
    }
}

private struct DiagnosticView: View {
    @ObservedObject var model: CaptureModel

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack {
                Text("Meeting Trans").font(.system(size: 28, weight: .semibold))
                Spacer()
                Label(model.micOnly ? ui("Receiving microphone audio", "Đang nhận micro") : model.phase.label,
                      systemImage: model.phase == .running ? "waveform.circle.fill" : "circle")
                    .foregroundStyle(model.phase == .running ? Color.green : .secondary)
            }
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 5) {
                    Text(ui("Audio app", "Ứng dụng phát tiếng")).font(.caption).foregroundStyle(.secondary)
                    HStack {
                        Picker(ui("Audio app", "Ứng dụng phát tiếng"), selection: $model.selection) {
                            Text(ui("Select app", "Chọn ứng dụng")).tag(nil as pid_t?)
                            ForEach(model.sourceChoices) { app in
                                Text(app.title).lineLimit(1).tag(Optional(app.pid))
                            }
                        }
                        .labelsHidden()
                        Button(ui("Refresh", "Làm mới"), action: model.refresh)
                    }
                    .disabled(!model.canChoose)
                }
                Spacer(minLength: 20)
                VStack(alignment: .leading, spacing: 7) {
                    Text(ui("Default microphone", "Micro mặc định")).font(.caption).foregroundStyle(.secondary)
                    Text(model.microphoneName)
                }
            }
            Text(model.selectedApp?.isBrowser == true
                 ? ui("All audio from this browser is captured. Use a dedicated browser or mute other tabs.", "Thu toàn bộ tiếng của trình duyệt đã chọn. Dùng trình duyệt riêng hoặc tắt tiếng các tab khác nếu cần.")
                 : model.teamsStatus)
                .foregroundStyle(.secondary)
            HStack(alignment: .top, spacing: 12) {
                MeterView(title: model.selectedApp?.isBrowser == true ? ui("Browser audio", "Tiếng trình duyệt") : ui("App audio", "Tiếng ứng dụng"),
                          tint: .blue, stats: model.stats.desktop,
                          running: model.phase == .running && !model.micOnly
                              && !model.missingSources.contains(.desktop), detailed: true)
                MeterView(title: ui("Mic", "Micro"), tint: .green, stats: model.stats.microphone,
                          running: model.phase == .running && !model.missingSources.contains(.microphone), detailed: true)
            }
            Text(String(format: ui("Both sources active for %.2f seconds", "Hai nguồn có tín hiệu đồng thời  %.2f giây"), model.stats.overlapSeconds))
                .font(.callout.monospacedDigit())
            if let notice = model.notice {
                Label(notice, systemImage: "exclamationmark.circle").foregroundStyle(.orange)
                    .textSelection(.enabled)
            } else {
                Text(ui("Test mode · Play a sample. Only measurements are saved.", "Chế độ kiểm thử · Phát tín hiệu mẫu. App chỉ lưu chỉ số đo."))
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
            controls
        }
        .padding(24)
    }

    private var controls: some View {
        HStack {
            Button(ui("Start", "Bắt đầu")) {
                Task {
                    if model.selectedApp?.isBrowser == true { await model.startAudioOnly() }
                    else { await model.start() }
                }
            }
            .buttonStyle(.borderedProminent)
            .keyboardShortcut(.defaultAction)
            .disabled(!model.canChoose || model.selectedApp == nil)
            Button(ui("Stop", "Dừng")) { Task { await model.stop() } }
                .disabled(model.phase != .running)
            if model.canUseSystemPicker && model.canChoose && model.selectedApp?.isBrowser != true {
                Button(ui("Grant audio access only", "Chỉ cấp quyền âm thanh")) { Task { await model.startAudioOnly() } }
                    .disabled(model.selection == nil)
            }
            if model.canChoose {
                Button(ui("Test mic", "Thử micro")) { Task { await model.startAudioOnly(diagnostic: true) } }
            }
            Spacer()
            Menu(ui("Permissions", "Cài đặt quyền")) {
                PermissionSettingsLinks()
                Button(ui("Try macOS ScreenCaptureKit", "Thử ScreenCaptureKit qua macOS")) { Task { await model.start(useSystemPicker: true) } }
                    .disabled(!model.canChoose || model.selection == nil)
            }
        }
    }
}
