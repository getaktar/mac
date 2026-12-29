import Foundation
import zlib

/// Writes a ZIP straight to disk as the files arrive (Download as ZIP,
/// docs/library.md 3.3): method STORE (most uploads are already
/// compressed), UTF-8 names (general purpose bit 11), sizes and CRC in a
/// data descriptor after each file (bit 3), and ZIP64 when the archive or
/// a file passes 4 GB. Nothing is staged twice: each file's bytes go from
/// the download into the archive.
final class ZipStreamWriter {
    enum WriteError: LocalizedError {
        case entryOpen
        case noEntry
        case tooLarge
        case closed

        var errorDescription: String? {
            switch self {
            case .entryOpen, .noEntry, .closed: String(localized: "The ZIP couldn\u{2019}t be written.")
            case .tooLarge: String(localized: "A file grew past what the ZIP expected.")
            }
        }
    }

    /// Past this, sizes and offsets need ZIP64. Lowered by the tests, which
    /// can't write 4 GB.
    nonisolated(unsafe) static var zip64Threshold: UInt64 = 0xFFFF_FFFF

    private struct Entry {
        var name: Data
        var dosTime: UInt16
        var dosDate: UInt16
        var offset: UInt64
        var crc: UInt32 = 0
        var size: UInt64 = 0
        var zip64: Bool
        var mode: UInt16
    }

    private let handle: FileHandle
    private var offset: UInt64 = 0
    private var entries: [Entry] = []
    private var current: Entry?
    private var isClosed = false

    /// Sizes and CRC go into each file's header once they're known, instead
    /// of a descriptor after it. Tools that read an archive from front to
    /// back can't tell where a stored file ends without them.
    private let sizesInHeader: Bool
    private var flags: UInt16 { sizesInHeader ? 0x0800 : 0x0808 }

    /// Creates (or empties) the file at `url`.
    init(url: URL, sizesInHeader: Bool = false) throws {
        self.sizesInHeader = sizesInHeader
        FileManager.default.createFile(atPath: url.path, contents: nil)
        handle = try FileHandle(forWritingTo: url)
        try handle.truncate(atOffset: 0)
    }

    deinit {
        try? handle.close()
    }

    var bytesWritten: UInt64 { offset }

    /// Starts a file. `sizeHint` is its expected size (from history or the
    /// listing), which decides whether it needs ZIP64 up front; a file that
    /// turns out larger than 4 GB without it fails.
    func beginEntry(name: String, modified: Date = .now, sizeHint: UInt64, mode: UInt16 = 0o644) throws {
        guard !isClosed else { throw WriteError.closed }
        guard current == nil else { throw WriteError.entryOpen }
        let (time, date) = Self.dosDateTime(modified)
        let zip64 = sizeHint >= Self.zip64Threshold || offset >= Self.zip64Threshold
        let entry = Entry(name: Data(name.utf8), dosTime: time, dosDate: date, offset: offset, zip64: zip64, mode: mode)
        var header = Data()
        header.appendLE(UInt32(0x0403_4B50))
        header.appendLE(UInt16(zip64 ? 45 : 20)) // version needed
        header.appendLE(flags) // bit 3: data descriptor, bit 11: UTF-8
        header.appendLE(UInt16(0)) // STORE
        header.appendLE(time)
        header.appendLE(date)
        header.appendLE(UInt32(0)) // CRC: known at the end
        header.appendLE(UInt32(zip64 ? 0xFFFF_FFFF : 0))
        header.appendLE(UInt32(zip64 ? 0xFFFF_FFFF : 0))
        header.appendLE(UInt16(entry.name.count))
        header.appendLE(UInt16(zip64 ? 20 : 0))
        header.append(entry.name)
        if zip64 {
            header.appendLE(UInt16(0x0001))
            header.appendLE(UInt16(16))
            header.appendLE(UInt64(0))
            header.appendLE(UInt64(0))
        }
        try write(header)
        current = entry
    }

