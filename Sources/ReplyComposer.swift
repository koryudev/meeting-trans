import AppKit
import SwiftUI

@MainActor
final class ReplyComposerPresentation: ObservableObject {
    @Published private(set) var opening: UUID?
    fileprivate weak var editor: NSTextView?
    private var returnFocus: (() -> Void)?

    var isExpanded: Bool { opening != nil }

    func open(returnFocus: (() -> Void)? = nil) {
        guard !isExpanded else { return }
        if let returnFocus {
            self.returnFocus = returnFocus
        } else {
            let window = NSApp?.keyWindow
            let responder = window?.firstResponder
            self.returnFocus = { [weak window, weak responder] in
                guard let window, window.isVisible else { return }
                window.makeKey()
                if let responder { window.makeFirstResponder(responder) }
            }
        }
        opening = UUID()
    }

    func collapse(restoreFocus: Bool = true) {
        guard isExpanded else { return }
        let restore = returnFocus
        returnFocus = nil
        opening = nil
        if restoreFocus { restore?() }
    }
}

struct ReplyComposer: View {
    enum Appearance {
        case light, dark

        var background: Color { self == .light ? .white : .white.opacity(0.06) }
        var border: Color { self == .light ? .black.opacity(0.12) : .white.opacity(0.16) }
        var reply: Color { self == .light ? Color(red: 0.03, green: 0.45, blue: 0.41) : .mint }
    }

    @ObservedObject private var model: MeetingModel
    @StateObject private var presentation: ReplyComposerPresentation
    private let appearance: Appearance
    private let showsOpenButton: Bool

    init(model: MeetingModel, presentation: ReplyComposerPresentation? = nil, appearance: Appearance = .light) {
        self.model = model
        _presentation = StateObject(wrappedValue: presentation ?? ReplyComposerPresentation())
        self.appearance = appearance
        showsOpenButton = presentation == nil
    }

