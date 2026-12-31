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

        var background: Color { self == .light ? Color(red: 0.98, green: 0.98, blue: 1) : .white.opacity(0.06) }
        var border: Color { self == .light ? Color(red: 0.92, green: 0.91, blue: 0.96) : .white.opacity(0.16) }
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
                    HStack(spacing: 8) {
                        Text(ui("Draft reply", "Soạn câu trả lời")).font(.subheadline.weight(.semibold))
                        Spacer(minLength: 0)
                        targetMenu
                        Button {
                            presentation.collapse()
                        } label: {
                            Image(systemName: "chevron.down")
                        }
                        .help(ui("Collapse editor", "Thu gọn ô soạn"))
                        .accessibilityLabel(ui("Collapse editor", "Thu gọn ô soạn"))
                    }
                    HStack(spacing: 4) {
                        ReplyDraftEditor(model: model, presentation: presentation, opening: opening,
                                         dark: appearance == .dark, translate: { translate() })
                            .frame(minHeight: 48, idealHeight: 48, maxHeight: 56)
                            .accessibilityLabel(ui("Vietnamese reply", "Câu trả lời tiếng Việt"))
                        let disabled = model.isBusy || model.isTranslatingDraft || draftIsBlank
                        Button { translate() } label: {
                            Image(systemName: "translate")
                                .font(.system(size: 15, weight: .medium))
                                .foregroundStyle(.white)
                                .frame(width: 28, height: 28)
                                .background(MeetingPalette.accent, in: RoundedRectangle(cornerRadius: 7))
                        }
                        .buttonStyle(.plain)
                        .disabled(disabled)
                        .opacity(disabled ? 0.45 : 1)
                        .accessibilityLabel(ui("Translate", "Dịch"))
                        .help(ui("Translate (Enter)", "Dịch (Enter)"))
                        .padding(.trailing, 7)
                    }
                    .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(appearance.border)
                        .allowsHitTesting(false))
                    if model.draft.needsTarget && model.draftReplyTarget == nil {
                        HStack(spacing: 8) {
                            Text(ui("Translate to which language?", "Dịch sang ngôn ngữ nào?"))
                            Spacer(minLength: 0)
                            Button(ui("Japanese", "Nhật")) { translate(to: .japanese) }
                            Button("ZH") { translate(to: .chinese) }
                            Button("KO") { translate(to: .korean) }
                            Button(ui("English", "Anh")) { translate(to: .english) }
                        }
                        .font(.caption)
                    }
                    if let error = model.draft.error {
                        Label(error, systemImage: "exclamationmark.circle")
                            .font(.caption)
                            .foregroundStyle(appearance == .light ? Color(red: 0.53, green: 0.27, blue: 0.05) : .orange)
                            .fixedSize(horizontal: false, vertical: true)
                    } else if model.isTranslatingDraft {
                        Text(ui("Translating…", "Đang dịch…")).font(.caption).foregroundStyle(.secondary)
                    }
                    if let result = model.draft.result, let target = model.draft.resultTarget {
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
                .padding(10)
                .background(appearance.background, in: RoundedRectangle(cornerRadius: 9))
                .overlay(RoundedRectangle(cornerRadius: 9).strokeBorder(appearance.border).allowsHitTesting(false))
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

    private var draftIsBlank: Bool {
        model.draft.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private var targetMenu: some View {
        Menu {
            Button(ui("Auto", "Tự động")) { chooseOverride(nil) }
            Button(ui("Japanese", "Tiếng Nhật")) { chooseOverride(.japanese) }
            Button(MeetingLanguage.chinese.label) { chooseOverride(.chinese) }
            Button(MeetingLanguage.korean.label) { chooseOverride(.korean) }
            Button(ui("English", "Tiếng Anh")) { chooseOverride(.english) }
        } label: {
            Text("VI → \(targetLabel)")
                .lineLimit(1)
        }
        .fixedSize()
        .accessibilityLabel(ui("Reply language", "Đích dịch câu trả lời"))
    }

    private var targetLabel: String {
        if let override = model.replyOverride { return override.label }
        return model.draftReplyTarget.map { ui("Auto · \($0.label)", "Tự động · \($0.label)") } ?? ui("Select language", "Chọn đích")
    }

    private func chooseOverride(_ choice: MeetingLanguage?) {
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
        editor.font = .systemFont(ofSize: 13)
        editor.textColor = dark ? .white : .labelColor
        editor.insertionPointColor = editor.textColor ?? .labelColor
        editor.drawsBackground = false
        editor.textContainerInset = NSSize(width: 4, height: 5)
        editor.isVerticallyResizable = true
        editor.autoresizingMask = [.width]
        editor.textContainer?.widthTracksTextView = true
        editor.setAccessibilityLabel(ui("Vietnamese reply", "Câu trả lời tiếng Việt"))
        scroll.drawsBackground = false
        scroll.documentView = editor
        scroll.hasVerticalScroller = true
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