    func write(chunk: Data) throws {
        guard var entry = current else { throw WriteError.noEntry }
        guard !chunk.isEmpty else { return }
        entry.crc = chunk.withUnsafeBytes { buffer in
            UInt32(crc32(uLong(entry.crc), buffer.bindMemory(to: Bytef.self).baseAddress, uInt(buffer.count)))
        }
        entry.size += UInt64(chunk.count)
        if !entry.zip64, entry.size >= Self.zip64Threshold { throw WriteError.tooLarge }
        current = entry
        try write(chunk)
    }

    /// Ends the file with its data descriptor, or completes its header.
    func finishEntry() throws {
        guard let entry = current else { throw WriteError.noEntry }
        guard !sizesInHeader else {
            try completeHeader(entry)
            entries.append(entry)
            current = nil
            return
        }
        var descriptor = Data()
        descriptor.appendLE(UInt32(0x0807_4B50))
        descriptor.appendLE(entry.crc)
        if entry.zip64 {
            descriptor.appendLE(entry.size)
            descriptor.appendLE(entry.size)
        } else {
            descriptor.appendLE(UInt32(entry.size))
            descriptor.appendLE(UInt32(entry.size))
        }
        try write(descriptor)
        entries.append(entry)
        current = nil
    }

    private func completeHeader(_ entry: Entry) throws {
        var fields = Data()
        fields.appendLE(entry.crc)
        if !entry.zip64 {
            fields.appendLE(UInt32(entry.size))
            fields.appendLE(UInt32(entry.size))
        }
        try handle.seek(toOffset: entry.offset + 14)
        try handle.write(contentsOf: fields)
        if entry.zip64 {
            var sizes = Data()
            sizes.appendLE(entry.size)
            sizes.appendLE(entry.size)
            // After the header, the name and the extra field's own header.
            try handle.seek(toOffset: entry.offset + 30 + UInt64(entry.name.count) + 4)
            try handle.write(contentsOf: sizes)
        }
        try handle.seek(toOffset: offset)
    }

    /// Leaves the file being written out: the archive is cut back to where
    /// it started (a download that failed half way).
    func discardEntry() throws {
        guard let entry = current else { return }
        try handle.truncate(atOffset: entry.offset)
        try handle.seek(toOffset: entry.offset)
        offset = entry.offset
        current = nil
    }

    /// Writes the central directory and closes the file. Returns how many
    /// files are in it.
    @discardableResult
    func close() throws -> Int {
        guard !isClosed else { return entries.count }
        if current != nil { try discardEntry() }
        let directoryStart = offset
        for entry in entries {
            let needsSize = entry.size >= Self.zip64Threshold || entry.zip64
            let needsOffset = entry.offset >= Self.zip64Threshold
            var extra = Data()
            if needsSize || needsOffset {
                var fields = Data()
                if needsSize {
                    fields.appendLE(entry.size)
                    fields.appendLE(entry.size)
                }
                if needsOffset { fields.appendLE(entry.offset) }
                extra.appendLE(UInt16(0x0001))
                extra.appendLE(UInt16(fields.count))
                extra.append(fields)
            }
            var record = Data()
            record.appendLE(UInt32(0x0201_4B50))
            record.appendLE(UInt16(0x0314)) // made by: Unix, 2.0
            record.appendLE(UInt16(entry.zip64 || needsOffset ? 45 : 20))
            record.appendLE(flags)
            record.appendLE(UInt16(0))
            record.appendLE(entry.dosTime)
            record.appendLE(entry.dosDate)
            record.appendLE(entry.crc)
            record.appendLE(UInt32(needsSize ? 0xFFFF_FFFF : UInt32(entry.size)))
            record.appendLE(UInt32(needsSize ? 0xFFFF_FFFF : UInt32(entry.size)))
            record.appendLE(UInt16(entry.name.count))
            record.appendLE(UInt16(extra.count))
            record.appendLE(UInt16(0)) // comment
            record.appendLE(UInt16(0)) // disk
            record.appendLE(UInt16(0)) // internal attributes
            record.appendLE((UInt32(0o100000) | UInt32(entry.mode)) << 16) // a file, -rw-r--r-- for most
            record.appendLE(UInt32(needsOffset ? 0xFFFF_FFFF : UInt32(entry.offset)))
            record.append(entry.name)
            record.append(extra)
            try write(record)
        }
        let directorySize = offset - directoryStart
        let count = UInt64(entries.count)
        let needsZip64 = entries.contains { $0.zip64 } || count >= 0xFFFF
            || directoryStart >= Self.zip64Threshold || directorySize >= Self.zip64Threshold
        if needsZip64 {
            let zip64End = offset
            var record = Data()
            record.appendLE(UInt32(0x0606_4B50))
            record.appendLE(UInt64(44))
            record.appendLE(UInt16(0x0314))
            record.appendLE(UInt16(45))
            record.appendLE(UInt32(0))
            record.appendLE(UInt32(0))
            record.appendLE(count)
            record.appendLE(count)
            record.appendLE(directorySize)
            record.appendLE(directoryStart)
            record.appendLE(UInt32(0x0706_4B50))
            record.appendLE(UInt32(0))
            record.appendLE(zip64End)
            record.appendLE(UInt32(1))
            try write(record)
        }
        var end = Data()
        end.appendLE(UInt32(0x0605_4B50))
        end.appendLE(UInt16(0))
        end.appendLE(UInt16(0))
        end.appendLE(UInt16(needsZip64 ? 0xFFFF : UInt16(count)))
        end.appendLE(UInt16(needsZip64 ? 0xFFFF : UInt16(count)))
        end.appendLE(UInt32(needsZip64 ? 0xFFFF_FFFF : UInt32(directorySize)))
        end.appendLE(UInt32(needsZip64 ? 0xFFFF_FFFF : UInt32(directoryStart)))
        end.appendLE(UInt16(0))
        try write(end)
        try handle.synchronize()
        try handle.close()
        isClosed = true
        return entries.count
    }

