import SwiftUI

struct TranslationProviderButton: View {
    @ObservedObject var model: MeetingModel
    let testing: Bool
    let test: () -> Void
    @State private var showingOptions = false

    var body: some View {
        let title = ui("Translator · \(model.provider.title)", "Bộ dịch · \(model.provider.title)")
        Group {
            if model.hyMTInstalled {
                Menu { options } label: { label }
                    .menuStyle(.borderlessButton)
                    .menuIndicator(.hidden)
            } else {
                // A popover keeps the download tooltip and cancel action available while the menu is open.
                Button { showingOptions.toggle() } label: { label }
                    .buttonStyle(.plain)
                    .popover(isPresented: $showingOptions, arrowEdge: .bottom) {
                        VStack(alignment: .leading, spacing: 10) {
                            options
                        }
                        .controlSize(.small)
                        .padding(14)
                        .frame(width: 280, alignment: .leading)
                    }
            }
        }
        .fixedSize()
        .help(title)
        .accessibilityLabel(title)
    }

    private var label: some View {
        HStack(spacing: 5) {
            Image(systemName: "slider.horizontal.3")
            Text(model.provider == .hyMT ? "HY-MT" : model.provider == .free ? "Google" :
                 ui("Translation off", "Tắt dịch"))
        }
        .font(.system(size: 12, weight: .medium))
        .foregroundStyle(MeetingPalette.original)
        .padding(.horizontal, 9).frame(height: 28)
        .background(MeetingPalette.muted.opacity(0.09), in: RoundedRectangle(cornerRadius: 8))
        .contentShape(Rectangle())
    }

    @ViewBuilder private var options: some View {
        TranslationOptions(model: model)
        if model.translationEnabled {
            Button(ui("Translate a sample", "Dịch thử một câu")) {
                showingOptions = false
                test()
            }
            .disabled(testing)
        }
    }
}

struct TranslationOptions: View {
    @ObservedObject var model: MeetingModel

    var body: some View {
        if !model.hyMTInstalled {
            downloadControls
            Divider()
        }
        Picker(ui("Translation provider", "Dịch văn bản"), selection: Binding(get: { model.provider }, set: model.selectProvider)) {
            if model.hyMTInstalled {
                Text(TranslationProvider.hyMT.title).tag(TranslationProvider.hyMT)
            }
            ForEach([TranslationProvider.free, .off], id: \.self) { provider in
                Text(provider.title).tag(provider)
            }
        }
        .pickerStyle(.inline)
        if model.provider == .hyMT {
            Text(ui("On-device translation · Speech stays on your Mac", "Dịch trên máy · Không gửi lời họp lên mạng"))
        } else if model.translationEnabled {
            Text(ui("Text goes to Google. Audio stays on this Mac.", "Gửi văn bản tới Google, giữ âm thanh trên máy"))
        }
        Divider()
        Toggle(ui("Microphone noise reduction", "Khử nhiễu mic"), isOn: $model.denoiseMicrophone)
        Toggle(ui("Auto-scroll", "Tự động cuộn"), isOn: $model.autoScroll)
    }

    @ViewBuilder private var downloadControls: some View {
        if let task = model.hyMTDownload {
            Button { task.cancel() } label: {
                Label(ui("Downloading HY-MT · Cancel", "Đang tải HY-MT · Hủy"), systemImage: "xmark.circle")
            }
            .help(ui("Cancel the HY-MT download", "Hủy tải HY-MT"))
        } else {
            let help = ui("Download HY-MT1.5-1.8B from Tencent on Hugging Face once (1.13 GB) to translate offline on this Mac.",
                          "Tải HY-MT1.5-1.8B của Tencent từ Hugging Face một lần (1,13 GB) để dịch ngoại tuyến trên máy Mac này.")
            Button { model.downloadHYMT() } label: {
                Label(ui("Download HY-MT · 1.13 GB", "Tải HY-MT · 1,13 GB"), systemImage: "arrow.down.circle")
            }
            .buttonStyle(.borderless)
            .help(help)
            .accessibilityHint(help)
            .disabled(model.isShuttingDown)
            if let error = model.hyMTDownloadError {
                Text(ui("Download failed. \(error)", "Tải không thành công. \(error)"))
                    .font(.caption).foregroundStyle(.red)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Link(ui("Model terms", "Điều khoản mô hình"), destination: HYModel.license)
                .font(.caption)
        }
    }
}

private func destinationSummary(_ outputs: [MeetingLanguage], separator: String) -> String {
    guard !outputs.isEmpty else { return "Auto" }
    let first = outputs.prefix(2).map { $0.rawValue.uppercased() }.joined(separator: separator)
    return outputs.count > 2 ? "\(first) +\(outputs.count - 2)" : first
}

private extension MeetingLanguageMode {
    var code: String { fixedLanguage?.rawValue.uppercased() ?? "Auto" }
}

extension MeetingModel {
    func sourceCode(_ source: AudioSource) -> String {
        let mode = sourceLanguage(source)
        if mode == .automatic, enabledSpeech.count == 1 { return enabledSpeech[0].rawValue.uppercased() }
        return mode.code
    }

