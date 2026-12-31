import Foundation

enum TranslationProvider: String, CaseIterable {
    case hyMT, free, cloud, off

    var title: String {
        switch self {
        case .hyMT: "HY-MT1.5-1.8B"
        case .free: "Google Translate Free"
        case .cloud: "Google Cloud"
        case .off: ui("Translation off", "Tắt dịch")
        }
    }
}

enum TranslationConfiguration {
    case hyMT
    case free
    case cloud(String)
    init(apiKey: String) { self = .cloud(apiKey) }

    var apiKey: String? {
        if case .cloud(let key) = self { return key }
        return nil
    }
    private struct KeyFile: Decodable { let apiKey: String }

    static func read(_ path: String?) throws -> Self {
        guard let path, !path.isEmpty else { throw TranslationProblem.missingConfig }
        do {
            let data = try Data(contentsOf: URL(fileURLWithPath: path))
            let value = try JSONDecoder().decode(KeyFile.self, from: data)
            let key = value.apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !key.isEmpty, key.utf8.allSatisfy({ (33...126).contains($0) }) else {
                throw TranslationProblem.missingConfig
            }
            return Self(apiKey: key)
        } catch {
            throw TranslationProblem.missingConfig
        }
    }
}

enum TranslationProblem: LocalizedError, Equatable {
    case local, missingConfig, transport, invalidResponse, freeRejected
    case http(Int, retryAfter: String? = nil)

    func retryDelay(after retries: Int, now: Date) -> Duration? {
        guard (0..<2).contains(retries) else { return nil }
        let backoff = Duration.seconds(retries + 1)
        switch self {
        case .transport:
            return backoff
        case .http(let status, let retryAfter) where status == 429 || (500..<600).contains(status):
            return max(backoff, Self.retryAfterDelay(retryAfter, now: now) ?? .zero)
        default:
            return nil
        }
    }

    private static func retryAfterDelay(_ header: String?, now: Date) -> Duration? {
        guard let value = header?.trimmingCharacters(in: .whitespacesAndNewlines) else { return nil }
        if !value.isEmpty, value.utf8.allSatisfy({ (48...57).contains($0) }) {
            let digits = value.drop(while: { $0 == "0" })
            return .seconds(digits.isEmpty ? 0 : Int64(digits) ?? Int64.max)
        }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        for format in ["EEE, dd MMM yyyy HH:mm:ss 'GMT'", "EEEE, dd-MMM-yy HH:mm:ss 'GMT'", "EEE MMM d HH:mm:ss yyyy"] {
            formatter.dateFormat = format
            if let date = formatter.date(from: value) {
                return .seconds(max(0, date.timeIntervalSince(now)))
            }
        }
        return nil
    }

    var errorDescription: String? {
        switch self {
        case .local: ui("HY-MT could not translate this line. Retry or choose another provider.", "HY-MT chưa dịch được câu này. Hãy thử lại hoặc chọn bộ dịch khác.")
        case .freeRejected: ui("Google Translate Free rejected the request. Try again later or use HY-MT.", "Google Translate Free từ chối yêu cầu. Thử lại sau hoặc chọn HY-MT.")
        case .missingConfig: ui("Translation settings unavailable.", "Thiếu cấu hình dịch.")
        case .transport: ui("Lost connection to Google. Retry when you're online.", "Mất kết nối với Google. Khi có mạng, bấm Thử dịch lại.")
        case .invalidResponse: ui("Google returned invalid data.", "Google trả về dữ liệu không hợp lệ.")
        case .http(400, _), .http(401, _), .http(403, _):
            ui("Google rejected the request. Check your API key.", "Google từ chối yêu cầu. Kiểm tra API key.")
        case .http(429, _):
            ui("Google rate limit reached (HTTP 429). Try again later.", "Google giới hạn tần suất yêu cầu (HTTP 429). Vui lòng thử lại sau.")
        case .http(let status, _): ui("Google returned HTTP \(status).", "Google trả về HTTP \(status).")
        }
    }
}

struct CloudTranslator {
    typealias Send = (URLRequest) async throws -> (Data, URLResponse)
    let send: Send

