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

struct DiagnosisWindow: Sendable {
    let target: DiagnosisTarget
    let intervals: [DiagnosisInterval]
    let marks: [Double]
    var network: ConnectionCheck?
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
    var processName: String?
    var id: String { kind.rawValue }
}

struct DiagnosisRules: Sendable {
    typealias Finding = DiagnosisFinding
    let window: DiagnosisWindow
    let ranks: [DiagnosisRank]
    let findings: [Finding]
    let markSummary: String?

    init(_ window: DiagnosisWindow) {
        self.window = window
        let ranks = window.ranks
        self.ranks = ranks
        let valid = window.valid
        self.findings = Self.evaluate(valid, ranks: ranks, network: window.network)
        self.markSummary = Self.markContext(window.marks, in: valid)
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

    private static func evaluate(_ points: [DiagnosisInterval], ranks: [DiagnosisRank],
                                 network: ConnectionCheck?) -> [Finding] {
        guard points.count >= 12 else {
            return [Finding(kind: .insufficient, level: .info, observed: "\(points.count) de 15 intervalos válidos.",
                against: "Se necesitan al menos 12 para valorar una carga sostenida.",
                check: "Repite la medición con la Mac despierta y la app abierta.")]
        }
        var result: [Finding] = []
        let pressured = points.filter { ($0.pressure ?? 0) > 1 && ($0.swap?.outs ?? 0) > 0 }
        if !pressured.isEmpty {
            result.append(Finding(kind: .memory, level: pressured.count >= 12 ? .high : .medium,
                observed: "Coincidieron presión y salidas de swap en \(pressured.count) de \(points.count) intervalos.",
                against: "La coincidencia no identifica la app responsable ni demuestra una pausa.",
                check: "Pausa una tarea pesada, mide otra vez y reanúdala."))
        }
        let hot = points.filter { ($0.thermal ?? -1) >= 2 }.count
        if hot >= 12 {
            result.append(Finding(kind: .thermal, level: .high,
                observed: "Estado serio o crítico en \(hot) de \(points.count) intervalos.",
                against: "El estado térmico no identifica un proceso ni mide la frecuencia.",
                check: "Deja enfriar la Mac con las rejillas libres y repite la misma tarea."))
        }
        if let rank = ranks.first(where: { $0.high >= 12 }) {
            result.append(Finding(kind: .process, level: .medium,
                observed: "Superó el 80 % de un núcleo en \(rank.high) intervalos. Media \(percent(rank.average)).",
                against: "Un núcleo ocupado no implica que toda la Mac esté saturada.",
                check: "Pausa la tarea que iniciaste, repite la prueba y luego reanúdala.",
                processName: rank.name))
        }
        result += context(points, network: network, active: !pressured.isEmpty)
        return Array(result.prefix(3))
    }

    private static func context(_ points: [DiagnosisInterval], network: ConnectionCheck?, active: Bool) -> [Finding] {
        var items: [Finding] = []
        if let network, network.errors >= 2 {
            items.append(Finding(kind: .network, level: .medium, observed: "\(network.errors) de 5 consultas fallaron.",
                against: "El servicio podría rechazar HEAD o estar bajo carga.",
                check: "Prueba otro destino público y después vuelve al original."))
        }
        if let disk = points.last?.disk, disk >= 90 {
            items.append(Finding(kind: .disk, level: .info, observed: "\(percent(disk)) del disco en uso.",
                against: "El espacio ocupado no mide la velocidad del disco.",
                check: "Pausa una transferencia y compara el resultado antes de reanudarla."))
        }
        if !active, let used = points.last?.occupied, used > 0 {
            let writes = points.filter { ($0.swap?.outs ?? 0) > 0 }.count
            items.append(Finding(kind: .occupied, level: .info,
                observed: String(format: "%.2f GiB ocupados. Salidas en %d intervalos.", used, writes),
                against: "El swap puede seguir ocupado después de que baje la demanda.",
                check: "Repite durante la pausa y compara las salidas con la presión de memoria."))
        }
        if network?.tunnel == true {
            items.append(Finding(kind: .tunnel, level: .info, observed: "La ruta por defecto pasa por un túnel.",
                against: "El destino puede usar otra ruta. No demuestra una demora de la VPN.",
                check: "Compara el mismo destino en otra red autorizada y vuelve a la anterior."))
        }
        return items
    }

    static func percent(_ value: Double) -> String { String(format: "%.1f %%", value) }

    var conclusion: String? {
        guard findings.allSatisfy({ $0.level == .info && $0.kind != .insufficient }) else { return nil }
        return "No pude aislar la causa. En \(window.valid.count) intervalos válidos no detecté CPU por proceso ni calor sostenidos, ni presión junto a salidas de swap."
    }
}
