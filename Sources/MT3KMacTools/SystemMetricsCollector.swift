import Foundation
import Darwin

/// Una captura por métrica, compartida entre el menú y el panel Stats.
@MainActor
final class SystemMetricsCollector {
    static let shared = SystemMetricsCollector()

    struct CPUSnapshot: Sendable {
        let user: Double
        let sys: Double
        let idle: Double
    }
    struct RAMSnapshot: Sendable {
        let used: Double
        let total: Double
        let app: Double
        let wired: Double
        let compressed: Double
        let free: Double
    }
    struct SwapSnapshot: Sendable {
        let used: Double
        let total: Double
    }
    struct DiskSnapshot: Sendable {
        let free: Double
        let total: Double
        let usedPercent: Double
    }
    struct LoadSnapshot: Sendable {
        let l1: Double
        let l5: Double
        let l15: Double
    }

    struct ProcessSnapshot: Sendable {
        let finishedAt: ContinuousClock.Instant
        let ticks: StatsParsers.CPUTicks?
        let rows: MetricReading<[DiagnosisProcess]>
    }

    actor MetricCache<Value: Sendable> {
        private var cached: (value: Value, capturedAt: ContinuousClock.Instant)?
        private var inFlight: Task<Value, Never>?

        func value(maxAge: TimeInterval, capture: @escaping @Sendable () async -> Value) async -> Value {
            // Una captura de diagnóstico no consume ni reemplaza otra ya iniciada.
            guard maxAge > 0 else { return await capture() }
            if let cached, cached.capturedAt.duration(to: .now) < .seconds(maxAge) {
                return cached.value
            }
            if let inFlight { return await inFlight.value }
            let task = Task {
                let value = await capture()
                cached = (value, .now)
                inFlight = nil
                return value
            }
            inFlight = task
            return await task.value
        }
    }

    private let cpuCache = MetricCache<MetricReading<CPUSnapshot>>()
    private let ramCache = MetricCache<MetricReading<RAMSnapshot>>()
    private let diskCache = MetricCache<MetricReading<DiskSnapshot>>()
    private let gpuCache = MetricCache<GPUUsageReading?>()
    private let swapCache = MetricCache<MetricReading<SwapSnapshot>>()
    private let loadCache = MetricCache<MetricReading<LoadSnapshot>>()
    private let processCache = MetricCache<ProcessSnapshot>()
    private let vmCache = MetricCache<String>()
    private let cyclesCache = MetricCache<MetricReading<Int>>()
    private var previousTicks: StatsParsers.CPUTicks?

    func cpu(maxAge: TimeInterval) async -> MetricReading<CPUSnapshot> {
        await cpuCache.value(maxAge: maxAge) { await self.captureCPU() }
    }

    func ram(maxAge: TimeInterval) async -> MetricReading<RAMSnapshot> {
        await ramCache.value(maxAge: maxAge) {
            let total = SystemInfo.physicalMemoryGB
            let text = await self.vmStat(maxAge: maxAge)
            guard let memory = StatsParsers.measuredMemory(text) else {
                return MetricReading(nil, "vm_stat incompleto")
            }
            return MetricReading(RAMSnapshot(used: memory.usedGB, total: total, app: memory.appGB,
                               wired: memory.wiredGB, compressed: memory.compressedGB,
                               free: max(0, total - memory.usedGB)), "RAM")
        }
    }

    nonisolated func disk(maxAge: TimeInterval) async -> MetricReading<DiskSnapshot> {
        await diskCache.value(maxAge: maxAge) {
            let path = FileManager.default.fileExists(atPath: "/System/Volumes/Data") ? "/System/Volumes/Data" : "/"
            let out = await self.run("/bin/df", ["-k", path])
            guard let disk = StatsParsers.disk(fromDF: out) else {
                return MetricReading(nil, "df sin datos válidos")
            }
            return MetricReading(DiskSnapshot(free: disk.freeGB, total: disk.totalGB, usedPercent: disk.usedPercent), "Disco")
        }
    }

    func gpu(maxAge: TimeInterval) async -> GPUUsageReading? {
        await gpuCache.value(maxAge: maxAge) { await GPUUsageReader.read() }
    }

    func swap(maxAge: TimeInterval) async -> MetricReading<SwapSnapshot> {
        await swapCache.value(maxAge: maxAge) {
            MetricReading(SystemInfo.swapUsage.map { SwapSnapshot(used: $0.usedGB, total: $0.totalGB) }, "vm.swapusage falló")
        }
    }

