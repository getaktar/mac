import Foundation

/// Checking files received through a file request before they're collected
/// (docs/share-pages.md, part 7, "Checking received files"): their first
/// bytes against their extension, and optionally their SHA-256 on
/// VirusTotal. A refused file is deleted unread and counted.
enum ReceivedFileCheck {
    /// Why a file was refused.
    enum Refusal: Equatable, Sendable {
        /// The first bytes aren't this extension's format.
        case wrongType(String)
        /// VirusTotal engines that flag it as malicious.
        case virusTotal(Int)

        var reason: String {
            switch self {
            case .wrongType(let ext): String(localized: "not a \(ext.uppercased()) file")
            case .virusTotal(let engines): String(localized: "VirusTotal: flagged by \(engines) engines")
            }
        }
    }

    /// Enough for every signature below (a PDF's `%PDF` may come after a
    /// little junk, which readers accept within the first kilobyte).
    static let headerLength = 1024

    /// Nil when the file passes: its extension's signature is there, or
    /// the format has none to check.
    static func typeRefusal(filename: String, header: Data) -> Refusal? {
        let ext = (filename as NSString).pathExtension.lowercased()
        guard let matches = matchesSignature(ext: ext, header: [UInt8](header.prefix(headerLength))) else { return nil }
        return matches ? nil : .wrongType(ext)
    }

    /// Whether `header` starts like an `ext` file; nil for a format without
    /// a signature to check (text, svg, anything not listed).
    static func matchesSignature(ext: String, header bytes: [UInt8]) -> Bool? {
        func starts(_ signature: [UInt8], at offset: Int = 0) -> Bool {
            bytes.count >= offset + signature.count && Array(bytes[offset..<offset + signature.count]) == signature
        }
        func ascii(_ text: String, at offset: Int = 0) -> Bool { starts(Array(text.utf8), at: offset) }
        switch ext {
        case "png":
            return starts([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A])
        case "jpg", "jpeg":
            return starts([0xFF, 0xD8, 0xFF])
        case "gif":
            return ascii("GIF87a") || ascii("GIF89a")
        case "webp":
            return ascii("RIFF") && ascii("WEBP", at: 8)
        case "wav":
            return ascii("RIFF") && ascii("WAVE", at: 8)
        case "pdf":
            let marker = Array("%PDF-".utf8)
            return bytes.count >= marker.count && (0...(bytes.count - marker.count)).contains { Array(bytes[$0..<$0 + marker.count]) == marker }
        case "zip", "docx", "xlsx", "pptx":
            // A local file header, an empty archive, or a spanned one.
            return starts([0x50, 0x4B, 0x03, 0x04]) || starts([0x50, 0x4B, 0x05, 0x06]) || starts([0x50, 0x4B, 0x07, 0x08])
        case "heic", "heif":
            return ascii("ftyp", at: 4) && ftypBrands(bytes).contains { heifBrands.contains($0) }
        case "mp4", "m4v":
            return ascii("ftyp", at: 4)
        case "mov":
            // Older QuickTime files start with another atom than `ftyp`.
            return ["ftyp", "moov", "mdat", "wide", "free", "skip", "pnot"].contains { ascii($0, at: 4) }
        case "mp3":
            // An ID3 tag, or straight into an MPEG audio frame.
            return ascii("ID3") || (bytes.count >= 2 && bytes[0] == 0xFF && bytes[1] & 0xE0 == 0xE0)
        default:
            return nil
        }
    }

    private static let heifBrands: Set<String> = ["heic", "heix", "hevc", "hevx", "heim", "heis", "mif1", "msf1"]

    /// The major and compatible brands of an ISO media file's `ftyp` box.
    private static func ftypBrands(_ bytes: [UInt8]) -> [String] {
        guard bytes.count >= 12 else { return [] }
        let size = Int(bytes[0]) << 24 | Int(bytes[1]) << 16 | Int(bytes[2]) << 8 | Int(bytes[3])
        let end = min(max(size, 12), bytes.count)
        var brands = [String(decoding: bytes[8..<12], as: UTF8.self)]
        var offset = 16
        while offset + 4 <= end {
            brands.append(String(decoding: bytes[offset..<offset + 4], as: UTF8.self))
            offset += 4
        }
        return brands
    }

    /// What the check's notification adds: "1 file was refused (not a PNG
    /// file)" with the reason for one file, "3 files were refused" for more.
    static func refusedLine(_ refusals: [Refusal]) -> String? {
        switch refusals.count {
        case 0: return nil
        case 1: return String(localized: "1 file was refused (\(refusals[0].reason))")
        default: return String(localized: "\(refusals.count) files were refused")
        }
    }
}

/// VirusTotal's file lookup (API v3), by the file's SHA-256 only: the file
/// itself is never sent.
enum VirusTotal {
    /// Settings > General > File Requests: Check Received Files with
    /// VirusTotal. Off unless turned on.
    static let settingKey = "requestsVirusTotal"
    /// The API key's account in the Keychain, next to the destinations' keys.
    static let keychainAccount = "virustotal-api-key"

    enum Verdict: Equatable, Sendable {
        /// Flagged by this many engines (1 or more refuses the file).
        case malicious(Int)
        /// Known and not flagged.
        case clean
        /// 404: VirusTotal hasn't seen the file.
        case unknown
        /// 429: over the key's quota.
        case rateLimited
        /// Anything else (a wrong key, a network error): let through.
        case failed(String)

        var refusal: ReceivedFileCheck.Refusal? {
            if case .malicious(let engines) = self, engines > 0 { return .virusTotal(engines) }
            return nil
        }
    }

    static func lookupURL(sha256: String) -> URL? {
        URL(string: "https://www.virustotal.com/api/v3/files/" + sha256.lowercased())
    }

    /// The verdict from an answer: `data.attributes.last_analysis_stats.malicious`.
    static func verdict(status: Int, body: Data) -> Verdict {
        switch status {
        case 200:
            guard let root = (try? JSONSerialization.jsonObject(with: body)) as? [String: Any],
                  let data = root["data"] as? [String: Any],
                  let attributes = data["attributes"] as? [String: Any],
                  let stats = attributes["last_analysis_stats"] as? [String: Any],
                  let malicious = (stats["malicious"] as? NSNumber)?.intValue else {
                return .failed("unreadable answer")
            }
            return malicious > 0 ? .malicious(malicious) : .clean
        case 404: return .unknown
        case 429: return .rateLimited
        default: return .failed("HTTP \(status)")
        }
    }
}
