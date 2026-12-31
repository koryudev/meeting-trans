import Foundation

// One resident, single-threaded recognizer per meeting. Only Vietnamese turns
// start it. Capture and the main thread never wait on this queue.
final class Gipformer: @unchecked Sendable {
    final class Request: @unchecked Sendable {
        private let done = DispatchGroup()
        private var text: String?

        fileprivate init() { done.enter() }

        fileprivate func complete(_ result: String?) {
            text = result?.trimmingCharacters(in: .whitespacesAndNewlines)
            done.leave()
        }

        // Only called from the source's ordered ASR lane. Late answers are
        // discarded, so a translation or an edited line can never be replaced.
        func result() -> String? {
            guard done.wait(timeout: .now() + .milliseconds(900)) == .success,
                  let text, !text.isEmpty else { return nil }
            return text
        }
    }

    private let queue = DispatchQueue(label: "meeting-trans.gipformer", qos: .userInitiated)
    private let capacity = DispatchSemaphore(value: 3) // mic, desktop, recovery
    private let executable: URL
    private let weights: URL
    // Worker and retry time are confined to queue.
    private var worker: Worker?
    private var retryAfter = DispatchTime.now()

    static func bundled() -> Gipformer? {
        guard let root = Bundle.main.resourceURL else { return nil }
        let folder = root.appending(path: "Gipformer")
        let weights = SpeechCatalog.shared.missing(.gipformer, in: folder).isEmpty ? folder : SpeechCatalog.storage
        guard SpeechCatalog.shared.missing(.gipformer, in: weights).isEmpty else { return nil }
        return Gipformer(directory: folder, weights: weights)
    }

    init?(directory: URL, weights: URL? = nil) {
        self.weights = weights ?? directory
        executable = directory.appendingPathComponent("meeting-gipformer")
        guard FileManager.default.isExecutableFile(atPath: executable.path) else { return nil }
    }

    func prepare() {
        queue.async { self.startIfNeeded() }
    }

    private func startIfNeeded() {
        guard worker == nil, DispatchTime.now() >= retryAfter else { return }
        do { worker = try Worker(executable: executable, weights: weights) }
        catch { retryAfter = .now() + .seconds(30) }
    }

    func submit(_ samples: ArraySlice<Float>) -> Request? {
        guard (1_600...400_000).contains(samples.count),
              capacity.wait(timeout: .now()) == .success else { return nil }
        let request = Request()
        queue.async {
            defer { self.capacity.signal() }
            self.startIfNeeded()
            do {
                request.complete(try self.worker?.transcribe(samples))
            } catch {
                self.worker = nil
                self.retryAfter = .now() + .seconds(30)
                request.complete(nil)
            }
        }
        return request
    }

    // Isolate the native runtime from the app. No HTTP endpoint, temporary
    // audio files or transcript logs. The helper exits on EOF as well.
    private final class Worker {
        let process = Process()
        let input = Pipe()
        let output = Pipe()

        init(executable: URL, weights: URL) throws {
            process.arguments = [weights.path]
            process.executableURL = executable
            process.environment = [:] // always load the bundled ONNX Runtime
            process.standardInput = input
            process.standardOutput = output
            process.standardError = FileHandle.nullDevice
            guard fcntl(input.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1) == 0 else {
                throw CocoaError(.fileWriteUnknown)
            }
            try process.run()
        }

        deinit {
            try? input.fileHandleForWriting.close()
            if process.isRunning { process.terminate() }
        }

        func transcribe(_ samples: ArraySlice<Float>) throws -> String? {
            // Also bound a blocked pipe if the native process hangs during load or inference.
            let watchdog = DispatchWorkItem { [process] in
                if process.isRunning { process.terminate() }
            }
            DispatchQueue.global().asyncAfter(deadline: .now() + .seconds(3), execute: watchdog)
            defer { watchdog.cancel() }
            var count = UInt32(samples.count).littleEndian
            var message = withUnsafeBytes(of: &count) { Data($0) }
            samples.withUnsafeBytes { message.append(contentsOf: $0) }
            try input.fileHandleForWriting.write(contentsOf: message)
            let length = try read(4).withUnsafeBytes { $0.loadUnaligned(as: UInt32.self).littleEndian }
            guard length <= 16_384 else { throw CocoaError(.fileReadCorruptFile) }
            return String(data: try read(Int(length)), encoding: .utf8)
        }

        private func read(_ count: Int) throws -> Data {
            var data = Data()
            while data.count < count {
                guard let part = try output.fileHandleForReading.read(upToCount: count - data.count),
                      !part.isEmpty else { throw CocoaError(.fileReadCorruptFile) }
                data.append(part)
            }
            return data
        }
    }
}
