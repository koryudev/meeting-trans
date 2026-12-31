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
        Toggle("Tự động cuộn", isOn: $model.autoScroll)
    }
}
