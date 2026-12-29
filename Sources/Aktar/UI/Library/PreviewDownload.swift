import Foundation

/// The connection previews download through: nothing cached, in memory or
/// on disk.
enum PreviewDownload {
    static let session: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.urlCache = nil
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.timeoutIntervalForResource = 120
        return URLSession(configuration: configuration)
    }()

    /// The file `request` asks for, or nil when it's over `maxBytes`: the
    /// download stops as soon as that's known. It's kept in the pieces it
    /// arrives in: read one byte at a time, as `bytes(for:)` gives it, a
    /// file of 1 MB held up the main thread for seconds.
    static func data(for request: URLRequest, maxBytes: Int64, through session: URLSession = session) async throws -> Data? {
        let download = LimitedDownload(maxBytes: maxBytes)
        let task = session.dataTask(with: request)
        task.delegate = download
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                download.continuation = continuation
                task.resume()
            }
        } onCancel: {
            task.cancel()
        }
    }

    /// Follows a redirect only to the same host.
    class SameHostRedirects: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
        func urlSession(
            _ session: URLSession,
            task: URLSessionTask,
            willPerformHTTPRedirection response: HTTPURLResponse,
            newRequest request: URLRequest,
            completionHandler: @escaping @Sendable (URLRequest?) -> Void
        ) {
            let from = task.originalRequest?.url?.host?.lowercased()
            let to = request.url?.host?.lowercased()
            completionHandler(from != nil && from == to ? request : nil)
        }
    }

    /// Its session calls it on one queue, one call at a time.
    private final class LimitedDownload: SameHostRedirects, URLSessionDataDelegate, @unchecked Sendable {
        /// Set before the task starts.
        var continuation: CheckedContinuation<Data?, Error>?
        private let maxBytes: Int64
        private var data = Data()
        private var isTooLarge = false
        private var isRefused = false

        init(maxBytes: Int64) { self.maxBytes = maxBytes }

        func urlSession(
            _ session: URLSession,
            dataTask: URLSessionDataTask,
            didReceive response: URLResponse,
            completionHandler: @escaping @Sendable (URLSession.ResponseDisposition) -> Void
        ) {
            if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
                isRefused = true
            } else if response.expectedContentLength > maxBytes {
                isTooLarge = true
            } else {
                data.reserveCapacity(Int(max(0, response.expectedContentLength)))
            }
            completionHandler(isRefused || isTooLarge ? .cancel : .allow)
        }

        func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive chunk: Data) {
            guard !isTooLarge else { return }
            data.append(chunk)
            guard data.count > maxBytes else { return }
            isTooLarge = true
            data = Data()
            dataTask.cancel()
        }

        func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
            defer { continuation = nil }
            if isTooLarge {
                continuation?.resume(returning: nil)
            } else if isRefused {
                continuation?.resume(throwing: URLError(.badServerResponse))
            } else if let error {
                continuation?.resume(throwing: error)
            } else {
                continuation?.resume(returning: data)
            }
        }
    }
}
