import Foundation

// MARK: - HLS model

public struct HLSVariantStream: Sendable, Hashable {
    public var uri: URL
    public var bandwidth: Int?
    public var averageBandwidth: Int?
    public var width: Int?
    public var height: Int?
    public var frameRate: Double?
    public var codecs: String?
    public var audioGroup: String?
}

public struct HLSRendition: Sendable, Hashable {
    public var type: String          // AUDIO, SUBTITLES, CLOSED-CAPTIONS, VIDEO
    public var groupID: String
    public var name: String
    public var language: String?
    public var isDefault: Bool
    public var uri: URL?
    public var channels: String?
}

public struct HLSMaster: Sendable {
    public var variants: [HLSVariantStream]
    public var renditions: [HLSRendition]
    public var drm: [DRMSystem]
}

public struct HLSMediaPlaylist: Sendable {
    public var plan: SegmentPlan
    public var targetDuration: Double
    public var mediaSequence: Int
    public var drm: [DRMSystem]
    public var usesAES128: Bool
}

public enum HLSPlaylist: Sendable {
    case master(HLSMaster)
    case media(HLSMediaPlaylist)
}

// MARK: - Parser

/// RFC 8216 parser covering everything a downloader needs: master variants,
/// alternate renditions, EXT-X-KEY (AES-128 vs DRM key formats), EXT-X-MAP
/// (fMP4 init), EXT-X-BYTERANGE, media sequence, discontinuities and ENDLIST.
public enum HLSParser {
    public static func parse(_ text: String, baseURL: URL, queryTemplates: [String: String] = [:]) throws -> HLSPlaylist {
        let lines = text.replacingOccurrences(of: "\r\n", with: "\n")
            .split(separator: "\n", omittingEmptySubsequences: true)
            .map { $0.trimmingCharacters(in: .whitespaces) }
        guard lines.first?.hasPrefix("#EXTM3U") == true else {
            throw MediaEngineError.invalidManifest("missing #EXTM3U header")
        }
        if lines.contains(where: { $0.hasPrefix("#EXT-X-STREAM-INF") }) {
            return .master(parseMaster(lines, baseURL: baseURL, queryTemplates: queryTemplates))
        }
        return .media(try parseMedia(lines, baseURL: baseURL, queryTemplates: queryTemplates))
    }

    static func parseMaster(_ lines: [String], baseURL: URL, queryTemplates: [String: String]) -> HLSMaster {
        var variants: [HLSVariantStream] = []
        var renditions: [HLSRendition] = []
        var drm: Set<DRMSystem> = []
        var pending: [String: String]?

        for line in lines {
            if line.hasPrefix("#EXT-X-STREAM-INF:") {
                pending = attributes(line.dropFirst("#EXT-X-STREAM-INF:".count))
            } else if line.hasPrefix("#EXT-X-MEDIA:") {
                let a = attributes(line.dropFirst("#EXT-X-MEDIA:".count))
                renditions.append(HLSRendition(
                    type: a["TYPE"] ?? "AUDIO", groupID: a["GROUP-ID"] ?? "", name: a["NAME"] ?? "Audio",
                    language: a["LANGUAGE"], isDefault: a["DEFAULT"] == "YES",
                    uri: a["URI"].flatMap { resolve($0, relativeTo: baseURL, queryTemplates: queryTemplates) },
                    channels: a["CHANNELS"]))
            } else if line.hasPrefix("#EXT-X-SESSION-KEY:") {
                let a = attributes(line.dropFirst("#EXT-X-SESSION-KEY:".count))
                if let system = drmSystem(forKey: a) { drm.insert(system) }
            } else if line.hasPrefix("#") {
                continue
            } else if let a = pending, let uri = resolve(line, relativeTo: baseURL, queryTemplates: queryTemplates) {
                var w: Int?, h: Int?
                if let res = a["RESOLUTION"]?.lowercased().split(separator: "x"), res.count == 2 {
                    w = Int(res[0]); h = Int(res[1])
                }
                variants.append(HLSVariantStream(
                    uri: uri, bandwidth: a["BANDWIDTH"].flatMap { Int($0) },
                    averageBandwidth: a["AVERAGE-BANDWIDTH"].flatMap { Int($0) },
                    width: w, height: h, frameRate: a["FRAME-RATE"].flatMap { Double($0) },
                    codecs: a["CODECS"], audioGroup: a["AUDIO"]))
                pending = nil
            }
        }
        return HLSMaster(variants: variants, renditions: renditions, drm: Array(drm))
    }