    var body: some View {
        Group {
            if let opening = presentation.opening, model.activeMeeting != nil {
                VStack(alignment: .leading, spacing: 8) {
                    input(opening)
                    if let error = model.draft.error {
                        Label(error, systemImage: "exclamationmark.circle")
                            .font(.caption)
                            .foregroundStyle(appearance == .light ? Color(red: 0.53, green: 0.27, blue: 0.05) : .orange)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    if let result = model.draft.result, let target = model.draft.resultTarget {
                        Divider()
                        HStack(alignment: .top, spacing: 8) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(target.label).font(.caption.weight(.semibold))
                                ViewThatFits(in: .vertical) {
                                    Text(result).fixedSize(horizontal: false, vertical: true)
                                    ScrollView { Text(result).frame(maxWidth: .infinity, alignment: .leading) }
                                }
                                .frame(maxHeight: 84, alignment: .topLeading)
                                .font(.callout)
                                .textSelection(.enabled)
                            }
                            .foregroundStyle(appearance.reply)
                            Spacer(minLength: 0)
                            Button(ui("Copy", "Sao chép")) {
                                NSPasteboard.general.clearContents()
                                NSPasteboard.general.setString(result, forType: .string)
                            }
                        }
                    }
                }
                .controlSize(.small)
                .padding(.horizontal, 8)
                .padding(.vertical, 7)
                .background {
                    RoundedRectangle(cornerRadius: 15, style: .continuous)
                        .fill(appearance.background)
                        .shadow(color: .black.opacity(0.05), radius: 3, y: 1)
                }
                .overlay {
                    RoundedRectangle(cornerRadius: 15, style: .continuous)
                        .strokeBorder(appearance.border).allowsHitTesting(false)
                }
                .environment(\.colorScheme, appearance == .light ? .light : .dark)
            } else if showsOpenButton, model.activeMeeting != nil {
                Button {
                    presentation.open()
                } label: {
                    Label(ui("Draft reply", "Soạn câu trả lời"), systemImage: "keyboard")
                }
                .controlSize(.small)
                .frame(maxWidth: .infinity, alignment: .trailing)
            }
        }
        .onChange(of: model.activeMeeting) { _, meeting in
            if meeting == nil { presentation.collapse() }
        }
    }

    private func input(_ opening: UUID) -> some View {
        let disabled = model.isBusy || model.isTranslatingDraft || draftIsBlank
        return VStack(spacing: 6) {
            ReplyDraftEditor(model: model, presentation: presentation, opening: opening,
                             dark: appearance == .dark, translate: { translate() })
                .frame(height: 44)
                .overlay(alignment: .topLeading) {
                    if model.draft.text.isEmpty {
                        Text(ui("Write a reply in Vietnamese…", "Nhập câu trả lời bằng tiếng Việt…"))
                            .font(.system(size: 14))
                            .foregroundStyle(.secondary)
                            .padding(.leading, 7).padding(.top, 5)
                            .allowsHitTesting(false).accessibilityHidden(true)
                    }
                }
                .accessibilityLabel(ui("Vietnamese reply", "Câu trả lời tiếng Việt"))
            HStack(spacing: 6) {
                targetMenu
                Spacer(minLength: 0)
                Button { presentation.collapse() } label: {
                    Image(systemName: "chevron.down")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(.secondary)
                        .frame(width: 28, height: 28).contentShape(Circle())
                }
                .accessibilityLabel(ui("Collapse editor", "Thu gọn ô soạn"))
                .help(ui("Collapse editor (Esc)", "Thu gọn ô soạn (Esc)"))
                Button { translate() } label: {
                    ZStack {
                        Circle().fill(Color.primary.opacity(disabled ? 0.07 : 1))
                        if model.isTranslatingDraft {
                            ProgressView().controlSize(.small)
                        } else {
                            Image(systemName: "translate")
                                .font(.system(size: 13, weight: .medium))
                                .foregroundStyle(disabled ? Color.secondary : (appearance == .light ? Color.white : Color.black))
                        }
                    }
                    .frame(width: 32, height: 32)
                }
                .disabled(disabled)
                .accessibilityLabel(model.isTranslatingDraft ? ui("Translating…", "Đang dịch…") : ui("Translate", "Dịch"))
                .help(ui("Translate (Enter)", "Dịch (Enter)"))
            }
            .buttonStyle(.plain)
        }
    }

    private var needsLanguage: Bool {
        model.draft.needsTarget && model.draftReplyTarget == nil
    }

    private var draftIsBlank: Bool {
        model.draft.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private var targetMenu: some View {
        Menu {
            Button(ui("Auto", "Tự động")) { chooseOverride(nil) }
            ForEach(MeetingLanguage.replyTargets) { language in
                Button(language.label) { chooseOverride(language) }
            }
        } label: {
            HStack(spacing: 6) {
                Image(systemName: "globe")
                Text("VI → \(targetLabel)").lineLimit(1)
                Image(systemName: "chevron.down").font(.system(size: 9, weight: .medium))
            }
            .font(.system(size: 12, weight: .medium))
            .foregroundStyle(needsLanguage ? (appearance == .light ? MeetingPalette.accent : Color.mint) : Color.secondary)
            .padding(.horizontal, 7).frame(height: 28)
            .background(Color.primary.opacity(needsLanguage ? 0.07 : 0), in: Capsule())
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize()
        .accessibilityLabel(ui("Reply language", "Đích dịch câu trả lời"))
    }

    private var targetLabel: String {
        if let override = model.replyOverride { return override.label }
        return model.draftReplyTarget.map { ui("Auto · \($0.label)", "Tự động · \($0.label)") } ?? (needsLanguage ? ui("Choose language to translate", "Chọn ngôn ngữ để dịch") : ui("Auto", "Tự động"))
    }

    private func chooseOverride(_ choice: MeetingLanguage?) {
        if needsLanguage, let choice {
            translate(to: choice)
            return
        }
        model.setReplyOverride(choice)
        model.draft.needsTarget = false
    }

    private func translate(to target: MeetingLanguage? = nil) {
        guard presentation.editor?.hasMarkedText() != true else { return }
        model.translateDraft(target: target)
    }
}

private struct ReplyDraftEditor: NSViewRepresentable {
    let model: MeetingModel
    let presentation: ReplyComposerPresentation
    let opening: UUID
    let dark: Bool
    let translate: () -> Void

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSScrollView()
        let editor = ReplyTextView(frame: .zero)
        editor.isRichText = false
        editor.isAutomaticQuoteSubstitutionEnabled = false
        editor.isAutomaticDashSubstitutionEnabled = false
        editor.isAutomaticTextReplacementEnabled = false
        editor.isAutomaticSpellingCorrectionEnabled = false
        editor.isContinuousSpellCheckingEnabled = false
        editor.writingToolsBehavior = .none
        editor.font = .systemFont(ofSize: 14)
        editor.textColor = dark ? .white : .labelColor
        editor.insertionPointColor = editor.textColor ?? .labelColor
        editor.drawsBackground = false
        editor.textContainerInset = NSSize(width: 2, height: 5)
        editor.isVerticallyResizable = true
        editor.autoresizingMask = [.width]
        editor.textContainer?.widthTracksTextView = true
        editor.setAccessibilityLabel(ui("Vietnamese reply", "Câu trả lời tiếng Việt"))
        scroll.drawsBackground = false
        scroll.documentView = editor
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        guard let editor = scroll.documentView as? ReplyTextView else { return }
        presentation.editor = editor
        editor.onTranslate = translate
        editor.onClear = { model.clearDraft() }
        editor.onCollapse = { presentation.collapse() }
        editor.onTextChange = { text in
            if model.draft.text != text { model.draft.text = text }
        }
        if editor.syncedRevision != model.draft.revision {
            if editor.string != model.draft.text {
                if editor.hasMarkedText() { editor.inputContext?.discardMarkedText() }
                editor.string = model.draft.text
            }
            editor.syncedRevision = model.draft.revision
        }
        if editor.opening != opening {
            editor.opening = opening
            editor.requestFocus { [weak presentation] in
                presentation?.opening == opening
            }
        }
    }
}

