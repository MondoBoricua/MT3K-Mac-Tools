import Foundation

struct DiagnosisSample: Sendable {
    enum Category: String, CaseIterable, Sendable {
        case input = "entrada de texto"
        case analysis = "análisis de texto"
        case layout = "distribución de vistas"
        case drawing = "dibujo y animación"
        case network = "red"
        case disk = "disco y bases de datos"
        case web = "JavaScript y web"
        case own = "código propio de la app"

        private var symbols: [String] {
            switch self {
            case .input: ["UIKB", "RemoteTextInput", "NSTextInput"]
            case .analysis: ["CoreNLP", "libicucore", "AppleSpell"]
            case .layout: ["layoutSubviews", "NSLayout", "AutoLayout"]
            case .drawing: ["QuartzCore", "CA::", "CoreGraphics", "Metal"]
            case .network: ["CFNetwork", "(in Network)", "Network.framework"]
            case .disk: ["libsqlite3", "CoreData", "pread", "write"]
            case .web: ["JavaScriptCore", "WebCore"]
            case .own: []
            }
        }

        static func match(_ symbol: String) -> Self? {
            allCases.first { category in category.symbols.contains { symbol.contains($0) } }
        }
    }

    let total: Int
    let busy: Int
    let weights: [Category: Int]

    var summary: String {
        let percent = Int((100 * Double(busy) / Double(total)).rounded())
        let top = weights.sorted {
            $0.value == $1.value ? $0.key.rawValue < $1.key.rawValue : $0.value > $1.value
        }.prefix(3).map {
            "\($0.key.rawValue) (\(Int((100 * Double($0.value) / Double(total)).rounded())) %)"
        }
        let result = "Mientras la usabas, el hilo principal estuvo ocupado el \(percent) % del tiempo."
        return top.isEmpty ? result : result + " Lo que más pesó fue " + top.joined(separator: ", ") + "."
    }

    private struct Frame {
        let depth: Int
        let count: Int
        let runLoop: Bool
        let waiting: Bool
        let category: Category?

        init?(_ line: Substring, parent: Frame?) {
            guard let start = line.firstIndex(where: \.isNumber), line[..<start].contains("+"),
                  let end = line[start...].firstIndex(of: " "),
                  let n = Int(line[start..<end]), n > 0 else { return nil }
            let symbol = String(line[line.index(after: end)...])
            depth = line.distance(from: line.startIndex, to: start)
            count = n
            runLoop = parent?.runLoop == true || symbol.contains("RunLoop") || symbol.contains("EventLoop")
            waiting = runLoop && ["mach_msg2_trap", "__psynch_cvwait", "kevent"].contains {
                symbol.hasPrefix($0)
            }
            // Atribuir la pila a su primera operación reconocible, no a cada callee.
            category = parent?.category ?? Category.match(symbol)
        }
    }

    static func parse(_ text: String) -> Self? {
        var total = 0
        var leaves = 0
        var weights: [Category: Int] = [:]
        var stack: [Frame] = []
        var busy = 0

        func account(_ leaf: Frame) {
            leaves += leaf.count
            guard !leaf.waiting else { return }
            busy += leaf.count
            weights[leaf.category ?? .own, default: 0] += leaf.count
        }

        for line in text.split(whereSeparator: \.isNewline) {
            if line.contains(" Thread_") && !line.contains("+") {
                if total > 0 { break }
                if line.contains("Main Thread") || line.contains("com.apple.main-thread") {
                    total = line.split(separator: " ").first.flatMap { Int($0) } ?? 0
                }
                continue
            }
            guard total > 0 else { continue }
            if line.hasPrefix("Total number") || line.hasPrefix("Binary Images:") { break }
            let depth = line.prefix { !$0.isNumber }.count
            guard line.prefix(depth).contains("+") else { continue }
            if let last = stack.last, last.depth >= depth { account(last) }
            while let last = stack.last, last.depth >= depth { stack.removeLast() }
            guard let frame = Frame(line, parent: stack.last), frame.count <= total else { return nil }
            stack.append(frame)
        }
        if let last = stack.last { account(last) }
        guard total > 0, leaves == total else { return nil }
        return Self(total: total, busy: busy, weights: weights)
    }
}

enum DiagnosisProfiler {
    enum Failure: Error { case incomplete }

    static func measure(pid: Int32) async throws -> DiagnosisSample {
        guard pid > 0 else { throw Failure.incomplete }
        let manager = FileManager.default
        let folder = manager.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try manager.createDirectory(at: folder, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? manager.removeItem(at: folder) }
        let output = folder.appendingPathComponent("main.sample.txt")
        let sampler = Process()
        sampler.executableURL = URL(fileURLWithPath: "/usr/bin/sample")
        sampler.arguments = [String(pid), "10", "1", "-file", output.path]
        sampler.standardOutput = FileHandle.nullDevice
        sampler.standardError = FileHandle.nullDevice
        try Task.checkCancellation()
        try sampler.run()
        // Solo interrumpir nuestro lector al cancelar. Nunca enviar señales a la app observada.
        await withTaskCancellationHandler {
            await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                DispatchQueue.global(qos: .utility).async {
                    sampler.waitUntilExit()
                    continuation.resume()
                }
            }
        } onCancel: {
            if sampler.isRunning { sampler.interrupt() }
        }
        try Task.checkCancellation()
        guard sampler.terminationStatus == 0,
              let result = DiagnosisSample.parse(try String(contentsOf: output, encoding: .utf8)) else {
            throw Failure.incomplete
        }
        return result
    }
}
