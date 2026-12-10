import Foundation

// MARK: - Minimal XML DOM (Foundation XMLParser)

final class XMLElementNode {
    let name: String
    let attributes: [String: String]
    var children: [XMLElementNode] = []
    var text = ""
    weak var parent: XMLElementNode?

    init(name: String, attributes: [String: String]) {
        // strip namespace prefixes ("mpd:Period" → "Period")
        self.name = name.split(separator: ":").last.map(String.init) ?? name
        self.attributes = attributes
    }

    func children(_ name: String) -> [XMLElementNode] { children.filter { $0.name == name } }
    func child(_ name: String) -> XMLElementNode? { children.first { $0.name == name } }
    subscript(attr: String) -> String? { attributes[attr] }
}

final class MiniXMLParser: NSObject, XMLParserDelegate {
    private var stack: [XMLElementNode] = []
    private(set) var root: XMLElementNode?

    static func parse(_ data: Data) throws -> XMLElementNode {
        let delegate = MiniXMLParser()
        let parser = XMLParser(data: data)
        parser.delegate = delegate
        guard parser.parse(), let root = delegate.root else {
            throw MediaEngineError.invalidManifest(parser.parserError?.localizedDescription ?? "invalid XML")
        }
        return root
    }

    func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?,
                qualifiedName qName: String?, attributes attributeDict: [String: String] = [:]) {
        let node = XMLElementNode(name: elementName, attributes: attributeDict)
        node.parent = stack.last
        stack.last?.children.append(node)
        if root == nil { root = node }
        stack.append(node)
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) { stack.last?.text += string }
    func parser(_ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?, qualifiedName qName: String?) {
        _ = stack.popLast()
    }
}

// MARK: - DASH model

public struct DASHRepresentation: Sendable {
    public var id: String
    public var contentType: String           // "video" | "audio" | "text"
    public var mimeType: String?
    public var codecs: String?
    public var bandwidth: Int?
    public var width: Int?
    public var height: Int?
    public var frameRate: Double?
    public var language: String?
    public var label: String?
    public var source: TrackSource
}

public struct DASHManifest: Sendable {
    public var representations: [DASHRepresentation]
    public var duration: Double?
    public var isLive: Bool
    public var drm: [DRMSystem]
}

// MARK: - Parser

/// MPEG-DASH (ISO/IEC 23009-1) parser supporting BaseURL inheritance,
/// SegmentTemplate ($Number$/$Time$/$RepresentationID$/$Bandwidth$ with printf
/// widths), SegmentTimeline (incl. r=-1), SegmentList and SegmentBase/single-file.
/// ContentProtection elements are surfaced as DRM (never decrypted).
public enum DASHParser {
    public static func parse(_ data: Data, manifestURL: URL) throws -> DASHManifest {
        let mpd = try MiniXMLParser.parse(data)
        guard mpd.name == "MPD" else { throw MediaEngineError.invalidManifest("root element is not <MPD>") }

        let isLive = mpd["type"] == "dynamic"
        let mpdDuration = mpd["mediaPresentationDuration"].flatMap(parseISODuration)
        let mpdBase = resolveBase(mpd, parent: manifestURL)
        var reps: [DASHRepresentation] = []
        var drm: Set<DRMSystem> = []

        // Multi-period manifests (ads/chapters): use the longest content period.
        let periods = mpd.children("Period")
        guard let period = periods.max(by: { (parseISODuration($0["duration"] ?? "") ?? 0) < (parseISODuration($1["duration"] ?? "") ?? 0) }) ?? periods.first else {
            throw MediaEngineError.invalidManifest("no <Period>")
        }
        let periodDuration = period["duration"].flatMap(parseISODuration) ?? mpdDuration ?? 0
        let periodBase = resolveBase(period, parent: mpdBase)

        for aset in period.children("AdaptationSet") {
            let asetBase = resolveBase(aset, parent: periodBase)
            let asetDRM = protection(of: aset)
            drm.formUnion(asetDRM)

            for rep in aset.children("Representation") {
                drm.formUnion(protection(of: rep))
                let mime = rep["mimeType"] ?? aset["mimeType"]
                let codecs = rep["codecs"] ?? aset["codecs"]
                var type = aset["contentType"] ?? mime?.split(separator: "/").first.map(String.init) ?? ""
                if type.isEmpty, let c = codecs?.lowercased() {
                    type = (c.hasPrefix("mp4a") || c.hasPrefix("opus") || c.hasPrefix("ac-3") || c.hasPrefix("ec-3")) ? "audio" : "video"
                }
                guard type == "video" || type == "audio" else { continue }

                let id = rep["id"] ?? UUID().uuidString
                let bandwidth = rep["bandwidth"].flatMap { Int($0) }
                let repBase = resolveBase(rep, parent: asetBase)

                let template = mergedTemplate(aset.child("SegmentTemplate"), rep.child("SegmentTemplate"))
                let source: TrackSource
                if let template {
                    source = .segmented(buildTemplatePlan(template, repID: id, bandwidth: bandwidth, base: repBase,
                                                          periodDuration: periodDuration, isLive: isLive, mime: mime))
                } else if let list = rep.child("SegmentList") ?? aset.child("SegmentList") {
                    source = .segmented(buildListPlan(list, base: repBase, isLive: isLive, mime: mime))
                } else {
                    source = .progressive(repBase)
                }

                reps.append(DASHRepresentation(
                    id: id, contentType: type, mimeType: mime, codecs: codecs, bandwidth: bandwidth,
                    width: (rep["width"] ?? aset["width"]).flatMap { Int($0) },
                    height: (rep["height"] ?? aset["height"]).flatMap { Int($0) },
                    frameRate: (rep["frameRate"] ?? aset["frameRate"]).flatMap(parseFrameRate),
                    language: aset["lang"] ?? rep["lang"], label: aset.child("Label")?.text ?? aset["label"],
                    source: source))
            }
        }
        return DASHManifest(representations: reps, duration: mpdDuration ?? (periodDuration > 0 ? periodDuration : nil),
                            isLive: isLive, drm: Array(drm))
    }

