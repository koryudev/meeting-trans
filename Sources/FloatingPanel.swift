import AppKit
import Combine
import SwiftUI

enum FloatingStyle: String, CaseIterable {
    case subtitle, conversation

    var preferredWidth: CGFloat { self == .subtitle ? 680 : 430 }
    var preferredHeight: CGFloat { self == .subtitle ? 198 : 398 }
    var title: String { self == .subtitle ? ui("Strip", "Thanh") : ui("Chat", "Khung") }
    var alternate: Self { self == .subtitle ? .conversation : .subtitle }
}

/// The presentation belongs to the panel. The draft and translation still belong to MeetingModel.
struct FloatingComposer {
    let content: AnyView
    let open: (@escaping () -> Void) -> Void
    let collapse: () -> Void
}

struct FloatingSessionControls {
    var pauseTitle: () -> String? = { nil }
    var togglePause: (() async -> Void)?
    let stop: () async -> Void
}

extension MeetingModel {
    var pauseTitle: String? {
        switch phase {
        case .recording: ui("Pause", "Tạm dừng")
        case .paused: ui("Resume", "Tiếp tục")
        default: nil
        }
    }

    var canControlCapture: Bool { pauseTitle != nil && !isBusy && !isShuttingDown }

    func togglePause() async {
        guard canControlCapture else { return }
        if phase == .paused { await resume() }
        else { await pause() }
    }
}

extension MeetingModel.Phase {
    var label: String {
        switch self {
        case .idle: ui("Ready", "Sẵn sàng")
        case .preparing: ui("Preparing", "Đang chuẩn bị")
        case .recording: ui("Recording", "Đang ghi")
        case .paused: ui("Pause", "Tạm dừng")
        case .saving: ui("Saving", "Đang lưu")
        }
    }
}

struct CaptureReselectionActions: View {
    @ObservedObject var capture: CaptureModel

    var body: some View {
        ForEach(capture.reconnectChoices) { app in
            Button(app.title) { capture.reconnect(to: app) }
        }
    }
}

final class MeetingFloatingPanel: NSPanel {
    var composing = false
    override var canBecomeKey: Bool { composing }
    override var canBecomeMain: Bool { false }
}

@MainActor
private final class FloatingPresentation: ObservableObject {
    @Published var style: FloatingStyle
    @Published var fontSize: CGFloat = 21
    @Published var backgroundOpacity = 0.94
    @Published var showsOriginal = true
    @Published var isComposing = false

    init(style: FloatingStyle) { self.style = style }
}

@MainActor
final class FloatingPanelController: NSObject, ObservableObject, NSWindowDelegate {
    private let presentation: FloatingPresentation
    private var style: FloatingStyle { presentation.style }
    private var isComposing: Bool { presentation.isComposing }

