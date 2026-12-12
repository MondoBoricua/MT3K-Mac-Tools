import Foundation

struct DiagnosisTurnover: Sendable {
    let appeared: Int
    let disappeared: Int

    init?(from previous: [DiagnosisProcess]?, to current: [DiagnosisProcess]?) {
        guard let previous, let current else { return nil }
        let ownPID = ProcessInfo.processInfo.processIdentifier
        func visible(_ rows: [DiagnosisProcess]) -> Set<DiagnosisProcess.ID> {
            Set(rows.compactMap { row in
                if row.parent == ownPID && ["ps", "df", "vm_stat"].contains(row.name) { return nil }
                return row.id
            })
        }
        let before = visible(previous)
        let after = visible(current)
        let common = before.intersection(after).count
        appeared = after.count - common
        disappeared = before.count - common
    }
}

struct DiagnosisCoverage: Sendable {
    let fraction: Double
    let activity: String?
    private let enoughCPU: Bool
    let possibleShortLivedWork: Bool

    init?(_ window: DiagnosisWindow) {
        let points = window.valid
        guard window.target.mode != .app, let cores = window.cores, cores > 0,
              points.count >= DiagnosisRules.minimumValid else { return nil }
        // Ambos acumulados en porcentaje de un núcleo × segundos, sin recortar al ranking visible.
        var measured = 0.0
        var observed = 0.0
        for point in points {
            guard let cpu = point.cpu, let processes = point.processes else { return nil }
            measured += cpu * Double(cores) * point.elapsed
            observed += processes.reduce(0.0) { $0 + $1.cpu } * point.elapsed
        }
        guard measured.isFinite, measured > 0, observed.isFinite, observed >= 0 else { return nil }
        fraction = observed / measured
        enoughCPU = (window.meanCPU ?? 0) >= 30
        // Incluso atribuyendo todo lo observado a usuario, debe quedar sin
        // explicar más de la mitad de la CPU total tras excluir el sistema.
        let userWork = points.compactMap { point -> Double? in
            guard let cpu = point.cpu, let sys = point.systemCPU, (0...cpu).contains(sys) else { return nil }
            return (cpu - sys) * Double(cores) * point.elapsed
        }
        possibleShortLivedWork = enoughCPU && userWork.count == points.count
            && userWork.reduce(0, +) - observed > 0.5 * measured
        let changes = points.compactMap(\.turnover)
        let seconds = points.reduce(0.0) { $0 + $1.elapsed }
        guard changes.count == points.count else {
            activity = nil
            return
        }
        let entries = Double(changes.reduce(0) { $0 + $1.appeared }) / seconds
        let exits = Double(changes.reduce(0) { $0 + $1.disappeared }) / seconds
        activity = String(format: "Entre tomas se observaron ≈ %.1f procesos nuevos por segundo y desaparecieron ≈ %.1f por segundo.",
                          entries, exits)
    }

    var notice: String? {
        guard enoughCPU, fraction < 0.5 else { return nil }
        let percent = fraction >= 0.4995 ? "menos del 50 %" : "el \(DiagnosisRules.percent(100 * fraction))"
        let message = "Solo se pudo atribuir \(percent) de la CPU total a procesos observados. "
            + "El tiempo de sistema, incluido kernel_task, no se puede atribuir con precisión a las apps."
        let explanation = possibleShortLivedWork
            ? " Parte del trabajo puede venir de procesos de vida corta que no llegan a verse entre tomas." : ""
        return message + explanation + (activity.map { " " + $0 } ?? "")
    }
}

struct DiagnosisProgram: Identifiable, Sendable {
    let name: String
    let count: Int
    let average: Double
    let peak: Double
    let maxRSS: Int
    let high: Int
    var id: String { name }
    var label: String { "\(name) ×\(count)" }

    private struct Bucket {
        var count = 0
        var weighted = 0.0
        var high = 0
        var peak = 0.0
        var maxRSS = 0

        mutating func add(_ members: [DiagnosisProcess.Usage], seconds: Double) {
            let cpu = members.reduce(0.0) { $0 + $1.cpu }
            count = max(count, members.count)
            peak = max(peak, cpu)
            maxRSS = max(maxRSS, members.map(\.rss).max() ?? 0)
            weighted += cpu * seconds
            if members.count > 1 && cpu > 100 { high += 1 }
        }
    }