    static func parseMedia(_ lines: [String], baseURL: URL, queryTemplates: [String: String]) throws -> HLSMediaPlaylist {
        var segments: [MediaSegment] = []
        var initSegment: MediaSegment?
        var targetDuration = 0.0
        var mediaSequence = 0
        var currentKey: SegmentKey?
        var drm: Set<DRMSystem> = []
        var usesAES = false
        var endList = false
        var pendingDuration: Double?
        var pendingRange: ClosedRange<Int64>?
        var nextRangeStart: Int64 = 0
        var isFMP4 = false

        for line in lines {
            if line.hasPrefix("#EXT-X-TARGETDURATION:") {
                targetDuration = Double(line.dropFirst("#EXT-X-TARGETDURATION:".count)) ?? 0
            } else if line.hasPrefix("#EXT-X-MEDIA-SEQUENCE:") {
                mediaSequence = Int(line.dropFirst("#EXT-X-MEDIA-SEQUENCE:".count)) ?? 0
            } else if line.hasPrefix("#EXTINF:") {
                let v = line.dropFirst("#EXTINF:".count).split(separator: ",", maxSplits: 1).first ?? "0"
                pendingDuration = Double(v.trimmingCharacters(in: .whitespaces)) ?? 0
            } else if line.hasPrefix("#EXT-X-BYTERANGE:") {
                let (len, off) = parseByteRange(String(line.dropFirst("#EXT-X-BYTERANGE:".count)))
                let start = off ?? nextRangeStart
                pendingRange = start...(start + len - 1)
                nextRangeStart = start + len
            } else if line.hasPrefix("#EXT-X-KEY:") {
                let a = attributes(line.dropFirst("#EXT-X-KEY:".count))
                let method = (a["METHOD"] ?? "NONE").uppercased()
                switch method {
                case "NONE":
                    currentKey = nil
                case "AES-128":
                    let format = a["KEYFORMAT"]?.lowercased() ?? "identity"
                    if format == "identity" {
                        usesAES = true
                        currentKey = SegmentKey(method: "AES-128",
                                                uri: a["URI"].flatMap { resolve($0, relativeTo: baseURL, queryTemplates: queryTemplates) },
                                                iv: a["IV"].flatMap(AES128.parseHexIV))
                    } else if let s = drmSystem(forKey: a) {
                        drm.insert(s)
                    }
                default: // SAMPLE-AES, SAMPLE-AES-CTR, ISO-23001-7 …
                    drm.insert(drmSystem(forKey: a) ?? .sampleAES)
                }
            } else if line.hasPrefix("#EXT-X-MAP:") {
                let a = attributes(line.dropFirst("#EXT-X-MAP:".count))
                if let uriS = a["URI"], let uri = resolve(uriS, relativeTo: baseURL, queryTemplates: queryTemplates) {
                    var range: ClosedRange<Int64>?
                    if let br = a["BYTERANGE"] {
                        let (len, off) = parseByteRange(br)
                        let start = off ?? 0
                        range = start...(start + len - 1)
                    }
                    isFMP4 = true
                    if initSegment == nil { initSegment = MediaSegment(url: uri, byteRange: range, key: currentKey) }
                }
            } else if line.hasPrefix("#EXT-X-ENDLIST") {
                endList = true
            } else if line.hasPrefix("#") {
                continue
            } else if let uri = resolve(line, relativeTo: baseURL, queryTemplates: queryTemplates) {
                let seq = mediaSequence + segments.count
                segments.append(MediaSegment(url: uri, byteRange: pendingRange, duration: pendingDuration ?? targetDuration,
                                             sequence: seq, key: currentKey))
                if pendingRange == nil { nextRangeStart = 0 }
                pendingDuration = nil
                pendingRange = nil
            }
        }
        if segments.isEmpty && drm.isEmpty { throw MediaEngineError.invalidManifest("media playlist has no segments") }

        let firstExt = segments.first?.url.pathExtension.lowercased() ?? "ts"
        let container: String = isFMP4 ? "mp4" : (["aac", "mp3", "ac3", "ec3"].contains(firstExt) ? firstExt : (["m4s", "mp4", "m4v", "m4a"].contains(firstExt) ? "mp4" : "ts"))
        return HLSMediaPlaylist(
            plan: SegmentPlan(initSegment: initSegment, segments: segments, containerHint: container, isLive: !endList),
            targetDuration: targetDuration, mediaSequence: mediaSequence, drm: Array(drm), usesAES128: usesAES)
    }

