import Foundation

enum DiagnosisMode: String, CaseIterable, Sendable {
    case mac = "Toda la Mac"
    case app = "Una app"
    case internet = "Internet"
}

struct DiagnosisTarget: Equatable, Sendable {
    let mode: DiagnosisMode
    var pid: Int32?
    var launch: Date?
    var url: URL?
}

struct DiagnosisInterval: Sendable, Identifiable {
    let id: Int
    let elapsed: Double
    let cpu: Double?
    let pressure: Int?
    let swap: DiagnosisSwap?
    let occupied: Double?
    let thermal: Int?
    let disk: Double?
    let processes: [DiagnosisProcess.Usage]?
    var freeGiB: Double?
    var missing: [String] = []

    var valid: Bool {
        (1...3).contains(elapsed) && cpu != nil && pressure != nil && swap != nil &&
            thermal != nil && occupied != nil && disk != nil && processes?.isEmpty == false && missing.isEmpty
    }
}

struct DiagnosisRank: Identifiable, Sendable {
    let id: DiagnosisProcess.ID
    let name: String
    let average: Double
    let peak: Double
    let high: Int
    let observations: Int
    let rss: Int
    let threads: Int?
}

struct DiagnosisResident: Sendable, Identifiable {
    let id: DiagnosisProcess.ID
    let name: String
    let rss: Int
}

struct DiagnosisWindow: Sendable {
    let target: DiagnosisTarget
    let intervals: [DiagnosisInterval]
    let marks: [Double]
    var network: ConnectionCheck?
    var ramGiB: Double?
    // La foto completa incluye procesos recién iniciados que aún no tienen delta de CPU.
    var lastResidents: [DiagnosisResident]?

    var residents: [DiagnosisResident] {
        let latest = lastResidents ?? valid.last?.processes?.map {
            DiagnosisResident(id: $0.id, name: $0.name, rss: $0.rss)
        } ?? []
        return latest.sorted { $0.rss == $1.rss ? $0.id.pid < $1.id.pid : $0.rss > $1.rss }
    }

    var valid: [DiagnosisInterval] { intervals.filter(\.valid) }

    func comparable(to prior: Self) -> Bool {
        guard target == prior.target, complete, prior.complete else { return false }
        return target.mode != .internet || (network?.interface == prior.network?.interface &&
            network?.errors == 0 && prior.network?.errors == 0 &&
            network?.timings.count == 5 && prior.network?.timings.count == 5)
    }

    private var complete: Bool { intervals.count == 15 && valid.map(\.id) == Array(1...15) }

    var ranks: [DiagnosisRank] {
        typealias Observation = (usage: DiagnosisProcess.Usage, duration: Double)
        var groups: [DiagnosisProcess.ID: [Observation]] = [:]
        for point in valid {
            for entry in point.processes ?? [] {
                groups[entry.id, default: []].append((entry, point.elapsed))
            }
        }
        return groups.compactMap { key, group -> DiagnosisRank? in
            guard let last = group.last?.usage else { return nil }
            let total = group.reduce(0.0) { $0 + $1.duration }
            let weighted = group.reduce(0.0) { $0 + $1.duration * $1.usage.cpu }
            return DiagnosisRank(id: key, name: last.name, average: weighted / total,
                                 peak: group.map(\.usage.cpu).max() ?? 0,
                                 high: group.filter { $0.usage.cpu > 80 }.count,
                                 observations: group.count, rss: last.rss, threads: last.threads)
        }.sorted {
            if $0.average == $1.average { return $0.id.pid < $1.id.pid }
            return $0.average > $1.average
        }
    }
}

