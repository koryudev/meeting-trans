import SwiftUI

func transcriptOrder(_ lhs: Segment, _ rhs: Segment) -> Bool {
    if lhs.start != rhs.start { return lhs.start < rhs.start }
    if lhs.source != rhs.source { return lhs.source == .desktop }
    return lhs.id.uuidString < rhs.id.uuidString
}

func floatingSubtitle(in turns: [Segment]) -> Segment? {
    guard let newest = turns.max(by: transcriptOrder) else { return nil }
    // Intervals that merely touch do not count as overlapping speech.
    let overlappingDesktop = turns.lazy.filter {
        $0.source == .desktop && $0.start <= newest.start
            && ($0.end > newest.start || $0.start == newest.start)
    }.max(by: transcriptOrder)
    return overlappingDesktop ?? newest
}

func transcriptPair(for segment: Segment, in meeting: Meeting) -> String {
    let source = meeting.language(of: segment)
    let code = source?.rawValue.uppercased() ?? "?"
    if let outputs = segment.outputs {
        let targets = outputs.filter { $0 != source }.map { $0.rawValue.uppercased() }
        return targets.isEmpty ? code : code + " → " + targets.joined(separator: ", ")
    }
    return [code,
     meeting.translationTarget(of: segment)?.rawValue.uppercased()]
        .compactMap { $0 }.joined(separator: " → ")
}

struct TranscriptTurn: Identifiable {
    let segment: Segment
    var preview: LiveUtterance?

    var id: UUID { segment.id }
    var isProvisional: Bool { preview != nil }

    func language(in meeting: Meeting) -> MeetingLanguage? {
        if let preview { return preview.language }
        return meeting.language(of: segment)
    }

    func pair(in meeting: Meeting) -> String {
        guard let preview else { return transcriptPair(for: segment, in: meeting) }
        if preview.language != nil, !preview.languageIsUncertain, segment.outputs != nil {
            return transcriptPair(for: segment, in: meeting)
        }
        var source = preview.language?.rawValue.uppercased() ?? "?"
        if preview.language != nil && preview.languageIsUncertain { source += "?" }
        return [source, segment.targetLanguage?.rawValue.uppercased()]
            .compactMap { $0 }.joined(separator: " → ")
    }

    var offersCorrection: Bool {
        !isProvisional && segment.languageIsUncertain
    }

    @MainActor
    func status(in meeting: Meeting, model: MeetingModel) -> String? {
        guard let preview else { return transcriptStatus(segment, in: meeting, model: model) }
        if let error = segment.translationError { return error }
        if segment.translation != nil { return ui("Draft translation", "Bản dịch tạm") }
        if segment.translationState == .pending { return ui("Translating preview", "Đang dịch tạm") }
        return preview.languageIsUncertain ? ui("Detecting language", "Đang nhận diện ngôn ngữ") : ui("Transcribing", "Đang chép lời")
    }
}

@MainActor
func transcriptTurns(in meeting: Meeting, model: MeetingModel) -> [TranscriptTurn] {
    var turns = meeting.segments.map { TranscriptTurn(segment: model.displaySegment($0, in: meeting)) }
    if meeting.id == model.activeMeeting {
        let finalized = Set(meeting.segments.map(\.id))
        for line in model.previews where !line.preview.isEmpty && !finalized.contains(line.id) {
            let translation = model.previewTranslations[line.id].flatMap { result in
                result.key.meeting == meeting.id && result.input.text.utf8.elementsEqual(line.preview.utf8)
                    && !line.languageIsUncertain && result.key.source == line.language ? result : nil
            }
            let localTarget = line.languageIsUncertain ? nil : line.language.flatMap {
                replyTarget(for: $0, override: nil, context: nil)
            }
            let segment = Segment(id: line.id, source: line.source, start: line.start, end: line.end,
                                  text: line.preview, language: line.language,
                                  targetLanguage: translation?.key.target ?? localTarget,
                                  translation: translation?.displayText, translationState: translation?.state ?? .local,
                                  translationError: translation?.error, revision: line.revision)
            var live = segment
            if !model.outputs.isEmpty { live.selectOutputs(model.outputs) }
            turns.append(TranscriptTurn(segment: live, preview: line))
        }
    }
    return turns.sorted { transcriptOrder($0.segment, $1.segment) }
}