    /// Resolves a relative HLS URI against `baseURL`.
    /// If the resolved URI has no query string:
    ///  1. Prefer a per-extension signed query captured from the browser (e.g. CloudFront
    ///     `*.key` and `*.ts` policies that differ from the `*.m3u8` policy, as on SproutVideo).
    ///  2. Otherwise inherit `baseURL`'s query string when staying on the same host.
    static func resolve(_ raw: String, relativeTo baseURL: URL, queryTemplates: [String: String]) -> URL? {
        guard let resolved = URL(string: raw, relativeTo: baseURL)?.absoluteURL else { return nil }
        guard resolved.query == nil else { return resolved }
        let host = (resolved.host ?? "").lowercased()
        let ext = resolved.pathExtension.lowercased()
        if !ext.isEmpty, let matched = queryTemplates["\(host)|.\(ext)"], !matched.isEmpty {
            var comps = URLComponents(url: resolved, resolvingAgainstBaseURL: false)
            comps?.percentEncodedQuery = matched
            return comps?.url ?? resolved
        }
        if let baseQuery = baseURL.query, !baseQuery.isEmpty, host == baseURL.host?.lowercased() {
            var comps = URLComponents(url: resolved, resolvingAgainstBaseURL: false)
            comps?.percentEncodedQuery = baseQuery
            return comps?.url ?? resolved
        }
        return resolved
    }

    static func drmSystem(forKey a: [String: String]) -> DRMSystem? {
        if let f = a["KEYFORMAT"], let s = DRMSystem.from(identifier: f) { return s }
        if let u = a["URI"], let s = DRMSystem.from(identifier: u) { return s }
        let method = a["METHOD"]?.uppercased() ?? ""
        return method.hasPrefix("SAMPLE-AES") ? .sampleAES : nil
    }

    static func parseByteRange(_ s: String) -> (Int64, Int64?) {
        let parts = s.split(separator: "@")
        let len = Int64(parts.first ?? "0") ?? 0
        let off = parts.count > 1 ? Int64(parts[1]) : nil
        return (len, off)
    }

    /// Attribute-list parser that respects quoted strings containing commas.
    public static func attributes(_ s: Substring) -> [String: String] {
        var result: [String: String] = [:]
        var key = "", value = ""
        var inKey = true, inQuotes = false
        for ch in s {
            if inKey {
                if ch == "=" { inKey = false } else if ch != "," { key.append(ch) }
            } else if ch == "\"" {
                inQuotes.toggle()
            } else if ch == "," && !inQuotes {
                result[key.trimmingCharacters(in: .whitespaces)] = value
                key = ""; value = ""; inKey = true
            } else {
                value.append(ch)
            }
        }
        if !key.isEmpty { result[key.trimmingCharacters(in: .whitespaces)] = value }
        return result
    }
}
