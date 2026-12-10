import Foundation
import CommonCrypto

/// Standard HLS `EXT-X-KEY:METHOD=AES-128` (full-segment AES-128-CBC, PKCS#7).
///
/// This is *transport* encryption whose key is served over HTTP to the same
/// authorised session that plays the video; it is not DRM. SAMPLE-AES / CENC /
/// FairPlay / Widevine are deliberately unsupported.
public enum AES128 {
    public static func decrypt(_ data: Data, key: Data, iv: Data) throws -> Data {
        guard key.count == kCCKeySizeAES128, iv.count == kCCBlockSizeAES128 else {
            throw MediaEngineError.unsupportedEncryption("AES-128 key/IV must be 16 bytes (got \(key.count)/\(iv.count))")
        }
        var out = Data(count: data.count + kCCBlockSizeAES128)
        var moved = 0
        let outCapacity = out.count
        let status = out.withUnsafeMutableBytes { outPtr in
            data.withUnsafeBytes { inPtr in
                key.withUnsafeBytes { keyPtr in
                    iv.withUnsafeBytes { ivPtr in
                        CCCrypt(CCOperation(kCCDecrypt), CCAlgorithm(kCCAlgorithmAES), CCOptions(kCCOptionPKCS7Padding),
                                keyPtr.baseAddress, kCCKeySizeAES128, ivPtr.baseAddress,
                                inPtr.baseAddress, data.count, outPtr.baseAddress, outCapacity, &moved)
                    }
                }
            }
        }
        guard status == kCCSuccess else {
            throw MediaEngineError.unsupportedEncryption("AES-128 decrypt failed (status \(status)) — wrong key or IV")
        }
        out.removeSubrange(moved..<out.count)
        return out
    }

    /// Test helper / symmetric counterpart.
    public static func encrypt(_ data: Data, key: Data, iv: Data) -> Data {
        var out = Data(count: data.count + kCCBlockSizeAES128)
        var moved = 0
        let cap = out.count
        _ = out.withUnsafeMutableBytes { o in
            data.withUnsafeBytes { i in key.withUnsafeBytes { k in iv.withUnsafeBytes { v in
                CCCrypt(CCOperation(kCCEncrypt), CCAlgorithm(kCCAlgorithmAES), CCOptions(kCCOptionPKCS7Padding),
                        k.baseAddress, kCCKeySizeAES128, v.baseAddress, i.baseAddress, data.count, o.baseAddress, cap, &moved)
            } } }
        }
        out.removeSubrange(moved..<out.count)
        return out
    }

    /// HLS default IV: media sequence number as a 128-bit big-endian integer.
    public static func ivFromSequence(_ sequence: Int) -> Data {
        var iv = Data(count: 16)
        var seq = UInt64(sequence).bigEndian
        withUnsafeBytes(of: &seq) { iv.replaceSubrange(8..<16, with: $0) }
        return iv
    }

    /// Parses `0x0123…` hex IVs.
    public static func parseHexIV(_ s: String) -> Data? {
        var hex = s.lowercased()
        if hex.hasPrefix("0x") { hex.removeFirst(2) }
        hex = String(repeating: "0", count: max(0, 32 - hex.count)) + hex
        guard hex.count == 32 else { return nil }
        var data = Data(capacity: 16)
        var idx = hex.startIndex
        while idx < hex.endIndex {
            let next = hex.index(idx, offsetBy: 2)
            guard let b = UInt8(hex[idx..<next], radix: 16) else { return nil }
            data.append(b)
            idx = next
        }
        return data
    }
}
