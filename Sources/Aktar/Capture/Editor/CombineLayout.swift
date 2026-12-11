import CoreGraphics
import Foundation

/// Combine and Split's geometry (docs/checks-and-extras.md, part 4), pure
/// so it's tested as it is; the same as the desktop app's
/// `captures/combine.rs`.
enum CombineLayout {
    static let minImages = 2
    static let maxImages = 20
    /// The combined canvas's longest side; past it every image is scaled
    /// down by the same factor.
    static let maxSide = 16_384
    /// Split's most rows and columns.
    static let maxParts = 10
    static let maxGap = 400

    enum Arrangement: String, CaseIterable, Sendable {
        case horizontal, vertical, grid
    }

    /// Top / center / bottom side by side; left / center / right stacked;
    /// both ways in each cell of a grid.
    enum Align: String, CaseIterable, Sendable {
        case start, center, end
    }

    struct Options: Equatable, Sendable {
        var arrangement: Arrangement = .horizontal
        var gap = 0
        /// `#RRGGBB`.
        var background = "#FFFFFF"
        var align: Align = .center
    }

    struct Placement: Equatable, Sendable {
        var width: Int
        var height: Int
        /// Per image, in the order given.
        var frames: [CGRect]
    }

    /// The grid's columns: as square as it gets, wider than tall.
    static func gridColumns(_ count: Int) -> Int {
        max(Int(Double(count).squareRoot().rounded(.up)), 1)
    }

    private static func offset(_ free: Int, _ align: Align) -> Int {
        switch align {
        case .start: 0
        case .center: free / 2
        case .end: free
        }
    }

    /// The gap is between the images and around them. Rows of a grid are
    /// as tall as their tallest image, columns as wide as their widest.
    static func layout(_ sizes: [(width: Int, height: Int)], options: Options) -> Placement {
        let gap = min(max(options.gap, 0), maxGap)
        let count = sizes.count
        let columns: Int = switch options.arrangement {
        case .horizontal: max(count, 1)
        case .vertical: 1
        case .grid: gridColumns(count)
        }
        let rows = max((count + columns - 1) / columns, 1)
        var columnWidths = Array(repeating: 0, count: columns)
        var rowHeights = Array(repeating: 0, count: rows)
        for (index, size) in sizes.enumerated() {
            columnWidths[index % columns] = max(columnWidths[index % columns], size.width)
            rowHeights[index / columns] = max(rowHeights[index / columns], size.height)
        }
        let width = columnWidths.reduce(0, +) + gap * (columns + 1)
        let height = rowHeights.reduce(0, +) + gap * (rows + 1)
        let (xAlign, yAlign): (Align, Align) = switch options.arrangement {
        case .horizontal: (.start, options.align)
        case .vertical: (options.align, .start)
        case .grid: (options.align, options.align)
        }
        var frames: [CGRect] = []
        for (index, size) in sizes.enumerated() {
            let row = index / columns, column = index % columns
            let cellX = gap * (column + 1) + columnWidths[..<column].reduce(0, +)
            let cellY = gap * (row + 1) + rowHeights[..<row].reduce(0, +)
            let x = cellX + offset(columnWidths[column] - size.width, xAlign)
            let y = cellY + offset(rowHeights[row] - size.height, yAlign)
            frames.append(CGRect(x: x, y: y, width: size.width, height: size.height))
        }
        return Placement(width: width, height: height, frames: frames)
    }

    /// The factor every image is scaled by so the canvas stays within
    /// `maxSide` (1 when it does already).
    static func fitScale(_ sizes: [(width: Int, height: Int)], options: Options) -> Double {
        let placement = layout(sizes, options: options)
        let longest = max(placement.width, placement.height)
        return longest <= maxSide ? 1 : Double(maxSide) / Double(longest)
    }

    // MARK: - Split

    /// The parts the inner guide lines make in an image `width` x
    /// `height`, rows first: lines on an edge, outside or repeated are
    /// dropped, at most 9 each way (10 x 10 parts). Named
    /// "<name> <row>-<column>.png".
    static func parts(width: Int, height: Int, xs: [Int], ys: [Int], name: String) -> [(rect: CGRect, filename: String)] {
        func edges(_ lines: [Int], _ size: Int) -> [Int] {
            [0] + Array(Set(lines.filter { $0 > 0 && $0 < size }).sorted().prefix(maxParts - 1)) + [size]
        }
        let columns = edges(xs, width), rows = edges(ys, height)
        var result: [(CGRect, String)] = []
        for row in 0..<(rows.count - 1) {
            for column in 0..<(columns.count - 1) {
                let rect = CGRect(x: columns[column], y: rows[row], width: columns[column + 1] - columns[column], height: rows[row + 1] - rows[row])
                result.append((rect, "\(name) \(row + 1)-\(column + 1).png"))
            }
        }
        return result
    }
}
