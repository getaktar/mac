import Foundation
import Vision

/// Reading QR codes out of an image, for Read QR Code (`QRCodeReader`).
enum QRPayloads {
    /// What the codes in the image say, in reading order (top to bottom,
    /// then left to right), without repeats. Empty when there are none.
    static func payloads(in imageURL: URL) -> [String] {
        let request = VNDetectBarcodesRequest()
        request.symbologies = [.qr, .microQR]
        let handler = VNImageRequestHandler(url: imageURL, options: [:])
        guard (try? handler.perform([request])) != nil else { return [] }
        let found = (request.results ?? [])
            .sorted { a, b in
                // Vision's origin is the bottom left.
                abs(a.boundingBox.midY - b.boundingBox.midY) > 0.05
                    ? a.boundingBox.midY > b.boundingBox.midY
                    : a.boundingBox.minX < b.boundingBox.minX
            }
            .compactMap { $0.payloadStringValue?.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        var seen = Set<String>()
        return found.filter { seen.insert($0).inserted }
    }

    /// The payload as a web link Open Link may open: http and https only,
    /// so a code can't start another app through its URL scheme.
    static func webLink(_ payload: String) -> URL? {
        guard let url = URL(string: payload), let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https", url.host?.isEmpty == false else { return nil }
        return url
    }
}
