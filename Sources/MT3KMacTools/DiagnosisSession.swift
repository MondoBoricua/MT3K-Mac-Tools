import AppKit
import Observation
import UniformTypeIdentifiers

struct DiagnosisReading: Sendable {
    let startedAt: ContinuousClock.Instant
    let snapshot: SystemMetricsCollector.ProcessSnapshot
    var time: ContinuousClock.Instant { snapshot.finishedAt }
    var rows: MetricReading<[DiagnosisProcess]> { snapshot.rows }
    let swap: MetricReading<DiagnosisSwap>
    let occupied: MetricReading<Double>
    let disk: MetricReading<SystemMetricsCollector.DiskSnapshot>
    let pressure: MetricReading<Int>
    let thermal: MetricReading<Int>

    let load: Double?
    var threads: [DiagnosisProcess.ID: Int] = [:]

    static func capture(using collector: SystemMetricsCollector) async -> Self {
        let startedAt = ContinuousClock.now
        let load = SystemInfo.loadAverages?.l1
        let pressure = SystemInfo.pressureReading
        let thermal = SystemInfo.thermalReading
        let occupied = SystemInfo.swapUsage?.usedGB
        async let snapshot = collector.processRows(maxAge: 0)
        async let vm = collector.vmStat(maxAge: 0)
        async let disk = collector.disk(maxAge: 0)
        return await Self(startedAt: startedAt, snapshot: snapshot,
                          swap: MetricReading(DiagnosisSwap.parse(vm), "Faltan contadores de swap"),
                          occupied: MetricReading(occupied, "vm.swapusage falló"), disk: disk,
                          pressure: pressure, thermal: MetricReading(thermal.value?.state, "Estado térmico"),
                          load: load)
    }

    func interval(_ id: Int, from base: Self, root: DiagnosisProcess.ID?) -> DiagnosisInterval {
        let seconds = base.time.duration(to: time).secondsValue
        let delta = base.swap.value.flatMap { swap.value?.delta(from: $0) }
        let cpu = base.snapshot.ticks.flatMap { first in
            snapshot.ticks.flatMap { StatsParsers.cpuUsage(fromTicks: $0, previous: first) }
        }
        var gaps = [pressure.reason, thermal.reason, rows.reason, occupied.reason, disk.reason,
                    swap.reason, base.rows.reason].compactMap { $0 }
        if cpu == nil { gaps.append("Falta el delta de CPU") }
        if delta == nil { gaps.append("Contadores de swap incompletos o reiniciados") }
        if !DiagnosisCadence.validDuration(seconds) { gaps.append("Intervalo fuera de tiempo") }
        let processes = usage(from: base, root: root, elapsed: seconds)
        if processes?.isEmpty != false { gaps.append("Proceso no observado") }
        return DiagnosisInterval(id: id, elapsed: seconds, cpu: cpu.map { $0.user + $0.sys }, systemCPU: cpu?.sys,
                                 pressure: pressure.value, swap: delta, occupied: occupied.value,
                                 thermal: thermal.value, disk: disk.value?.usedPercent, processes: processes,
                                 freeGiB: disk.value?.free, load: load, processCount: rows.value?.count,
                                 turnover: root == nil ? DiagnosisTurnover(from: base.rows.value, to: rows.value) : nil,
                                 missing: gaps)
    }

    func residents(root: DiagnosisProcess.ID?) -> [DiagnosisResident] {
        guard let rows = rows.value else { return [] }
        let members = root.map { DiagnosisProcess.family(rows, root: $0) }
        return rows.compactMap { row in
            guard members?.contains(row.id) != false else { return nil }
            return DiagnosisResident(id: row.id, name: row.name, rss: row.rss)
        }
    }

    private func usage(from base: Self, root: DiagnosisProcess.ID?, elapsed: Double) -> [DiagnosisProcess.Usage]? {
        guard let before = base.rows.value, let now = rows.value else { return nil }
        let all = DiagnosisProcess.usage(from: before, to: now, elapsed: elapsed)
        guard let root else { return all }
        let members = DiagnosisProcess.family(now, root: root)
        guard all.contains(where: { $0.id == root }) else { return nil }
        return all.filter { members.contains($0.id) }.map {
            var value = $0
            value.threads = threads[value.id]
            return value
        }
    }
}

enum DiagnosisCadence {
    static let step = 2.0
    static let limit = 75.0
    static let intervals = 15

