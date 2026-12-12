// Menu bar — MenuBarBridge: polling y captura de métricas para popovers y medidores.
import SwiftUI
import AppKit
import Combine

@MainActor
final class MenuBarBridge: ObservableObject {
    @Published var ollamaUp: Bool = false
    @Published var ollamaModels: Int = 0
    @Published var caffeinatePID: Int32?
    @Published var caffeinateMode: String = ""
    @Published var ramUsedGB: Double = 0
    @Published var ramTotalGB: Double = 0
    @Published var ramAppGB: Double = 0
    @Published var ramWiredGB: Double = 0
    @Published var ramCompressedGB: Double = 0
    @Published var ramFreeGB: Double = 0
    @Published var swapUsedGB: Double = 0
    @Published var swapTotalGB: Double = 0
    @Published var diskFreeGB: Double = 0
    @Published var diskTotalGB: Double = 0
    @Published var diskUsedPercent: Double = 0
    @Published var cpuTotal: Double = 0
    @Published var cpuUser: Double = 0
    @Published var cpuSys: Double = 0
    @Published var cpuIdle: Double = 100
    @Published var loadAvg1: Double = 0
    @Published var loadAvg5: Double = 0
    @Published var loadAvg15: Double = 0
    @Published var uptime: String = ""
    @Published var processCount: Int = 0
    @Published var batteryCycles: Int = 0
    @Published var brewOutdatedCount: Int = 0
    /// El último chequeo de `brew outdated` falló (o el JSON vino truncado):
    /// NO equivale a "0 actualizaciones"; el conteo anterior se conserva.
    @Published var brewOutdatedFailed: Bool = false
    /// Fecha del último chequeo EXITOSO (nil = todavía no se verificó nada).
    /// Publicada para que el popover pueda decir "hace N min" del último dato.
    @Published private(set) var brewOutdatedCheckedAt: Date?
    @Published var gpuUsagePercent: Double = .nan
    @Published var gpuRendererPercent: Double = .nan
    @Published var gpuTilerPercent: Double = .nan
    @Published var gpuMemoryGB: Double = 0
    @Published var topCPU: [ProcessSample] = []
    @Published var topRAM: [ProcessSample] = []
    @Published var cpuHistory: [Double] = []
    @Published var ramHistory: [Double] = []
    @Published var diskHistory: [Double] = []
    @Published var lastUpdate: Date = .distantPast

    // Temperatura nativa (IOHID en Apple Silicon)
    @Published var cpuTempC: Double = .nan
    @Published var gpuTempC: Double = .nan
    @Published var cpuTempMax: Double = .nan

    private var refreshInFlight = false
    private var fullPollingActive = false
    private var initialFullRefreshPending = false
    private var compactInterval: TimeInterval = 15
    private var pollTimer: Timer?
    private var pollInterval: TimeInterval = 60
    private var pollMode: PollMode = .full
    private let maxHistorySamples = 48
    private var brewCheckTask: Task<Void, Never>?
    private let brewOutdatedTTL: TimeInterval = BrewUpdatesDisplay.defaultTTL
    private var brewCheckInvalidated = false
    private var brewObserver: AnyCancellable?