    var sourceSummary: String {
        let mic = sourceCode(.microphone)
        let desktop = sourceCode(.desktop)
        return mode.needsAppAudio && desktop != mic ? "\(desktop)/\(mic)" : mic
    }

    func sourceDescription(appName: String? = nil) -> String {
        let mic = ui("Mic", "Micro") + " · " + sourceCode(.microphone)
        guard mode.needsAppAudio else { return mic }
        let title = appName ?? inputTitle(.desktop)
        return title + " · " + sourceCode(.desktop) + "    " + mic
    }

    func inputTitle(_ source: AudioSource) -> String {
        if source == .microphone { return ui("Mic", "Micro") }
        return mode.desktopLabel
    }

    func captureAction(_ source: AudioSource) -> String {
        let enable = mutedSources.contains(source)
        if source == .microphone {
            return enable ? ui("Enable mic capture", "Bật thu micro") : ui("Disable mic capture", "Tắt thu micro")
        }
        if mode == .system {
            return enable ? ui("Enable system audio capture", "Bật thu âm hệ thống") : ui("Disable system audio capture", "Tắt thu âm hệ thống")
        }
        return enable ? ui("Enable app audio capture", "Bật thu tiếng ứng dụng") : ui("Disable app audio capture", "Tắt thu tiếng ứng dụng")
    }

    func captureIcon(_ source: AudioSource) -> String {
        let off = mutedSources.contains(source)
        if source == .microphone { return off ? "mic.slash.fill" : "mic.fill" }
        return off ? "speaker.slash.fill" : "speaker.wave.2.fill"
    }
}

private struct SourceLanguagePicker: View {
    @ObservedObject var model: MeetingModel
    let source: AudioSource
    var compact = false

    var body: some View {
        let title = model.inputTitle(source)
        let selection = Binding(get: { model.sourceLanguage(source) },
                                set: { model.selectLanguage($0, on: source) })
        let picker = Picker(title, selection: selection) {
            Text(MeetingLanguageMode.automatic.label).tag(MeetingLanguageMode.automatic)
            ForEach(model.enabledSpeech) { language in
                Text(language.label).tag(MeetingLanguageMode(rawValue: language.rawValue)!)
            }
        }
        if compact {
            Menu(title + " · " + selection.wrappedValue.code) {
                picker.pickerStyle(.inline).labelsHidden()
            }
        } else {
            VStack(alignment: .leading, spacing: 4) {
                Label(title, systemImage: source == .microphone ? "mic" : "macwindow")
                    .font(.system(size: 12)).foregroundStyle(MeetingPalette.muted)
                picker.labelsHidden().pickerStyle(.menu).accessibilityLabel(title)
            }
        }
    }
}

struct CaptionLanguages: View {
    @ObservedObject var model: MeetingModel
    var body: some View {
        HStack(spacing: 4) {
            Menu {
                Section(ui("Source language", "Ngôn ngữ nguồn")) {
                    if model.mode.needsAppAudio {
                        SourceLanguagePicker(model: model, source: .desktop, compact: true)
                    }
                    SourceLanguagePicker(model: model, source: .microphone, compact: true)
                }
            } label: {
                Text(model.sourceSummary)
            }
            .help(model.sourceDescription())
            Text("→")
            Menu {
                ForEach(MeetingLanguage.allCases) { language in
                    Toggle(language.label, isOn: Binding(
                        get: { model.outputs.contains(language) },
                        set: { selected in
                            let next = selected ? model.outputs + [language] : model.outputs.filter { $0 != language }
                            if !next.isEmpty { model.selectOutputs(next) }
                        }
                    ))
                    .disabled(model.outputs == [language])
                }
                Divider()
                Button(ui("Auto by conversation", "Tự động theo lượt trả lời")) { model.selectOutputs([]) }
            } label: {
                Text(destinationSummary(model.outputs, separator: ", "))
            }
            .help(ui("Choose one or more translation languages", "Chọn một hoặc nhiều ngôn ngữ hiển thị"))
        }
        .menuStyle(.borderlessButton)
        .fixedSize()
        .disabled(model.isBusy)
    }
}

/// Keep the selection open while combining multiple caption languages.
struct CaptionPicker: View {
    @ObservedObject var model: MeetingModel
    @State private var expanded = false
    private let choices: [MeetingLanguage] = [.english, .vietnamese, .japanese, .chinese, .korean]