@MainActor
func transcriptStatus(_ segment: Segment, in meeting: Meeting, model: MeetingModel) -> String? {
    if segment.outputs != nil && segment.language == segment.targetLanguage { return nil }
    if let error = segment.translationError { return error }
    if segment.translationState == .pending { return ui("Translating", "Đang dịch") }
    if segment.languageIsUncertain {
        return ui("Low confidence", "Nhận diện chưa chắc chắn")
    }
    if let translation = segment.translation, !translation.isEmpty { return nil }
    if meeting.language(of: segment) == .vietnamese && segment.targetLanguage == nil {
        return model.waitsForReplyContext(segment, in: meeting)
            ? ui("Waiting for previous speech", "Đang chờ nhận dạng lượt trước") : ui("Select a target language", "Đang chờ chọn ngôn ngữ đích")
    }
    switch segment.translationState {
    case .missingConfig: return ui("Translation settings unavailable", "Thiếu cấu hình dịch.")
    case .failed: return ui("Translation failed", "Dịch chưa thành công")
    default: return ui("No translation yet", "Chưa có bản dịch")
    }
}

enum MeetingPalette {
    static let sidebar = color(0x1e2036)
    static let sidebarSelection = color(0x3b3c60)
    static let sidebarControl = color(0x30324d)
    static let sidebarText = color(0xeceefd)
    static let sidebarMuted = color(0xa6abc5)
    static let wave = color(0xa8a2ff)
    static let ink = color(0x1c2036)
    static let original = color(0x64687b)
    static let muted = color(0x71758b)
    static let divider = color(0xedecf4)
    static let footer = color(0xfafaff)
    static let primary = color(0x242744)
    static let accent = color(0x594aca)
    static let accentBackground = color(0xefedff)
    static let temporary = color(0xf4f3ff)
    static let reply = color(0x087469)
    static let replyBackground = color(0xdbf5f1)

    static func color(_ hex: UInt32) -> Color {
        Color(red: Double((hex >> 16) & 255) / 255,
              green: Double((hex >> 8) & 255) / 255,
              blue: Double(hex & 255) / 255)
    }
}

func meetingClock(_ seconds: TimeInterval) -> String {
    guard seconds.isFinite, let elapsed = Int(exactly: max(0, seconds).rounded(.down)) else { return "—" }
    if elapsed >= 3600 {
        return String(format: "%d:%02d:%02d", elapsed / 3600, elapsed / 60 % 60, elapsed % 60)
    }
    return String(format: "%02d:%02d", elapsed / 60, elapsed % 60)
}

struct TranscriptRow: View {
    let segment: Segment
    let source: String
    let pair: String
    let isReply: Bool
    let isTemporary: Bool
    let speaking: Bool
    let status: String?
    var action: Action?
    var correction: TranscriptCorrectionMenu?

    struct Action {
        let title: String
        let symbol: String
        var highlighted = false
        let perform: () -> Void
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 9) {
                    metadata
                    Spacer(minLength: 6)
                    trailing
                }
                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 9) { metadata }
                    HStack(spacing: 9) { trailing }
                }
            }
            VStack(alignment: .leading, spacing: 5) {
                Text(segment.text)
                    .font(.system(size: 20, weight: .semibold))
                    .foregroundStyle(speaking ? MeetingPalette.accent
                                     : isReply ? MeetingPalette.reply : MeetingPalette.ink)
                    .padding(.vertical, 2)
                    .textSelection(.enabled)
                if let translation = segment.translation, !translation.isEmpty {
                    Text(translation)
                        .font(.system(size: 15))
                        .foregroundStyle(MeetingPalette.original)
                        .padding(.vertical, 1)
                        .textSelection(.enabled)
                }
                if let status, !isTemporary {
                    Text(status).font(.system(size: 12)).foregroundStyle(MeetingPalette.muted)
                        .textSelection(.enabled)
                }
            }
            .lineSpacing(3)
            .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.vertical, 17)
        .padding(.horizontal, 14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background {
            if speaking || action?.highlighted == true {
                RoundedRectangle(cornerRadius: 12).fill(MeetingPalette.temporary)
            }
        }
        .overlay(alignment: .top) {
            if !speaking && action?.highlighted != true { Rectangle().fill(MeetingPalette.divider).frame(height: 1) }
        }
    }

    @ViewBuilder private var metadata: some View {
        Text(pair)
            .font(.system(size: 11, weight: .semibold))
            .padding(.horizontal, 7).padding(.vertical, 4)
            .foregroundStyle(isReply ? MeetingPalette.reply : MeetingPalette.accent)
            .background(isReply ? MeetingPalette.replyBackground : MeetingPalette.accentBackground,
                        in: RoundedRectangle(cornerRadius: 5))
        Text(source).fontWeight(.medium).foregroundStyle(MeetingPalette.muted)
        Text("\(meetingClock(segment.start))–\(meetingClock(segment.end))")
            .monospacedDigit().foregroundStyle(MeetingPalette.muted)
    }

    @ViewBuilder private var trailing: some View {
        if isTemporary, let status {
            Label(status, systemImage: "circle.fill")
                .font(.system(size: 12, weight: .medium)).foregroundStyle(MeetingPalette.accent)
                .labelStyle(.titleAndIcon)
        }
        if let action {
            Button(action: action.perform) { Label(action.title, systemImage: action.symbol) }
                .buttonStyle(MeetingButtonStyle(tone: .accent, compact: true))
        }
        if let correction { correction }
    }
}

