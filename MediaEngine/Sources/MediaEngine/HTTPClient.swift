import Foundation

/// Thin URLSession wrapper that always applies the captured browser session
/// headers (Cookie/Referer/Origin/User-Agent/Authorization) to every request.
public final class HTTPClient: Sendable {
    public static let shared = HTTPClient()

    public let session: URLSession

    public init(maxConnectionsPerHost: Int = 16) {
        let config = URLSessionConfiguration.ephemeral   // no shared cookie jar / cache
        config.httpMaximumConnectionsPerHost = maxConnectionsPerHost
        config.timeoutIntervalForRequest = 30
        config.timeoutIntervalForResource = 60 * 60 * 24
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        config.httpShouldSetCookies = false
        config.waitsForConnectivity = true
        session = URLSession(configuration: config)
    }

    /// Creates an independent ephemeral URLSession that forces its own dedicated
    /// TCP/TLS socket instead of multiplexing over a single HTTP/2 connection.
    /// This defeats per-connection CDN throttling (IDM-style multi-socket turbo).
    public func makeWorkerSession() -> URLSession {
        let config = URLSessionConfiguration.ephemeral
        config.httpMaximumConnectionsPerHost = 2
        config.timeoutIntervalForRequest = 30
        config.timeoutIntervalForResource = 60 * 60 * 24
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        config.httpShouldSetCookies = false
        config.waitsForConnectivity = true
        config.urlCache = nil
        return URLSession(configuration: config)
    }

    public func request(_ url: URL, context: RequestContext, range: ClosedRange<Int64>? = nil, method: String = "GET") -> URLRequest {
        var req = URLRequest(url: url)
        req.httpMethod = method
        context.apply(to: &req)
        if let range { req.setValue("bytes=\(range.lowerBound)-\(range.upperBound)", forHTTPHeaderField: "Range") }
        return req
    }

    /// GET (optionally ranged) with retry + status validation.
    public func data(_ url: URL, context: RequestContext, range: ClosedRange<Int64>? = nil, retries: Int = 3) async throws -> (Data, HTTPURLResponse) {
        var attempt = 0
        while true {
            try Task.checkCancellation()
            do {
                let (data, resp) = try await session.data(for: request(url, context: context, range: range))
                guard let http = resp as? HTTPURLResponse else { throw URLError(.badServerResponse) }
                try Self.validate(http, url: url)
                return (data, http)
            } catch let error as MediaEngineError {
                if case .httpStatus(let code, _) = error, (500...599).contains(code) || code == 429, attempt < retries {
                    attempt += 1
                    try await Task.sleep(for: .milliseconds(400 * (1 << attempt)))
                    continue
                }
                throw error
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                if (error as? URLError)?.code == .cancelled { throw CancellationError() }
                guard attempt < retries else { throw error }
                attempt += 1
                try await Task.sleep(for: .milliseconds(400 * (1 << attempt)))
            }
        }
    }

    public func text(_ url: URL, context: RequestContext) async throws -> (String, HTTPURLResponse) {
        let (data, resp) = try await data(url, context: context)
        let text = String(data: data, encoding: .utf8) ?? String(decoding: data, as: UTF8.self)
        return (text, resp)
    }

    static func validate(_ http: HTTPURLResponse, url: URL) throws {
        switch http.statusCode {
        case 200...299: return
        case 401, 403, 410: throw MediaEngineError.expiredOrForbidden(url)
        default: throw MediaEngineError.httpStatus(http.statusCode, url)
        }
    }
}

extension HTTPURLResponse {
    /// Total size from `Content-Range: bytes 0-0/12345` or `Content-Length`.
    var totalResourceLength: Int64? {
        if let cr = value(forHTTPHeaderField: "Content-Range"), let slash = cr.lastIndex(of: "/") {
            let total = cr[cr.index(after: slash)...]
            if let n = Int64(total) { return n }
        }
        if statusCode == 200, expectedContentLength > 0 { return expectedContentLength }
        return nil
    }

    var acceptsRanges: Bool {
        statusCode == 206 || (value(forHTTPHeaderField: "Accept-Ranges")?.lowercased().contains("bytes") ?? false)
    }

    /// Filename from Content-Disposition (RFC 6266, incl. filename*=UTF-8'').
    var suggestedFilenameFromDisposition: String? {
        guard let cd = value(forHTTPHeaderField: "Content-Disposition") else { return nil }
        for part in cd.split(separator: ";").map({ $0.trimmingCharacters(in: .whitespaces) }) {
            if part.lowercased().hasPrefix("filename*=") {
                let v = part.dropFirst("filename*=".count)
                if let r = v.range(of: "''") { return String(v[r.upperBound...]).removingPercentEncoding }
            }
        }
        for part in cd.split(separator: ";").map({ $0.trimmingCharacters(in: .whitespaces) }) where part.lowercased().hasPrefix("filename=") {
            return part.dropFirst("filename=".count).trimmingCharacters(in: CharacterSet(charactersIn: "\"'"))
        }
        return nil
    }
}
