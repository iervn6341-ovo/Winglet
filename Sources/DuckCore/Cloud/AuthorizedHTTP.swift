import Foundation

/// Observes byte counters of the task URLSession creates for an async call.
final class TransferObserver: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    private let progress: ProgressHandler?
    private let base: Int64
    private var observations: [NSKeyValueObservation] = []

    init(progress: ProgressHandler?, base: Int64 = 0) {
        self.progress = progress
        self.base = base
    }

    func urlSession(_ session: URLSession, didCreateTask task: URLSessionTask) {
        guard let progress else { return }
        let base = self.base
        observations.append(task.observe(\.countOfBytesReceived) { t, _ in
            if t.countOfBytesReceived > 0 { progress(base + t.countOfBytesReceived) }
        })
        observations.append(task.observe(\.countOfBytesSent) { t, _ in
            if t.countOfBytesSent > 0 { progress(base + t.countOfBytesSent) }
        })
    }
}

/// Executes requests with a bearer token; refreshes once on 401.
public final class AuthorizedHTTP: @unchecked Sendable {
    let session: OAuthSession
    weak var transcript: TranscriptSink?
    let urlSession: URLSession

    public init(session: OAuthSession, transcript: TranscriptSink?, urlSession: URLSession = .shared) {
        self.session = session
        self.transcript = transcript
        self.urlSession = urlSession
    }

    enum Body {
        case none
        case data(Data, contentType: String?)
        case file(URL)
    }

    @discardableResult
    func send(_ request: URLRequest, body: Body = .none, authorize: Bool = true,
              progress: ProgressHandler? = nil, progressBase: Int64 = 0) async throws -> (Data, HTTPURLResponse) {
        var attempt = 0
        while true {
            var req = request
            if authorize {
                let token = try await session.accessToken(forceRefresh: attempt > 0)
                req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
            }
            if case .data(_, let type?) = body { req.setValue(type, forHTTPHeaderField: "Content-Type") }
            transcript?.log(.request, "\(req.httpMethod ?? "GET") \(req.url?.absoluteString ?? "")")
            let observer = TransferObserver(progress: progress, base: progressBase)
            let (data, response): (Data, URLResponse)
            switch body {
            case .none: (data, response) = try await urlSession.data(for: req, delegate: observer)
            case .data(let d, _): (data, response) = try await urlSession.upload(for: req, from: d, delegate: observer)
            case .file(let url): (data, response) = try await urlSession.upload(for: req, fromFile: url, delegate: observer)
            }
            guard let http = response as? HTTPURLResponse else { throw DuckError.protocolError("非 HTTP 回應") }
            transcript?.log(.response, "HTTP \(http.statusCode)")
            if http.statusCode == 401 && authorize && attempt == 0 {
                attempt += 1
                continue
            }
            guard (200..<300).contains(http.statusCode) else {
                throw DuckError.server(code: http.statusCode, message: Self.errorMessage(data))
            }
            return (data, http)
        }
    }

    /// Streams a response body to a file.
    func download(_ request: URLRequest, to localURL: URL, progress: @escaping ProgressHandler) async throws {
        var attempt = 0
        while true {
            var req = request
            let token = try await session.accessToken(forceRefresh: attempt > 0)
            req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
            transcript?.log(.request, "\(req.httpMethod ?? "GET") \(req.url?.absoluteString ?? "")")
            let (tmp, response) = try await urlSession.download(for: req, delegate: TransferObserver(progress: progress))
            guard let http = response as? HTTPURLResponse else { throw DuckError.protocolError("非 HTTP 回應") }
            transcript?.log(.response, "HTTP \(http.statusCode)")
            if http.statusCode == 401 && attempt == 0 {
                attempt += 1
                try? FileManager.default.removeItem(at: tmp)
                continue
            }
            guard (200..<300).contains(http.statusCode) else {
                let data = (try? Data(contentsOf: tmp)) ?? Data()
                try? FileManager.default.removeItem(at: tmp)
                throw DuckError.server(code: http.statusCode, message: Self.errorMessage(data))
            }
            try? FileManager.default.removeItem(at: localURL)
            try FileManager.default.moveItem(at: tmp, to: localURL)
            return
        }
    }

    func json<T: Decodable>(_ type: T.Type, _ request: URLRequest, body: Body = .none) async throws -> T {
        let (data, _) = try await send(request, body: body)
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .custom { d in
            let s = try d.singleValueContainer().decode(String.self)
            if let date = ISO8601.parse(s) { return date }
            throw DecodingError.dataCorrupted(.init(codingPath: d.codingPath, debugDescription: "日期格式無效：\(s)"))
        }
        return try decoder.decode(T.self, from: data)
    }

    static func errorMessage(_ data: Data) -> String {
        if let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            if let e = obj["error"] as? [String: Any], let m = e["message"] as? String { return m }
            if let m = obj["error_summary"] as? String { return m }
            if let m = obj["error_description"] as? String { return m }
            if let m = obj["error"] as? String { return m }
        }
        return String(data: data.prefix(500), encoding: .utf8) ?? ""
    }
}

enum ISO8601 {
    static let fractional: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f
    }()
    static let plain = ISO8601DateFormatter()

    static func parse(_ s: String) -> Date? { fractional.date(from: s) ?? plain.date(from: s) }
}

/// JSON body helper.
func jsonBody(_ object: Any) throws -> AuthorizedHTTP.Body {
    .data(try JSONSerialization.data(withJSONObject: object), contentType: "application/json")
}

/// Dropbox requires JSON in HTTP headers to be ASCII: escape everything outside 0x20–0x7E.
func asciiJSON(_ object: [String: Any]) throws -> String {
    let data = try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])
    let text = String(decoding: data, as: UTF8.self)
    var out = ""
    for unit in text.utf16 {
        if unit >= 0x20 && unit < 0x7F {
            out.append(Character(Unicode.Scalar(unit)!))
        } else {
            out += String(format: "\\u%04x", unit)
        }
    }
    return out
}
