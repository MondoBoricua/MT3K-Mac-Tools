import AppKit
import Observation
import UniformTypeIdentifiers

private struct DiagnosisReading: Sendable {
    let time: ContinuousClock.Instant
    let ticks: StatsParsers.CPUTicks?
    let rows: MetricReading<[DiagnosisProcess]>
    let swap: MetricReading<DiagnosisSwap>
    let occupied: MetricReading<Double>
    let disk: MetricReading<SystemMetricsCollector.DiskSnapshot>
    let pressure: MetricReading<Int>
    let thermal: MetricReading<Int>

    @MainActor static func capture() async -> Self {
        let collector = SystemMetricsCollector.shared
        let ticks = collector.readCPUTicks()
        let time = ContinuousClock.now
        let pressure = SystemInfo.pressureReading
        let thermal = SystemInfo.thermalReading
        let rows = await collector.processRows(maxAge: 0)
        let vm = Task.isCancelled ? "" : await collector.vmStat(maxAge: 0)
        let swap = await collector.swap(maxAge: 0)
        let disk = Task.isCancelled ? MetricReading<SystemMetricsCollector.DiskSnapshot>(nil, "Cancelado")
            : await collector.disk(maxAge: 0)
        return Self(time: time, ticks: ticks, rows: rows,
                    swap: MetricReading(DiagnosisSwap.parse(vm), "Faltan contadores de swap"),
                    occupied: MetricReading(swap.value?.used, swap.reason ?? "Swap"),
                    disk: disk,
                    pressure: pressure, thermal: MetricReading(thermal.value?.state, thermal.reason ?? "Estado térmico"))
    }

    func interval(_ id: Int, from base: Self, root: DiagnosisProcess.ID?) -> DiagnosisInterval {
        let seconds = base.time.duration(to: time).secondsValue
        let delta = base.swap.value.flatMap { swap.value?.delta(from: $0) }
        let cpu = base.ticks.flatMap { first in
            ticks.flatMap { StatsParsers.cpuUsage(fromTicks: $0, previous: first) }
        }
        var gaps = [pressure.reason, thermal.reason, rows.reason, occupied.reason, disk.reason,
                    swap.reason, base.rows.reason].compactMap { $0 }
        if cpu == nil { gaps.append("Falta el delta de CPU") }
        if delta == nil { gaps.append("Contadores de swap incompletos o reiniciados") }
        if !(1...3).contains(seconds) { gaps.append("Intervalo fuera de tiempo") }
        let processes = usage(from: base, root: root, elapsed: seconds)
        if processes?.isEmpty != false { gaps.append("Proceso no observado") }
        return DiagnosisInterval(id: id, elapsed: seconds, cpu: cpu.map { $0.user + $0.sys },
                                 pressure: pressure.value, swap: delta, occupied: occupied.value,
                                 thermal: thermal.value, disk: disk.value?.usedPercent, processes: processes,
                                 freeGiB: disk.value?.free, missing: gaps)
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
            value.threads = DiagnosisProcess.threads(value.id.pid)
            return value
        }
    }
}

private extension Duration {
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
    private var task: Task<Void, Never>?
    private var started = ContinuousClock.now
    private(set) var marks: [Double] = []
    private(set) var progress = 0
    private(set) var sampling = false
    private(set) var result: DiagnosisRules?
    private(set) var previous: DiagnosisWindow?
    private(set) var error: String?
    var running: Bool { task != nil }

    func takeAutostart() -> DiagnosisAutostart? {
        guard !Self.didAutostart,
              let request = DiagnosisAutostart(ProcessInfo.processInfo.environment["MT3K_DIAGNOSIS_AUTOSTART"])
        else { return nil }
        Self.didAutostart = true
        return request
    }

    func mark() {
        let offset = started.duration(to: .now).secondsValue
        if running && !sampling && offset <= 30 { marks.append(offset) }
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
        error = nil
        task = Task {
            defer { if !Task.isCancelled { task = nil } }
            do {
                let report = try await measure(target)
                try Task.checkCancellation()
                previous = comparing ? result?.window : nil
                result = report
            } catch is CancellationError {
                return
            } catch is ConnectionCheck.Failure {
                if !Task.isCancelled { self.error = "Destino privado o sin resolución pública. Comprueba la dirección." }
            } catch {
                if !Task.isCancelled { self.error = "La app ya no está disponible. Actualiza la lista y vuelve a elegirla." }
            }
        }
    }

    private func isSameApp(_ target: DiagnosisTarget) -> Bool {
        guard let pid = target.pid, let app = NSRunningApplication(processIdentifier: pid),
              !app.isTerminated, let launch = target.launch else { return false }
        return app.launchDate == launch
    }

    private func measure(_ target: DiagnosisTarget) async throws -> DiagnosisRules {
        async let network = ConnectionCheck.run(target.url)
        var last = await DiagnosisReading.capture()
        let root = last.rows.value?.first { $0.id.pid == target.pid }?.id
        if target.mode == .app && (root == nil || !isSameApp(target)) { throw DiagnosisProfiler.Failure.incomplete }
        var points: [DiagnosisInterval] = []
        for index in 1...15 {
            try await Task.sleep(until: started.advanced(by: .seconds(index * 2)), clock: .continuous)
            try Task.checkCancellation()
            // No recuperar en ráfaga las tomas perdidas si la Mac se durmió.
            if started.duration(to: .now).secondsValue > Double(index * 2 + 1) {
                points.append(DiagnosisInterval(id: index, elapsed: 0, cpu: nil, pressure: nil, swap: nil,
                                                occupied: nil, thermal: nil, disk: nil, processes: nil,
                                                missing: ["Toma fuera de tiempo"]))
                continue
            }
            let reading = await DiagnosisReading.capture()
            try Task.checkCancellation()
            points.append(reading.interval(index, from: last, root: root))
            last = reading
            progress = index
        }
        let connection = try await network
        try Task.checkCancellation()
        let window = DiagnosisWindow(target: target, intervals: points, marks: marks, network: connection,
                                     ramGiB: SystemInfo.physicalMemoryGB, lastResidents: last.residents(root: root))
        return await Task.detached(priority: .utility) { DiagnosisRules(window) }.value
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
