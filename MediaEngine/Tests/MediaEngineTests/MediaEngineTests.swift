import Testing
import Foundation
@testable import MediaEngine

@Suite("MediaEngine Core Tests")
struct MediaEngineTests {

    @Test("Parses HLS master playlist with variants and separate audio renditions")
    func parseHLSMaster() throws {
        let m3u8 = """
        #EXTM3U
        #EXT-X-VERSION:6
        #EXT-X-MEDIA:TYPE=AUDIO,GROUP-ID="aac",NAME="English",LANGUAGE="en",DEFAULT=YES,URI="audio/en.m3u8"
        #EXT-X-STREAM-INF:BANDWIDTH=6000000,RESOLUTION=1920x1080,FRAME-RATE=60.0,CODECS="avc1.64002a,mp4a.40.2",AUDIO="aac"
        1080p/index.m3u8
        #EXT-X-STREAM-INF:BANDWIDTH=2500000,RESOLUTION=1280x720,CODECS="avc1.4d401f,mp4a.40.2",AUDIO="aac"
        720p/index.m3u8
        """
        let base = URL(string: "https://cdn.example.com/hls/master.m3u8")!
        let parsed = try HLSParser.parse(m3u8, baseURL: base)
        guard case .master(let master) = parsed else {
            Issue.record("Expected master playlist"); return
        }
        #expect(master.variants.count == 2)
        #expect(master.variants[0].height == 1080)
        #expect(master.variants[0].frameRate == 60.0)
        #expect(master.variants[0].uri.absoluteString == "https://cdn.example.com/hls/1080p/index.m3u8")
        #expect(master.renditions.count == 1)
        #expect(master.renditions[0].uri?.absoluteString == "https://cdn.example.com/hls/audio/en.m3u8")
        #expect(master.drm.isEmpty)
    }

    @Test("Detects HLS AES-128 vs FairPlay SAMPLE-AES DRM")
    func parseHLSEncryption() throws {
        let aesPlaylist = """
        #EXTM3U
        #EXT-X-TARGETDURATION:6
        #EXT-X-MEDIA-SEQUENCE:10
        #EXT-X-KEY:METHOD=AES-128,URI="https://keys.example.com/k.key",IV=0x0000000000000000000000000000000A
        #EXTINF:6.0,
        seg10.ts
        #EXT-X-ENDLIST
        """
        let base = URL(string: "https://cdn.example.com/v/index.m3u8")!
        let parsedAES = try HLSParser.parse(aesPlaylist, baseURL: base)
        guard case .media(let media) = parsedAES else { Issue.record("Expected media playlist"); return }
        #expect(media.usesAES128)
        #expect(media.drm.isEmpty)
        #expect(media.plan.segments.count == 1)
        #expect(media.plan.segments[0].key?.method == "AES-128")

        let fairplayPlaylist = """
        #EXTM3U
        #EXT-X-TARGETDURATION:6
        #EXT-X-KEY:METHOD=SAMPLE-AES,URI="skd://fairplay.example.com/key",KEYFORMAT="com.apple.streamingkeydelivery"
        #EXTINF:6.0,
        seg1.ts
        #EXT-X-ENDLIST
        """
        let parsedDRM = try HLSParser.parse(fairplayPlaylist, baseURL: base)
        guard case .media(let drmMedia) = parsedDRM else { Issue.record("Expected media playlist"); return }
        #expect(drmMedia.drm.contains(.fairplay))
    }

    @Test("HLSParser inherits signed CloudFront query tokens on relative segments and keys")
    func hlsInheritsQueryTokens() throws {
        let m3u8 = """
        #EXTM3U
        #EXT-X-TARGETDURATION:6
        #EXT-X-KEY:METHOD=AES-128,URI="240.key"
        #EXTINF:6.0,
        240_00001.ts
        #EXT-X-ENDLIST
        """
        let base = URL(string: "https://hls2.videos.sproutvideo.com/abc/video/240.m3u8?Policy=XYZ&Signature=SIG&Key-Pair-Id=K1")!
        let parsed = try HLSParser.parse(m3u8, baseURL: base)
        guard case .media(let media) = parsed else { Issue.record("Expected media"); return }
        #expect(media.plan.segments[0].url.query == "Policy=XYZ&Signature=SIG&Key-Pair-Id=K1")
        #expect(media.plan.segments[0].key?.uri?.query == "Policy=XYZ&Signature=SIG&Key-Pair-Id=K1")
    }