    static func validDuration(_ elapsed: Double) -> Bool { (1...12).contains(elapsed) }

    static func next(after last: Double, now: Double, count: Int, psFinished: Double? = nil) -> Double? {
        // Evitar ráfagas y pares de ps separados por menos del intervalo mínimo.
        let next = max(last + step, now + 0.5, (psFinished ?? last) + 1)
        return count < intervals && next < limit ? next : nil
    }
}

private extension DiagnosisReading {
    // El productor sigue midiendo aunque la interfaz aún no pueda consumir las lecturas.
    static func stream(using collector: SystemMetricsCollector, start: ContinuousClock.Instant,
                       pid: Int32?) -> AsyncStream<Self> {
        AsyncStream { continuation in
            let deadline = start.advanced(by: .seconds(DiagnosisCadence.limit))
            let timer = Task.detached {
                try await Task.sleep(until: deadline, clock: .continuous)
                continuation.finish()
            }
            let producer = Task.detached(priority: .userInitiated) {
                defer { continuation.finish() }
                var index = 0
                while !Task.isCancelled && ContinuousClock.now < deadline {
                    var reading = await capture(using: collector)
                    guard !Task.isCancelled, ContinuousClock.now <= deadline else { return }
                    if let pid { reading.collectThreads(pid) }
                    continuation.yield(reading)
                    guard let offset = DiagnosisCadence.next(
                        after: start.duration(to: reading.startedAt).secondsValue,
                        now: start.duration(to: .now).secondsValue, count: index,
                        psFinished: start.duration(to: reading.time).secondsValue
                    ) else { return }
                    index += 1
                    try await Task.sleep(until: start.advanced(by: .seconds(offset)), clock: .continuous)
                }
            }
            continuation.onTermination = { _ in
                timer.cancel()
                producer.cancel()
            }
        }
    }

    mutating func collectThreads(_ pid: Int32) {
        guard let rows = rows.value, let root = rows.first(where: { $0.id.pid == pid })?.id else { return }
        for id in DiagnosisProcess.family(rows, root: root) {
            threads[id] = DiagnosisProcess.threads(id.pid)
        }
    }
}

extension Duration {
    var secondsValue: Double {
        Double(components.seconds) + Double(components.attoseconds) / 1e18
    }
}

enum DiagnosisAutostart: Equatable, Sendable {
    case system
    case app(String, sample: Bool)
    case internet

    init?(_ raw: String?) {
        switch raw {
        case "1", "system": self = .system
        case "internet": self = .internet
        default:
            guard let parts = raw?.split(separator: ":", omittingEmptySubsequences: false),
                  parts.count == 2, ["app", "sample"].contains(parts[0]), !parts[1].isEmpty,
                  parts[1].split(separator: ".", omittingEmptySubsequences: false).allSatisfy({ label in
                      !label.isEmpty && label.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-") }
                  }) else { return nil }
            self = .app(String(parts[1]), sample: parts[0] == "sample")
        }
    }
}

@MainActor @Observable
final class DiagnosisSession {
    private static var didAutostart = false
    private(set) var pendingApp: DiagnosisAppRequest?

    private var task: Task<Void, Never>?
    private var started = ContinuousClock.now
    private(set) var marks: [Double] = []
    private(set) var progress = 0
    private(set) var measuredSeconds = 0
    private(set) var sampling = false
    private(set) var result: DiagnosisRules?
    private(set) var previous: DiagnosisWindow?
    private(set) var error: String?
    var running: Bool { task != nil }

    func queueApp(_ request: DiagnosisAppRequest) {
        pendingApp = request
    }

    func startQueuedApp(in apps: [DiagnosisApp]?) -> Int32? {
        guard let pendingApp else { return nil }
        switch pendingApp.resolve(in: apps) {
        case .pending:
            return nil
        case .error(let message):
            self.pendingApp = nil
            error = message
            return nil
        case .start(let target, let sample):
            self.pendingApp = nil
            if sample { profile(target) } else { start(target) }
            return target.pid
        }
    }

    func takeAutostart() -> DiagnosisAutostart? {
        guard !Self.didAutostart,
              let request = DiagnosisAutostart(ProcessInfo.processInfo.environment["MT3K_DIAGNOSIS_AUTOSTART"])
        else { return nil }
        Self.didAutostart = true
        return request
    }

    func mark() {
        let offset = started.duration(to: .now).secondsValue
        if running && !sampling && offset <= DiagnosisCadence.limit { marks.append(offset) }
    }

