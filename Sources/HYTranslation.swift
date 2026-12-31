import Foundation

/// A single local inference process shared by speech, previews and typed drafts.
/// No TCP listener. The socket directory is private to this app instance.
@MainActor
final class HYTranslation {
    static let shared = HYTranslation(directory: Bundle.main.resourceURL?.appendingPathComponent("HYMT"))
    private let directory: URL?
    private var process: Process?
    private var socket: String?

    init(directory: URL?) { self.directory = directory }

    func stop() {
        if let process, process.isRunning { process.terminate() }
        process = nil
        socket = nil
    }

    private func start() throws -> (Process, String) {
        if let process, let socket, process.isRunning { return (process, socket) }
        guard let directory else { throw TranslationProblem.local }
        let runtime = directory.appendingPathComponent("runtime/llama-server")
        let model = HYModel.location(in: directory)
        let files = FileManager.default
        guard files.isExecutableFile(atPath: runtime.path), files.isReadableFile(atPath: model.path)
        else { throw TranslationProblem.local }
        let folder = URL(fileURLWithPath: "/tmp/meeting-trans-\(UUID())", isDirectory: true)
        try files.createDirectory(at: folder, withIntermediateDirectories: false,
                                  attributes: [.posixPermissions: 0o700])
        let path = folder.appendingPathComponent("translate.sock").path
        let worker = Process()
        worker.executableURL = runtime
        worker.arguments = ["-m", model.path, "--host", path, "--offline", "--no-ui", "--no-mmproj",
                            "--log-disable", "--sleep-idle-seconds", "300", "-np", "1", "-c", "4096"]
        worker.environment = ["HOME": NSHomeDirectory(), "TMPDIR": NSTemporaryDirectory()]
        worker.standardOutput = FileHandle.nullDevice
        worker.standardError = FileHandle.nullDevice
        worker.standardInput = FileHandle.nullDevice
        worker.terminationHandler = { _ in
            _ = unlink(path)
            _ = rmdir(folder.path)
        }
        do { try worker.run() }
        catch {
            _ = rmdir(folder.path)
            throw TranslationProblem.local
        }
        process = worker
        socket = path
        return (worker, path)
    }

    func translate(_ text: String, to target: MeetingLanguage) async throws -> String {
        let name: String = switch target {
        case .english: "English"
        case .chinese: "Simplified Chinese"
        case .korean: "Korean"
        case .japanese: "Japanese"
        case .vietnamese: "Vietnamese"
        }
        let prompt = "Translate the following segment into \(name), without additional explanation.\n\n" + text
        do {
            try Task.checkCancellation()
            let (worker, path) = try start()
            let deadline = ContinuousClock.now + .seconds(45)
            while !FileManager.default.fileExists(atPath: path) {
                guard worker === process, worker.isRunning, ContinuousClock.now < deadline else {
                    if worker === process { stop() }
                    throw TranslationProblem.local
                }
                try await Task.sleep(for: .milliseconds(100))
            }
            guard worker === process else { throw CancellationError() }
            let payload = try JSONSerialization.data(withJSONObject: [
                "messages": [["role": "user", "content": prompt]],
                "max_tokens": min(1024, max(128, text.utf8.count * 2)),
                "temperature": 0.7, "top_p": 0.6, "top_k": 20, "repeat_penalty": 1.05, "seed": 42
            ])
            let data = try await WebTranslation.local(payload, socket: path)
            try Task.checkCancellation()
            guard worker === process else { throw CancellationError() }
            guard let choice = try JSONDecoder().decode(Reply.self, from: data).choices.first,
                  choice.finish_reason == "stop" else { throw TranslationProblem.local }
            let value = choice.message.content.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !value.isEmpty else { throw TranslationProblem.local }
            return value
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            try Task.checkCancellation()
            throw TranslationProblem.local
        }
    }

    private struct Reply: Decodable {
        struct Choice: Decodable {
            struct Message: Decodable { let content: String }
            let message: Message
            let finish_reason: String
        }
        let choices: [Choice]
    }
}