    private var destinations: String {
        destinationSummary(model.outputs, separator: " + ")
    }

    var body: some View {
        Button { expanded.toggle() } label: {
            HStack(spacing: 8) {
                HStack(spacing: 5) {
                    if model.mode.needsAppAudio {
                        Image(systemName: model.mode == .system ? "speaker.wave.2" : "macwindow")
                        Text(model.sourceCode(.desktop)).padding(.trailing, 4)
                    }
                    Image(systemName: "mic.fill")
                    Text(model.sourceCode(.microphone))
                }
                .foregroundStyle(MeetingPalette.ink)
                Image(systemName: "arrow.right").font(.system(size: 10, weight: .medium))
                    .foregroundStyle(MeetingPalette.muted)
                Text(destinations)
                Image(systemName: "chevron.down").font(.system(size: 9, weight: .semibold))
            }
            .font(.system(size: 12, weight: .semibold))
            .foregroundStyle(MeetingPalette.accent)
            .padding(.horizontal, 10).frame(height: 28)
            .background(MeetingPalette.accentBackground, in: RoundedRectangle(cornerRadius: 8))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .fixedSize()
        .help(model.sourceDescription())
        .accessibilityLabel(ui("Languages · \(model.sourceDescription()) to \(destinations)", "Ngôn ngữ · \(model.sourceDescription()) sang \(destinations)"))
        .disabled(model.isBusy)
        .popover(isPresented: $expanded, arrowEdge: .bottom) {
            VStack(alignment: .leading, spacing: 10) {
                Text(ui("Source language", "Ngôn ngữ nguồn")).fontWeight(.semibold)
                if model.mode.needsAppAudio {
                    SourceLanguagePicker(model: model, source: .desktop)
                }
                SourceLanguagePicker(model: model, source: .microphone)
                VietnameseASRPicker(model: model)
                if model.activeMeeting == nil {
                    Button {
                        expanded = false
                        model.showingSpeechModels = true
                    } label: {
                        Label(ui("Download languages…", "Tải ngôn ngữ…"), systemImage: "arrow.down.circle")
                    }.buttonStyle(.plain).foregroundStyle(MeetingPalette.accent)
                }
                Divider().padding(.vertical, 3)
                Text(ui("Translate to", "Dịch sang")).fontWeight(.semibold)
                HStack(spacing: 6) {
                    ForEach(choices) { lang in
                        let active = model.outputs.contains(lang)
                        Button {
                            model.selectOutputs(active ? model.outputs.filter { $0 != lang } : model.outputs + [lang])
                        } label: {
                            HStack(spacing: 4) {
                                Image(systemName: active ? "checkmark.circle.fill" : "circle")
                                Text(lang.rawValue.uppercased())
                            }
                            .frame(maxWidth: .infinity).frame(height: 30)
                            .foregroundStyle(active ? MeetingPalette.accent : MeetingPalette.muted)
                            .background(active ? MeetingPalette.accentBackground : Color.secondary.opacity(0.08),
                                        in: RoundedRectangle(cornerRadius: 7))
                        }
                        .buttonStyle(.plain)
                        .disabled(model.outputs == [lang])
                        .accessibilityLabel(lang.label)
                        .accessibilityValue(active ? ui("Selected", "Đã chọn") : ui("Not selected", "Chưa chọn"))
                    }
                }
                Menu(ui("More languages…", "Ngôn ngữ khác…")) {
                    ForEach(MeetingLanguage.allCases.filter { !choices.contains($0) }) { language in
                        Toggle(language.label, isOn: Binding(
                            get: { model.outputs.contains(language) },
                            set: { on in model.selectOutputs(on ? model.outputs + [language] : model.outputs.filter { $0 != language }) }
                        )).disabled(model.outputs == [language])
                    }
                }
                Button { model.selectOutputs([]) } label: {
                    Label(ui("Auto by conversation", "Tự động theo lượt trả lời"), systemImage: model.outputs.isEmpty ? "checkmark.circle.fill" : "circle")
                }.buttonStyle(.plain).foregroundStyle(model.outputs.isEmpty ? MeetingPalette.accent : MeetingPalette.muted)
            }
            .padding(16).frame(width: 356).preferredColorScheme(.light)
        }
    }
}