struct TranscriptView: View {
    @ObservedObject var model: MeetingModel
    @ObservedObject var edits: TranscriptEditPresentation
    var rowAction: ((Meeting, Segment) -> TranscriptRow.Action?)?

    var body: some View {
        let meeting = model.showing
        let isLive = meeting?.id != nil && meeting?.id == model.activeMeeting
        let turns = meeting.map { transcriptTurns(in: $0, model: model) } ?? []
        TranscriptScroll(isLive: isLive, autoScroll: model.autoScroll) {
            if let meeting, !turns.isEmpty {
                ForEach(turns) { turn in
                    row(turn, in: meeting, isLive: isLive)
                }
            } else if model.isLoadingHistory {
                ProgressView(ui("Loading history", "Đang mở lịch sử"))
                    .padding(14)
            } else {
                Text(isLive ? ui("Captions will appear when speech is detected.", "Lời thoại sẽ hiện khi nhận dạng được tiếng nói.")
                     : meeting != nil ? ui("This meeting has no transcript.", "Cuộc họp này chưa có lời thoại.")
                     : ui("Click Start to transcribe your meeting.", "Bấm Bắt đầu để chép lời cuộc họp."))
                    .foregroundStyle(MeetingPalette.muted)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(14)
            }
        }
        .id(meeting?.id)
    }

    private func row(_ turn: TranscriptTurn, in meeting: Meeting, isLive: Bool) -> some View {
        let segment = turn.segment
        let isWaiting = segment.translationState == .pending
        let source = segment.source == .desktop ? meeting.mode.desktopLabel : segment.source.label
        return TranscriptRow(
            segment: segment,
            source: source,
            pair: turn.pair(in: meeting),
            isReply: turn.language(in: meeting) == .vietnamese,
            isTemporary: turn.isProvisional || (isLive && isWaiting),
            speaking: turn.isProvisional && model.speakingSources.contains(segment.source),
            status: turn.status(in: meeting, model: model),
            action: turn.isProvisional ? nil : rowAction?(meeting, segment),
            correction: turn.offersCorrection
                ? TranscriptCorrectionMenu(model: model, edits: edits, meetingID: meeting.id, segmentID: segment.id)
                : nil
        )
        .font(.system(size: 13))
    }

}

@MainActor
final class TranscriptEditPresentation: ObservableObject {
    struct Feedback {
        let message: String
        var isError = false
    }

    @Published private(set) var workingMeetingID: UUID?
    @Published private(set) var feedback: [UUID: Feedback] = [:]

    var isWorking: Bool { workingMeetingID != nil }

    func run(meetingID: UUID, _ operation: @escaping @MainActor () async throws -> String) {
        guard !isWorking else { return }
        workingMeetingID = meetingID
        feedback[meetingID] = nil
        Task {
            defer { workingMeetingID = nil }
            do {
                let message = try await operation()
                feedback[meetingID] = Feedback(message: message)
            } catch {
                feedback[meetingID] = Feedback(message: error.localizedDescription, isError: true)
            }
        }
    }

    func dismissFeedback(in meetingID: UUID) { feedback[meetingID] = nil }
}

struct TranscriptEditFeedback: View {
    @ObservedObject var edits: TranscriptEditPresentation
    let meetingID: UUID