@MainActor
final class ReplyTextView: NSTextView {
    var onTranslate: (() -> Void)?
    var onClear: (() -> Void)?
    var onCollapse: (() -> Void)?
    var onTextChange: ((String) -> Void)?
    var opening: UUID?
    var syncedRevision: Int?
    private var focusAllowed: (() -> Bool)?

    override var needsPanelToBecomeKey: Bool { true }

    override func menu(for event: NSEvent) -> NSMenu? {
        let standard = super.menu(for: event)
        guard !string.isEmpty else { return standard }
        let menu = standard?.copy() as? NSMenu ?? NSMenu()
        if !menu.items.isEmpty { menu.insertItem(.separator(), at: 0) }
        menu.insertItem(withTitle: ui("Clear draft and translation", "Xóa nháp và bản dịch"),
                        action: #selector(clearDraft), keyEquivalent: "", at: 0).target = self
        return menu
    }

    @objc private func clearDraft() {
        inputContext?.discardMarkedText()
        onClear?()
    }

    func requestFocus(ifAllowed: @escaping () -> Bool) {
        focusAllowed = ifAllowed
        scheduleFocus()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        scheduleFocus()
    }

    private func scheduleFocus() {
        guard window != nil, focusAllowed != nil else { return }
        DispatchQueue.main.async { [weak self] in
            guard let self, let window = self.window, let allowed = self.focusAllowed else { return }
            self.focusAllowed = nil
            guard allowed() else { return }
            window.makeKey()
            window.makeFirstResponder(self)
        }
    }

    override func didChangeText() {
        super.didChangeText()
        publishCommittedText()
    }

    override func unmarkText() {
        super.unmarkText()
        publishCommittedText()
    }

    private func publishCommittedText() {
        if !hasMarkedText() { onTextChange?(string) }
    }

    override func keyDown(with event: NSEvent) {
        if hasMarkedText() {
            super.keyDown(with: event)
            return
        }
        let modifiers = event.modifierFlags.intersection([.shift, .control, .option, .command])
        switch event.keyCode {
        case 36 where modifiers.isEmpty, 76 where modifiers.isEmpty:
            if !event.isARepeat { onTranslate?() }
        case 36 where modifiers == .shift, 76 where modifiers == .shift:
            insertNewline(nil)
        case 53 where modifiers.isEmpty:
            onCollapse?()
        default:
            super.keyDown(with: event)
        }
    }
}