    private let defaults: UserDefaults
    private weak var mainWindow: NSWindow?
    private var mainCloseObserver: NSObjectProtocol?
    private weak var previousKeyWindow: NSWindow?
    private var previousApplication: NSRunningApplication?
    private var composerBaseFrame: NSRect?
    private var composer: FloatingComposer?
    private var reopenMain: (() -> Void)?
    private var sessionPending: () -> Bool = { false }
    private var canShowPanel: () -> Bool = { false }
    private var updatingFrame = false
    var quitPending = false
    private var observers = Set<AnyCancellable>()
    private(set) var panel: MeetingFloatingPanel?

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        presentation = FloatingPresentation(
            style: defaults.string(forKey: "floating.style").flatMap(FloatingStyle.init(rawValue:)) ?? .subtitle
        )
    }

    var mainIsVisible: Bool { mainWindow?.isVisible == true || mainWindow?.isMiniaturized == true }

    func configure(model: MeetingModel, capture: CaptureModel, controls: FloatingSessionControls,
                   composer: FloatingComposer? = nil,
                   transcriptEdits: TranscriptEditPresentation? = nil,
                   reopenMain: @escaping () -> Void) {
        self.reopenMain = reopenMain
        sessionPending = { [weak model] in model?.activeMeeting != nil || model?.isBusy == true }
        canShowPanel = { [weak model] in model?.activeMeeting != nil }
        guard panel == nil else { return }
        self.composer = composer

        let window = MeetingFloatingPanel(
            contentRect: restoredFrame(for: style),
            styleMask: [.nonactivatingPanel, .resizable, .titled, .fullSizeContentView],
            backing: .buffered, defer: false
        )
        window.identifier = NSUserInterfaceItemIdentifier("meeting-floating")
        window.title = ui("Meeting Trans · Floating captions", "Meeting Trans · Cửa sổ nổi")
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        for button in [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton] {
            window.standardWindowButton(button)?.isHidden = true
        }
        window.backgroundColor = .clear
        window.isOpaque = false
        window.hasShadow = true
        window.isReleasedWhenClosed = false
        window.level = .floating
        window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        window.hidesOnDeactivate = false
        window.becomesKeyOnlyIfNeeded = true
        window.delegate = self
        let host = FloatingHostingView(rootView: FloatingContents(
            model: model, capture: capture, state: presentation, controller: self, controls: controls,
            composerContent: composer?.content, edits: transcriptEdits ?? TranscriptEditPresentation()
        ))
        host.sizingOptions = []
        host.safeAreaRegions = []
        // AppKit owns the panel frame. A direct SwiftUI content view can
        // resize a titled, full-size panel on every layout pass at launch.
        let container = NSView(frame: NSRect(origin: .zero, size: window.frame.size))
        host.frame = container.bounds
        host.autoresizingMask = [.width, .height]
        container.addSubview(host)
        window.contentView = container
        panel = window
        applyFrame(restoredFrame(for: style))
        Publishers.CombineLatest(model.$activeMeeting, model.$isBusy)
            .dropFirst()
            .sink { [weak self] _, _ in
                Task { @MainActor in self?.sessionChanged() }
            }
            .store(in: &observers)
        NotificationCenter.default.publisher(for: NSApplication.didChangeScreenParametersNotification)
            .sink { [weak self] _ in
                Task { @MainActor in self?.screensChanged() }
            }
            .store(in: &observers)
    }

    func attachMainWindow(_ window: NSWindow) {
        guard mainWindow !== window else { return }
        if let mainCloseObserver { NotificationCenter.default.removeObserver(mainCloseObserver) }
        mainWindow = window
        mainCloseObserver = NotificationCenter.default.addObserver(
            forName: NSWindow.willCloseNotification, object: window, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.mainWillClose() }
        }
    }

    private func mainWillClose() {
        if let mainCloseObserver { NotificationCenter.default.removeObserver(mainCloseObserver) }
        mainCloseObserver = nil
        mainWindow = nil
        if sessionPending(), panel?.isVisible != true { show() }
    }

    func show() {
        guard let panel else { return }
        if !panel.isVisible {
            applyFrame(restoredFrame(for: style))
            panel.orderFrontRegardless()
        }
        if panel.isVisible { mainWindow?.orderOut(nil) }
    }

    func showMain() {
        closeComposer(restoreFocus: false)
        if let panel, panel.isVisible {
            saveFrame()
            panel.orderOut(nil)
        }
        if let mainWindow {
            if mainWindow.isMiniaturized { mainWindow.deminiaturize(nil) }
            NSApp.activate()
            mainWindow.makeKeyAndOrderFront(nil)
        } else {
            reopenMain?()
            NSApp.activate()
        }
    }

    func selectStyle(_ newStyle: FloatingStyle) {
        guard newStyle != style else { return }
        saveFrame()
        defaults.set(newStyle.rawValue, forKey: "floating.style")
        let nextFrame = restoredFrame(for: newStyle)
        if isComposing { composerBaseFrame = nextFrame }

        // Hide the chat before shrinking it, and restore its window size before revealing it.
        // Otherwise even a single layout at strip width rewraps the turn under the reader.
        if newStyle == .subtitle { presentation.style = .subtitle }
        applyFrame(isComposing ? expandedFrame(nextFrame) : nextFrame, save: false)
        if newStyle == .conversation {
            panel?.contentView?.layoutSubtreeIfNeeded()
            presentation.style = .conversation
        }
        saveFrame()
    }

    func sessionChanged() {
        guard !quitPending else { return }
        if !canShowPanel() { closeComposer(restoreFocus: false) }
        if !sessionPending(), !canShowPanel(), panel?.isVisible == true {
            if !mainIsVisible { showMain() }
            hide(restoreFocus: false)
        }
    }

    func hide(restoreFocus: Bool = true) {
        guard let panel else { return }
        let shouldOpenMain = !quitPending && !mainIsVisible && (sessionPending() || panel.isVisible)
        closeComposer(restoreFocus: restoreFocus && !shouldOpenMain)
        saveFrame()
        panel.orderOut(nil)
        if shouldOpenMain { showMain() }
    }

    func openComposer() {
        guard let panel, let composer, canShowPanel(), !isComposing else { return }
        previousApplication = NSWorkspace.shared.frontmostApplication
        previousKeyWindow = NSApp.keyWindow
        composerBaseFrame = panel.frame
        panel.composing = true
        presentation.isComposing = true
        applyFrame(expandedFrame(panel.frame))
        if panel.isVisible { panel.makeKey() }
        composer.open { [weak self] in self?.endComposition(restoreFocus: true) }
    }

    private func closeComposer(restoreFocus: Bool) {
        guard isComposing else { return }
        endComposition(restoreFocus: restoreFocus)
        composer?.collapse()
    }

    private func endComposition(restoreFocus: Bool) {
        guard isComposing, let panel else { return }
        let hadKey = panel.isKeyWindow
        presentation.isComposing = false
        panel.composing = false
        if hadKey { panel.resignKey() }
        if let composerBaseFrame { applyFrame(composerBaseFrame) }
        composerBaseFrame = nil
        saveFrame()
        if restoreFocus, hadKey {
            if NSApp.isActive, let previousKeyWindow, previousKeyWindow.isVisible {
                previousKeyWindow.makeKey()
            } else if NSApp.isActive, let previousApplication, !previousApplication.isTerminated,
                      previousApplication.processIdentifier != ProcessInfo.processInfo.processIdentifier {
                previousApplication.activate()
            }
        }
        previousKeyWindow = nil
        previousApplication = nil
    }

    private func expandedFrame(_ frame: NSRect) -> NSRect {
        NSRect(x: frame.minX, y: frame.minY - 190, width: frame.width, height: frame.height + 190)
    }

    private func restoredFrame(for style: FloatingStyle) -> NSRect {
        if let value = defaults.string(forKey: "floating.frame.\(style.rawValue)") {
            let saved = NSRectFromString(value)
            if saved.width > 0, saved.height > 0, let visible = visibleFrame(for: saved) {
                return Self.clamped(saved, in: visible)
            }
        }
        let bounds = (mainWindow?.screen ?? panel?.screen ?? NSScreen.main)?.visibleFrame
            ?? NSRect(x: 0, y: 0, width: 1280, height: 800)
        let width = style.preferredWidth
        let height = style.preferredHeight
        let frame = NSRect(x: style == .subtitle ? bounds.midX - width / 2 : bounds.maxX - width - 20,
                           y: style == .subtitle ? bounds.minY + 78 : bounds.maxY - height - 70,
                           width: width, height: height)
        return Self.clamped(frame, in: bounds)
    }

    private func visibleFrame(for frame: NSRect) -> NSRect? {
        func coverage(_ screen: NSScreen) -> CGFloat {
            let overlap = frame.intersection(screen.frame)
            return overlap.isNull ? 0 : overlap.width * overlap.height
        }
        let matching = NSScreen.screens.max { coverage($0) < coverage($1) }
        if let matching, coverage(matching) > 0 { return matching.visibleFrame }
        return (mainWindow?.screen ?? NSScreen.main ?? NSScreen.screens.first)?.visibleFrame
    }

    nonisolated static func clamped(_ frame: NSRect, in bounds: NSRect) -> NSRect {
        let width = min(frame.width, bounds.width)
        let height = min(frame.height, bounds.height)
        return NSRect(x: min(max(frame.minX, bounds.minX), bounds.maxX - width),
                      y: min(max(frame.minY, bounds.minY), bounds.maxY - height),
                      width: width, height: height)
    }

    private func applyFrame(_ proposed: NSRect, save: Bool = true) {
        guard let panel else { return }
        let bounds = visibleFrame(for: proposed)
        let frame = bounds.map { Self.clamped(proposed, in: $0) } ?? proposed
        updatingFrame = true
        panel.minSize = NSSize(width: min(360, bounds?.width ?? 360), height: min(136, bounds?.height ?? 136))
        panel.setFrame(frame, display: panel.isVisible)
        updatingFrame = false
        if save { saveFrame() }
    }

    private func saveFrame() {
        guard !updatingFrame, let panel else { return }
        let frame = composerBaseFrame ?? panel.frame
        defaults.set(NSStringFromRect(frame), forKey: "floating.frame.\(style.rawValue)")
    }

    func screensChanged() {
        guard let panel else { return }
        if let base = composerBaseFrame, let bounds = visibleFrame(for: base) {
            composerBaseFrame = Self.clamped(base, in: bounds)
        }
        applyFrame(panel.frame)
    }

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        hide()
        return false
    }

    func windowDidMove(_ notification: Notification) {
        if !updatingFrame, let base = composerBaseFrame, let panel {
            composerBaseFrame = NSRect(x: panel.frame.minX, y: panel.frame.maxY - base.height,
                                       width: panel.frame.width, height: base.height)
        }
        saveFrame()
    }

    func windowDidResize(_ notification: Notification) { saveFrame() }
}

