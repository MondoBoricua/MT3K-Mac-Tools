import Foundation

extension DiagnosisWindow {
    var cpuAverage: String {
        meanCPU.map(DiagnosisRules.percent) ?? "Sin lectura"
    }

    var pressureCount: Int { valid.filter { ($0.pressure ?? 0) > 1 }.count }

    var swapActivity: String {
        guard !valid.isEmpty else { return "Sin lectura" }
        let ins = valid.reduce(0.0) { $0 + Double($1.swap?.ins ?? 0) }
        let outs = valid.reduce(0.0) { $0 + Double($1.swap?.outs ?? 0) }
        return String(format: "%.0f ↓ / %.0f ↑", ins, outs)
    }

    var swapUsed: String {
        guard let value = valid.last?.occupied else { return "Sin lectura" }
        return String(format: "%.2f GiB", value)
    }

    var summary: String {
        guard !valid.isEmpty else { return "Sin lectura" }
        return "CPU \(cpuAverage) · Presión elevada \(pressureCount)/\(valid.count) · Swap \(swapActivity) páginas"
    }

    var familyCPU: [Double] {
        valid.compactMap(\.processes).map { $0.reduce(0.0) { $0 + $1.cpu } }
    }

    var meanFamilyCPU: Double {
        let points = valid
        let duration = points.reduce(0.0) { $0 + $1.elapsed }
        guard duration > 0 else { return 0 }
        return zip(familyCPU, points).reduce(0.0) { $0 + $1.0 * $1.1.elapsed } / duration
    }

    var appSummary: String? {
        guard target.mode == .app else { return nil }
        let samples = valid.compactMap(\.processes)
        guard let last = samples.last, !samples.isEmpty else { return "App sin lectura" }
        let threads = last.compactMap(\.threads)
        let count = threads.count == last.count ? String(threads.reduce(0, +)) : "sin lectura"
        return "App e hijos · CPU media \(DiagnosisRules.percent(meanFamilyCPU)) de un núcleo · "
            + "\(last.count) procesos · Hilos al final \(count)"
    }

    func comparison(_ prior: Self) -> String {
        guard comparable(to: prior) else { return "Ventanas no comparables. Hay huecos o cambió el destino o la ruta." }
        return "Antes · \(prior.summary)\nAhora · \(summary)"
    }
}

extension ConnectionCheck {
    var rows: [(String, String)] {
        [("DNS", summary(\.dns)), ("Conexión", summary(\.connect)),
         ("TLS", summary(\.tls)), ("Primer byte", summary(\.firstByte))]
    }
}

extension DiagnosisRules {
    // Lista permitida de campos. Ningún valor libre (nombres, URLs, interfaz o pilas) entra al archivo.
    func markdown(previous: DiagnosisWindow? = nil) -> String {
        var lines = ["# Diagnóstico · \(window.target.mode.rawValue)", "",
                     "\(window.valid.count) de 15 intervalos válidos", window.summary,
                     "Swap ocupado al final de la última lectura válida: \(window.swapUsed)",
                     "Swap en páginas: ↓ entradas, ↑ salidas. kernel_task no observado."]
        if !sampleOnly {
            lines.append(String(format: "Duración observada · %.1f s", window.duration))
            if let slow = window.slowMeasurement { lines.append(slow) }
            if let ratio = window.loadRatio { lines.append(String(format: "Carga por núcleo · %.1f", ratio)) }
        }
        if sampleOnly { lines = ["# Diagnóstico · Muestra profunda (10 s)"] }
        if !sampleOnly, let app = window.appSummary { lines.append(app) }
        if let note = coverage?.notice { lines.append(note) }
        if let markSummary { lines.append(markSummary) }
        if let conclusion { lines.append(conclusion) }
        for finding in findings {
            let heading = finding.stopped ? ConnectionCheck.unverifiedMessage : finding.kind.rawValue
            lines += ["", "## \(heading) · \(finding.level.rawValue)",
                      finding.observed, "En contra: \(finding.against)", "Prueba: \(finding.check)"]
        }
        if let previous { lines += ["", "## Comparación", window.comparison(previous)] }
        if let network = window.network {
            lines += ["", "## Internet", "Errores: \(network.errors) de \(network.timings.count). Mediana / máximo y cantidad de lecturas."]
            if network.rejectedPeer && !findings.contains(where: { $0.stopped }) {
                lines.append(ConnectionCheck.unverifiedMessage)
            }
            lines += network.rows.map { "- \($0.0): \($0.1)" }
        }
        if let deep, !findings.contains(where: { $0.kind == .sample }) { lines += ["", "## Muestra experimental independiente", deep.summary] }
        if sampleOnly { return lines.joined(separator: "\n") + "\n" }
        lines += ["", "## CPU por proceso · porcentaje de un núcleo"]
        for (index, rank) in ranks.prefix(5).enumerated() {
            lines.append("- Proceso \(index + 1) · media \(Self.percent(rank.average)), pico \(Self.percent(rank.peak))")
        }
        return lines.joined(separator: "\n") + "\n"
    }
}
