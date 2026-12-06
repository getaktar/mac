import CommonCrypto
import Compression
import CryptoKit
import Foundation
import Security

/// The crypto of history sync (docs/history-sync.md, "Crypto"): the
/// passphrase rules, PBKDF2 + HKDF to the data key, the check value, and the
/// AKS1 envelope every sync file is sealed in. `docs/sync/test.mjs` is the
/// reference; `docs/sync/vectors.json` the shared vectors.
enum SyncCrypto {
    static let iterations = 600_000
    static let minIterations = 100_000
    static let maxIterations = 10_000_000
    static let minPassphraseLength = 12
    static let saltLength = 16

    // MARK: - Passphrase

    /// NFC, then what JavaScript's `String.prototype.trim` removes at both
    /// ends (see `jsTrim`), as `docs/sync/test.mjs` does. Inner spaces are
    /// kept.
    static func normalizePassphrase(_ passphrase: String) -> String {
        jsTrim(passphrase.precomposedStringWithCanonicalMapping)
    }

    /// JavaScript's `trim`: its WhiteSpace (tab, U+000B, U+000C, space,
    /// U+00A0, U+FEFF and every Zs character) and LineTerminator (U+000A,
    /// U+000D, U+2028, U+2029). Not Unicode's whole White_Space: U+0085
    /// (NEL) stays, as it does in JavaScript.
    static func jsTrim(_ string: String) -> String {
        let scalars = Array(string.unicodeScalars)
        var start = 0
        var end = scalars.count
        while start < end, isJSTrimmed(scalars[start]) { start += 1 }
        while end > start, isJSTrimmed(scalars[end - 1]) { end -= 1 }
        var out = String.UnicodeScalarView()
        out.append(contentsOf: scalars[start..<end])
        return String(out)
    }

    static func isJSTrimmed(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar.value {
        case 0x09, 0x0A, 0x0B, 0x0C, 0x0D, 0x20, 0xA0, 0xFEFF, 0x2028, 0x2029:
            return true
        default:
            return scalar.properties.generalCategory == .spaceSeparator
        }
    }

    /// Unicode scalar values after normalizing.
    static func passphraseLength(_ passphrase: String) -> Int {
        normalizePassphrase(passphrase).unicodeScalars.count
    }

    static func isLongEnough(_ passphrase: String) -> Bool {
        passphraseLength(passphrase) >= minPassphraseLength
    }

    /// Suggest: 20 characters of the transfer code's alphabet as
    /// `XXXX-XXXX-XXXX-XXXX-XXXX` (100 bits).
    static func suggestPassphrase() -> String {
        let alphabet = DestinationTransfer.codeAlphabet
        var characters: [Character] = []
        while characters.count < 20 {
            for byte in randomBytes(24) where characters.count < 20 {
                // 32 letters: every byte value maps evenly (256 = 8 * 32).
                characters.append(alphabet[Int(byte) % alphabet.count])
            }
        }
        return stride(from: 0, to: 20, by: 4).map { String(characters[$0..<($0 + 4)]) }.joined(separator: "-")
    }

    // MARK: - Keys

    /// PBKDF2-HMAC-SHA256 of the normalized passphrase. Takes a moment on
    /// purpose; call it off the main thread.
    static func masterKey(passphrase: String, salt: Data, iterations: Int = iterations) -> Data {
        let password = Array(normalizePassphrase(passphrase).utf8).map { CChar(bitPattern: $0) }
        var key = [UInt8](repeating: 0, count: 32)
        let status = salt.withUnsafeBytes { saltBytes in
            CCKeyDerivationPBKDF(
                CCPBKDFAlgorithm(kCCPBKDF2),
                password, password.count,
                saltBytes.bindMemory(to: UInt8.self).baseAddress, salt.count,
                CCPseudoRandomAlgorithm(kCCPRFHmacAlgSHA256),
                UInt32(iterations),
                &key, key.count
            )
        }
        precondition(status == kCCSuccess, "PBKDF2 failed (\(status))")
        return Data(key)
    }

    static func dataKey(master: Data, syncID: String) -> Data {
        let key = HKDF<SHA256>.deriveKey(
            inputKeyMaterial: SymmetricKey(data: master),
            salt: Data(syncID.utf8),
            info: Data("aktar-sync-v1 data".utf8),
            outputByteCount: 32
        )
        return key.withUnsafeBytes { Data($0) }
    }

    static func dataKey(passphrase: String, salt: Data, iterations: Int, syncID: String) -> Data {
        dataKey(master: masterKey(passphrase: passphrase, salt: salt, iterations: iterations), syncID: syncID)
    }

