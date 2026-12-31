import CryptoKit
import Foundation
import zlib

struct SpeechCatalog: Decodable, Sendable {
    struct Language: Decodable, Sendable {
        let code, name, vi, file: String
    }
    struct Asset: Decodable, Sendable {
        let bytes: Int
        let sha256: String
    }
    let tinyURL, gipURL: String
    let languages: [Language]
    let files: [String: Asset]

    static let shared: Self = {
        let url = Bundle.main.url(forResource: "SpeechCatalog", withExtension: "json")
            ?? URL(fileURLWithPath: "Resources/SpeechCatalog.json") // command-line checks
        return try! JSONDecoder().decode(Self.self, from: Data(contentsOf: url))
    }()
    static let core = ["tinylid.bin", "silero_vad.onnx"]
    static let gip = ["tokens.txt", "encoder.onnx", "decoder.onnx", "joiner.onnx"]
    static let storage = URL.applicationSupportDirectory.appending(path: "Meeting Trans/Models/Speech")
    static var directory: URL {
        if let bundled = Bundle.main.resourceURL?.appending(path: "TinyASR"),
           FileManager.default.fileExists(atPath: bundled.appending(path: "tinylid.bin").path) {
            return bundled // development fixtures
        }
        return storage
    }

    enum Pack: Hashable, Sendable {
        case language(MeetingLanguage)
        case gipformer

        var filenames: [String] {
            switch self {
            case .language(let language): SpeechCatalog.core + [language.modelFilename]
            case .gipformer: SpeechCatalog.gip
            }
        }
    }

    func present(_ filename: String, in root: URL) -> Bool {
        guard let size = try? root.appending(path: filename).resourceValues(forKeys: [.fileSizeKey]).fileSize,
              size > 0 else { return false }
        return !Self.gip.contains(filename) || files[filename]?.bytes == size
    }

    func missing(_ pack: Pack, in root: URL) -> [String] {
        pack.filenames.filter { !present($0, in: root) }
    }

    func active(in root: URL) -> [MeetingLanguage] {
        guard Self.core.allSatisfy({ present($0, in: root) }) else { return [] }
        let selected = try? String(contentsOf: root.appending(path: "languages.txt"), encoding: .utf8)
        let codes = selected?.components(separatedBy: .newlines) ?? (["TinyASR", "models"].contains(root.lastPathComponent) ? ["en","vi","ja","zh","ko"] : [])
        return MeetingLanguage.allCases.filter { codes.contains($0.rawValue) && present($0.modelFilename, in: root) }
    }

    func select(_ language: MeetingLanguage, enabled: Bool, in root: URL) throws {
        var selected = Set(active(in: root))
        if enabled { selected.insert(language) } else { selected.remove(language) }
        try selected.map(\.rawValue).sorted().joined(separator: "\n").write(
            to: root.appending(path: "languages.txt"), atomically: true, encoding: .utf8)
    }

    // Called only by a click in the language manager. Never infer a selection
    // from a downloaded filename, since a pack can contain several languages.
    func install(_ pack: Pack, in root: URL, session: URLSession = .shared) async throws {
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let gzip = pack != .gipformer
        for name in missing(pack, in: root) {
            try Task.checkCancellation()
            let url = URL(string: gzip ? tinyURL + name + ".gz" : gipURL + name)!
            var request = URLRequest(url: url)
            request.setValue("identity", forHTTPHeaderField: "Accept-Encoding")
            let (temp, response) = try await session.download(for: request)
            defer { try? FileManager.default.removeItem(at: temp) }
            guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw URLError(.badServerResponse) }
            try verifyAndStore(temp, name: name, gzip: gzip, in: root)
        }
        try Task.checkCancellation()
        if case .language(let language) = pack { try select(language, enabled: true, in: root) }
    }

    func verifyAndStore(_ file: URL, name: String, gzip: Bool, in root: URL) throws {
        let data = try Data(contentsOf: file, options: .mappedIfSafe)
        guard let asset = files[name], data.count == asset.bytes,
              SHA256.hash(data: data).map({ String(format: "%02x", $0) }).joined() == asset.sha256
        else { throw URLError(.cannotDecodeRawData) }
        let staged = root.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: staged) }
        if gzip {
            guard let input = gzopen(file.path, "rb") else { throw URLError(.cannotDecodeRawData) }
            defer { gzclose(input) }
            try Data().write(to: staged)
            let output = try FileHandle(forWritingTo: staged)
            defer { try? output.close() }
            var buffer = [UInt8](repeating: 0, count: 131072)
            while true {
                try Task.checkCancellation()
                let count = buffer.withUnsafeMutableBytes { gzread(input, $0.baseAddress, UInt32($0.count)) }
                guard count >= 0 else { throw URLError(.cannotDecodeRawData) }
                if count == 0 { break }
                try output.write(contentsOf: buffer.prefix(Int(count)))
            }
        } else {
            try data.write(to: staged)
        }
        try Task.checkCancellation()
        let target = root.appending(path: name)
        if rename(staged.path, target.path) != 0 { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
    }
}