struct DiagnosisFinding: Sendable, Identifiable {
    enum Kind: String, Sendable {
        case insufficient = "Sin datos suficientes"
        case memory = "La Mac está moviendo memoria al disco"
        case thermal = "La Mac está bajo presión térmica"
        case process = "Un proceso mantiene ocupado un núcleo"
        case busy = "La Mac está muy ocupada, repartida entre varios procesos"
        case tight = "La memoria está justa"
        case appBusy = "La app está trabajando duro"
        case appIdle = "La app casi no usó CPU: si la sentiste lenta, no fue por cálculo"
        case sample = "Hilo principal ocupado"
        case firstByte = "El destino tarda en responder"
        case dns = "La resolución de nombres es lenta"
        case connection = "La conexión tarda y sale por un túnel"
        case network = "Fallaron varias consultas al destino"
        case disk = "Queda poco espacio en disco"
        case occupied = "Hay swap ocupado"
        case tunnel = "La ruta usa un túnel"
    }

    enum Level: String, Sendable {
        case high = "Atención"
        case medium = "Indicio"
        case info = "Contexto"
    }

    let kind: Kind
    let level: Level
    let observed: String
    let against: String
    let check: String
    // Solo para pantalla. El exportador usa campos sin nombres ni identificadores.
    var processName: String?
    var details: String?
    var samplePercent: Int?
    var title: String {
        guard let samplePercent else { return kind.rawValue }
        return "El hilo principal de \(processName ?? "la app") estuvo ocupado el \(samplePercent) % del tiempo"
    }
    var id: String { kind.rawValue }
}

struct DiagnosisRules: Sendable {
    typealias Finding = DiagnosisFinding
    let window: DiagnosisWindow
    let ranks: [DiagnosisRank]
    let residents: [DiagnosisResident]
    let deep: DiagnosisSample?
    var sampleOnly: Bool { deep != nil && window.intervals.isEmpty }
    private(set) var findings: [Finding] = []
    let markSummary: String?

    init(_ window: DiagnosisWindow, deep: DiagnosisSample? = nil, appName: String? = nil) {
        self.window = window
        let ranks = window.ranks
        self.ranks = ranks
        let valid = window.valid
        self.residents = Array(window.residents.prefix(5))
        self.deep = deep
        self.markSummary = Self.markContext(window.marks, in: valid)
        self.findings = evaluate(valid, appName: appName)
    }

    private static func markContext(_ marks: [Double], in points: [DiagnosisInterval]) -> String? {
        guard let last = marks.last else { return nil }
        guard last.isFinite, (0...30).contains(last) else { return nil }
        let slot = max(1, Int(ceil(last / 2)))
        let stamp = String(format: "%d marca(s) · Última a los %.1f s", marks.count, last)
        guard let point = points.first(where: { $0.id == slot }), let cpu = point.cpu, let swap = point.swap else {
            return stamp + " · sin lectura en ese intervalo"
        }
        return stamp + String(format: " · CPU %.0f %%", cpu) + " · \(swap.outs) páginas enviadas al disco"
    }

    private enum Limit {
        static let sustained = 12
        static let busyCPU = 60.0
        static let heavyCPU = 85.0
        static let appIdle = 15.0
        static let sampleBusy = 30.0
        static let firstByteMS = 800.0
        static let dnsMS = 150.0
        static let connectMS = 150.0
        static let swapShare = 25.0
        static let diskUsed = 90.0
        static let diskFreeGiB = 10.0
    }