    static func checkValue(key: Data, syncID: String, epoch: Int) -> String {
        let mac = HMAC<SHA256>.authenticationCode(for: Data("aktar-sync-v1 check|\(syncID)|\(epoch)".utf8), using: SymmetricKey(data: key))
        return base64URL(Data(mac))
    }

    /// Constant time.
    static func checkMatches(key: Data, syncID: String, epoch: Int, check: String) -> Bool {
        let expected = Array(checkValue(key: key, syncID: syncID, epoch: epoch).utf8)
        let given = Array(check.utf8)
        guard expected.count == given.count else { return false }
        var difference: UInt8 = 0
        for index in expected.indices { difference |= expected[index] ^ given[index] }
        return difference == 0
    }

    // MARK: - Envelope

    enum FileType: UInt8, Sendable {
        case segment = 1
        case snapshot = 2
        case device = 3
    }

    enum OpenError: Error, Equatable {
        /// Not a sync file at all (ignored).
        case notAktar
        /// Written by a newer version: skipped without advancing past it.
        case newer
        /// Wrong key, moved, altered, cut short, or over a limit.
        case damaged
    }

    static let headerLength = 24
    static let tagLength = 16

    /// Limits (refused as damaged when larger).
    static let maxDeviceFile = 16 * 1024
    static let maxSegmentPlaintext = 1024 * 1024
    static let maxSnapshotFile = 64 * 1024 * 1024
    static let maxInflated = 256 * 1024 * 1024
    /// A segment file: its plaintext limit plus the envelope.
    static let maxSegmentFile = maxSegmentPlaintext + headerLength + tagLength

    static func header(type: FileType, compression: UInt8, epoch: Int, nonce: Data) -> Data {
        var header = Data("AKS1".utf8)
        header.append(1)
        header.append(type.rawValue)
        header.append(compression)
        header.append(0)
        let epoch32 = UInt32(truncatingIfNeeded: epoch)
        header.append(contentsOf: [UInt8(epoch32 >> 24 & 0xFF), UInt8(epoch32 >> 16 & 0xFF), UInt8(epoch32 >> 8 & 0xFF), UInt8(epoch32 & 0xFF)])
        header.append(nonce)
        return header
    }

    /// `payload` is what goes into the cipher: the JSON, or its raw
    /// DEFLATE when `compression` is 1. `path` is the file's path below
    /// `.aktar/sync/`.
    static func seal(key: Data, path: String, type: FileType, compression: UInt8, epoch: Int, nonce: Data, payload: Data) throws -> Data {
        precondition(nonce.count == 12)
        let header = header(type: type, compression: compression, epoch: epoch, nonce: nonce)
        let box = try AES.GCM.seal(payload, using: SymmetricKey(data: key), nonce: AES.GCM.Nonce(data: nonce), authenticating: header + Data(path.utf8))
        return header + box.ciphertext + box.tag
    }

    /// Seals JSON with a new random nonce; snapshots are compressed.
    static func seal(key: Data, path: String, type: FileType, epoch: Int, json: Data) throws -> Data {
        let compress = type == .snapshot
        let payload = compress ? try deflate(json) : json
        return try seal(key: key, path: path, type: type, compression: compress ? 1 : 0, epoch: epoch, nonce: randomBytes(12), payload: payload)
    }

    struct Opened: Equatable {
        var type: UInt8
        var epoch: Int
        var compression: UInt8
        /// The JSON (inflated).
        var plaintext: Data
    }

    /// Opens a sync file. `expectType` and `expectEpoch` come from its
    /// name; a mismatch is damage.
    static func open(key: Data, path: String, bytes: Data, expectType: FileType? = nil, expectEpoch: Int? = nil, maxInflated: Int = maxInflated) throws -> Opened {
        let bytes = Data(bytes)
        guard bytes.count >= headerLength + tagLength, bytes.prefix(4) == Data("AKS1".utf8) else { throw OpenError.notAktar }
        let version = bytes[4]
        guard version != 0 else { throw OpenError.notAktar }
        let compression = bytes[6]
        guard version <= 1, bytes[7] == 0, compression <= 1 else { throw OpenError.newer }
        let type = bytes[5]
        let epoch = Int(UInt32(bytes[8]) << 24 | UInt32(bytes[9]) << 16 | UInt32(bytes[10]) << 8 | UInt32(bytes[11]))
        if let expectType, type != expectType.rawValue { throw OpenError.damaged }
        if let expectEpoch, epoch != expectEpoch { throw OpenError.damaged }
        let header = bytes.prefix(headerLength)
        let nonce = bytes[12..<24]
        let ciphertext = bytes[headerLength..<(bytes.count - tagLength)]
        let tag = bytes.suffix(tagLength)
        let payload: Data
        do {
            let box = try AES.GCM.SealedBox(nonce: AES.GCM.Nonce(data: nonce), ciphertext: ciphertext, tag: tag)
            payload = try AES.GCM.open(box, using: SymmetricKey(data: key), authenticating: header + Data(path.utf8))
        } catch {
            throw OpenError.damaged
        }
        var plaintext = payload
        if compression == 1 {
            guard let inflated = inflate(payload, maxOutput: maxInflated) else { throw OpenError.damaged }
            plaintext = inflated
        }
        return Opened(type: type, epoch: epoch, compression: compression, plaintext: plaintext)
    }

