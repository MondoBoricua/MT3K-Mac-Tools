import Foundation

/// Una instancia por transferencia. Solo la cola serial de delegados de URLSession
/// accede a los contadores, el error y el archivo una vez iniciada la tarea.
final class UpdateDownload: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    private let file: FileHandle
    private let progress: @Sendable (UpdatePhase) -> Void
    private let completion: AsyncThrowingStream<Void, Error>.Continuation
    private var received: Int64 = 0
    private var expected: Int64?
    private var failure: UpdateError?

    private init(file: FileHandle, progress: @escaping @Sendable (UpdatePhase) -> Void,
                 completion: AsyncThrowingStream<Void, Error>.Continuation) {
        self.file = file
        self.progress = progress
        self.completion = completion
    }

    static func fetch(_ asset: UpdateRelease.Asset, to url: URL,
                      configuration config: URLSessionConfiguration = .ephemeral,
                      progress: @escaping @Sendable (UpdatePhase) -> Void) async throws {
        try Task.checkCancellation()
        guard let source = asset.downloadURL else { throw UpdateError.host }
        if let size = asset.size { try UpdatePolicy.checkSize(size) }
        guard FileManager.default.createFile(atPath: url.path, contents: nil) else { throw UpdateError.disk }
        let (stream, completion) = AsyncThrowingStream<Void, Error>.makeStream()
        let delegate = try UpdateDownload(file: FileHandle(forWritingTo: url), progress: progress,
                                          completion: completion)
        config.urlCredentialStorage = nil
        config.httpCookieStorage = nil
        config.timeoutIntervalForResource = 600
        let session = URLSession(configuration: config, delegate: delegate, delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        var request = URLRequest(url: source)
        request.setValue("identity", forHTTPHeaderField: "Accept-Encoding")
        session.dataTask(with: request).resume()
        var iterator = stream.makeAsyncIterator()
        _ = try await iterator.next()
        try Task.checkCancellation()
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
        guard UpdatePolicy.allows(request.url) else {
            failure = .host
            completionHandler(nil)
            task.cancel()
            return
        }
        completionHandler(request)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
                    completionHandler: @escaping @Sendable (URLSession.ResponseDisposition) -> Void) {
        guard failure == nil, UpdatePolicy.allows(response.url),
              let http = response as? HTTPURLResponse, http.statusCode == 200 else {
            failure = failure ?? .download
            completionHandler(.cancel)
            return
        }
        if let length = http.value(forHTTPHeaderField: "Content-Length") {
            guard let bytes = Int64(length), (try? UpdatePolicy.checkSize(bytes)) != nil else {
                failure = .size
                completionHandler(.cancel)
                return
            }
            expected = bytes
        }
        completionHandler(.allow)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        guard failure == nil else { return }
        do {
            let next = received + Int64(data.count)
            try UpdatePolicy.checkSize(next)
            if let expected, next > expected { throw UpdateError.download }
            try file.write(contentsOf: data)
            if received == 0 || received / 262_144 != next / 262_144 || next == expected {
                progress(.downloading(received: next, total: expected))
            }
            received = next
        } catch {
            failure = error as? UpdateError ?? .disk
            dataTask.cancel()
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        do {
            try file.close()
        } catch {
            failure = failure ?? .disk
        }
        if error != nil || received == 0 || (expected != nil && received != expected) {
            failure = failure ?? .download
        }
        completion.finish(throwing: failure)
    }
}
