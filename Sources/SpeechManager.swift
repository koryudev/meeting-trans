import SwiftUI

struct VietnameseASRPicker: View {
    @ObservedObject var model: MeetingModel

    var body: some View {
        if model.enabledSpeech.contains(.vietnamese) {
            HStack {
                Text(ui("Vietnamese ASR", "Nhận dạng tiếng Việt"))
                Spacer()
                if model.activeMeeting != nil {
                    Text(model.preferredVietnameseASR.rawValue).foregroundStyle(.secondary)
                } else {
                    Picker(ui("Vietnamese ASR", "Nhận dạng tiếng Việt"), selection: Binding(
                        get: { model.vietnameseASR }, set: model.selectVietnameseASR
                    )) {
                        ForEach(MeetingModel.VietnameseASR.allCases, id: \.self) { choice in
                            Text(choice == .automatic ? "Auto · " + model.automaticVietnameseASR.rawValue : choice.rawValue)
                                .tag(choice)
                                .disabled(choice == .gipformer && !model.gipformerInstalled)
                        }
                    }
                    .labelsHidden()
                    .frame(width: 165)
                    .disabled(model.isBusy)
                }
            }
        }
    }
}

struct SpeechManager: View {
    @ObservedObject var model: MeetingModel
    @Environment(\.dismiss) private var dismiss
    @State private var query = ""
    @State private var pending: SpeechCatalog.Pack?
    @State private var task: Task<Void, Never>?
    @State private var message = ""
    private let catalog = SpeechCatalog.shared
    private var root: URL { model.modelDirectory ?? SpeechCatalog.storage }

    private var results: [MeetingLanguage] {
        MeetingLanguage.allCases.filter { lang in
            let item = lang.metadata
            let keys = [item.name, item.vi, item.code, lang == .vietnamese ? "Gipformer" : ""]
            return query.isEmpty || keys.contains { $0.localizedStandardContains(query) }
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(ui("Speech languages", "Ngôn ngữ nhận giọng nói")).font(.title2.bold())
            Text(ui("Download the languages you need. Sizes include missing shared files. Auto uses only enabled languages.",
                    "Tự chọn từng tiếng để tải. Dung lượng đã gồm các tệp dùng chung còn thiếu. Auto chỉ dùng các tiếng đang bật."))
                .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            VietnameseASRPicker(model: model).disabled(task != nil)
            TextField(ui("Search by name or code", "Tìm theo tên hoặc mã ngôn ngữ"), text: $query)
                .textFieldStyle(.roundedBorder).disabled(task != nil)
            ScrollView {
                LazyVStack(spacing: 0) {
                    if results.isEmpty { Text(ui("No matching languages", "Không tìm thấy ngôn ngữ")).padding() }
                    ForEach(results) { language in
                        row(.language(language), title: language.label, detail: language.rawValue.uppercased())
                        if language == .vietnamese && model.enabledSpeech.contains(language) &&
                            Bundle.main.resourceURL.map({ FileManager.default.isExecutableFile(atPath: $0.appending(path: "Gipformer/meeting-gipformer").path) }) == true {
                            row(.gipformer, title: ui("Gipformer · Live Vietnamese captions", "Gipformer · Phụ đề trực tiếp tiếng Việt"),
                                detail: ui("CC BY-NC 4.0 · Non-commercial", "CC BY-NC 4.0 · Phi thương mại"))
                        }
                    }
                }.padding(.trailing, 8)
            }
            Divider()
            HStack {
                if pending != nil {
                    ProgressView().controlSize(.small)
                    Text(ui("Downloading and verifying…", "Đang tải và kiểm tra…"))
                } else {
                    Text(message).foregroundStyle(.secondary).lineLimit(2)
                }
                Spacer()
                if let task {
                    Button(ui("Cancel download", "Hủy tải")) { task.cancel() }
                } else {
                    Button(ui("Done", "Xong")) { dismiss() }.keyboardShortcut(.defaultAction)
                }
            }
        }
        .padding(22).frame(width: 480, height: 520)
        .interactiveDismissDisabled(task != nil)
    }

    private func row(_ pack: SpeechCatalog.Pack, title: String, detail: String) -> some View {
        let bytes = catalog.missing(pack, in: root).reduce(0) { $0 + (catalog.files[$1]?.bytes ?? 0) }
        return VStack(spacing: 0) {
            HStack {
                VStack(alignment: .leading, spacing: 3) {
                    Text(title).fontWeight(.medium)
                    Text(detail).font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                if case .language(let language) = pack, model.enabledSpeech.contains(language) {
                    Button { change(pack, disable: language) } label: {
                        Label(ui("Enabled", "Đang bật"), systemImage: "checkmark.circle.fill")
                    }
                    .help(ui("Disable and keep files on this Mac", "Tắt và giữ tệp đã tải trên máy"))
                } else if pack == .gipformer && bytes == 0 {
                    Label(ui("Installed", "Đã tải"), systemImage: "checkmark.circle.fill").foregroundStyle(.secondary)
                } else {
                    let size = String(format: "%.1f MB", Double(bytes) / 1_000_000)
                    Button { change(pack) } label: {
                        if bytes == 0 {
                            Text(ui("Enable", "Bật"))
                        } else {
                            Label(ui("Download ", "Tải ") + size, systemImage: "arrow.down.circle")
                        }
                    }
                    .help(bytes == 0 ? ui("Reuse downloaded files", "Dùng lại gói đã tải") : "Hugging Face · " + size)
                }
            }
            .disabled(task != nil).padding(.vertical, 8)
            Divider()
        }
    }

    private func change(_ pack: SpeechCatalog.Pack, disable: MeetingLanguage? = nil) {
        guard task == nil else { return }
        pending = pack
        message = ""
        task = Task {
            defer { pending = nil; task = nil; model.refreshSpeech() }
            do {
                if let disable {
                    try catalog.select(disable, enabled: false, in: root)
                } else {
                    try await catalog.install(pack, in: root)
                }
            } catch {
                message = Task.isCancelled ? ui("Download cancelled.", "Đã hủy tải.") : error.localizedDescription
            }
        }
    }
}