    func cancel() {
        task?.cancel()
        task = nil
        sampling = false
    }

    func clear() {
        guard !running else { return }
        result = nil
        previous = nil
        error = nil
    }

    func start(_ target: DiagnosisTarget, comparing: Bool = false) {
        guard !running else { return }
        started = .now
        marks = []
        progress = 0
        measuredSeconds = 0
        error = nil
        guard target.mode != .app || isSameApp(target) else {
            error = "La app ya no está disponible. Actualiza la lista y vuelve a elegirla."
            return
        }
        let stream = DiagnosisReading.stream(using: .shared, start: started, pid: target.pid)
        task = Task {
            defer { if !Task.isCancelled { task = nil } }
            do {
                let report = try await measure(target, stream: stream)
                try Task.checkCancellation()
                previous = comparing ? result?.window : nil
                result = report
            } catch is CancellationError {
                return
            } catch let failure as ConnectionCheck.Failure {
                if !Task.isCancelled { self.error = failure.message }
            } catch {
                if !Task.isCancelled { self.error = "La app ya no está disponible. Actualiza la lista y vuelve a elegirla." }
            }
        }
    }

    private func isSameApp(_ target: DiagnosisTarget) -> Bool {
        guard let pid = target.pid, let app = NSRunningApplication(processIdentifier: pid),
              !app.isTerminated, let launch = target.launch else { return false }
        return app.launchDate == launch || DiagnosisApp.startTime(pid: pid) == launch
    }

    private func measure(_ target: DiagnosisTarget, stream: AsyncStream<DiagnosisReading>) async throws -> DiagnosisRules {
        async let network = ConnectionCheck.run(target.url)
        var readings: [DiagnosisReading] = []
        for await reading in stream {
            try Task.checkCancellation()
            readings.append(reading)
            progress = readings.count - 1
            measuredSeconds = Int(started.duration(to: reading.time).secondsValue)
        }
        try Task.checkCancellation()
        let connection = try await network
        let root = readings.first?.rows.value?.first { $0.id.pid == target.pid }?.id
        if target.mode == .app && (root == nil || !isSameApp(target)) { throw DiagnosisProfiler.Failure.incomplete }
        let marks = marks
        let start = started
        return await Task.detached(priority: .userInitiated) {
            let points = zip(readings, readings.dropFirst()).enumerated().map { index, pair in
                pair.1.interval(index + 1, from: pair.0, root: root)
            }
            let delay = readings.first.map { start.duration(to: $0.time).secondsValue } ?? 0
            let window = DiagnosisWindow(target: target, intervals: points, marks: marks,
                                         network: connection, ramGiB: SystemInfo.physicalMemoryGB,
                                         lastResidents: readings.last?.residents(root: root),
                                         cores: ProcessInfo.processInfo.processorCount, initialDelay: delay)
            return DiagnosisRules(window)
        }.value
    }

    func profile(_ target: DiagnosisTarget) {
        guard !running, target.mode == .app, let pid = target.pid, isSameApp(target) else {
            error = "Vuelve a seleccionar una app abierta."
            return
        }
        error = nil
        sampling = true
        task = Task {
            defer {
                if !Task.isCancelled {
                    task = nil
                    sampling = false
                }
            }
            do {
                let reading = try await DiagnosisProfiler.measure(pid: pid)
                try Task.checkCancellation()
                guard isSameApp(target) else { throw DiagnosisProfiler.Failure.incomplete }
                let name = NSRunningApplication(processIdentifier: pid)?.localizedName
                let prior = result?.window
                let window = prior.flatMap { $0.target == target ? $0 : nil }
                    ?? DiagnosisWindow(target: target, intervals: [], marks: [])
                let report = await Task.detached(priority: .utility) {
                    DiagnosisRules(window, deep: reading, appName: name)
                }.value
                try Task.checkCancellation()
                result = report
            } catch {
                if !Task.isCancelled {
                    self.error = "No se pudo leer el hilo principal. Puede que la app se cerrara o macOS denegara el acceso."
                }
            }
        }
    }

    func export() {
        guard let result else { return }
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "Diagnóstico.md"
        panel.allowedContentTypes = [UTType(filenameExtension: "md") ?? .plainText]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            try result.markdown(previous: previous).write(to: url, atomically: true, encoding: .utf8)
        } catch {
            self.error = "No se pudo guardar el resumen. Elige otra carpeta."
        }
    }
}
