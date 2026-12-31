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
                    Button("Mở cửa sổ chính", action: floating.showMain)
                    Button("Mở cửa sổ nổi", action: floating.show)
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
        let provider = saved.flatMap(TranslationProvider.init(rawValue:)) ?? .hyMT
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
        Menu("Chọn lại tiến trình") { CaptureReselectionActions(capture: capture) }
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
                alert.messageText = "Dừng và lưu cuộc họp trước khi thoát?"
                alert.informativeText = "Meeting Trans sẽ đợi lưu dữ liệu trên máy trước khi thoát."
                alert.addButton(withTitle: "Dừng, lưu và thoát")
                alert.addButton(withTitle: "Quay lại cuộc họp")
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
    @Environment(\.openWindow) private var openWindow
    @ObservedObject var capture: CaptureModel
    @ObservedObject var meetings: MeetingModel
    @ObservedObject var floating: FloatingPanelController
    let panelComposer: ReplyComposerPresentation
    let transcriptEdits: TranscriptEditPresentation

    var body: some View {
        MainMeetingView(capture: capture, meetings: meetings, playback: meetings.playback,
                        transcriptEdits: transcriptEdits, showFloating: floating.show)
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
            let speaking = running && recent && speechDetected && !checkingLevel
            let status: String = {
                if unavailable { return "Mất nguồn" }
                if !running { return "Chưa thu" }
                if !recent { return source == .desktop ? "Im lặng" : "Chờ tín hiệu" }
                if checkingLevel { return db > -60 ? level : "Im lặng" }
                if speaking { return "Có lời nói" }
                return db > -60 ? "Chưa rõ lời" : "Im lặng"
            }()
            let bar = ProgressView(value: min(1, (db + 60) / 60))
                .tint(tint)
                .accessibilityLabel("Mức \(title)")
            if !detailed {
                HStack(spacing: 7) {
                    Text(title).fontWeight(.medium).lineLimit(1)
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
                        Text("\(stats.nonSilentBuffers) có tín hiệu")
                        if stats.unreadableBuffers > 0 { Text("\(stats.unreadableBuffers) không đọc được") }
                        Spacer()
                        if let first = stats.firstPTS, let last = stats.lastPTS {
                            Text(String(format: "PTS %.2f s", last - first))
                                .accessibilityLabel(String(format: "Presentation timestamp span %.2f seconds", last - first))
                        }
                    }
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
                    if running && !recent {
                        Text(stats.buffers == 0 ? "Đang chờ mẫu âm thanh" : "Không nhận được mẫu mới")
                            .font(.caption).foregroundStyle(.orange)
                    } else if running && db == -60 {
                        Text("Im lặng").font(.caption).foregroundStyle(.secondary)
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
                canChooseSource: canEdit,
                select: { meetings.selectedMeeting = $0 }
            )
            VStack(spacing: 0) {
                MeetingHeader(title: title, subtitle: subtitle, status: headerActions)
                if isLivePage { liveSetup }
                if needsModel {
                    MeetingNotice(message: downloadError ?? (download == nil
                        ? "Dịch ngoại tuyến cần tải HY-MT từ Tencent qua Hugging Face (1,13 GB). Xem điều khoản trước khi tải."
                        : "Đang tải và kiểm tra HY-MT (1,13 GB)…")) {
                        if let download {
                            ProgressView().controlSize(.small)
                            Button("Hủy") { download.cancel() }
                        } else {
                            Link("Điều khoản", destination: HYModel.license)
                            Button("Tải HY-MT") { downloadModel() }
                            Button("Chỉ chép lời") { meetings.selectProvider(.off) }
                        }
                    }.padding(.horizontal, 30)
                }
                notices
                firstReplyTarget
                if let meeting = meetings.showing {
                    HStack {
                        if isLivePage {
                            Toggle("Tự động cuộn", isOn: $meetings.autoScroll)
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
                    Text("Đang thử mức âm. Thanh đo phản ứng cả với tiếng nền. Bấm Bắt đầu để ghi và chép lời.")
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
        .alert("Dịch thử · Anh → Việt", isPresented: Binding(
            get: { sampleResult != nil }, set: { if !$0 { sampleResult = nil } }
        )) { Button("Đóng") { sampleResult = nil } }
        message: { Text(sampleResult ?? "") }
        .alert("Xóa cuộc họp?", isPresented: Binding(
            get: { pendingDeletion != nil }, set: { if !$0 { pendingDeletion = nil } }
        ), presenting: pendingDeletion) { meeting in
            Button("Xóa", role: .destructive) {
                Task { await meetings.deleteMeeting(meeting.id) }
            }
            Button("Hủy", role: .cancel) {}
        } message: { meeting in
            Text("Xóa “\(meeting.displayTitle)” cùng âm thanh, lời thoại và bản dịch đã lưu?")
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
                    Label("Mở nổi", systemImage: "macwindow.on.rectangle")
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
            title: playing ? "Dừng phát" : "Nghe lại",
            symbol: playing ? "stop.circle.fill" : "play.circle",
            highlighted: playing
        ) {
            playback.toggleSentence(segment, meetingID: meeting.id)
        }
    }

    private var title: String {
        if isLivePage { return hasLiveMeeting ? "Cuộc họp đang diễn ra" : "Cuộc họp mới" }
        return meetings.showing?.displayTitle ?? "Lịch sử"
    }

    private var subtitle: String {
        if isLivePage || meetings.showing == nil {
            let mode = meetings.showing?.mode ?? meetings.mode
            let source = mode.needsAppAudio ? capture.selectedApp.map { "\($0.name) + micro" } : "Micro"
            return [mode.label, source, meetings.recognitionMode.label]
                .compactMap { $0 }.joined(separator: " · ")
        }
        return "Bản ghi lời thoại · Lưu trên máy"
    }

    private var sessionStatus: some View {
        TimelineView(.periodic(from: .now, by: 1)) { _ in
            let status: MeetingSessionStatus = if let meeting = meetings.showing, !isLivePage {
                .neutral(meeting.archivedDuration.map(meetingClock) ?? "Lịch sử")
            } else if meetings.phase == .recording {
                .recording(meetings.elapsedSeconds)
            } else if startingPreview {
                .neutral("Đang chuẩn bị thử mức âm")
            } else if capture.isPreview {
                .neutral("Đang thử mức âm")
            } else if meetings.phase == .paused {
                .neutral("Tạm dừng  \(meetingClock(meetings.elapsedSeconds))")
            } else {
                .neutral(meetings.phase.label)
            }
            MeetingStatusBadge(status: status)
        }
    }

    private var liveSetup: some View {
        VStack(alignment: .leading, spacing: 10) {
            if meetings.phase == .paused && meetings.mode.needsAppAudio {
                HStack {
                    sourcePicker
                    Button("Làm mới", action: capture.refresh)
                    Text("Chọn lại nguồn nếu ứng dụng họp đã khởi động lại.")
                        .font(.caption).foregroundStyle(MeetingPalette.muted)
                }
                .disabled(meetings.isBusy || !capture.canChoose)
            } else if !hasLiveMeeting && meetings.mode.needsAppAudio {
                HStack(spacing: 12) {
                    sourcePicker
                    Button("Làm mới", action: capture.refresh)
                }
                .disabled(!canEdit)
                Text(sourceHint).fixedSize(horizontal: false, vertical: true)
                    .font(.system(size: 12)).foregroundStyle(MeetingPalette.muted)
            }
            HStack(spacing: 8) {
                if meetings.mode.needsAppAudio {
                    compactMeter(meetings.mode == .brave ? "Trình duyệt" : "Teams",
                                 source: .desktop, tint: MeetingPalette.accent, stats: capture.stats.desktop)
                }
                compactMeter("Micro", source: .microphone, tint: MeetingPalette.reply,
                             stats: capture.stats.microphone)
                    .accessibilityHint(capture.microphoneName)
                Toggle(isOn: $meetings.denoiseMicrophone) {
                    Label("Lọc mic", systemImage: meetings.denoiseMicrophone ? "checkmark.circle.fill" : "circle")
                }
                .toggleStyle(.button)
                .controlSize(.small)
                .fixedSize()
                .accessibilityLabel("Khử nhiễu mic")
                .help(meetings.denoiseMicrophone ? "Đang khử nhiễu mic · Bấm để tắt" : "Bật khử nhiễu mic")
                Spacer(minLength: 0)
                CaptionPicker(model: meetings)
                translationMenu.layoutPriority(1)
            }
        }
        .padding(.horizontal, 30)
        .padding(.bottom, 6)
    }

    private var sourcePicker: some View {
        Picker(meetings.mode == .brave ? "Trình duyệt" : "Ứng dụng", selection: $capture.selection) {
            Text(meetings.mode == .brave ? "Chọn trình duyệt" : "Chọn Teams").tag(nil as pid_t?)
            ForEach(capture.sourceChoices) { app in
                Text(app.title).tag(Optional(app.pid))
            }
        }
        .fixedSize()
    }

    private var sourceHint: String {
        if meetings.mode == .teamsDesktop { return "\(capture.teamsStatus) Nên dùng tai nghe." }
        if capture.selectedApp == nil { return "Mở trình duyệt dùng cho Teams Web, rồi bấm Làm mới." }
        return "Thu toàn bộ tiếng của trình duyệt đã chọn, kể cả các tab khác. Nên dùng tai nghe."
    }

    private func compactMeter(_ title: String, source: AudioSource, tint: Color, stats: SourceStats) -> some View {
        MeterView(title: title, tint: tint, stats: stats,
                  running: capture.phase == .running && !capture.missingSources.contains(source), detailed: false,
                  source: source, checkingLevel: capture.isPreview,
                  speechDetected: meetings.previews.contains { $0.source == source },
                  unavailable: capture.phase == .running && capture.missingSources.contains(source),
                  deviceName: source == .microphone ? capture.microphoneName : capture.selectedApp?.title)
    }

    private var translationMenu: some View {
        let label = meetings.provider == .cloud && meetings.configPath == nil
            ? "Cloud thiếu cấu hình" : meetings.provider.title
        return Menu {
            TranslationOptions(model: meetings)
            if meetings.translationEnabled {
                Button("Dịch thử một câu") { testTranslation() }.disabled(testingTranslation || needsModel)
            }
        } label: {
            HStack(spacing: 5) {
                Image(systemName: "slider.horizontal.3")
                Text(meetings.provider == .hyMT ? "HY-MT" : meetings.provider == .free ? "Google" :
                     meetings.provider == .cloud ? "Cloud" : "Tắt dịch")
            }
            .font(.system(size: 12, weight: .medium))
            .foregroundStyle(MeetingPalette.original)
            .padding(.horizontal, 9).frame(height: 28)
            .background(MeetingPalette.muted.opacity(0.09), in: RoundedRectangle(cornerRadius: 8))
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .help("Bộ dịch · \(label)")
        .accessibilityLabel("Bộ dịch · \(label)")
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
                if !Task.isCancelled { downloadError = "Không tải được HY-MT. " + error.localizedDescription }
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
            MeetingNotice(message: "Cuộc họp chưa được lưu đầy đủ. \(failure) Kiểm tra dung lượng trống và quyền ghi.") {
                Button("Thử lưu lại") { Task { await meetings.retrySaving() } }
                    .disabled(meetings.isRetryingSave || meetings.isShuttingDown)
            }
        } else if let notice = meetings.notice {
            MeetingNotice(message: notice) {
                if isLivePage && canStart { Button("Thử lại", action: start) }
            }
        }
        if isLivePage, let notice = capture.notice {
            MeetingNotice(message: notice) {
                if canStart {
                    Button("Thử lại", action: start)
                } else if canEdit {
                    Button("Làm mới nguồn", action: capture.refresh)
                }
                permissionMenu
            }
        }
        if isLivePage && capture.requiresReselection {
            MeetingNotice(message: "Chọn lại tiến trình để tiếp tục thu tiếng ứng dụng.") {
                CaptureReselectionMenu(capture: capture)
            }
        }
    }

    @ViewBuilder private var firstReplyTarget: some View {
        if meetings.needsFirstReplyTarget {
            HStack {
                Text("Chọn đích cho lời Việt đang chờ")
                Button("Tiếng Nhật") { meetings.chooseFirstReplyTarget(.japanese) }
                Button("Tiếng Anh") { meetings.chooseFirstReplyTarget(.english) }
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
                        Label("Soạn câu trả lời", systemImage: "keyboard")
                    }
                    .buttonStyle(MeetingButtonStyle(tone: .accent))
                }
            } else {
                permissionMenu
                if meetings.translationEnabled {
                    Button(testingTranslation ? "Đang dịch…" : "Dịch thử") { testTranslation() }
                        .disabled(testingTranslation || needsModel)
                }
                Button(capture.isPreview ? "Kết thúc thử" : "Thử mức âm") {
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
                    Label("Dừng", systemImage: "stop.fill")
                }
                .buttonStyle(MeetingButtonStyle(tone: .primary))
                .disabled(!meetings.canControlCapture)
            } else {
                Button(action: start) { Label("Bắt đầu", systemImage: "play.fill") }
                    .buttonStyle(MeetingButtonStyle(tone: .primary))
                    .keyboardShortcut(.defaultAction)
                    .disabled(needsModel || (!canStart && !(capture.isPreview && capture.phase == .running && !meetings.isShuttingDown)))
            }
        } else if let meeting = meetings.showing {
            translationMenu
            Spacer(minLength: 8)
            Button("Xóa cuộc họp…") { pendingDeletion = meeting }
                .buttonStyle(MeetingButtonStyle(tone: .plain))
            .disabled(!meetings.canDeleteMeeting(meeting) || transcriptEdits.isWorking)
            Button(hasLiveMeeting ? "Trở lại cuộc họp" : "Cuộc họp mới") {
                meetings.selectedMeeting = meetings.activeMeeting
            }
            .buttonStyle(MeetingButtonStyle(tone: .accent))
        }
    }

    private var replyMenu: some View {
        let auto = meetings.automaticReplyTarget.map { "Tự động · \($0.label)" } ?? "Tự động"
        return HStack(spacing: 9) {
            Text("Trả lời").fixedSize()
            Menu {
                Picker("Dịch lời tôi sang", selection: Binding(
                    get: { meetings.replyOverride }, set: meetings.setReplyOverride
                )) {
                    Text(auto).tag(nil as MeetingLanguage?)
                    Text("Tiếng Nhật").tag(Optional(MeetingLanguage.japanese))
                    Text("Tiếng Anh").tag(Optional(MeetingLanguage.english))
                }
                if meetings.mode.needsAppAudio {
                    Divider()
                    Text("Tắt mic trong Teams trước khi nói nháp")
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
            Button("Thử dịch lại") { meetings.retryTranslation(meeting: meeting.id) }
                .buttonStyle(MeetingButtonStyle(tone: .plain))
                .disabled(!meetings.translationEnabled)
        }
    }

    @ViewBuilder private var backlogMenu: some View {
        if let meeting = meetings.showing, !(meetings.transcriptionBacklog[meeting.id] ?? []).isEmpty {
            Menu("Chép bù") {
                TranscriptBacklogActions(model: meetings, edits: transcriptEdits, meeting: meeting)
            }
            .fixedSize()
        }
    }

    private var permissionMenu: some View {
        Menu("Cài đặt quyền") { PermissionSettingsLinks(includesAppAudio: meetings.mode.needsAppAudio) }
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
        guard !meetings.isShuttingDown else { return }
        await capture.startAudioOnly(microphoneOnly: !meetings.mode.needsAppAudio, preview: true)
    }
}

private extension Meeting {
    var displayTitle: String {
        if let title, !title.isEmpty { return title }
        let locale = Locale(identifier: "vi_VN")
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
    let history: [Meeting]
    let selection: UUID?
    let liveID: UUID?
    @Binding var mode: InputMode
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
                Label(liveID == nil ? "Cuộc họp mới" : "Đang họp",
                      systemImage: liveID == nil ? "plus" : "circle.fill")
                    .labelStyle(.titleAndIcon)
            }

            sidebarHeading("LỊCH SỬ").padding(.top, 18)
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

            sidebarHeading("NGUỒN ÂM THANH").padding(.top, 22)
            Menu {
                Picker("Nguồn âm thanh", selection: $mode) {
                    ForEach(InputMode.allCases) { Text(sourceLabel($0)).tag($0) }
                }
            } label: {
                Text(sourceLabel(mode))
            }
            .menuStyle(.borderlessButton)
            .padding(.vertical, 9)
            .padding(.horizontal, 12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(MeetingPalette.sidebarControl, in: RoundedRectangle(cornerRadius: 9))
            .disabled(!canChooseSource)
            .accessibilityLabel("Nguồn âm thanh · \(sourceLabel(mode))")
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

    private func historyDetail(_ meeting: Meeting) -> String {
        let duration = meeting.archivedDuration.map(meetingClock)
        let state = meeting.state == .interrupted ? "Bị gián đoạn" : nil
        return [sourceLabel(meeting.mode), duration, state].compactMap { $0 }.joined(separator: " · ")
    }

    private func sourceLabel(_ mode: InputMode) -> String {
        mode.needsAppAudio ? "\(mode.label) + mic" : mode.label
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
        settingsLink("Micro", pane: "Privacy_Microphone")
        if includesAppAudio {
            settingsLink("Ghi màn hình và âm thanh hệ thống", pane: "Privacy_ScreenCapture")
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
                Label(model.micOnly ? "Đang nhận micro" : model.phase.rawValue,
                      systemImage: model.phase == .running ? "waveform.circle.fill" : "circle")
                    .foregroundStyle(model.phase == .running ? Color.green : .secondary)
            }
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 5) {
                    Text("Ứng dụng phát tiếng").font(.caption).foregroundStyle(.secondary)
                    HStack {
                        Picker("Ứng dụng phát tiếng", selection: $model.selection) {
                            Text("Chọn ứng dụng").tag(nil as pid_t?)
                            ForEach(model.sourceChoices) { app in
                                Text(app.title).tag(Optional(app.pid))
                            }
                        }
                        .labelsHidden()
                        Button("Làm mới", action: model.refresh)
                    }
                    .disabled(!model.canChoose)
                }
                Spacer(minLength: 20)
                VStack(alignment: .leading, spacing: 7) {
                    Text("Micro mặc định").font(.caption).foregroundStyle(.secondary)
                    Text(model.microphoneName)
                }
            }
            Text(model.selectedApp?.isBrowser == true
                 ? "Thu toàn bộ tiếng của trình duyệt đã chọn. Dùng trình duyệt riêng hoặc tắt tiếng các tab khác nếu cần."
                 : model.teamsStatus)
                .foregroundStyle(.secondary)
            HStack(alignment: .top, spacing: 12) {
                MeterView(title: model.selectedApp?.isBrowser == true ? "Tiếng trình duyệt" : "Tiếng ứng dụng",
                          tint: .blue, stats: model.stats.desktop,
                          running: model.phase == .running && !model.micOnly
                              && !model.missingSources.contains(.desktop), detailed: true)
                MeterView(title: "Micro", tint: .green, stats: model.stats.microphone,
                          running: model.phase == .running && !model.missingSources.contains(.microphone), detailed: true)
            }
            Text(String(format: "Hai nguồn có tín hiệu đồng thời  %.2f giây", model.stats.overlapSeconds))
                .font(.callout.monospacedDigit())
            if let notice = model.notice {
                Label(notice, systemImage: "exclamationmark.circle").foregroundStyle(.orange)
                    .textSelection(.enabled)
            } else {
                Text("Chế độ kiểm thử · Phát tín hiệu mẫu. App chỉ lưu chỉ số đo.")
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
            controls
        }
        .padding(24)
    }

    private var controls: some View {
        HStack {
            Button("Bắt đầu") {
                Task {
                    if model.selectedApp?.isBrowser == true { await model.startAudioOnly() }
                    else { await model.start() }
                }
            }
            .buttonStyle(.borderedProminent)
            .keyboardShortcut(.defaultAction)
            .disabled(!model.canChoose || model.selectedApp == nil)
            Button("Dừng") { Task { await model.stop() } }
                .disabled(model.phase != .running)
            if model.canUseSystemPicker && model.canChoose && model.selectedApp?.isBrowser != true {
                Button("Chỉ cấp quyền âm thanh") { Task { await model.startAudioOnly() } }
                    .disabled(model.selection == nil)
            }
            if model.canChoose {
                Button("Thử micro") { Task { await model.startAudioOnly(diagnostic: true) } }
            }
            Spacer()
            Menu("Cài đặt quyền") {
                PermissionSettingsLinks()
                Button("Thử ScreenCaptureKit qua macOS") { Task { await model.start(useSystemPicker: true) } }
                    .disabled(!model.canChoose || model.selection == nil)
            }
        }
    }
}
