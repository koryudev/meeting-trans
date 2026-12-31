import AppKit
import SwiftUI
import UniformTypeIdentifiers

struct TranscriptExport: Sendable {
    let meeting: Meeting

    var filename: String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd HH-mm-ss"
        return "Meeting Trans \(formatter.string(from: meeting.startedAt)).txt"
    }

    func write(to url: URL, includeTranslations: Bool) throws {
        let title = meeting.title?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let date = meeting.startedAt.formatted(.dateTime.day().month(.wide).year().hour().minute().second()
            .locale(InterfaceLanguage.current.locale))
        var text = title.isEmpty ? ui("Meeting transcript", "Bản ghi cuộc họp") : title
        text += "\n\(date)\n"

        // Only finalized rows belong to the meeting. Live previews and drafts stay out of the file.
        for row in meeting.segments.sorted(by: transcriptOrder) {
            let source = row.source == .desktop ? meeting.mode.desktopLabel : row.source.label
            text += "\n[\(timestamp(row.start)) – \(timestamp(row.end))] \(source)\n"
            text += line(row.text, language: meeting.language(of: row))
            if includeTranslations, let translation = row.translation,
               !translation.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                // Multi-language results already carry a code on each translated line.
                let target = row.extraTargets.isEmpty ? meeting.translationTarget(of: row) : nil
                text += line(translation, language: target)
            }
        }
        try text.write(to: url, atomically: true, encoding: .utf8)
    }

    private func line(_ text: String, language: MeetingLanguage?) -> String {
        let prefix = language.map { $0.rawValue.uppercased() + "  " } ?? ""
        return prefix + text + "\n"
    }

    private func timestamp(_ seconds: TimeInterval) -> String {
        guard seconds.isFinite, let ms = Int64(exactly: (max(0, seconds) * 1000).rounded()) else { return "—" }
        return String(format: "%02lld:%02lld:%02lld.%03lld", ms / 3_600_000, ms / 60_000 % 60,
                      ms / 1000 % 60, ms % 1000)
    }
}

struct TranscriptExportButton: View {
    let meeting: Meeting
    let isLive: Bool
    @State private var exporting = false
    @State private var failure: String?

    var body: some View {
        Button {
            let snapshot = TranscriptExport(meeting: meeting)
            exporting = true
            Task { await save(snapshot) }
        } label: {
            Label(ui("Export TXT", "Xuất TXT"), systemImage: "square.and.arrow.down")
        }
        .buttonStyle(MeetingButtonStyle(tone: .accent))
        .disabled(exporting || meeting.segments.isEmpty)
        .help(ui("Save finalized lines as a text file", "Lưu các câu đã chốt vào tệp văn bản"))
        .alert(ui("Could not export transcript", "Không xuất được bản ghi"), isPresented: Binding(
            get: { failure != nil }, set: { if !$0 { failure = nil } }
        )) { Button(ui("Close", "Đóng")) { failure = nil } }
        message: { Text(failure ?? "") }
    }

    @MainActor
    private func save(_ snapshot: TranscriptExport) async {
        defer { exporting = false }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.plainText]
        panel.nameFieldStringValue = snapshot.filename
        panel.isExtensionHidden = false
        panel.canCreateDirectories = true
        if isLive {
            panel.message = ui("Only lines finalized when you clicked Export are included. Recording continues.",
                               "Chỉ xuất các câu đã chốt lúc bạn bấm Xuất. Phiên ghi vẫn tiếp tục.")
        }
        let translations = NSButton(checkboxWithTitle: ui("Include translations", "Kèm bản dịch"),
                                    target: nil, action: nil)
        translations.state = .on
        translations.sizeToFit()
        panel.accessoryView = translations
        let response: NSApplication.ModalResponse
        if let window = NSApp.keyWindow {
            response = await panel.beginSheetModal(for: window)
        } else {
            response = await panel.begin()
        }
        guard response == .OK, let url = panel.url else { return }
        let includeTranslations = translations.state == .on
        do {
            try await Task.detached(priority: .utility) {
                try snapshot.write(to: url, includeTranslations: includeTranslations)
            }.value
        } catch {
            failure = error.localizedDescription
        }
    }
}