    // MARK: - DEFLATE

    /// Raw DEFLATE (RFC 1951): the Compression framework's ZLIB is raw
    /// DEFLATE without a zlib or gzip header.
    static func deflate(_ data: Data) throws -> Data {
        guard let out = process(data, operation: COMPRESSION_STREAM_ENCODE, maxOutput: Int.max) else {
            throw OpenError.damaged
        }
        return out
    }

    /// Inflates raw DEFLATE, refusing (nil) anything that would come out
    /// larger than `maxOutput` (a zip bomb) or that isn't valid DEFLATE.
    static func inflate(_ data: Data, maxOutput: Int = maxInflated) -> Data? {
        process(data, operation: COMPRESSION_STREAM_DECODE, maxOutput: maxOutput)
    }

    private static func process(_ input: Data, operation: compression_stream_operation, maxOutput: Int) -> Data? {
        let bufferSize = 64 * 1024
        let destination = UnsafeMutablePointer<UInt8>.allocate(capacity: bufferSize)
        defer { destination.deallocate() }
        var stream = compression_stream(dst_ptr: destination, dst_size: bufferSize, src_ptr: destination, src_size: 0, state: nil)
        guard compression_stream_init(&stream, operation, COMPRESSION_ZLIB) == COMPRESSION_STATUS_OK else { return nil }
        defer { compression_stream_destroy(&stream) }
        var output = Data()
        let ok: Bool = input.withUnsafeBytes { (raw: UnsafeRawBufferPointer) -> Bool in
            let source = raw.bindMemory(to: UInt8.self)
            // An empty input still needs a valid pointer.
            var empty: UInt8 = 0
            stream.src_ptr = source.baseAddress.map { UnsafePointer($0) } ?? withUnsafePointer(to: &empty) { $0 }
            stream.src_size = source.count
            while true {
                stream.dst_ptr = destination
                stream.dst_size = bufferSize
                let status = compression_stream_process(&stream, Int32(COMPRESSION_STREAM_FINALIZE.rawValue))
                let produced = bufferSize - stream.dst_size
                if produced > 0 {
                    if output.count + produced > maxOutput { return false }
                    output.append(destination, count: produced)
                }
                switch status {
                case COMPRESSION_STATUS_OK:
                    // Decoding input that ends without a final block would
                    // spin here: no progress and nothing left to read.
                    if produced == 0, stream.src_size == 0 { return false }
                    continue
                case COMPRESSION_STATUS_END:
                    return true
                default:
                    return false
                }
            }
        }
        return ok ? output : nil
    }

    // MARK: - Helpers

    static func randomBytes(_ count: Int) -> Data {
        var bytes = [UInt8](repeating: 0, count: count)
        let status = SecRandomCopyBytes(kSecRandomDefault, count, &bytes)
        precondition(status == errSecSuccess, "SecRandomCopyBytes failed: \(status)")
        return Data(bytes)
    }

    static func base64URL(_ data: Data) -> String {
        DestinationTransfer.base64URLEncoded(data)
    }

    static func fromBase64URL(_ string: String) -> Data? {
        DestinationTransfer.base64URLDecoded(string)
    }
}

extension Data {
    init?(syncHex hex: String) {
        guard hex.count % 2 == 0 else { return nil }
        var bytes: [UInt8] = []
        bytes.reserveCapacity(hex.count / 2)
        var index = hex.startIndex
        while index < hex.endIndex {
            let next = hex.index(index, offsetBy: 2)
            guard let byte = UInt8(hex[index..<next], radix: 16) else { return nil }
            bytes.append(byte)
            index = next
        }
        self.init(bytes)
    }

    var syncHex: String { map { String(format: "%02x", $0) }.joined() }
}
