import Foundation
import Darwin

struct ConnectionCheck: Sendable {
    static let presets = ["apple.com", "cloudflare.com", "web.whatsapp.com", "telegram.org"]

    struct Timing: Sendable {
        var dns: Double?
        var connect: Double?
        var tls: Double?
        var firstByte: Double?
        var failed = false

        init(_ metric: URLSessionTaskTransactionMetrics? = nil, failed: Bool = false) {
            self.failed = failed
            guard let metric else { return }
            dns = Self.ms(metric.domainLookupStartDate, metric.domainLookupEndDate)
            connect = Self.ms(metric.connectStartDate, metric.secureConnectionStartDate ?? metric.connectEndDate)
            tls = Self.ms(metric.secureConnectionStartDate, metric.secureConnectionEndDate)
            firstByte = Self.ms(metric.requestStartDate, metric.responseStartDate)
        }

        private static func ms(_ start: Date?, _ end: Date?) -> Double? {
            guard let start, let end, end >= start else { return nil }
            return end.timeIntervalSince(start) * 1000
        }
    }

    let interface: String?
    let timings: [Timing]
    var rejectedPeer = false
    var errors: Int { timings.filter(\.failed).count }
    var tunnel: Bool { interface?.hasPrefix("utun") == true }

    func statistics(_ key: KeyPath<Timing, Double?>) -> (median: Double, maximum: Double, count: Int)? {
        let values = timings.compactMap { $0[keyPath: key] }.sorted()
        guard let last = values.last else { return nil }
        let median = (values[(values.count - 1) / 2] + values[values.count / 2]) / 2
        return (median, last, values.count)
    }

    func summary(_ key: KeyPath<Timing, Double?>) -> String {
        guard let stats = statistics(key) else { return "Sin lectura" }
        return String(format: "%.1f / %.1f ms · %d", stats.median, stats.maximum, stats.count)
    }

    static func route(_ text: String) -> String? {
        for line in text.split(whereSeparator: \.isNewline) {
            let fields = line.split(whereSeparator: \.isWhitespace)
            if fields.count == 2, fields[0] == "interface:" { return String(fields[1]) }
        }
        return nil
    }

    static func destination(_ input: String) -> URL? {
        guard !input.contains("\\"),
              let parts = URLComponents(string: input),
              parts.scheme?.lowercased() == "https", parts.user == nil, parts.password == nil,
              parts.fragment == nil, parts.port == nil || parts.port == 443,
              let url = parts.url, let host = url.host?.lowercased(),
              !host.contains("%"), !host.hasSuffix(".") else { return nil }
        let literal = host.trimmingCharacters(in: CharacterSet(charactersIn: "[]"))
        if literal.contains(":") { return publicIP(literal) ? url : nil }
        var v4 = in_addr()
        if inet_aton(literal, &v4) == 1 {
            return publicIP(literal) ? url : nil
        }
        let labels = host.split(separator: ".", omittingEmptySubsequences: false)
        guard labels.count > 1, host.count <= 253,
              let suffix = labels.last, suffix.contains(where: \.isLetter),
              !["localhost", "local", "internal", "lan", "home", "corp", "arpa", "test", "invalid", "onion"].contains(String(suffix)),
              labels.allSatisfy({ label in
                  (1...63).contains(label.count) && label.first != "-" && label.last != "-"
                      && label.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-") }
              }) else { return nil }
        return url
    }

    static func publicIP(_ address: String) -> Bool {
        var v4 = in_addr()
        if inet_pton(AF_INET, address, &v4) == 1 {
            let n = UInt32(bigEndian: v4.s_addr)
            let a = n >> 24
            let b = (n >> 16) & 255
            let c = (n >> 8) & 255
            if [0, 10, 127].contains(a) || a >= 224 { return false }
            if a == 100 && (64...127).contains(b) { return false }
            if a == 169 && b == 254 || a == 172 && (16...31).contains(b) { return false }
            if a == 192 && (b == 168 || b == 0 || (b == 88 && c == 99)) { return false }
            if a == 198 && (b == 18 || b == 19 || (b == 51 && c == 100)) { return false }
            return !(a == 203 && b == 0 && c == 113)
        }
        var v6 = in6_addr()
        guard inet_pton(AF_INET6, address, &v6) == 1 else { return false }
        let bytes = withUnsafeBytes(of: v6) { Array($0) }
        guard bytes[0] & 0xe0 == 0x20 else { return false }
        if bytes[0] == 0x20 && bytes[1] == 0x02 { return false }
        return !bytes.starts(with: [0x20, 0x01, 0x0d, 0xb8]) && !bytes.starts(with: [0x20, 0x01, 0, 0])
    }

