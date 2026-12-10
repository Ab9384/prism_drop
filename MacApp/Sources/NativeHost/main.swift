import Foundation
import Darwin

/// Chrome / Brave / Edge / Arc Native Messaging Host (`com.prismdrop.host`).
///
/// Framing (Chrome Native Messaging spec):
///   4-byte little-endian UInt32 byte length followed by UTF-8 JSON payload
///   on stdin (browser → host) and stdout (host → browser).
///
/// Forwards each message to the running PrismDrop macOS app over a local Unix
/// domain socket (`~/Library/Caches/PrismDrop/ipc.sock`). If the app is not
/// running and the message is a `grab`, launches the app and retries briefly.

enum NativeHost {
    static var socketPath: String {
        let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first!
        return caches.appendingPathComponent("PrismDrop/ipc.sock").path
    }

    static func run() {
        while let payload = readFramedMessage() {
            let reply = forwardToApp(payload)
            writeFramedMessage(reply)
        }
    }

    static func readFramedMessage() -> Data? {
        var lengthBytes = [UInt8](repeating: 0, count: 4)
        let n = readExact(&lengthBytes, count: 4)
        guard n == 4 else { return nil }
        let len = Int(UInt32(littleEndian: lengthBytes.withUnsafeBytes { $0.load(as: UInt32.self) }))
        guard len > 0, len <= 10 * 1024 * 1024 else { return nil }
        var body = [UInt8](repeating: 0, count: len)
        guard readExact(&body, count: len) == len else { return nil }
        return Data(body)
    }

    static func readExact(_ buf: UnsafeMutablePointer<UInt8>, count: Int) -> Int {
        var total = 0
        while total < count {
            let r = Darwin.read(STDIN_FILENO, buf.advanced(by: total), count - total)
            if r <= 0 { return total }
            total += r
        }
        return total
    }

    static func writeFramedMessage(_ data: Data) {
        var len = UInt32(data.count).littleEndian
        withUnsafeBytes(of: &len) { _ = Darwin.write(STDOUT_FILENO, $0.baseAddress!, 4) }
        data.withUnsafeBytes { raw in
            guard let base = raw.baseAddress else { return }
            var written = 0
            while written < raw.count {
                let w = Darwin.write(STDOUT_FILENO, base.advanced(by: written), raw.count - written)
                if w <= 0 { break }
                written += w
            }
        }
    }

    static func forwardToApp(_ payload: Data) -> Data {
        if let response = deliver(payload) { return response }

        // If this is a user-initiated grab/magnet, launch PrismDrop.app and wait for IPC
        if isGrabMessage(payload) {
            launchApp()
            for _ in 0..<32 {
                usleep(250_000)
                if let response = deliver(payload) { return response }
            }
        }
        return Data(#"{"ok":false,"error":"PrismDrop app is not running"}"#.utf8)
    }

    static func deliver(_ payload: Data) -> Data? {
        if let r = sendUnixSocket(payload) { return r }
        if let r = sendLoopbackHTTP(payload) { return r }
        return nil
    }

    static func sendLoopbackHTTP(_ payload: Data) -> Data? {
        guard let url = URL(string: "http://127.0.0.1:47821/ipc") else { return nil }
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.httpBody = payload
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.timeoutInterval = 1.5
        let sem = DispatchSemaphore(value: 0)
        var out: Data?
        URLSession.shared.dataTask(with: req) { data, resp, _ in
            if let http = resp as? HTTPURLResponse, http.statusCode == 200, let data, !data.isEmpty {
                out = data
            }
            sem.signal()
        }.resume()
        _ = sem.wait(timeout: .now() + 2.0)
        return out
    }

    static func isGrabMessage(_ data: Data) -> Bool {
        guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let t = obj["type"] as? String else { return false }
        return t == "grab" || t == "magnet"
    }

    static func launchApp() {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/open")
        let installed = "/Applications/PrismDrop.app"
        if FileManager.default.fileExists(atPath: installed) {
            p.arguments = [installed]
        } else {
            p.arguments = ["-a", "PrismDrop"]
        }
        try? p.run()
    }

    static func sendUnixSocket(_ payload: Data) -> Data? {
        let fd = Darwin.socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { return nil }
        defer { Darwin.close(fd) }

        var addr = sockaddr_un()
        addr.sun_family = sa_family_t(AF_UNIX)
        let pathBytes = Array(socketPath.utf8)
        let maxLen = MemoryLayout.size(ofValue: addr.sun_path)
        guard pathBytes.count < maxLen else { return nil }
        withUnsafeMutableBytes(of: &addr.sun_path) { raw in
            raw.copyBytes(from: pathBytes)
            raw[pathBytes.count] = 0
        }

        let res = withUnsafePointer(to: &addr) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.connect(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        guard res == 0 else { return nil }

        // 4-byte length prefix + payload
        var len = UInt32(payload.count).littleEndian
        _ = withUnsafeBytes(of: &len) { Darwin.write(fd, $0.baseAddress!, 4) }
        payload.withUnsafeBytes { raw in
            guard let base = raw.baseAddress else { return }
            var sent = 0
            while sent < raw.count {
                let w = Darwin.write(fd, base.advanced(by: sent), raw.count - sent)
                if w <= 0 { break }
                sent += w
            }
        }

        // Read response length + body
        var rLenBytes = [UInt8](repeating: 0, count: 4)
        var got = 0
        while got < 4 {
            let n = Darwin.read(fd, &rLenBytes[got], 4 - got)
            if n <= 0 { return nil }
            got += n
        }
        let rLen = Int(UInt32(littleEndian: rLenBytes.withUnsafeBytes { $0.load(as: UInt32.self) }))
        guard rLen > 0, rLen <= 1024 * 1024 else { return nil }
        var rBody = [UInt8](repeating: 0, count: rLen)
        got = 0
        while got < rLen {
            let n = Darwin.read(fd, &rBody[got], rLen - got)
            if n <= 0 { return nil }
            got += n
        }
        return Data(rBody)
    }
}

NativeHost.run()