private final class FloatingHostingView: NSHostingView<FloatingContents> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

private struct FloatingContents: View {
    @AppStorage(InterfaceLanguage.key) private var interfaceLanguage = InterfaceLanguage.english
    @ObservedObject var model: MeetingModel
    @ObservedObject var capture: CaptureModel
    @ObservedObject var state: FloatingPresentation
    weak var controller: FloatingPanelController?
    let controls: FloatingSessionControls
    let composerContent: AnyView?
    @ObservedObject var edits: TranscriptEditPresentation
    @State private var readingAnchor: UUID?
    @State private var conversationSize = CGSize.zero

    private let muted = MeetingPalette.color(0xc6c9dc)
    private let original = MeetingPalette.color(0xc2c6dd)
    private let accent = MeetingPalette.color(0xb6aaff)

    var body: some View {
        let meeting = model.meetings.first { $0.id == model.activeMeeting }
        let turns = meeting.map { transcriptTurns(in: $0, model: model) } ?? []
        let heldTurn = readingAnchor.flatMap { id in turns.first { $0.id == id } }
        let current = floatingSubtitle(in: turns.map(\.segment))
        let speakingTurns = turns.filter { $0.isProvisional && model.speakingSources.contains($0.segment.source) }
        let subtitle = heldTurn ?? speakingTurns.last ?? turns.first { $0.id == current?.id }
        VStack(alignment: .leading, spacing: 0) {
            header(meeting: meeting, turn: subtitle)
            if let notice = model.saveFailure ?? capture.notice ?? model.notice, !notice.isEmpty {
                Label(notice, systemImage: "exclamationmark.triangle")
                    .font(.system(size: 11)).foregroundStyle(.orange)
                    .lineLimit(2).help(notice)
                    .padding(.bottom, 6)
            }
            if let meeting {
                TranscriptEditFeedback(edits: edits, meetingID: meeting.id)
            }
            if let meeting, let subtitle {
                ZStack(alignment: .topLeading) {
                    let strip = state.style == .subtitle
                    if strip {
                        VStack(spacing: 0) {
                            TranscriptScroll(isLive: heldTurn == nil, autoScroll: model.autoScroll,
                                             horizontalPadding: 0, bottomPadding: 6, isSubtitle: true) {
                                // Keep the last translation readable while a new turn is still being decoded.
                                if heldTurn == nil, speakingTurns.count > 1 {
                                    ForEach(speakingTurns.dropLast()) { other in
                                        caption(other, in: meeting, leading: true, showPair: false)
                                        Divider().padding(.vertical, 6)
                                    }
                                } else if heldTurn == nil, model.translationEnabled, subtitle.segment.translation == nil,
                                   let previous = turns.last(where: { transcriptOrder($0.segment, subtitle.segment) }),
                                   let text = previous.segment.translation, !text.isEmpty {
                                    Text(text).font(.system(size: state.fontSize * 0.78))
                                        .foregroundStyle(muted).fixedSize(horizontal: false, vertical: true)
                                        .frame(maxWidth: .infinity, alignment: .leading)
                                    Divider().padding(.vertical, 6)
                                }
                                caption(subtitle, in: meeting, leading: true, showPair: false)
                            }
                                .frame(maxHeight: .infinity)
                                .id(heldTurn?.id ?? meeting.id)
                            if heldTurn != nil {
                                Button { readingAnchor = nil } label: {
                                    Label(ui("Back to live", "Trở về trực tiếp"), systemImage: "arrow.down")
                                }
                                .buttonStyle(MeetingButtonStyle(tone: .accent, compact: true))
                            }
                        }
                    }
                    // Only retain a hidden conversation while reading history. The scroll view
                    // keeps the exact line within a wrapped turn as new turns arrive.
                    if !strip || heldTurn != nil {
                        TranscriptScroll(isLive: true, autoScroll: model.autoScroll, horizontalPadding: 0, bottomPadding: 0,
                                         readingAnchor: $readingAnchor) {
                            ForEach(turns) { turn in
                                caption(turn, in: meeting, leading: turn.id == turns.last?.id, showPair: true)
                                    .padding(.vertical, 10)
                                    .overlay(alignment: .bottom) {
                                        if turn.id != turns.last?.id { Divider().overlay(.white.opacity(0.15)) }
                                    }
                            }
                        }
                        .id(meeting.id)
                        .onGeometryChange(for: CGSize.self) { $0.size } action: { size in
                            if !strip { conversationSize = size }
                        }
                        .frame(width: strip ? conversationSize.width : nil,
                               height: strip ? conversationSize.height : nil)
                        .frame(width: strip ? 0 : nil, height: strip ? 0 : nil)
                        .opacity(strip ? 0 : 1)
                        .allowsHitTesting(!strip)
                        .accessibilityHidden(strip)
                    }
                }
            } else {
                Text(model.phase == .recording
                     ? model.allSourcesMuted ? ui("Audio off", "Đã tắt thu âm") : ui("Listening…", "Đang nghe…")
                     : model.phase.label)
                    .font(.system(size: state.fontSize)).foregroundStyle(muted)
                    .frame(maxHeight: .infinity, alignment: .topLeading)
            }
            if state.isComposing, let composerContent {
                Divider().padding(.vertical, 6)
                ScrollView { composerContent }.frame(height: 174)
            }
        }
        .padding(.horizontal, 20)
        .padding(.bottom, 18)
        .environment(\.locale, interfaceLanguage.locale)
        .id(interfaceLanguage)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .foregroundStyle(.white)
        .preferredColorScheme(.dark)
        .environment(\.colorScheme, .dark)
        .background {
            FloatingBackdrop()
                .overlay(MeetingPalette.color(0x151725).opacity(state.backgroundOpacity))
        }
        .clipShape(.rect(cornerRadius: 17))
        .overlay { RoundedRectangle(cornerRadius: 17).strokeBorder(.white.opacity(0.22)).allowsHitTesting(false) }
        .onChange(of: heldTurn?.id) { _, id in
            if id == nil { readingAnchor = nil }
        }
        .onChange(of: meeting?.id) { _, _ in readingAnchor = nil }
    }