    // MARK: helpers

    static func protection(of node: XMLElementNode) -> Set<DRMSystem> {
        Set(node.children("ContentProtection").compactMap { DRMSystem.from(identifier: $0["schemeIdUri"] ?? "") })
    }

    static func resolveBase(_ node: XMLElementNode, parent: URL) -> URL {
        guard let raw = node.child("BaseURL")?.text.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty,
              let url = URL(string: raw, relativeTo: parent)?.absoluteURL else { return parent }
        return url
    }

    /// Representation-level SegmentTemplate attributes override AdaptationSet-level ones.
    static func mergedTemplate(_ a: XMLElementNode?, _ r: XMLElementNode?) -> (attrs: [String: String], timeline: XMLElementNode?)? {
        guard a != nil || r != nil else { return nil }
        let attrs = (a?.attributes ?? [:]).merging(r?.attributes ?? [:]) { _, new in new }
        return (attrs, r?.child("SegmentTimeline") ?? a?.child("SegmentTimeline"))
    }

    static func buildTemplatePlan(_ t: (attrs: [String: String], timeline: XMLElementNode?), repID: String, bandwidth: Int?,
                                  base: URL, periodDuration: Double, isLive: Bool, mime: String?) -> SegmentPlan {
        let timescale = Double(t.attrs["timescale"] ?? "1") ?? 1
        let startNumber = Int(t.attrs["startNumber"] ?? "1") ?? 1
        let media = t.attrs["media"] ?? ""
        var initSeg: MediaSegment?
        if let ini = t.attrs["initialization"] {
            let s = substitute(ini, repID: repID, number: nil, time: nil, bandwidth: bandwidth)
            if let u = URL(string: s, relativeTo: base)?.absoluteURL { initSeg = MediaSegment(url: u) }
        }

        var segments: [MediaSegment] = []
        if let timeline = t.timeline {
            var time: Int64 = 0
            var number = startNumber
            let sNodes = timeline.children("S")
            for (idx, s) in sNodes.enumerated() {
                if let tt = s["t"].flatMap({ Int64($0) }) { time = tt }
                let d = Int64(s["d"] ?? "0") ?? 0
                var repeatCount = Int(s["r"] ?? "0") ?? 0
                if repeatCount < 0 {   // repeat until next S@t or period end
                    let end: Int64 = idx + 1 < sNodes.count ? (sNodes[idx + 1]["t"].flatMap { Int64($0) } ?? time) : Int64(periodDuration * timescale)
                    repeatCount = d > 0 ? max(0, Int((end - time + d - 1) / d) - 1) : 0
                }
                for _ in 0...repeatCount {
                    let path = substitute(media, repID: repID, number: number, time: time, bandwidth: bandwidth)
                    if let u = URL(string: path, relativeTo: base)?.absoluteURL {
                        segments.append(MediaSegment(url: u, duration: Double(d) / timescale, sequence: number))
                    }
                    time += d; number += 1
                }
            }
        } else if let dur = Double(t.attrs["duration"] ?? ""), dur > 0 {
            let segDuration = dur / timescale
            let count = periodDuration > 0 ? Int((periodDuration / segDuration).rounded(.up)) : (isLive ? 0 : 1)
            for i in 0..<max(count, 0) {
                let n = startNumber + i
                let path = substitute(media, repID: repID, number: n, time: Int64(Double(i) * dur), bandwidth: bandwidth)
                if let u = URL(string: path, relativeTo: base)?.absoluteURL {
                    segments.append(MediaSegment(url: u, duration: segDuration, sequence: n))
                }
            }
        }
        return SegmentPlan(initSegment: initSeg, segments: segments, containerHint: containerHint(mime), isLive: isLive)
    }