    var body: some View {
        if edits.workingMeetingID == meetingID {
            ProgressView(ui("Transcribing again…", "Đang chép lại…"))
                .controlSize(.small).font(.caption)
        } else if let feedback = edits.feedback[meetingID] {
            HStack {
                Label(feedback.message, systemImage: feedback.isError ? "exclamationmark.circle" : "checkmark.circle")
                    .font(.caption).lineLimit(2).help(feedback.message)
                Button { edits.dismissFeedback(in: meetingID) } label: {
                    Image(systemName: "xmark")
                }
                .buttonStyle(.plain)
                .accessibilityLabel(ui("Dismiss transcription notice", "Đóng thông báo chép lại"))
            }
        }
    }
}

struct TranscriptCorrectionMenu: View {
    @ObservedObject var model: MeetingModel
    @ObservedObject var edits: TranscriptEditPresentation
    let meetingID: UUID
    let segmentID: UUID

    var body: some View {
        Menu(ui("Retranscribe in another language", "Chép lại theo ngôn ngữ")) {
            TranscriptCorrectionActions(model: model, edits: edits, meetingID: meetingID, segmentID: segmentID)
        }
        .menuStyle(.borderlessButton)
        .fixedSize()
        .disabled(edits.isWorking || model.isBusy || model.isShuttingDown)
    }
}

struct TranscriptCorrectionActions: View {
    @ObservedObject var model: MeetingModel
    @ObservedObject var edits: TranscriptEditPresentation
    let meetingID: UUID
    let segmentID: UUID

    var body: some View {
        if model.activeMeeting == nil {
            Button(ui("Download languages…", "Tải ngôn ngữ…")) { model.showingSpeechModels = true }
        }
        ForEach(model.enabledSpeech) { language in
            Button(language.label) {
                edits.run(meetingID: meetingID) {
                    _ = try await model.correctTranscript(meeting: meetingID, segment: segmentID, language: language)
                    return ui("Transcription updated.", "Đã chép lại đoạn nói.")
                }
            }
        }
        .disabled(edits.isWorking || model.isBusy || model.isShuttingDown)
    }
}

struct TranscriptBacklogActions: View {
    @ObservedObject var model: MeetingModel
    @ObservedObject var edits: TranscriptEditPresentation
    let meeting: Meeting

    var body: some View {
        let ranges = Set(model.transcriptionBacklog[meeting.id] ?? []).sorted {
            if $0.start != $1.start { return $0.start < $1.start }
            if $0.source != $1.source { return $0.source == .desktop }
            return $0.end < $1.end
        }
        ForEach(ranges, id: \.self) { range in
            let label = "\(range.source.label) · \(timestamp(range.start))–\(timestamp(range.end))"
            Button(label) { replay(range) }
            if let context = nearbyAudio(for: range) {
                Button(ui("\(label) · Include adjacent audio", "\(label) · Kèm âm thanh liền kề")) { replay(range, using: context) }
            }
        }
        .disabled(edits.isWorking || model.isBusy || model.isShuttingDown)
    }

    private func nearbyAudio(for range: ASRBacklog) -> ASRBacklog? {
        guard range.end - range.start < 0.5 else { return nil }
        let limit = meeting.id == model.activeMeeting ? model.elapsedSeconds
            : meeting.durationMS.map { Double($0) / 1_000 } ?? range.end
        let start = max(0, range.start - 0.5)
        let end = max(range.end, min(limit, range.end + 0.5))
        guard end - start >= 0.5 else { return nil }
        return ASRBacklog(source: range.source, start: start, end: end)
    }

    private func timestamp(_ seconds: TimeInterval) -> String {
        guard let centiseconds = Int(exactly: (max(0, seconds) * 100).rounded(.down)) else { return "—" }
        return meetingClock(Double(centiseconds / 100)) + String(format: ".%02d", centiseconds % 100)
    }

    private func replay(_ range: ASRBacklog, using context: ASRBacklog? = nil) {
        edits.run(meetingID: meeting.id) {
            let recovered = try await model.backfillTranscription(meeting: meeting.id, range: range, using: context)
            return recovered.isEmpty ? ui("No speech detected in the recovered audio.", "Không nhận dạng được tiếng nói trong khoảng đã chép bù.") : ui("Missed audio transcribed.", "Đã chép bù lời thoại.")
        }
    }
}