    private func header(meeting: Meeting?, turn: TranscriptTurn?) -> some View {
        return ViewThatFits(in: .horizontal) {
            HStack(spacing: 6) {
                identity(pair: nil)
                CaptionLanguages(model: model)
                Spacer(minLength: 0)
                button(state.showsOriginal ? ui("Hide source", "Ẩn gốc") : ui("Show source", "Hiện gốc")) { state.showsOriginal.toggle() }
                tools(meeting: meeting, turn: turn)
            }
            HStack(spacing: 5) {
                identity(pair: nil, compact: true)
                CaptionLanguages(model: model)
                Spacer(minLength: 0)
                icon(state.showsOriginal ? "eye.slash" : "eye",
                     label: state.showsOriginal ? ui("Hide original", "Ẩn nguyên văn") : ui("Show original", "Hiện nguyên văn")) {
                    state.showsOriginal.toggle()
                }
                tools(meeting: meeting, turn: turn)
            }
        }
        .padding(.vertical, 12)
        .font(.system(size: 12, weight: .medium))
    }

    private func identity(pair: String?, compact: Bool = false) -> some View {
        HStack(spacing: 6) {
            ZStack {
                Text("⠿").font(.system(size: 20)).foregroundStyle(accent)
                FloatingGrip().accessibilityHidden(true)
            }
            .frame(width: 20, height: 24)
            .help(ui("Drag to move", "Kéo để di chuyển"))
            if compact {
                VStack(alignment: .leading, spacing: 2) {
                    if let pair { Text(pair).fontWeight(.semibold).fixedSize() }
                    sessionStatus(compact: true).font(.system(size: 10, weight: .medium))
                }
            } else {
                if let pair { Text(pair).fontWeight(.semibold).fixedSize() }
                sessionStatus(compact: false)
            }
        }
        .foregroundStyle(muted)
    }