    static func buildListPlan(_ list: XMLElementNode, base: URL, isLive: Bool, mime: String?) -> SegmentPlan {
        let timescale = Double(list["timescale"] ?? "1") ?? 1
        let dur = (Double(list["duration"] ?? "0") ?? 0) / timescale
        var initSeg: MediaSegment?
        if let ini = list.child("Initialization") {
            let u = ini["sourceURL"].flatMap { URL(string: $0, relativeTo: base)?.absoluteURL } ?? base
            initSeg = MediaSegment(url: u, byteRange: ini["range"].flatMap(parseRange))
        }
        let segs = list.children("SegmentURL").enumerated().compactMap { i, s -> MediaSegment? in
            let u = s["media"].flatMap { URL(string: $0, relativeTo: base)?.absoluteURL } ?? base
            return MediaSegment(url: u, byteRange: s["mediaRange"].flatMap(parseRange), duration: dur, sequence: i)
        }
        return SegmentPlan(initSegment: initSeg, segments: segs, containerHint: containerHint(mime), isLive: isLive)
    }

    static func containerHint(_ mime: String?) -> String {
        guard let m = mime?.lowercased() else { return "mp4" }
        if m.contains("webm") { return "webm" }
        return "mp4"
    }

    /// `$RepresentationID$`, `$Number%05d$`, `$Time$`, `$Bandwidth$`, `$$`.
    static func substitute(_ template: String, repID: String, number: Int?, time: Int64?, bandwidth: Int?) -> String {
        var out = ""
        var i = template.startIndex
        while i < template.endIndex {
            guard template[i] == "$", let close = template[template.index(after: i)...].firstIndex(of: "$") else {
                out.append(template[i]); i = template.index(after: i); continue
            }
            let token = String(template[template.index(after: i)..<close])
            let parts = token.split(separator: "%", maxSplits: 1)
            let name = parts.first.map(String.init) ?? ""
            let width = parts.count > 1 ? Int(parts[1].filter(\.isNumber)) ?? 0 : 0
            func pad(_ v: String) -> String { String(repeating: "0", count: max(0, width - v.count)) + v }
            switch name {
            case "": out.append("$")
            case "RepresentationID": out += repID
            case "Number": out += pad(String(number ?? 0))
            case "Time": out += pad(String(time ?? 0))
            case "Bandwidth": out += pad(String(bandwidth ?? 0))
            default: out += "$\(token)$"
            }
            i = template.index(after: close)
        }
        return out
    }

    static func parseRange(_ s: String) -> ClosedRange<Int64>? {
        let p = s.split(separator: "-")
        guard p.count == 2, let a = Int64(p[0]), let b = Int64(p[1]), b >= a else { return nil }
        return a...b
    }

    static func parseFrameRate(_ s: String) -> Double? {
        let p = s.split(separator: "/")
        if p.count == 2, let n = Double(p[0]), let d = Double(p[1]), d > 0 { return n / d }
        return Double(s)
    }

    /// ISO-8601 durations like `PT1H2M3.5S`, `P1DT2H`.
    public static func parseISODuration(_ s: String) -> Double? {
        guard s.hasPrefix("P") else { return nil }
        var total = 0.0, number = "", inTime = false
        for ch in s.dropFirst() {
            switch ch {
            case "T": inTime = true
            case "0"..."9", ".": number.append(ch)
            default:
                let v = Double(number) ?? 0
                number = ""
                switch (ch, inTime) {
                case ("Y", _): total += v * 31_536_000
                case ("M", false): total += v * 2_592_000
                case ("W", _): total += v * 604_800
                case ("D", _): total += v * 86_400
                case ("H", true): total += v * 3600
                case ("M", true): total += v * 60
                case ("S", true): total += v
                default: break
                }
            }
        }
        return total
    }
}