struct TranscriptScroll<Rows: View>: View {
    private struct Viewport: Equatable {
        let offset: CGFloat
        let contentHeight: CGFloat
        let containerHeight: CGFloat
        let atEnd: Bool

        init(_ geometry: ScrollGeometry) {
            offset = geometry.contentOffset.y
            contentHeight = geometry.contentSize.height
            containerHeight = geometry.containerSize.height
            atEnd = contentHeight - geometry.visibleRect.maxY <= 32
        }

        func layoutChanged(since previous: Self) -> Bool {
            contentHeight != previous.contentHeight || containerHeight != previous.containerHeight
        }
    }

    let isLive: Bool
    let autoScroll: Bool
    private let isSubtitle: Bool
    var horizontalPadding: CGFloat
    var bottomPadding: CGFloat
    private let readingAnchor: Binding<UUID?>?
    private let rows: Rows
    @State private var following: Bool
    @State private var interacting = false
    @State private var pageAdvance: Task<Void, Never>?
    @State private var pageOffset: CGFloat?
    @State private var readyToPage = false
    @State private var pageEnd: CGFloat = 0
    @State private var pageHeight: CGFloat = 0
    @State private var settling: Task<Void, Never>?
    @State private var scrollPosition: ScrollPosition

    init(isLive: Bool, autoScroll: Bool = true, horizontalPadding: CGFloat = 28, bottomPadding: CGFloat = 18,
         readingAnchor: Binding<UUID?>? = nil, isSubtitle: Bool = false, @ViewBuilder rows: () -> Rows) {
        self.isLive = isLive
        self.autoScroll = autoScroll
        self.isSubtitle = isSubtitle
        self.horizontalPadding = horizontalPadding
        self.bottomPadding = bottomPadding
        self.readingAnchor = readingAnchor
        self.rows = rows()
        let heldTurn = readingAnchor?.wrappedValue
        _following = State(initialValue: heldTurn == nil)
        var position = ScrollPosition(idType: UUID.self)
        if let heldTurn { position.scrollTo(id: heldTurn, anchor: .top) }
        _scrollPosition = State(initialValue: position)
    }

    @ViewBuilder private var content: some View {
        if isSubtitle {
            // Measure the current caption in one pass so an estimated height cannot cancel paging.
            VStack(alignment: .leading, spacing: 0) { rows }
        } else {
            LazyVStack(alignment: .leading, spacing: 0) {
                rows
            }
            .scrollTargetLayout(isEnabled: readingAnchor != nil)
        }
    }

