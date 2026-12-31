import SwiftUI

struct TranslationOptions: View {
    @ObservedObject var model: MeetingModel

    var body: some View {
        Picker(ui("Translation provider", "Dịch văn bản"), selection: Binding(get: { model.provider }, set: model.selectProvider)) {
            ForEach([TranslationProvider.hyMT, .free, .off], id: \.self) { provider in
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
    var sourceSummary: String {
        guard mode.needsAppAudio, language != microphoneLanguage else { return recognitionMode.code }
        return "\(language.code)/\(microphoneLanguage.code)"
    }

    func sourceDescription(appName: String? = nil) -> String {
        let mic = ui("Mic", "Micro") + " · " + microphoneLanguage.code
        guard mode.needsAppAudio else { return mic }
        let title = appName ?? inputTitle(.desktop)
        return title + " · " + language.code + "    " + mic
    }

    func inputTitle(_ source: AudioSource) -> String {
        if source == .microphone { return ui("Mic", "Micro") }
        return mode.desktopLabel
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
            ForEach([MeetingLanguageMode.automatic, .english, .vietnamese, .japanese, .chinese, .korean]) { mode in
                Text(compact && mode != .automatic ? mode.label : mode.code).tag(mode)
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
                picker.labelsHidden().pickerStyle(.segmented).accessibilityLabel(title)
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
                ForEach([MeetingLanguage.english, .vietnamese, .japanese, .chinese, .korean]) { language in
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

    private var source: String { model.sourceSummary }
    private var destinations: String {
        destinationSummary(model.outputs, separator: " + ")
    }

    var body: some View {
        Button { expanded.toggle() } label: {
            HStack(spacing: 8) {
                Text(source).foregroundStyle(MeetingPalette.ink)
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
        .accessibilityLabel(ui("Languages · \(source) to \(destinations)", "Ngôn ngữ · \(source) sang \(destinations)"))
        .disabled(model.isBusy)
        .popover(isPresented: $expanded, arrowEdge: .bottom) {
            VStack(alignment: .leading, spacing: 10) {
                Text(ui("Source language", "Ngôn ngữ nguồn")).fontWeight(.semibold)
                if model.mode.needsAppAudio {
                    SourceLanguagePicker(model: model, source: .desktop)
                }
                SourceLanguagePicker(model: model, source: .microphone)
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
                Button { model.selectOutputs([]) } label: {
                    Label(ui("Auto by conversation", "Tự động theo lượt trả lời"), systemImage: model.outputs.isEmpty ? "checkmark.circle.fill" : "circle")
                }.buttonStyle(.plain).foregroundStyle(model.outputs.isEmpty ? MeetingPalette.accent : MeetingPalette.muted)
            }
            .padding(16).frame(width: 356).preferredColorScheme(.light)
        }
    }
}
