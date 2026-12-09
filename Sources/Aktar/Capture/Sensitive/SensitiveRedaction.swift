import CoreGraphics
import Foundation

/// "Blur and Upload" (docs/capture-editor.md, "Sensitive info"): pixelate
/// items over what was found, padded 4 px, in the capture's document, so
/// the editor's export hides them and the document keeps them.
enum SensitiveRedaction {
    static let padding: CGFloat = 4

    /// The pixelate block for a box: its height (a found line becomes one
    /// row of blocks, each about two characters wide, so nothing stays
    /// readable), at least the editor's 12 px.
    static func block(forHeight height: CGFloat) -> Double {
        max(Double(height), CaptureRenderer.pixelBlock)
    }

    /// `boxes` are in pixels of the image that was checked: the export
    /// (`exported` true, with the document's crop and backdrop) or the
    /// original. Boxes outside the image are dropped; parts outside are cut.
    static func addPixelation(over boxes: [CGRect], to document: inout CaptureDocument, exported: Bool) {
        let canvas = document.canvas
        for box in boxes {
            var rect = box
            if exported {
                // Export pixels to image pixels: past the backdrop's
                // margin, from the crop's corner.
                rect = rect.offsetBy(dx: CGFloat(-canvas.contentX) + canvas.content.minX, dy: CGFloat(-canvas.contentY) + canvas.content.minY)
            }
            rect = rect.insetBy(dx: -padding, dy: -padding).intersection(document.imageRect)
            guard !rect.isNull, rect.width >= 1, rect.height >= 1 else { continue }
            let rounded = CGRect(x: rect.minX.rounded(.down), y: rect.minY.rounded(.down),
                                 width: (rect.maxX.rounded(.up) - rect.minX.rounded(.down)),
                                 height: (rect.maxY.rounded(.up) - rect.minY.rounded(.down)))
            let item = CaptureItem(id: document.newItemID(for: .pixelate), kind: .pixelate, fields: [
                "x": CaptureDocument.number(rounded.minX),
                "y": CaptureDocument.number(rounded.minY),
                "width": CaptureDocument.number(rounded.width),
                "height": CaptureDocument.number(rounded.height),
                "block": CaptureDocument.number(block(forHeight: rounded.height)),
            ])
            document.items.append(item)
        }
    }

    /// A box from Vision (fractions, origin bottom left) in pixels of a
    /// `width` x `height` image, origin top left.
    static func pixelBox(_ normalized: CGRect, width: Int, height: Int) -> CGRect {
        CGRect(x: normalized.minX * CGFloat(width), y: (1 - normalized.maxY) * CGFloat(height),
               width: normalized.width * CGFloat(width), height: normalized.height * CGFloat(height))
    }
}