    // Rechazar también respuestas mixtas y destinos que resuelvan a la red local.
    private static func requirePublicResolution(_ url: URL) async throws {
        guard let host = url.host?.trimmingCharacters(in: CharacterSet(charactersIn: "[]")) else { throw Failure.privateDestination }
        try await Task.detached(priority: .utility) {
            var list: UnsafeMutablePointer<addrinfo>?
            guard getaddrinfo(host, nil, nil, &list) == 0, let first = list else { throw Failure.unresolved }
            defer { freeaddrinfo(first) }
            var node = list
            while let info = node?.pointee {
                var buffer = [CChar](repeating: 0, count: Int(NI_MAXHOST))
                guard getnameinfo(info.ai_addr, info.ai_addrlen, &buffer, socklen_t(buffer.count),
                                  nil, 0, NI_NUMERICHOST) == 0,
                      publicIP(String(decoding: buffer.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self))
                else { throw Failure.privateDestination }
                node = info.ai_next
            }
        }.value
    }

    enum Failure: Error {
        case privateDestination
        case unresolved

        var message: String {
            switch self {
            case .privateDestination: "Destino no público. Elige otra dirección HTTPS."
            case .unresolved: "No se pudo resolver el destino. Revisa la conexión y la dirección."
            }
        }
    }

    // La dirección se conoce después de la petición. Puede corresponder a un proxy.
    static func rejectsPeer(_ remote: String?, failed: Bool) -> Bool {
        // Sin par, un fallo cuenta como intento. Una respuesta exitosa exige verificarlo.
        guard let remote else { return !failed }
        return !publicIP(remote.trimmingCharacters(in: CharacterSet(charactersIn: "[]")))
    }

    static let unverifiedMessage = "No pude verificar el destino. La consulta se detuvo."

    static func run(_ url: URL?) async throws -> Self? {
        guard let url else { return nil }
        guard destination(url.absoluteString) == url else { throw Failure.privateDestination }
        let raw = try? await runShell(executable: "/sbin/route", args: ["-n", "get", "default"])
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpCookieStorage = nil
        configuration.urlCredentialStorage = nil
        configuration.urlCache = nil
        configuration.timeoutIntervalForResource = 4
        let session = URLSession(configuration: configuration)
        defer { session.invalidateAndCancel() }
        var timings: [Timing] = []
        var request = URLRequest(url: url)
        request.httpMethod = "HEAD"
        for index in 0..<5 {
            if index > 0 { try await Task.sleep(for: .seconds(1)) }
            try Task.checkCancellation()
            try await requirePublicResolution(url)
            try Task.checkCancellation()
            let delegate = RequestMetrics()
            let failed: Bool
            do {
                let (_, response) = try await withTaskCancellationHandler {
                    try await session.data(for: request, delegate: delegate)
                } onCancel: {
                    session.invalidateAndCancel()
                }
                let code = (response as? HTTPURLResponse)?.statusCode ?? 0
                failed = !(200..<400).contains(code)
            } catch {
                failed = true
            }
            try Task.checkCancellation()
            let metric = delegate.metric
            if rejectsPeer(metric?.remoteAddress, failed: failed) {
                timings.append(Timing(failed: true))
                return Self(interface: raw.flatMap(route), timings: timings, rejectedPeer: true)
            }
            timings.append(Timing(metric, failed: failed))
        }
        return Self(interface: raw.flatMap(route), timings: timings)
    }
}

private final class RequestMetrics: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    private let lock = NSLock()
    private var result: URLSessionTaskTransactionMetrics?
    var metric: URLSessionTaskTransactionMetrics? { lock.withLock { result } }

    func urlSession(_ session: URLSession, task: URLSessionTask, didFinishCollecting metrics: URLSessionTaskMetrics) {
        lock.withLock { result = metrics.transactionMetrics.last }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}