    private func evaluate(_ points: [DiagnosisInterval], appName: String?) -> [Finding] {
        var items = networkFindings()
        if let deep, deep.busyPercent >= Limit.sampleBusy {
            items.append(Finding(kind: .sample, level: .medium, observed: deep.summary,
                against: "Muestra independiente de 10 s. Puede incluir esperas no reconocidas.",
                check: deep.recommendation, processName: appName, samplePercent: Int(deep.busyPercent.rounded())))
        }
        if points.count >= Limit.sustained {
            items += cpuFindings(points)
            items += memoryFindings(points)
            let hot = points.filter { ($0.thermal ?? -1) >= 2 }.count
            if hot >= Limit.sustained {
                items.append(Finding(kind: .thermal, level: .high,
                    observed: "Estado serio o crítico en \(hot) de \(points.count) intervalos.",
                    against: "El estado térmico no identifica un proceso ni mide la frecuencia.",
                    check: "Deja enfriar la Mac con las rejillas libres y repite la misma tarea."))
            }
            if let disk = diskFinding(points.last) { items.append(disk) }
        } else if !sampleOnly {
            items.append(Finding(kind: .insufficient, level: .info, observed: "\(points.count) de 15 intervalos válidos.",
                against: "Se necesitan al menos 12 para valorar una carga sostenida.",
                check: "Repite la medición con la Mac despierta y la app abierta."))
        }
        // Primero gravedad. En empates, pruebas específicas y reversibles antes que cambios generales.
        let order: [Finding.Kind] = [.sample, .appBusy, .appIdle, .network, .firstByte, .dns, .connection,
                                     .process, .busy, .memory, .tight, .thermal, .insufficient, .disk, .occupied, .tunnel]
        let levels: [Finding.Level] = [.high, .medium, .info]
        return Array(items.sorted { a, b in
            if a.level != b.level {
                return (levels.firstIndex(of: a.level) ?? levels.count) < (levels.firstIndex(of: b.level) ?? levels.count)
            }
            return (order.firstIndex(of: a.kind) ?? order.count) < (order.firstIndex(of: b.kind) ?? order.count)
        }.prefix(3))
    }

    private func cpuFindings(_ points: [DiagnosisInterval]) -> [Finding] {
        if window.target.mode == .app {
            let cpu = window.familyCPU
            let active = cpu.filter { $0 > 80 }.count
            let average = cpu.reduce(0, +) / Double(points.count)
            let observed = "App e hijos · media de \(Self.percent(average)) de un núcleo."
            if active >= Limit.sustained {
                return [Finding(kind: .appBusy, level: .medium,
                    observed: observed + " Superaron el 80 % en \(active) intervalos.",
                    against: "La actividad puede ser parte normal del trabajo de la app.",
                    check: "Pausa la tarea en la app y repite la medición.")]
            }
            if average < Limit.appIdle {
                return [Finding(kind: .appIdle, level: .info, observed: observed,
                    against: "Una media baja puede ocultar picos cortos o esperas del hilo principal.",
                    check: "Usa la Muestra profunda mientras reproduces el problema, o el modo Internet.")]
            }
            return []
        }
        if let rank = ranks.first(where: { $0.high >= Limit.sustained }) {
            return [Finding(kind: .process, level: .medium,
                observed: "Superó el 80 % de un núcleo en \(rank.high) intervalos. Media \(Self.percent(rank.average)).",
                against: "Un núcleo ocupado no implica que toda la Mac esté saturada.",
                check: "Pausa la tarea que iniciaste, repite la prueba y luego reanúdala.",
                processName: rank.name)]
        }
        let busy = points.filter { ($0.cpu ?? 0) >= Limit.busyCPU }.count
        guard busy >= Limit.sustained else { return [] }
        let heavy = points.filter { ($0.cpu ?? 0) >= Limit.heavyCPU }.count
        let names = ranks.prefix(3).map { "\($0.name) · \(Self.percent($0.average))" }
        return [Finding(kind: .busy, level: heavy >= Limit.sustained ? .high : .medium,
            observed: "CPU total media de \(window.cpuAverage). Al menos 60 % en \(busy) de \(points.count) intervalos.",
            against: "Ningún proceso superó el 80 % de un núcleo durante 12 intervalos.",
            check: "Pausa la primera tarea de la lista si la iniciaste tú, o cierra su app, y repite.",
            processName: ranks.first?.name, details: "Media por núcleo · " + names.joined(separator: "   ·   "))]
    }