    init() {
        brewObserver = NotificationCenter.default.publisher(for: .mt3kBrewStateChanged)
            .sink { [weak self] _ in
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    self.brewOutdatedCheckedAt = nil
                    self.brewCheckInvalidated = true
                    self.scheduleBrewOutdatedCheck()
                }
            }
    }

    func startPolling(interval: TimeInterval = 60) {
        startPolling(interval: interval, mode: .full)
    }

    func startCompactPolling(interval: TimeInterval = 15) {
        compactInterval = interval
        guard !fullPollingActive else { return }
        startPolling(interval: interval, mode: .compact)
    }

    func refreshCaffeineStatus() {
        caffeinatePID = MT3KCaffeinate.activePID()
        caffeinateMode = MT3KCaffeinate.mode
    }

    private func startPolling(interval: TimeInterval, mode: PollMode) {
        if mode == .full {
            fullPollingActive = true
        } else {
            guard !activeCompactMetrics.isEmpty else { return }
            if pollTimer != nil, pollMode == .compact, pollInterval == interval { return }
        }
        pollInterval = interval
        pollMode = mode
        Task {
            guard pollTimer != nil, pollMode == mode else { return }
            if mode == .full, refreshInFlight {
                initialFullRefreshPending = true
            } else {
                await refresh(mode: mode)
            }
        }
        pollTimer?.invalidate()
        pollTimer = Timer.scheduledTimer(withTimeInterval: interval, repeats: true) { [weak self] _ in
            Task { @MainActor in
                guard let self, self.pollTimer != nil, self.pollMode == mode else { return }
                await self.refresh(mode: mode)
            }
        }
    }

    func stopFullPolling() {
        fullPollingActive = false
        initialFullRefreshPending = false
        pollTimer?.invalidate()
        pollTimer = nil
        if !activeCompactMetrics.isEmpty {
            startPolling(interval: compactInterval, mode: .compact)
        }
    }

    func stopCompactPollingIfUnused() {
        guard !fullPollingActive, activeCompactMetrics.isEmpty else { return }
        pollTimer?.invalidate()
        pollTimer = nil
    }

    private func finishRefresh() {
        refreshInFlight = false
        if initialFullRefreshPending, fullPollingActive {
            initialFullRefreshPending = false
            Task {
                guard fullPollingActive else { return }
                await refresh(mode: .full)
            }
        }
    }

    func refresh(mode: PollMode = .full) async {
        guard !refreshInFlight else { return }
        refreshInFlight = true
        defer { finishRefresh() }
        if mode == .compact {
            await refreshCompactMetrics()
            return
        }

        // Ollama — un solo GET a /api/tags resuelve "¿está arriba?" y el conteo de modelos
        let ollama = await fetchOllamaStatus()
        ollamaUp = ollama.up
        ollamaModels = ollama.models

        // Temperatura nativa Apple Silicon (IOHID)
        if let reading = MacTemperature.shared.read() {
            cpuTempC = reading.cpuPerformanceC
            gpuTempC = reading.gpuC
            cpuTempMax = reading.cpuMaxC
        } else {
            cpuTempC = .nan
            gpuTempC = .nan
            cpuTempMax = .nan
        }

        caffeinatePID = MT3KCaffeinate.activePID()
        caffeinateMode = MT3KCaffeinate.mode

        let ram = await SystemMetricsCollector.shared.ram(maxAge: pollInterval)
        ramUsedGB = ram.used
        ramTotalGB = ram.total
        ramAppGB = ram.app
        ramWiredGB = ram.wired
        ramCompressedGB = ram.compressed
        ramFreeGB = ram.free
        let swap = await SystemMetricsCollector.shared.swap(maxAge: pollInterval)
        swapUsedGB = swap.used
        swapTotalGB = swap.total
        let disk = await SystemMetricsCollector.shared.disk(maxAge: pollInterval)
        diskFreeGB = disk.free
        diskTotalGB = disk.total
        diskUsedPercent = disk.usedPercent
        let cpu = await SystemMetricsCollector.shared.cpu(maxAge: pollInterval)
        cpuUser = cpu.user
        cpuSys = cpu.sys
        cpuIdle = cpu.idle
        cpuTotal = min(100, cpu.user + cpu.sys)
        let load = await SystemMetricsCollector.shared.load(maxAge: pollInterval)
        loadAvg1 = load.l1
        loadAvg5 = load.l5
        loadAvg15 = load.l15
        uptime = await SystemMetricsCollector.shared.uptime()
        let processes = await SystemMetricsCollector.shared.processes(limit: 7, maxAge: pollInterval)
        processCount = processes.count
        batteryCycles = await SystemMetricsCollector.shared.batteryCycles(maxAge: pollInterval)
        scheduleBrewOutdatedCheck()
        topCPU = processes.topCPU
        topRAM = processes.topRAM
        if let gpu = await SystemMetricsCollector.shared.gpu(maxAge: pollInterval) {
            gpuUsagePercent = gpu.devicePercent
            gpuRendererPercent = gpu.rendererPercent
            gpuTilerPercent = gpu.tilerPercent
            gpuMemoryGB = gpu.memoryGB
        } else {
            gpuUsagePercent = .nan
            gpuRendererPercent = .nan
            gpuTilerPercent = .nan
            gpuMemoryGB = 0
        }

        appendHistory(cpuTotal, to: &cpuHistory)
        appendHistory(ramTotalGB > 0 ? (ramUsedGB / ramTotalGB) * 100 : .nan, to: &ramHistory)
        appendHistory(diskUsedPercent, to: &diskHistory)
        lastUpdate = Date()
    }

    private func refreshCompactMetrics(metrics: Set<CompactMenuMetric>? = nil) async {
        let active = metrics ?? activeCompactMetrics
        refreshCaffeineStatus()

        if active.isEmpty {
            if pollMode == .compact {
                pollTimer?.invalidate()
                pollTimer = nil
                pollInterval = 60
            }
            return
        }

        if active.contains(.cpu) {
            if let reading = MacTemperature.shared.read() {
                cpuTempC = reading.cpuPerformanceC
                gpuTempC = reading.gpuC
                cpuTempMax = reading.cpuMaxC
            } else {
                cpuTempC = .nan
                gpuTempC = .nan
                cpuTempMax = .nan
            }
            let cpu = await SystemMetricsCollector.shared.cpu(maxAge: pollInterval)
            cpuUser = cpu.user
            cpuSys = cpu.sys
            cpuIdle = cpu.idle
            cpuTotal = min(100, cpu.user + cpu.sys)
            appendHistory(cpuTotal, to: &cpuHistory)
        }

        if active.contains(.ram) {
            let ram = await SystemMetricsCollector.shared.ram(maxAge: pollInterval)
            ramUsedGB = ram.used
            ramTotalGB = ram.total
            ramAppGB = ram.app
            ramWiredGB = ram.wired
            ramCompressedGB = ram.compressed
            ramFreeGB = ram.free
            appendHistory(ramTotalGB > 0 ? (ramUsedGB / ramTotalGB) * 100 : .nan, to: &ramHistory)
        }

        if active.contains(.disk) {
            let disk = await SystemMetricsCollector.shared.disk(maxAge: pollInterval)
            diskFreeGB = disk.free
            diskTotalGB = disk.total
            diskUsedPercent = disk.usedPercent
            appendHistory(diskUsedPercent, to: &diskHistory)
        }

        if active.contains(.gpu) {
            if let gpu = await SystemMetricsCollector.shared.gpu(maxAge: pollInterval) {
                gpuUsagePercent = gpu.devicePercent
                gpuRendererPercent = gpu.rendererPercent
                gpuTilerPercent = gpu.tilerPercent
                gpuMemoryGB = gpu.memoryGB
            } else {
                gpuUsagePercent = .nan
                gpuRendererPercent = .nan
                gpuTilerPercent = .nan
                gpuMemoryGB = 0
            }
        }

        lastUpdate = Date()
    }

    func refreshMetric(_ metric: CompactMenuMetric) async {
        guard !refreshInFlight else { return }
        refreshInFlight = true
        defer { finishRefresh() }
        await refreshCompactMetrics(metrics: [metric])
        if metric == .ram {
            let swap = await SystemMetricsCollector.shared.swap(maxAge: pollInterval)
            swapUsedGB = swap.used
            swapTotalGB = swap.total
        }
        if metric == .cpu {
            let load = await SystemMetricsCollector.shared.load(maxAge: pollInterval)
            loadAvg1 = load.l1
            loadAvg5 = load.l5
            loadAvg15 = load.l15
            uptime = await SystemMetricsCollector.shared.uptime()
        }
        if metric != .gpu {
            let processes = await SystemMetricsCollector.shared.processes(limit: 7, maxAge: pollInterval)
            if metric == .cpu { topCPU = processes.topCPU }
            else { topRAM = processes.topRAM }
        }
    }

    func toggleCaffeine() async {
        if MT3KCaffeinate.activePID() != nil {
            _ = MT3KCaffeinate.stop()
        } else {
            _ = try? MT3KCaffeinate.start(
                args: ["-d", "-i", "-m", "-s", "-u"],
                mode: "Caffeine agresivo · pantalla despierta"
            )
        }
        await refresh()
    }

    private func fetchOllamaStatus() async -> (up: Bool, models: Int) {
        guard let url = URL(string: "http://localhost:11434/api/tags") else { return (false, 0) }
        var request = URLRequest(url: url)
        request.timeoutInterval = 2
        do {
            let (data, response) = try await URLSession.shared.data(for: request)
            guard (response as? HTTPURLResponse)?.statusCode == 200 else { return (false, 0) }
            struct R: Decodable { struct M: Decodable {}; let models: [M] }
            let count = (try? JSONDecoder().decode(R.self, from: data).models.count) ?? 0
            return (true, count)
        } catch {
            return (false, 0)
        }
    }

    enum PollMode { case compact, full }

    private var activeCompactMetrics: Set<CompactMenuMetric> {
        var active = Set<CompactMenuMetric>()
        let defaults = UserDefaults.standard
        if defaults.bool(forKey: "menuMetricDiskEnabled") { active.insert(.disk) }
        if defaults.bool(forKey: "menuMetricCPUEnabled") { active.insert(.cpu) }
        if defaults.bool(forKey: "menuMetricGPUEnabled") { active.insert(.gpu) }
        if defaults.bool(forKey: "menuMetricRAMEnabled") { active.insert(.ram) }
        return active
    }

    // brew outdated tarda segundos — corre aparte del refresh para que el
    // popover abra al instante y el badge aparezca cuando termine.
    private func scheduleBrewOutdatedCheck(force: Bool = false) {
        guard brewCheckTask == nil else { return }
        // El TTL sólo difiere re-chequeos tras un ÉXITO (checkedAt se arma sólo
        // con éxito): tras un fallo checkedAt queda nil y esto no corta nada.
        if !force, let checkedAt = brewOutdatedCheckedAt,
           Date().timeIntervalSince(checkedAt) < brewOutdatedTTL { return }
        brewCheckInvalidated = false
        brewCheckTask = Task { [weak self] in
            guard let self else { return }
            defer {
                self.brewCheckTask = nil
                if self.brewCheckInvalidated { self.scheduleBrewOutdatedCheck() }
            }
            let brew = "/opt/homebrew/bin/brew"
            guard FileManager.default.isExecutableFile(atPath: brew) else {
                // Sin ejecutable no hay "0 actualizaciones": se marca el fallo y
                // el próximo ciclo reintenta (el TTL no aplica: nunca hubo éxito).
                self.brewOutdatedFailed = true
                return
            }
            // Una sola llamada --json --greedy (misma política que el panel Apps),
            // parseada por el contador compartido BrewOutdated y decodificando
            // SOLO stdout: un aviso de brew en stderr ya no invalida el JSON.
            let rawData = await BrewOutdated.fetchOutdatedJSON(brewPath: brew)
            guard !Task.isCancelled else { return }
            guard !self.brewCheckInvalidated else { return }
            if let count = rawData.flatMap({ BrewOutdated.count(fromJSON: $0) }) {
                self.brewOutdatedCount = count
                self.brewOutdatedFailed = false
                // El TTL largo (15 min) sólo se arma tras un ÉXITO: un fallo deja
                // checkedAt intacto y el siguiente refresh reintenta de inmediato.
                self.brewOutdatedCheckedAt = Date()
            } else {
                // Fallo de brew o JSON truncado: NO es "0 actualizaciones"; se
                // conserva el conteo anterior y se marca el error.
                self.brewOutdatedFailed = true
            }
        }
    }

    private func appendHistory(_ value: Double, to history: inout [Double]) {
        guard !value.isNaN else { return }
        history.append(max(0, min(100, value)))
        if history.count > maxHistorySamples {
            history.removeFirst(history.count - maxHistorySamples)
        }
    }

    private func checked(_ command: String) async -> String {
        (try? await runShell(executable: "/bin/zsh", args: ["-lc", "\(command) || true"]))?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    }

    // No deinit cleanup of `pollTimer`: `@MainActor` classes can't access non-Sendable
    // refs from nonisolated `deinit` in Swift 6. The process tearing down releases the timer.
}
