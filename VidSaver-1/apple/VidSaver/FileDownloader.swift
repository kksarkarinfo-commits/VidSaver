//
//  VidSaver
//  Copyright © 2026 KKsarkar. All rights reserved.
//

import Foundation

/// Downloads one file with progress (0...1, or nil when the size is unknown).
final class FileDownloader: NSObject, URLSessionDownloadDelegate {

    private var continuation: CheckedContinuation<URL, Error>?
    private var destination: URL!
    private var onProgress: ((Double?) -> Void)?
    private var task: URLSessionDownloadTask?

    static func download(_ url: String, headers: [String: String], to dest: URL,
                         progress: @escaping (Double?) -> Void) async throws -> URL {
        try await FileDownloader().run(url, headers: headers, to: dest, progress: progress)
    }

    private func run(_ url: String, headers: [String: String], to dest: URL,
                     progress: @escaping (Double?) -> Void) async throws -> URL {
        guard let u = URL(string: url) else { throw VSError("Bad video link") }
        destination = dest
        onProgress = progress
        var req = URLRequest(url: u)
        req.timeoutInterval = 60
        req.setValue(headers["User-Agent"] ?? HTTPClient.mobileUA, forHTTPHeaderField: "User-Agent")
        headers.forEach { req.setValue($0.value, forHTTPHeaderField: $0.key) }
        let session = URLSession(configuration: .default, delegate: self, delegateQueue: nil)
        defer { session.finishTasksAndInvalidate() }
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (cont: CheckedContinuation<URL, Error>) in
                self.continuation = cont
                let t = session.downloadTask(with: req)
                self.task = t
                t.resume()
            }
        } onCancel: { [weak self] in
            self?.task?.cancel()
        }
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didWriteData bytesWritten: Int64,
                    totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64) {
        let p: Double? = totalBytesExpectedToWrite > 0 ? Double(totalBytesWritten) / Double(totalBytesExpectedToWrite) : nil
        onProgress?(p)
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
        let status = (downloadTask.response as? HTTPURLResponse)?.statusCode ?? 200
        guard (200..<300).contains(status) else {
            finish(.failure(VSError("Video server answered HTTP \(status)")))
            return
        }
        do {
            try? FileManager.default.removeItem(at: destination)
            try FileManager.default.moveItem(at: location, to: destination)
            finish(.success(destination))
        } catch {
            finish(.failure(error))
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        if let error = error { finish(.failure(error)) }
    }

    private func finish(_ result: Result<URL, Error>) {
        guard let c = continuation else { return }
        continuation = nil
        c.resume(with: result)
    }
}