    static func rank(_ points: [DiagnosisInterval]) -> [Self] {
        var groups: [String: Bucket] = [:]
        let duration = points.reduce(0.0) { $0 + $1.elapsed }
        guard duration > 0 else { return [] }
        for point in points {
            let byName = Dictionary(grouping: point.processes ?? [], by: \.name)
            for (name, members) in byName {
                groups[name, default: Bucket()].add(members, seconds: point.elapsed)
            }
        }
        return groups.map { name, group in
            Self(name: name, count: group.count, average: group.weighted / duration,
                 peak: group.peak, maxRSS: group.maxRSS, high: group.high)
        }.sorted {
            $0.average == $1.average ? $0.name < $1.name : $0.average > $1.average
        }
    }
}

extension DiagnosisWindow {
    var meanCPU: Double? {
        let points = valid
        let seconds = points.reduce(0.0) { $0 + $1.elapsed }
        guard seconds > 0 else { return nil }
        return points.reduce(0.0) { $0 + ($1.cpu ?? 0) * $1.elapsed } / seconds
    }

    var hasHighCPU: Bool { (meanCPU ?? 0) >= 50 }

    var loadRatio: Double? {
        guard let cores, cores > 0 else { return nil }
        let values = valid.compactMap(\.load)
        guard !values.isEmpty else { return nil }
        return values.reduce(0, +) / Double(values.count) / Double(cores)
    }

    func midpoint(_ point: DiagnosisInterval) -> Double {
        initialDelay + intervals.prefix { $0.id != point.id }.reduce(0) { $0 + $1.elapsed } + point.elapsed / 2
    }

    var slowMeasurement: String? {
        guard let medianDuration, medianDuration > 4 else { return nil }
        return String(format: "Las lecturas tardan más de lo normal. Mediana de %.1f s por toma (lo normal son 2).",
                      medianDuration)
    }
}

extension DiagnosisRules {
    var coverageCheck: String? {
        guard coverage?.possibleShortLivedWork == true else { return nil }
        return "Si iniciaste una compilación, pruebas o un script, pausa esa tarea y repite la medición."
    }

    var leadingPrograms: [DiagnosisProgram] {
        Array(programs.prefix(3).filter { $0.average >= 20 })
    }

    var programLeaders: String? {
        guard !leadingPrograms.isEmpty else { return nil }
        return leadingPrograms.map { "\($0.label): \(Self.percent($0.average)) de un núcleo" }.joined(separator: " · ")
    }

    private var loadFinding: Finding? {
        guard let cores = window.cores, cores > 0, let ratio = window.loadRatio else { return nil }
        let ratios = window.valid.compactMap(\.load).map { $0 / Double(cores) }
        let high = ratios.filter { $0 >= 5 }.count
        guard ratios.filter({ $0 >= 2 }).count >= sustained else { return nil }
        let count = window.valid.compactMap(\.processCount).last.map { "\($0) procesos" } ?? "procesos sin lectura"
        let observed = String(format: "Carga media de 1 min · %.1f con %d núcleos, %@", ratio * Double(cores), cores, count)
        let caveat = "La carga puede reflejar esperas de disco u otros recursos, o trabajo que ya terminó."
        if window.target.mode == .app {
            return Finding(kind: .load, level: .info, observed: "Dato de toda la Mac. " + observed,
                against: "La carga global no identifica a esta app como causa.",
                check: "Compara con el modo Toda la Mac.")
        }
        let busy = window.hasHighCPU
        let check = busy && !leadingPrograms.isEmpty
            ? "Pausa o cierra lo que no necesites ahora de esa lista y repite."
            : "Repite la medición en un minuto y compara la carga y la CPU."
        let level: Finding.Level = busy && high >= sustained ? .high : .medium
        let contextOnly = window.target.mode == .mac && !busy
        return Finding(kind: .load, level: contextOnly ? .info : level,
            observed: observed + " · CPU media \(window.cpuAverage)", against: caveat,
            check: busy ? coverageCheck ?? check : check, details: busy ? programLeaders : nil)
    }

    func saturationFindings() -> [Finding] {
        var items: [Finding] = []
        if let loadFinding { items.append(loadFinding) }
        if let group = programs.first(where: { $0.high >= sustained }) {
            items.append(Finding(kind: .program, level: .medium,
                observed: "Hasta \(group.count) procesos. Media conjunta de \(Self.percent(group.average)) de un núcleo. Superaron el 100 % en \(group.high) intervalos.",
                against: "El mismo ejecutable puede servir a varias apps. El consumo por sí solo no identifica una pausa.",
                check: "Pausa una de las tareas que iniciaste con ese programa y repite.",
                processName: group.name))
        }
        return items
    }
}