    private func memoryFindings(_ points: [DiagnosisInterval]) -> [Finding] {
        let pressured = points.filter { ($0.pressure ?? 0) >= 2 }
        let active = pressured.filter { ($0.swap?.outs ?? 0) > 0 }.count
        if active > 0 {
            return [Finding(kind: .memory, level: active >= Limit.sustained ? .high : .medium,
                observed: "Coincidieron presión y salidas de swap en \(active) de \(points.count) intervalos.",
                against: "La coincidencia no identifica la app responsable ni demuestra una pausa.",
                check: "Pausa una tarea pesada, mide otra vez y reanúdala.")]
        }
        let writes = points.filter { ($0.swap?.outs ?? 0) > 0 }.count
        var items: [Finding] = []
        let used = points.last?.occupied ?? 0
        var swap = String(format: "Swap ocupado · %.2f GiB", used)
        if let ram = window.ramGiB, ram > 0, 100 * used / ram >= Limit.swapShare {
            swap += String(format: ", equivale a %.0f %% de tu RAM", 100 * used / ram)
        }
        if pressured.count >= Limit.sustained && writes == 0 {
            let critical = pressured.filter { $0.pressure == 4 }.count
            let top = residents.prefix(3).map { "\($0.name) · \(StatsParsers.formatBytes(Double($0.rss) * 1024))" }
            items.append(Finding(kind: .tight, level: critical >= Limit.sustained ? .high : .medium,
                observed: "Presión elevada en \(pressured.count) de \(points.count) intervalos. \(swap).",
                against: "Sin salidas de swap en la ventana, no hay indicios de que escribir memoria al disco te frene ahora.",
                check: "Cierra la app de mayor memoria residente que no estés usando y repite.",
                processName: residents.first?.name, details: top.isEmpty ? "Memoria residente sin lectura" : "Memoria residente · " + top.joined(separator: "   ·   ")))
        }
        if used > 0 {
            items.append(Finding(kind: .occupied, level: .info,
                observed: "\(swap). Salidas en \(writes) intervalos.",
                against: "El swap puede seguir ocupado después de que baje la demanda.",
                check: "Repite durante la pausa y compara las salidas con la presión de memoria."))
        }
        return items
    }

    private func diskFinding(_ point: DiagnosisInterval?) -> Finding? {
        guard let disk = point?.disk, disk >= Limit.diskUsed else { return nil }
        let free = point?.freeGiB
        let space = free.map { String(format: " Quedan %.2f GiB libres.", $0) } ?? ""
        return Finding(kind: .disk, level: (free ?? .infinity) < Limit.diskFreeGiB ? .medium : .info,
            observed: "\(Self.percent(disk)) del disco en uso." + space,
            against: "El espacio ocupado no mide la velocidad del disco.",
            check: "Libera espacio (panel Sistema) y repite.")
    }

    private func networkFindings() -> [Finding] {
        guard let network = window.network else { return [] }
        var items: [Finding] = []
        if network.errors >= 2 {
            items.append(Finding(kind: .network, level: .medium, observed: "\(network.errors) de 5 consultas fallaron.",
                against: "El servicio podría rechazar HEAD o estar bajo carga.",
                check: "Prueba otro destino público y después vuelve al original."))
        }
        func delay(_ key: KeyPath<ConnectionCheck.Timing, Double?>, _ threshold: Double, _ kind: Finding.Kind,
                   _ label: String, _ against: String) {
            guard let stats = network.statistics(key), stats.median > threshold else { return }
            items.append(Finding(kind: kind, level: .medium,
                observed: String(format: "%@ · mediana %.1f ms · %d lecturas.", label, stats.median, stats.count),
                against: against, check: "Compara otro destino público y luego repite con el original."))
        }
        delay(\.firstByte, Limit.firstByteMS, .firstByte, "Primer byte", "La espera incluye el trayecto de red.")
        delay(\.dns, Limit.dnsMS, .dns, "DNS", "La caché puede cambiar el tiempo entre consultas.")
        if network.tunnel {
            delay(\.connect, Limit.connectMS, .connection, "Conexión",
                  "La ruta por defecto usa un túnel. No se ha probado que sea la causa ni que el destino use esa ruta.")
            if !items.contains(where: { $0.kind == .connection }) {
                items.append(Finding(kind: .tunnel, level: .info, observed: "La ruta por defecto pasa por un túnel.",
                    against: "El destino puede usar otra ruta. No demuestra una demora de la VPN.",
                    check: "Compara el mismo destino en otra red autorizada y vuelve a la anterior."))
            }
        }
        return items
    }

    static func percent(_ value: Double) -> String { String(format: "%.1f %%", value) }
}