    @Test("Parses DASH MPD with SegmentTemplate, SegmentTimeline, and Widevine DRM detection")
    func parseDASH() throws {
        let mpd = """
        <?xml version="1.0" encoding="UTF-8"?>
        <MPD type="static" mediaPresentationDuration="PT12S">
          <Period duration="PT12S">
            <AdaptationSet contentType="video" mimeType="video/mp4">
              <ContentProtection schemeIdUri="urn:uuid:edef8ba9-79d6-4ace-a3c8-27dcd51d21ed"/>
              <SegmentTemplate timescale="1000" initialization="init-$RepresentationID$.mp4" media="chunk-$RepresentationID$-$Number%04d$.m4s" startNumber="1">
                <SegmentTimeline>
                  <S t="0" d="4000" r="2"/>
                </SegmentTimeline>
              </SegmentTemplate>
              <Representation id="1080" width="1920" height="1080" bandwidth="5000000" codecs="avc1.640028"/>
            </AdaptationSet>
          </Period>
        </MPD>
        """
        let url = URL(string: "https://cdn.example.com/dash/manifest.mpd")!
        let parsed = try DASHParser.parse(Data(mpd.utf8), manifestURL: url)
        #expect(parsed.duration == 12.0)
        #expect(parsed.drm.contains(.widevine))
        #expect(parsed.representations.count == 1)
        if case .segmented(let plan) = parsed.representations[0].source {
            #expect(plan.initSegment?.url.absoluteString == "https://cdn.example.com/dash/init-1080.mp4")
            #expect(plan.segments.count == 3)
            #expect(plan.segments[0].url.absoluteString == "https://cdn.example.com/dash/chunk-1080-0001.m4s")
            #expect(plan.segments[2].url.absoluteString == "https://cdn.example.com/dash/chunk-1080-0003.m4s")
        } else {
            Issue.record("Expected segmented DASH plan")
        }
    }

    @Test("AES-128-CBC encrypt/decrypt round-trip and sequence IV")
    func aes128RoundTrip() throws {
        let key = Data((0..<16).map { UInt8($0) })
        let iv = AES128.ivFromSequence(42)
        #expect(iv.count == 16)
        #expect(iv.last == 42)

        let plain = Data("PrismDrop test media segment payload!".utf8)
        let cipher = AES128.encrypt(plain, key: key, iv: iv)
        #expect(cipher != plain)
        let recovered = try AES128.decrypt(cipher, key: key, iv: iv)
        #expect(recovered == plain)
    }

    @Test("Extracts media URLs from HTML pages preferring manifests")
    func extractHTMLMedia() {
        let html = """
        <html><head>
          <meta property="og:video" content="https://cdn.example.com/clip.mp4"/>
        </head><body>
          <script>const src = "https://cdn.example.com/hls/master.m3u8?token=abc";</script>
        </body></html>
        """
        let base = URL(string: "https://example.com/watch")!
        let urls = MediaProber.extractMediaURLs(fromHTML: html, base: base)
        #expect(urls.count == 2)
        #expect(urls[0].pathExtension == "m3u8")
    }

    @Test("Sanitizes unsafe filenames")
    func sanitizeFilename() {
        #expect(DownloadRunner.sanitize("My / Cool: Video? *2026*") == "My Cool Video 2026")
        #expect(DownloadRunner.sanitize("   ") == "Video")
    }

    @Test("ProgressAggregator finishes tracks without exclusivity violations")
    func progressAggregatorFinish() async {
        let agg = ProgressAggregator()
        await agg.configure(track: "a-video", total: 1000, unitsTotal: 2, resume: TrackResumeState())
        await agg.add(track: "a-video", bytes: 1000)
        await agg.complete(track: "a-video", unit: 0)
        await agg.complete(track: "a-video", unit: 1)
        await agg.finish(track: "a-video")
        let state = await agg.resumeState("a-video")
        #expect(state?.finished == true)
        #expect(state?.bytesDone == 1000)
    }
}