    var body: some View {
        ScrollView {
            content
                .padding(.horizontal, horizontalPadding)
                .padding(.bottom, bottomPadding)
        }
        .scrollPosition($scrollPosition, anchor: .top)
        .defaultScrollAnchor(isLive && autoScroll && following ? .bottom : .top, for: .initialOffset)
        // Restoring a panel materializes the entire existing history in several passes.
        // Only page subsequent arrivals, never intermediate estimates of the initial stack.
        .task {
            try? await Task.sleep(for: .milliseconds(200))
            if !Task.isCancelled { readyToPage = true }
        }
        .onScrollPhaseChange { _, phase, context in
            guard isLive else { return }
            switch phase {
            case .interacting, .decelerating:
                settling?.cancel()
                settling = nil
                cancelPaging()
                interacting = true
                updateFollowing(atEnd: Viewport(context.geometry).atEnd)
            case .idle where interacting:
                updateFollowing(atEnd: Viewport(context.geometry).atEnd)
                interacting = false
            default:
                break
            }
        }
        .onScrollGeometryChange(for: Viewport.self, of: Viewport.init) { previous, current in
            guard isLive else { return }
            if current.layoutChanged(since: previous) || pageHeight == 0 {
                pageEnd = current.contentHeight
                pageHeight = current.containerHeight
                // A wheel jump to the bottom can also change LazyVStack's height estimate.
                if !following && !previous.atEnd && current.atEnd && current.offset > previous.offset && !interacting {
                    updateFollowing(atEnd: true)
                }
                if autoScroll && following && !interacting {
                    let growth = current.contentHeight - previous.contentHeight
                    if readyToPage && previous.containerHeight > 0 && growth > current.containerHeight * 0.8 {
                        let first = min(previous.offset, previous.contentHeight - current.containerHeight)
                        advance(from: first)
                    } else if pageAdvance == nil {
                        scrollToLive()
                    }
                }
            } else if let target = pageOffset, current.offset != previous.offset {
                if abs(current.offset - target) > 2 {
                    cancelPaging()
                    updateFollowing(atEnd: current.atEnd)
                }
            } else if settling == nil, current.offset != previous.offset,
                      readingAnchor == nil || scrollPosition.isPositionedByUser {
                // Wheel or accessibility scrolling can move the view without a gesture phase.
                updateFollowing(atEnd: current.atEnd)
            }
        }
        .onChange(of: scrollPosition.viewID(type: UUID.self)) { _, id in
            if !following, scrollPosition.isPositionedByUser, let id {
                readingAnchor?.wrappedValue = id
            }
        }
        .onChange(of: readingAnchor?.wrappedValue) { previous, current in
            if previous != nil && current == nil && !following { scrollToLive() }
        }
        .onChange(of: autoScroll) { _, enabled in
            cancelPaging()
            settling?.cancel()
            settling = nil
            if isLive && enabled {
                Task { @MainActor in
                    await Task.yield()
                    scrollToLive()
                }
            }
        }
        .onDisappear { readyToPage = false; cancelPaging(); settling?.cancel(); settling = nil }
        .padding(.trailing, isLive ? 32 : 0)
        .overlay(alignment: .bottomTrailing) {
            if isLive && autoScroll && !following {
                Button { scrollToLive() } label: {
                    Image(systemName: "arrow.down.circle.fill").font(.system(size: 23))
                }
                .buttonStyle(.plain)
                .foregroundStyle(MeetingPalette.wave)
                .help(ui("Back to live", "Trở về trực tiếp"))
                .accessibilityLabel(ui("Back to live", "Trở về trực tiếp"))
                .padding(.bottom, 10)
                .padding(.trailing, 5)
            }
        }
    }

    private func cancelPaging() {
        pageAdvance?.cancel()
        pageAdvance = nil
        pageOffset = nil
    }

    // Keep a few lines in common between screens when an entire translation arrives at once.
    private func advance(from offset: CGFloat) {
        let height = pageHeight
        guard height > 0, pageAdvance == nil else { return }
        let next = max(0, offset + height * 0.72)
        guard next + height < pageEnd else { scrollToLive(); return }
        settling?.cancel()
        settling = nil
        pageOffset = next
        scrollPosition.scrollTo(y: next)
        pageAdvance = Task { @MainActor in
            try? await Task.sleep(for: .seconds(2))
            guard !Task.isCancelled else { return }
            pageAdvance = nil
            pageOffset = nil
            if following && !interacting {
                advance(from: next)
            }
        }
    }

    private func updateFollowing(atEnd: Bool) {
        following = atEnd
        if atEnd {
            readingAnchor?.wrappedValue = nil
        } else if let id = scrollPosition.viewID(type: UUID.self) {
            readingAnchor?.wrappedValue = id
        }
    }

    private func scrollToLive() {
        cancelPaging()
        updateFollowing(atEnd: true)
        // A short spacer at the live edge distorts LazyVStack's estimate of offscreen
        // turn heights. Target the edge itself so turn IDs remain stable across resizes.
        scrollPosition.scrollTo(edge: .bottom)
        guard readingAnchor == nil, settling == nil else { return }
        settling = Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(80))
            guard !Task.isCancelled else { return }
            if following && !interacting && pageHeight > 0 {
                scrollPosition.scrollTo(y: max(0, pageEnd - pageHeight))
            }
            settling = nil
        }
    }
}

struct MeetingButtonStyle: ButtonStyle {
    enum Tone { case primary, accent, plain }
    let tone: Tone
    var compact = false
    @Environment(\.isEnabled) private var enabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: compact ? 12 : 13, weight: .semibold))
            .foregroundStyle(tone == .primary ? Color.white : MeetingPalette.accent)
            .padding(.horizontal, compact ? 9 : 14)
            .padding(.vertical, compact ? 4 : 9)
            .background(background, in: RoundedRectangle(cornerRadius: compact ? 6 : 9))
            .opacity(enabled ? (configuration.isPressed ? 0.72 : 1) : 0.45)
    }

    private var background: Color {
        switch tone {
        case .primary: MeetingPalette.primary
        case .accent: MeetingPalette.accentBackground
        case .plain: .clear
        }
    }
}
