import Foundation
import CWebTranslation

enum WebTranslation {
    // Use the system HTTP library for the web endpoint. No cookies, files,
    // shell arguments or Cloud credentials are involved.
    static func send(_ request: URLRequest) async throws -> (Data, URLResponse) {
        guard let url = request.url, url.scheme == "https", url.host == "translate.googleapis.com",
              url.path == "/translate_a/single", let body = request.httpBody else {
            throw TranslationProblem.invalidResponse
        }
        return try await post(url, body: body, socket: "")
    }

    static func local(_ body: Data, socket: String) async throws -> Data {
        guard socket.hasPrefix("/"), socket.hasSuffix(".sock") else { throw TranslationProblem.local }
        // llama-server creates the socket before it finishes loading the weights.
        let deadline = ContinuousClock.now + .seconds(45)
        let endpoint = URL(string: "http://localhost/v1/chat/completions")!
        while true {
            let (data, response) = try await post(endpoint, body: body, socket: socket)
            switch (response as? HTTPURLResponse)?.statusCode {
            case 200: return data
            case 503 where ContinuousClock.now < deadline:
                try await Task.sleep(for: .milliseconds(150))
            default: throw TranslationProblem.local
            }
        }
    }

    private static func post(_ url: URL, body: Data, socket: String) async throws -> (Data, URLResponse) {
        try Task.checkCancellation()
        let task = Task.detached(priority: .userInitiated) {
            try Task.checkCancellation()
            var result = MTResponse()
            result.cancelled = { Task.isCancelled ? 1 : 0 }
            defer { free(result.bytes) }
            let ok = body.withUnsafeBytes { bytes in
                mt_translate(url.absoluteString, socket, bytes.baseAddress, bytes.count, &result)
            }
            try Task.checkCancellation()
            let headers = result.retry_after > 0 ? ["Retry-After": String(result.retry_after)] : [:]
            guard ok != 0, result.status > 0,
                  let response = HTTPURLResponse(url: url, statusCode: result.status,
                                                 httpVersion: nil, headerFields: headers)
            else { throw TranslationProblem.transport }
            let data = result.bytes.map { Data(bytes: $0, count: result.length) } ?? Data()
            return (data, response as URLResponse)
        }
        return try await withTaskCancellationHandler {
            try await task.value
        } onCancel: { task.cancel() }
    }
}