    private func sessionStatus(compact: Bool) -> some View {
        TimelineView(.periodic(from: .now, by: 1)) { _ in
            let showClock = model.phase == .recording || model.phase == .paused
            let off = model.phase == .recording && model.allSourcesMuted
            let label = off ? ui("Audio off", "Đã tắt thu âm") : model.phase.label
            let status = showClock ? "\(label) \(meetingClock(model.elapsedSeconds))" : label
            Label(compact && showClock ? meetingClock(model.elapsedSeconds) : status,
                  systemImage: off ? "speaker.slash.fill" : model.phase == .recording ? "circle.fill" : model.phase == .paused ? "pause.fill" : "circle")
                .accessibilityLabel(status)
                .labelStyle(.titleAndIcon)
                .foregroundStyle(model.phase == .recording ? Color(red: 1, green: 0.65, blue: 0.69) : muted)
                .monospacedDigit()
                .lineLimit(1)
                .minimumScaleFactor(0.8)
                .help(status)
        }
    }

    @ViewBuilder private func tools(meeting: Meeting?, turn: TranscriptTurn?) -> some View {
        button(state.style.alternate.title) { controller?.selectStyle(state.style.alternate) }
            .help(state.style == .subtitle ? ui("Switch to conversation", "Đổi sang khung hội thoại") : ui("Switch to subtitles", "Đổi sang thanh phụ đề"))
        button("A−") { state.fontSize = max(13, state.fontSize - 2) }.accessibilityLabel(ui("Decrease text size", "Giảm cỡ chữ"))
        button("A+") { state.fontSize = min(37, state.fontSize + 2) }.accessibilityLabel(ui("Increase text size", "Tăng cỡ chữ"))
        if composerContent != nil {
            icon("keyboard", label: ui("Draft reply", "Soạn câu trả lời")) { controller?.openComposer() }
                .disabled(model.activeMeeting == nil || state.isComposing)
        }
        options(meeting: meeting, turn: turn)
        icon("arrow.up.right", label: ui("Open main window", "Mở cửa sổ chính")) { controller?.showMain() }
        icon("xmark", label: ui("Close floating window", "Đóng cửa sổ nổi")) { controller?.hide() }
    }

