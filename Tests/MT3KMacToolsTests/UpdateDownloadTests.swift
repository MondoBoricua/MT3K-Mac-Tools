import Foundation
import Testing
@testable import MT3KMacTools

private final class UpdateFixture: URLProtocol, @unchecked Sendable {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard let url = request.url else { return }
        let fields = url.lastPathComponent == "wait" ? [:] : ["Content-Length": url.lastPathComponent]
        guard let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: fields)
        else { return }
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        if url.lastPathComponent == "wait" {
            client?.urlProtocol(self, didLoad: Data(repeating: 1, count: 128 * 1024))
            return
        }
        client?.urlProtocol(self, didLoad: Data("abc".utf8))
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}

@Suite("Descarga y avisos de versión")
struct UpdateDownloadTests {
    @Test("URLSession valida Content-Length y recibe bytes reales sin salir a la red", arguments: [3, 200_000_001, 4])
    func responseLength(_ length: Int) async throws {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [UpdateFixture.self]
        let root = try UpdateInstaller.privateDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let file = root.appending(path: "response.zip")
        let asset = UpdateRelease.Asset(name: "MT3K-Mac-Tools-v2-arm64.zip",
                                        browser_download_url: "https://github.com/\(length)", size: nil)
        do {
            try await UpdateDownload.fetch(asset, to: file, configuration: config) { phase in
                #expect(phase == .downloading(received: 3, total: Int64(length)))
            }
            #expect(length == 3)
            #expect(try Data(contentsOf: file) == Data("abc".utf8))
        } catch let error as UpdateError {
            #expect(length != 3)
            #expect(error == (length == 4 ? .download : .size))
            if length > 4 {
                #expect(try Data(contentsOf: file).isEmpty)
            }
        }
    }

    @Test("Cancela tras el primer progreso aunque no haya Content-Length")
    func cancel() async throws {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [UpdateFixture.self]
        config.timeoutIntervalForRequest = 5
        let root = try UpdateInstaller.privateDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let asset = UpdateRelease.Asset(name: "MT3K-Mac-Tools-v2-arm64.zip",
                                        browser_download_url: "https://github.com/wait", size: nil)
        let (stream, signal) = AsyncStream<UpdatePhase>.makeStream()
        let task = Task {
            defer { signal.finish() }
            try await UpdateDownload.fetch(asset, to: root.appending(path: "file.zip"), configuration: config) {
                signal.yield($0)
            }
        }
        var iterator = stream.makeAsyncIterator()
        let first = await iterator.next()
        task.cancel()
        guard case let .downloading(received, nil) = first else {
            Issue.record("No se recibió progreso antes de cancelar")
            _ = try? await task.value
            return
        }
        #expect(received > 0)
        await #expect(throws: CancellationError.self) { try await task.value }
    }

    @Test("Solo se pide permiso si la versión es nueva, los avisos están activos y aún no se notificó")
    func notificationPolicy() {
        #expect(UpdateFeed.shouldNotify("1.3", current: "1.2", sent: ["1.2"], enabled: true))
        #expect(!UpdateFeed.shouldNotify("1.3", current: "1.2", sent: ["1.3", "1.4"], enabled: true))
        #expect(!UpdateFeed.shouldNotify("1.3", current: "1.3", sent: [], enabled: true))
        #expect(!UpdateFeed.shouldNotify("1.3", current: "1.2", sent: [], enabled: false))
    }
}
