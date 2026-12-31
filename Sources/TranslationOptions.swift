import SwiftUI

struct TranslationOptions: View {
    @ObservedObject var model: MeetingModel

    var body: some View {
        Picker("Dịch văn bản", selection: Binding(get: { model.provider }, set: model.selectProvider)) {
            ForEach(TranslationProvider.allCases, id: \.self) { provider in
                Text(provider.title).tag(provider)
            }
        }
        .pickerStyle(.inline)
        if model.provider == .cloud {
            Button(model.configPath == nil ? "Chọn cấu hình Google…" : "Đổi cấu hình Google…",
                   action: model.chooseConfig)
        }
        if model.provider == .hyMT {
            Text("Dịch trên máy · Không gửi lời họp lên mạng")
        } else if model.translationEnabled {
            Text("Gửi văn bản tới Google, giữ âm thanh trên máy")
        }
        Divider()
        Toggle("Khử nhiễu mic", isOn: $model.denoiseMicrophone)
        Toggle("Tự động cuộn", isOn: $model.autoScroll)
    }
}

struct CaptionLanguages: View {
    @ObservedObject var model: MeetingModel
    var body: some View {
        HStack(spacing: 4) {
            Menu {
                ForEach(MeetingLanguageMode.allCases) { language in
                    Button(language.label) { model.selectLanguage(language) }
                }
            } label: {
                Text(model.recognitionMode.fixedLanguage?.rawValue.uppercased() ?? "Auto")
            }
            .help(model.mode == .room ? "Ngôn ngữ micro" : "Ngôn ngữ của ứng dụng họp · Micro tự nhận diện")
            Text("→")
            Menu {
                ForEach([MeetingLanguage.english, .vietnamese, .japanese]) { language in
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
                Button("Tự động theo lượt trả lời") { model.selectOutputs([]) }
            } label: {
                Text(model.outputs.isEmpty ? "Auto" : model.outputs.map { $0.rawValue.uppercased() }.joined(separator: ", "))
            }
            .help("Chọn một hoặc nhiều ngôn ngữ hiển thị")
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
    private let choices: [MeetingLanguage] = [.english, .vietnamese, .japanese]

    private var source: String { model.recognitionMode.fixedLanguage?.rawValue.uppercased() ?? "Auto" }
    private var destinations: String {
        model.outputs.isEmpty ? "Auto" : model.outputs.map { $0.rawValue.uppercased() }.joined(separator: " + ")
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
        .help("Chọn tiếng gốc và các ngôn ngữ hiển thị")
        .accessibilityLabel("Ngôn ngữ · \(source) sang \(destinations)")
        .disabled(model.isBusy)
        .popover(isPresented: $expanded, arrowEdge: .bottom) {
            VStack(alignment: .leading, spacing: 10) {
                Text(model.mode == .room ? "Ngôn ngữ micro" : "Ngôn ngữ ứng dụng họp").fontWeight(.semibold)
                Picker("Tiếng gốc", selection: Binding(get: { model.recognitionMode }, set: model.selectLanguage)) {
                    Text("Auto").tag(MeetingLanguageMode.automatic)
                    ForEach([MeetingLanguageMode.english, .vietnamese, .japanese]) { mode in
                        Text(mode.rawValue.uppercased()).tag(mode)
                    }
                }.labelsHidden().pickerStyle(.segmented)
                Divider().padding(.vertical, 3)
                Text("Hiển thị").fontWeight(.semibold)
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
                        .accessibilityValue(active ? "Đã chọn" : "Chưa chọn")
                    }
                }
                Button { model.selectOutputs([]) } label: {
                    Label("Tự động theo lượt trả lời", systemImage: model.outputs.isEmpty ? "checkmark.circle.fill" : "circle")
                }.buttonStyle(.plain).foregroundStyle(model.outputs.isEmpty ? MeetingPalette.accent : MeetingPalette.muted)
            }
            .padding(16).frame(width: 272).preferredColorScheme(.light)
        }
    }
}