    init(send: @escaping Send = { request in
        if request.url?.host == "translate.googleapis.com" { return try await WebTranslation.send(request) }
        let configuration = URLSessionConfiguration.ephemeral
        configuration.urlCache = nil
        let session = URLSession(configuration: configuration)
        defer { session.finishTasksAndInvalidate() }
        return try await session.data(for: request, delegate: GoogleRedirectPolicy())
    }) {
        self.send = send
    }

    func translate(_ text: String, from language: MeetingLanguage,
                   to target: MeetingLanguage = .vietnamese,
                   using config: TranslationConfiguration) async throws -> String {
        var request: URLRequest
        switch config {
        case .hyMT:
            return try await HYTranslation.shared.translate(text, to: target)
        case .cloud(let key):
            let endpoint = URL(string: "https://translation.googleapis.com/language/translate/v2")!
            request = URLRequest(url: endpoint, timeoutInterval: 15)
            request.setValue("application/json; charset=utf-8", forHTTPHeaderField: "Content-Type")
            request.setValue(key, forHTTPHeaderField: "x-goog-api-key")
            request.httpBody = try JSONEncoder().encode(
                Payload(q: [text], source: language.rawValue, target: target.rawValue)
            )
        case .free:
            // Keep the transcript out of URLs, and never send Cloud credentials here.
            var endpoint = URLComponents(string: "https://translate.googleapis.com/translate_a/single")!
            endpoint.queryItems = [URLQueryItem(name: "client", value: "gtx"),
                                   URLQueryItem(name: "sl", value: language == .chinese ? "zh-CN" : language.rawValue),
                                   URLQueryItem(name: "tl", value: target == .chinese ? "zh-CN" : target.rawValue),
                                   URLQueryItem(name: "dt", value: "t")]
            guard let url = endpoint.url,
                  let escaped = text.addingPercentEncoding(withAllowedCharacters: .alphanumerics) else {
                throw TranslationProblem.invalidResponse
            }
            request = URLRequest(url: url, timeoutInterval: 15)
            request.setValue("MeetingTrans/0.3 (macOS)", forHTTPHeaderField: "User-Agent")
            request.setValue("application/json", forHTTPHeaderField: "Accept")
            request.setValue("application/x-www-form-urlencoded; charset=utf-8", forHTTPHeaderField: "Content-Type")
            request.httpBody = Data("q=\(escaped)".utf8)
        }
        request.httpMethod = "POST"
        let response: (Data, URLResponse)
        do {
            response = try await send(request)
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            try Task.checkCancellation()
            throw TranslationProblem.transport
        }
        guard let http = response.1 as? HTTPURLResponse else {
            throw TranslationProblem.invalidResponse
        }
        guard (200..<300).contains(http.statusCode) else {
            if case .free = config, [400, 401, 403].contains(http.statusCode) {
                throw TranslationProblem.freeRejected
            }
            throw TranslationProblem.http(http.statusCode, retryAfter: http.value(forHTTPHeaderField: "Retry-After"))
        }
        if case .free = config {
            guard let root = try? JSONSerialization.jsonObject(with: response.0) as? [Any],
                  let chunks = root.first as? [[Any]] else { throw TranslationProblem.invalidResponse }
            let parts = chunks.compactMap { $0.first as? String }
            let output = parts.joined()
            guard parts.count == chunks.count, !output.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            else { throw TranslationProblem.invalidResponse }
            return output
        }
        guard let value = try? JSONDecoder().decode(Reply.self, from: response.0),
              let first = value.data.translations.first, !first.translatedText.isEmpty else {
            throw TranslationProblem.invalidResponse
        }
        return first.translatedText
    }

    private struct Payload: Encodable {
        let q: [String]
        let source: String
        let target: String
        let format = "text"
    }

    private struct Reply: Decodable {
        struct Data: Decodable {
            struct Translation: Decodable { let translatedText: String }
            let translations: [Translation]
        }
        let data: Data
    }
}

private final class GoogleRedirectPolicy: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
                    completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}
