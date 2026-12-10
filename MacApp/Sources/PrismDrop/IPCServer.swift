import Foundation
import Darwin
import MediaEngine

// MARK: - Wire contract (matches BrowserExtension/shared/background.js)

struct BrowserMessage: Codable, Sendable {
    struct Page: Codable, Sendable {
        var url: String
        var title: String
        var thumbnail: String?
    }
    struct WireStream: Codable, Sendable {
        var url: String
        var kind: String?
        var mime: String?
        var headers: [String: String]?
        var size: Int64?
        var detectedAt: Double?
        var via: String?
    }
    struct VideoInfo: Codable, Sendable {
        var width: Int?
        var height: Int?
        var duration: Double?
        var currentSrc: String?
    }

    var v: Int
    var type: String           // "grab" | "detected" | "ping"
    var browser: String
    var tabId: Int?
    var frameUrl: String?
    var page: Page
    var streams: [WireStream]
    var preferredUrl: String?
    var video: VideoInfo?
    var drm: [String]
    var extQueries: [String: String]?
}

extension BrowserMessage {
    /// Converts the wire message into `DetectedStream` items for the app.
    func toDetectedStreams() -> [DetectedStream] {
        let drmSystems = drm.compactMap { DRMSystem(rawValue: $0.lowercased()) }
        let pageURL = URL(string: page.url)
        let thumbURL = page.thumbnail.flatMap(URL.init(string:))
        let allURLs = streams.compactMap { URL(string: $0.url) }

        var results: [DetectedStream] = streams.compactMap { w in
            guard let url = URL(string: w.url) else { return nil }
            var headers = w.headers ?? [:]
            if headers["Referer"] == nil, let ref = frameUrl ?? (page.url.isEmpty ? nil : page.url) {
                headers["Referer"] = ref
            }
            let kind = w.kind.flatMap(StreamKind.init(rawValue:)) ?? StreamKind.guess(url: url, mime: w.mime)
            let date = w.detectedAt.map { Date(timeIntervalSince1970: $0 / 1000.0) } ?? .now
            return DetectedStream(
                url: url,
                pageURL: pageURL,
                pageTitle: page.title.isEmpty ? nil : page.title,
                kind: kind,
                mimeType: w.mime,
                context: RequestContext(headers: headers, queryTemplates: extQueries ?? [:]),
                source: browser,
                detectedAt: date,
                drmHint: drmSystems,
                thumbnailURL: thumbURL,
                durationHint: video?.duration,
                sizeHint: w.size,
                alternates: allURLs.filter { $0 != url }
            )
        }

        // If user clicked grab with a preferredUrl not already first, promote or synthesize it.
        if let pref = preferredUrl, let prefURL = URL(string: pref) {
            if let idx = results.firstIndex(where: { $0.url == prefURL }) {
                let item = results.remove(at: idx)
                results.insert(item, at: 0)
            } else {
                var headers: [String: String] = [:]
                if let ref = frameUrl ?? (page.url.isEmpty ? nil : page.url) { headers["Referer"] = ref }
                results.insert(
                    DetectedStream(
                        url: prefURL,
                        pageURL: pageURL,
                        pageTitle: page.title.isEmpty ? nil : page.title,
                        context: RequestContext(headers: headers, queryTemplates: extQueries ?? [:]),
                        source: browser,
                        drmHint: drmSystems,
                        thumbnailURL: thumbURL,
                        durationHint: video?.duration,
                        alternates: allURLs
                    ),
                    at: 0
                )
            }
        }

        // Always fall back to the page URL if no direct stream URL was captured yet
        // (e.g., user clicked grab on a blob:/MSE player before manifest sniffing).
        if results.isEmpty, let pageURL, let scheme = pageURL.scheme?.lowercased(), scheme == "http" || scheme == "https" {
            results.append(
                DetectedStream(
                    url: pageURL,
                    pageURL: pageURL,
                    pageTitle: page.title.isEmpty ? nil : page.title,
                    kind: .page,
                    context: RequestContext(headers: ["Referer": pageURL.absoluteString]),
                    source: browser,
                    drmHint: drmSystems,
                    thumbnailURL: thumbURL,
                    durationHint: video?.duration
                )
            )
        }
        return results
    }
}

// MARK: - Unix Domain Socket Server