    private func options(meeting: Meeting?, turn: TranscriptTurn?) -> some View {
        let auto = model.automaticReplyTarget.map { ui("Auto · \($0.label)", "Tự động · \($0.label)") } ?? ui("Auto", "Tự động")
        return Menu {
            Section(ui("Capture in Meeting Trans", "Thu âm trong Meeting Trans")) {
                ForEach(AudioSource.allCases.filter { $0 == .microphone || model.mode.needsAppAudio }, id: \.self) { source in
                    Button { model.toggleSource(source) } label: {
                        Label(model.captureAction(source), systemImage: model.captureIcon(source))
                    }
                    .disabled(!model.canControlCapture)
                }
            }
            Divider()
            Picker(ui("Translate my reply to", "Dịch lời tôi sang"), selection: Binding(
                get: { model.replyOverride }, set: model.setReplyOverride
            )) {
                Text(auto).tag(nil as MeetingLanguage?)
                Text(ui("Japanese", "Tiếng Nhật")).tag(Optional(MeetingLanguage.japanese))
                Text(MeetingLanguage.chinese.label).tag(Optional(MeetingLanguage.chinese))
                Text(MeetingLanguage.korean.label).tag(Optional(MeetingLanguage.korean))
                Text(ui("English", "Tiếng Anh")).tag(Optional(MeetingLanguage.english))
            }
            .disabled(model.activeMeeting == nil)
            if meeting?.mode.needsAppAudio == true {
                Text(ui("Mute your meeting mic before rehearsing", "Tắt mic trong ứng dụng họp trước khi nói nháp"))
            }
            if let meeting, model.needsFirstReplyTarget(in: meeting) {
                Menu(ui("Choose a language for pending Vietnamese replies", "Chọn đích cho lời Việt đang chờ")) {
                    Button(ui("Japanese", "Tiếng Nhật")) { model.chooseFirstReplyTarget(.japanese, meetingID: meeting.id) }
                    Button(MeetingLanguage.chinese.label) { model.chooseFirstReplyTarget(.chinese, meetingID: meeting.id) }
                    Button(MeetingLanguage.korean.label) { model.chooseFirstReplyTarget(.korean, meetingID: meeting.id) }
                    Button(ui("English", "Tiếng Anh")) { model.chooseFirstReplyTarget(.english, meetingID: meeting.id) }
                }
            }
            if let meeting {
                transcriptOptions(meeting: meeting, turn: turn)
            }
            Button(state.showsOriginal ? ui("Hide original", "Ẩn nguyên văn") : ui("Show original", "Hiện nguyên văn")) { state.showsOriginal.toggle() }
            Picker(ui("Opacity", "Độ đục"), selection: Binding(
                get: { state.backgroundOpacity }, set: { state.backgroundOpacity = $0 }
            )) {
                Text("70%").tag(0.70)
                Text("82%").tag(0.82)
                Text("94%").tag(0.94)
                Text("100%").tag(1.0)
            }
            Divider()
            if model.saveFailure != nil {
                Button(ui("Retry save", "Thử lưu lại")) { Task { await model.retrySaving() } }
                    .disabled(model.isRetryingSave || model.isShuttingDown)
            }
            if capture.requiresReselection && !model.mutedSources.contains(.desktop) {
                Menu(ui("Reselect process", "Chọn lại tiến trình")) { CaptureReselectionActions(capture: capture) }
                    .disabled(capture.reconnectChoices.isEmpty)
            }
            if let title = controls.pauseTitle(), let togglePause = controls.togglePause {
                Button(title) { Task { await togglePause() } }.disabled(!model.canControlCapture)
            }
            Button(ui("Stop and save", "Dừng và lưu")) { Task { await controls.stop() } }
                .disabled(!model.canControlCapture)
        } label: {
            Image(systemName: "ellipsis.circle")
        }
        .menuIndicator(.hidden)
        .menuStyle(.borderlessButton)
        .fixedSize()
        .accessibilityLabel(ui("Meeting options", "Tùy chọn cuộc họp"))
        .help(ui("Translation, display and meeting controls", "Đích dịch, hiển thị và điều khiển phiên"))
    }