    func load(maxAge: TimeInterval) async -> MetricReading<LoadSnapshot> {
        await loadCache.value(maxAge: maxAge) {
            MetricReading(SystemInfo.loadAverages.map { LoadSnapshot(l1: $0.l1, l5: $0.l5, l15: $0.l15) }, "getloadavg falló")
        }
    }

    nonisolated func vmStat(maxAge: TimeInterval) async -> String {
        await vmCache.value(maxAge: maxAge) { await self.run("/usr/bin/vm_stat", []) }
    }

    nonisolated func processRows(maxAge: TimeInterval) async -> ProcessSnapshot {
        await processCache.value(maxAge: maxAge) {
            let columns = "pid=,ppid=,lstart=,time=,rss=,%cpu=,comm="
            let text = try? await runShell(executable: "/bin/ps", args: ["-A", "-o", columns], extraEnv: ["LC_ALL": "C"])
            // Sellar el fin de ps y los ticks juntos, antes de parsear o esperar otros lectores.
            let finishedAt = ContinuousClock.now
            let ticks = self.readCPUTicks()
            let rows = await Task.detached(priority: .utility) { DiagnosisProcess.parse(text ?? "") }.value
            return ProcessSnapshot(finishedAt: finishedAt, ticks: ticks,
                                   rows: MetricReading(rows.isEmpty ? nil : rows, "ps sin filas válidas"))
        }
    }

    func processes(limit: Int, maxAge: TimeInterval) async -> StatsParsers.ProcessTable {
        guard let rows = await processRows(maxAge: maxAge).rows.value else {
            return StatsParsers.ProcessTable(count: -1, topCPU: [], topRAM: [])
        }
        return StatsParsers.processTable(rows: rows.map {
            (String($0.id.pid), $0.name, $0.recentCPU, Double($0.rss) * 1024)
        }, limit: limit)
    }

    func batteryCycles(maxAge: TimeInterval) async -> Int {
        let reading = await cyclesCache.value(maxAge: maxAge) {
            let raw = await self.run("/usr/sbin/ioreg", ["-rn", "AppleSmartBattery"])
            return MetricReading(StatsParsers.measuredCycles(raw), "Sin CycleCount")
        }
        return reading.value ?? -1
    }

    func uptime() async -> String {
        guard let boot = SystemInfo.bootTime else { return "Sin lectura" }
        return StatsParsers.formatUptime(Date().timeIntervalSince(boot))
    }

    nonisolated func readCPUTicks() -> StatsParsers.CPUTicks? {
        var info = host_cpu_load_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<host_cpu_load_info_data_t>.size / MemoryLayout<integer_t>.size)
        let host = mach_host_self()
        defer { mach_port_deallocate(mach_task_self_, host) }
        let result = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                host_statistics(host, HOST_CPU_LOAD_INFO, $0, &count)
            }
        }
        guard result == KERN_SUCCESS else { return nil }
        return (info.cpu_ticks.0, info.cpu_ticks.1, info.cpu_ticks.2, info.cpu_ticks.3)
    }

    private func captureCPU() async -> MetricReading<CPUSnapshot> {
        if let ticks = readCPUTicks() {
            let previous: StatsParsers.CPUTicks
            let current: StatsParsers.CPUTicks
            if let previousTicks {
                previous = previousTicks
                current = ticks
            } else {
                previous = ticks
                try? await Task.sleep(for: .milliseconds(250))
                guard let next = readCPUTicks() else { return await fallbackCPU() }
                current = next
            }
            previousTicks = current
            let result = StatsParsers.cpuUsage(fromTicks: current, previous: previous)
            return MetricReading(result.map { CPUSnapshot(user: $0.user, sys: $0.sys, idle: $0.idle) },
                                 "Sin variación de ticks")
        }
        return await fallbackCPU()
    }

    private func fallbackCPU() async -> MetricReading<CPUSnapshot> {
        previousTicks = nil
        let out = await run("/usr/bin/top", ["-l", "1", "-n", "0"])
        let cpu = StatsParsers.cpuUsage(fromTop: out)
        return MetricReading(cpu.map { CPUSnapshot(user: $0.user, sys: $0.sys, idle: $0.idle) },
                             "Mach y top sin lectura")
    }

    private nonisolated func run(_ executable: String, _ args: [String]) async -> String {
        (try? await runShell(executable: executable, args: args, extraEnv: ["LC_ALL": "C"]))?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    }
}