/// Listens on `~/Library/Caches/PrismDrop/ipc.sock` for messages forwarded by
/// `prismdrop-host` (Chrome/Brave/Edge/Arc) or `SafariWebExtensionHandler`.
final class IPCServer: @unchecked Sendable {
    static var socketURL: URL {
        let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first!
        return caches.appending(path: "PrismDrop/ipc.sock")
    }

    static let loopbackPort: UInt16 = 47821

    private var serverFD: Int32 = -1
    private var tcpFD: Int32 = -1
    private var running = false
    private let onMessage: @Sendable (BrowserMessage) -> Void

    init(onMessage: @escaping @Sendable (BrowserMessage) -> Void) {
        self.onMessage = onMessage
    }

    func start() {
        guard !running else { return }
        running = true
        startUnixSocket()
        startLoopbackHTTP()
    }

    private func startUnixSocket() {
        let sockURL = Self.socketURL
        try? FileManager.default.createDirectory(at: sockURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        unlink(sockURL.path)

        let fd = Darwin.socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { return }
        serverFD = fd

        var addr = sockaddr_un()
        addr.sun_family = sa_family_t(AF_UNIX)
        let bytes = Array(sockURL.path.utf8)
        guard bytes.count < MemoryLayout.size(ofValue: addr.sun_path) else {
            Darwin.close(fd); return
        }
        withUnsafeMutableBytes(of: &addr.sun_path) { raw in
            raw.copyBytes(from: bytes)
            raw[bytes.count] = 0
        }
        let bindRes = withUnsafePointer(to: &addr) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.bind(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        guard bindRes == 0, Darwin.listen(fd, 16) == 0 else {
            Darwin.close(fd); return
        }
        chmod(sockURL.path, 0o600)

        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            self?.acceptLoop()
        }
    }

    /// Loopback-only (127.0.0.1:47821) HTTP POST /ipc endpoint for sandboxed
    /// Safari Web Extension (`SafariWebExtensionHandler`).
    private func startLoopbackHTTP() {
        let fd = Darwin.socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else { return }
        var yes: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &yes, socklen_t(MemoryLayout<Int32>.size))

        var addr = sockaddr_in()
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = Self.loopbackPort.bigEndian
        addr.sin_addr = in_addr(s_addr: INADDR_LOOPBACK.bigEndian)

        let rc = withUnsafePointer(to: &addr) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        guard rc == 0, Darwin.listen(fd, 16) == 0 else {
            Darwin.close(fd); return
        }
        tcpFD = fd

        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            while let self, self.running, self.tcpFD >= 0 {
                let client = Darwin.accept(self.tcpFD, nil, nil)
                if client < 0 {
                    if errno == EINTR { continue }
                    break
                }
                DispatchQueue.global(qos: .userInitiated).async {
                    self.handleHTTPClient(client)
                }
            }
        }
    }

    private func handleHTTPClient(_ fd: Int32) {
        defer { Darwin.close(fd) }
        var tv = timeval(tv_sec: 5, tv_usec: 0)
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))

        var raw = Data()
        var buf = [UInt8](repeating: 0, count: 8192)
        var headerEnd: Range<Data.Index>?
        var contentLength = 0
        var isOptions = false
        let sep = Data("\r\n\r\n".utf8)

        while raw.count < 10 * 1024 * 1024 {
            let n = Darwin.read(fd, &buf, buf.count)
            if n <= 0 { break }
            raw.append(contentsOf: buf[0..<n])
            if headerEnd == nil, let r = raw.range(of: sep) {
                headerEnd = r
                let headerText = String(decoding: raw[..<r.lowerBound], as: UTF8.self)
                isOptions = headerText.hasPrefix("OPTIONS ")
                for line in headerText.split(separator: "\r\n") {
                    if line.lowercased().hasPrefix("content-length:") {
                        contentLength = Int(line.dropFirst("content-length:".count).trimmingCharacters(in: .whitespaces)) ?? 0
                    }
                }
                if isOptions { break }
            }
            if let r = headerEnd, raw.count - r.upperBound >= contentLength { break }
        }

        if isOptions {
            let preflight = "HTTP/1.1 204 No Content\r\nAccess-Control-Allow-Origin: *\r\nAccess-Control-Allow-Methods: POST, OPTIONS\r\nAccess-Control-Allow-Headers: Content-Type\r\nConnection: close\r\n\r\n"
            let out = Data(preflight.utf8)
            out.withUnsafeBytes { ptr in if let base = ptr.baseAddress { _ = Darwin.write(fd, base, ptr.count) } }
            return
        }

        let reply: Data
        if let r = headerEnd, contentLength > 0 {
            let body = raw[r.upperBound..<min(raw.count, r.upperBound + contentLength)]
            if let msg = try? JSONDecoder().decode(BrowserMessage.self, from: Data(body)) {
                if msg.type != "ping" { onMessage(msg) }
                reply = Data(#"{"ok":true,"app":"PrismDrop","version":"1.0"}"#.utf8)
            } else {
                reply = Data(#"{"ok":false,"error":"Malformed JSON payload"}"#.utf8)
            }
        } else {
            reply = Data(#"{"ok":false,"error":"Empty body"}"#.utf8)
        }

        let httpResp = "HTTP/1.1 200 OK\r\nAccess-Control-Allow-Origin: *\r\nContent-Type: application/json\r\nContent-Length: \(reply.count)\r\nConnection: close\r\n\r\n"
        let out = Data(httpResp.utf8) + reply
        out.withUnsafeBytes { ptr in
            if let base = ptr.baseAddress { _ = Darwin.write(fd, base, ptr.count) }
        }
    }

    func stop() {
        running = false
        if serverFD >= 0 { Darwin.close(serverFD); serverFD = -1 }
        if tcpFD >= 0 { Darwin.close(tcpFD); tcpFD = -1 }
        unlink(Self.socketURL.path)
    }

    private func acceptLoop() {
        while running, serverFD >= 0 {
            let client = Darwin.accept(serverFD, nil, nil)
            if client < 0 {
                if errno == EINTR { continue }
                break
            }
            DispatchQueue.global(qos: .userInitiated).async { [weak self] in
                self?.handleClient(client)
            }
        }
    }

    private func handleClient(_ fd: Int32) {
        defer { Darwin.close(fd) }
        var tv = timeval(tv_sec: 5, tv_usec: 0)
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
        var lenBytes = [UInt8](repeating: 0, count: 4)
        guard readExact(fd, &lenBytes, 4) == 4 else { return }
        let len = Int(UInt32(littleEndian: lenBytes.withUnsafeBytes { $0.load(as: UInt32.self) }))
        guard len > 0, len <= 10 * 1024 * 1024 else { return }
        var body = [UInt8](repeating: 0, count: len)
        guard readExact(fd, &body, len) == len else { return }

        let reply: Data
        if let msg = try? JSONDecoder().decode(BrowserMessage.self, from: Data(body)) {
            if msg.type != "ping" {
                onMessage(msg)
            }
            reply = Data(#"{"ok":true,"app":"PrismDrop","version":"1.0"}"#.utf8)
        } else {
            reply = Data(#"{"ok":false,"error":"Malformed JSON payload"}"#.utf8)
        }

        var rLen = UInt32(reply.count).littleEndian
        _ = withUnsafeBytes(of: &rLen) { Darwin.write(fd, $0.baseAddress!, 4) }
        reply.withUnsafeBytes { raw in
            if let base = raw.baseAddress { _ = Darwin.write(fd, base, raw.count) }
        }
    }

    private func readExact(_ fd: Int32, _ buf: UnsafeMutablePointer<UInt8>, _ count: Int) -> Int {
        var total = 0
        while total < count {
            let r = Darwin.read(fd, buf.advanced(by: total), count - total)
            if r <= 0 { return total }
            total += r
        }
        return total
    }

    /// Decodes `prismdrop://ingest?payload=<base64url>` fallback URLs.
    static func decodeURLScheme(_ url: URL) -> BrowserMessage? {
        guard url.scheme?.lowercased() == "prismdrop",
              let comps = URLComponents(url: url, resolvingAgainstBaseURL: false),
              var b64 = comps.queryItems?.first(where: { $0.name == "payload" })?.value else {
            return nil
        }
        b64 = b64.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        let pad = (4 - b64.count % 4) % 4
        b64 += String(repeating: "=", count: pad)
        guard let data = Data(base64Encoded: b64) else { return nil }
        return try? JSONDecoder().decode(BrowserMessage.self, from: data)
    }
}