    private func write(_ data: Data) throws {
        try handle.write(contentsOf: data)
        offset += UInt64(data.count)
    }

    /// MS-DOS time and date, local, two-second precision; 1980 at the
    /// earliest.
    static func dosDateTime(_ date: Date) -> (time: UInt16, date: UInt16) {
        let parts = Calendar.current.dateComponents([.year, .month, .day, .hour, .minute, .second], from: date)
        // Split into typed steps: Xcode 26.3's type checker gives up on the
        // one-line versions of these shifts and ors.
        let year: Int = max(1980, min(2107, parts.year ?? 1980))
        let hour: Int = parts.hour ?? 0
        let minute: Int = parts.minute ?? 0
        let second: Int = parts.second ?? 0
        let month: Int = parts.month ?? 1
        let dayOfMonth: Int = parts.day ?? 1
        let timeBits: Int = (hour << 11) | (minute << 5) | (second / 2)
        let dateBits: Int = ((year - 1980) << 9) | (month << 5) | dayOfMonth
        return (UInt16(timeBits), UInt16(dateBits))
    }
}

/// Names inside the archive: repeats get ` (2)`, ` (3)`, ... before the
/// extension, compared without case (as Finder would on extract).
struct ZipEntryNames {
    private var used: Set<String> = []

    mutating func unique(_ raw: String) -> String {
        let name = Self.sanitized(raw)
        if used.insert(name.lowercased()).inserted { return name }
        let ns = name as NSString
        let ext = ns.pathExtension
        let base = ext.isEmpty ? name : ns.deletingPathExtension
        var number = 2
        while true {
            let candidate = ext.isEmpty ? "\(base) (\(number))" : "\(base) (\(number)).\(ext)"
            if used.insert(candidate.lowercased()).inserted { return candidate }
            number += 1
        }
    }

    /// No leading slash, `..` or empty parts, so nothing lands outside the
    /// folder it's extracted to; backslashes become slashes.
    static func sanitized(_ raw: String) -> String {
        let parts = raw.replacingOccurrences(of: "\\", with: "/")
            .split(separator: "/", omittingEmptySubsequences: true)
            .filter { $0 != "." && $0 != ".." }
        let name = parts.joined(separator: "/")
        return name.isEmpty ? "file" : name
    }
}

private extension Data {
    mutating func appendLE<T: FixedWidthInteger>(_ value: T) {
        var little = value.littleEndian
        Swift.withUnsafeBytes(of: &little) { append(contentsOf: $0) }
    }
}
