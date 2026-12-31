import Foundation

@main
struct HYTranslationChecks {
    @MainActor
    static func main() async throws {
        let root = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
        let engine = HYTranslation(directory: root)
        defer { engine.stop() }
        let inputs: [(String, MeetingLanguage, String)] = [
            ("EN → VI", .vietnamese, "Can we start the meeting?"),
            ("JA → VI", .vietnamese, "来週の火曜日までに、見積書を送っていただけますか？"),
            ("VI → JA", .japanese, "Tôi sẽ gửi báo cáo trước 3 giờ chiều nay."),
            ("VI → EN", .english, "Tôi sẽ sửa lỗi đăng nhập và cập nhật trước thứ Sáu."),
            ("EN → FR", .french, "The meeting starts tomorrow at ten o'clock."),
            ("EN → VI", .vietnamese, "Could you share your screen, please?")
        ]
        for (pair, target, input) in inputs {
            let before = ContinuousClock.now
            let result = try await engine.translate(input, to: target)
            guard !result.isEmpty, result != input else { throw TranslationProblem.local }
            print(pair, before.duration(to: .now), result)
        }
        let unavailable = HYTranslation(directory: nil)
        do {
            _ = try await unavailable.translate("Test", to: .vietnamese)
            fatalError("No model installed")
        } catch TranslationProblem.local {
            print("PASS missing local engine fails without using a network provider")
        }
    }
}