    @ViewBuilder
    private func transcriptOptions(meeting: Meeting, turn: TranscriptTurn?) -> some View {
        TranslationOptions(model: model)
        if meeting.segments.contains(where: {
            model.canRetryTranslation($0, in: meeting) && $0.translationState != .pending
        }) {
            Button(ui("Retry translation", "Thử dịch lại")) { model.retryTranslation(meeting: meeting.id) }
                .disabled(!model.translationEnabled)
        }
        if let turn, turn.offersCorrection {
            Menu(ui("Retranscribe in another language", "Chép lại theo ngôn ngữ")) {
                TranscriptCorrectionActions(model: model, edits: edits, meetingID: meeting.id, segmentID: turn.id)
            }
        }
        if !(model.transcriptionBacklog[meeting.id] ?? []).isEmpty {
            Menu(ui("Transcribe missed audio", "Chép bù đoạn bị bỏ qua")) {
                TranscriptBacklogActions(model: model, edits: edits, meeting: meeting)
            }
        }
    }

    private func button(_ title: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title).padding(.horizontal, 4).padding(.vertical, 4)
                .background(.white.opacity(0.09), in: .rect(cornerRadius: 5))
        }
        .buttonStyle(.plain).fixedSize()
    }

    private func icon(_ symbol: String, label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) { Image(systemName: symbol).padding(4).contentShape(Rectangle()) }
            .buttonStyle(.plain).help(label).accessibilityLabel(label)
    }

    private func caption(_ turn: TranscriptTurn, in meeting: Meeting, leading: Bool, showPair: Bool) -> some View {
        let segment = turn.segment
        let translation = segment.translation.flatMap { $0.isEmpty ? nil : $0 }
        let speaking = turn.isProvisional && model.speakingSources.contains(segment.source)
        let isReply = turn.language(in: meeting) == .vietnamese
        let fontSize = state.fontSize * (leading ? 1 : 0.85)
        return VStack(alignment: .leading, spacing: 5) {
            if showPair || meeting.mode.needsAppAudio {
                HStack {
                    let source = segment.source == .desktop ? meeting.mode.desktopLabel : segment.source.label
                    Text(source + " · " + turn.pair(in: meeting))
                        .font(.system(size: 11, weight: .semibold)).foregroundStyle(muted)
                    Spacer()
                    if showPair && turn.offersCorrection {
                        TranscriptCorrectionMenu(model: model, edits: edits, meetingID: meeting.id, segmentID: turn.id)
                            .font(.caption)
                    }
                }
            }
            let showOriginal = state.showsOriginal || translation == nil
            if showOriginal {
                Text(segment.text)
                    .font(.system(size: fontSize, weight: .semibold))
                    .lineSpacing(3)
                    .foregroundStyle(speaking ? accent
                                     : isReply ? MeetingPalette.color(0x8de5d1)
                                     : leading ? .white : MeetingPalette.color(0xd2d4e0))
            }
            if let translation {
                Text(translation)
                    .font(.system(size: showOriginal ? max(10, fontSize * 0.78) : fontSize))
                    .lineSpacing(3)
                    .foregroundStyle(showOriginal ? original : speaking ? accent : .white)
            }
            if let status = turn.status(in: meeting, model: model) {
                Text(status).font(.system(size: 11)).foregroundStyle(segment.translationState == .pending ? accent : muted)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .fixedSize(horizontal: false, vertical: true)
    }
}

private struct FloatingGrip: NSViewRepresentable {
    final class GripView: NSView {
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
        override func mouseDown(with event: NSEvent) { window?.performDrag(with: event) }
        override func resetCursorRects() { addCursorRect(bounds, cursor: .openHand) }
    }

    func makeNSView(context: Context) -> GripView { GripView() }
    func updateNSView(_ nsView: GripView, context: Context) {}
}

private struct FloatingBackdrop: NSViewRepresentable {
    func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.material = .hudWindow
        view.blendingMode = .behindWindow
        view.state = .active
        return view
    }

    func updateNSView(_ nsView: NSVisualEffectView, context: Context) {}
}
