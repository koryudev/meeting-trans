import CryptoKit
import Foundation

enum HYModel {
    static let filename = "HY-MT1.5-1.8B-Q4_K_M.gguf"
    static let repository = "https://huggingface.co/tencent/HY-MT1.5-1.8B-GGUF"
    static let revision = "265b2e615a7dc9b06c435dc878829ad99a512ba2"
    static let license = URL(string: "\(repository)/blob/\(revision)/License.txt")!
    static let destination = URL.applicationSupportDirectory
        .appending(path: "Meeting Trans/Models").appending(path: filename)

    static func location(in directory: URL) -> URL {
        let bundled = directory.appending(path: filename)
        return FileManager.default.isReadableFile(atPath: bundled.path) ? bundled : destination
    }

    static var installed: Bool {
        guard let root = Bundle.main.resourceURL else { return false }
        return FileManager.default.isReadableFile(atPath: location(in: root.appending(path: "HYMT")).path)
    }

    static func download() async throws {
        let url = URL(string: "\(repository)/resolve/\(revision)/\(filename)?download=true")!
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForResource = 3600
        let session = URLSession(configuration: configuration)
        defer { session.invalidateAndCancel() }
        let (temp, response) = try await session.download(from: url)
        defer { try? FileManager.default.removeItem(at: temp) }
        guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw URLError(.badServerResponse) }
        try install(temp, at: destination)
    }

    static func install(_ file: URL, at target: URL) throws {
        let input = try FileHandle(forReadingFrom: file)
        defer { try? input.close() }
        var hash = SHA256()
        while let data = try input.read(upToCount: 1_048_576), !data.isEmpty {
            try Task.checkCancellation()
            hash.update(data: data)
        }
        guard hash.finalize().map({ String(format: "%02x", $0) }).joined() ==
                "4383ac0c3c8e476de98ff979c2a3f069f8c4fb385e7860cf2d28da896cc477c7" else {
            throw URLError(.cannotDecodeRawData)
        }
        try FileManager.default.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.moveItem(at: file, to: target)
    }
}
