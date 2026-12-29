import Foundation

/// The creation and modification times inside a QuickTime or MPEG-4 file
/// (`mvhd`, `tkhd`, `mdhd`). An export writes its own clock there, so the
/// same video cleaned twice made two different files: it was never found as
/// already uploaded, and an upload couldn't go on after a restart.
enum VideoTimes {
    /// Seconds since 1904, as the file keeps them.
    typealias Times = (created: UInt64, modified: UInt64)

    /// The movie's own times, nil when they can't be found.
    static func read(_ url: URL) -> Times? {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        var times: Times?
        try? walk(handle) { type, offset, wide in
            guard type == "mvhd", times == nil else { return }
            let width = wide ? 8 : 4
            let data = try read(handle, at: offset, count: width * 2)
            times = (number(data.prefix(width)), number(data.suffix(width)))
        }
        return times
    }

    /// Writes `times` over the ones of the movie, its tracks and their
    /// media. Nothing moves: they're replaced in place. False, and the file
    /// as it was, when its atoms can't be followed.
    @discardableResult
    static func write(_ times: Times, to url: URL) -> Bool {
        guard let handle = try? FileHandle(forUpdating: url) else { return false }
        defer { try? handle.close() }
        do {
            var places: [(offset: UInt64, wide: Bool)] = []
            try walk(handle) { _, offset, wide in places.append((offset, wide)) }
            guard !places.isEmpty else { return false }
            for place in places {
                try handle.seek(toOffset: place.offset)
                try handle.write(contentsOf: bytes(times.created, wide: place.wide) + bytes(times.modified, wide: place.wide))
            }
            return true
        } catch {
            return false
        }
    }

    private enum Malformed: Error { case atom }
    private static let containers: Set<String> = ["moov", "trak", "mdia"]
    private static let headers: Set<String> = ["mvhd", "tkhd", "mdhd"]

    /// Calls `found` with where the two times of each header start, and
    /// whether they take 8 bytes each instead of 4.
    private static func walk(_ handle: FileHandle, found: (String, UInt64, Bool) throws -> Void) throws {
        func atoms(from start: UInt64, to end: UInt64) throws {
            var offset = start
            while offset + 8 <= end {
                let head = try read(handle, at: offset, count: 8)
                var size = number(head.prefix(4))
                var headerSize: UInt64 = 8
                if size == 1 {
                    size = number(try read(handle, at: offset + 8, count: 8))
                    headerSize = 16
                } else if size == 0 {
                    size = end - offset
                }
                // A QuickTime container may end with four zero bytes.
                guard size >= headerSize, size <= end - offset else { throw Malformed.atom }
                let type = String(decoding: head.suffix(4), as: UTF8.self)
                if containers.contains(type) {
                    try atoms(from: offset + headerSize, to: offset + size)
                } else if headers.contains(type) {
                    let wide = try read(handle, at: offset + headerSize, count: 1).first == 1
                    guard size >= headerSize + 4 + (wide ? 16 : 8) else { throw Malformed.atom }
                    try found(type, offset + headerSize + 4, wide)
                }
                offset += size
            }
        }
        try atoms(from: 0, to: try handle.seekToEnd())
    }

    private static func read(_ handle: FileHandle, at offset: UInt64, count: Int) throws -> Data {
        try handle.seek(toOffset: offset)
        guard let data = try handle.read(upToCount: count), data.count == count else { throw Malformed.atom }
        return data
    }

    private static func number(_ data: Data) -> UInt64 {
        data.reduce(0) { $0 << 8 | UInt64($1) }
    }

    private static func bytes(_ value: UInt64, wide: Bool) -> Data {
        if wide { return withUnsafeBytes(of: value.bigEndian) { Data($0) } }
        return withUnsafeBytes(of: UInt32(truncatingIfNeeded: value).bigEndian) { Data($0) }
    }
}
