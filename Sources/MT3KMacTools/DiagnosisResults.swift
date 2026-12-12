import SwiftUI
import Charts

struct DiagnosisResults: View {
    let report: DiagnosisRules
    let previous: DiagnosisWindow?
    let repeatAction: () -> Void
    let save: () -> Void

    private var window: DiagnosisWindow { report.window }
    private var baseline: DiagnosisWindow? {
        guard let previous, window.comparable(to: previous) else { return nil }
        return previous
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Resultados").font(.title3.bold())
                Text("\(window.valid.count)/15 intervalos").foregroundStyle(Theme.textSecondary)
                Spacer()
                Button("Repetir y comparar", systemImage: "arrow.triangle.2.circlepath", action: repeatAction)
                Button("Exportar resumen", systemImage: "square.and.arrow.up", action: save)
                    .help("Guardar Markdown sin nombres, PID, rutas ni direcciones")
            }
            if let summary = report.markSummary {
                Label(summary, systemImage: "flag.fill").foregroundStyle(Theme.amber)
            }
            if let previous {
                Text(window.comparison(previous)).monospacedDigit()
                    .foregroundStyle(baseline == nil ? Theme.amber : .primary)
                    .diagnosisCard()
            }
            if let conclusion = report.conclusion {
                Label(conclusion, systemImage: "magnifyingglass").diagnosisCard()
            }
            if let network = window.network {
                DiagnosisNetworkResults(network: network, previous: baseline?.network)
            }
            if let app = window.appSummary {
                Text(app).font(.headline).monospacedDigit()
                if let prior = baseline?.appSummary { Text("Antes · " + prior).foregroundStyle(Theme.textSecondary) }
            }
            ForEach(report.findings) { DiagnosisFindingView(finding: $0) }
            series
            processes
        }
    }

    private var series: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("Ventana de 30 s").font(.headline)
                Spacer()
                if baseline != nil {
                    Label("Antes", systemImage: "square.fill").foregroundStyle(Theme.textSecondary)
                    Label("Ahora", systemImage: "square.fill").foregroundStyle(Theme.blue)
                }
            }
            if window.valid.count < 15 {
                let gaps = Set(window.intervals.flatMap(\.missing)).sorted().joined(separator: " · ")
                Text("Intervalos sin lectura · " + gaps).foregroundStyle(Theme.amber)
            }
            ForEach(DiagnosisSeries.allCases, id: \.self) { series in
                DiagnosisChart(series: series, current: window, previous: baseline)
            }
            Text("Swap ocupado · \(window.swapUsed)   —   Actividad · \(window.swapActivity) páginas (entradas / salidas)")
                .font(.callout).foregroundStyle(Theme.textSecondary)
        }
        .diagnosisCard()
    }

    private var processes: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Procesos · CPU en porcentaje de un núcleo").font(.headline)
            Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 7) {
                GridRow {
                    Text("Proceso").frame(maxWidth: .infinity, alignment: .leading)
                    Text("Media")
                    Text("Pico")
                    Text("Intervalos")
                    Text("RSS")
                    if window.target.mode == .app { Text("Hilos") }
                }
                .font(.caption.bold()).foregroundStyle(Theme.textSecondary)
                ForEach(report.ranks.prefix(window.target.mode == .app ? report.ranks.count : 8)) { rank in
                    GridRow {
                        Text(rank.name).lineLimit(1).truncationMode(.middle).help(rank.name)
                        Text(DiagnosisRules.percent(rank.average))
                        Text(DiagnosisRules.percent(rank.peak))
                            .foregroundStyle(rank.peak > 80 ? Theme.amber : .primary)
                        Text("\(rank.observations)/15")
                        Text(StatsParsers.formatBytes(Double(rank.rss) * 1024))
                        if window.target.mode == .app { Text(rank.threads.map { String($0) } ?? "—") }
                    }
                }
            }
            .monospacedDigit()
            Text("Media y pico de los intervalos observados. RSS e hilos de la última lectura por proceso. kernel_task no observado.")
                .font(.caption).foregroundStyle(Theme.textSecondary)
        }
        .diagnosisCard()
    }
}

private struct DiagnosisFindingView: View {
    let finding: DiagnosisFinding

    private var tint: Color {
        switch finding.level {
        case .high: Theme.orange
        case .medium: Theme.amber
        case .info: Theme.blue
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(finding.kind.rawValue).font(.headline)
                if let process = finding.processName { Text(process).lineLimit(1).truncationMode(.middle) }
                Spacer()
                Text(finding.level.rawValue).font(.caption.bold()).foregroundStyle(tint)
                    .padding(.horizontal, 9).padding(.vertical, 4).background(tint.opacity(0.12), in: Capsule())
                    .fixedSize()
            }
            Text(finding.observed).monospacedDigit()
            Text("En contra · \(finding.against)").foregroundStyle(Theme.textSecondary)
            Label(finding.check, systemImage: "arrow.uturn.backward.circle").font(.callout)
        }
        .diagnosisCard()
    }
}

private enum DiagnosisSeries: String, CaseIterable {
    case cpu = "CPU total (%)"
    case pressure = "Presión de memoria"
    case swap = "Swap (páginas)"

    func value(_ point: DiagnosisInterval) -> Double {
        switch self {
        case .cpu: point.cpu ?? 0
        case .pressure: point.pressure == 4 ? 3 : Double(point.pressure ?? 0)
        case .swap: Double(point.swap?.ins ?? 0) + Double(point.swap?.outs ?? 0)
        }
    }

    func summary(_ window: DiagnosisWindow) -> String {
        guard !window.valid.isEmpty else { return "Sin lectura" }
        switch self {
        case .cpu: return window.cpuAverage + " de media"
        case .pressure: return "1 normal · 2 aviso · 3 crítica"
        case .swap: return "Entradas + salidas cada 2 s"
        }
    }
}

private struct DiagnosisChart: View {
    let series: DiagnosisSeries
    let current: DiagnosisWindow
    let previous: DiagnosisWindow?

    private var upper: Double {
        switch series {
        case .cpu: 100
        case .pressure: 3
        case .swap: max(1, (current.valid + (previous?.valid ?? [])).map(series.value).max() ?? 1)
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(series.rawValue).font(.callout.bold())
                Spacer()
                Text(series.summary(current)).foregroundStyle(Theme.textSecondary).monospacedDigit()
            }
            Chart {
                if let previous {
                    bars(previous, name: "Antes", color: Theme.textSecondary)
                }
                bars(current, name: "Ahora", color: Theme.blue)
                ForEach(Array(Set(current.marks)).sorted(), id: \.self) { time in
                    RuleMark(x: .value("Marca", time)).foregroundStyle(Theme.amber)
                }
            }
            .chartXScale(domain: 0.0...30.0)
            .chartYScale(domain: 0.0...upper)
            .chartXAxis { AxisMarks(values: [0, 6, 12, 18, 24, 30]) }
            .frame(height: 88)
            .accessibilityLabel("\(series.rawValue) durante 30 segundos")
        }
    }

    @ChartContentBuilder
    private func bars(_ window: DiagnosisWindow, name: String, color: Color) -> some ChartContent {
        ForEach(window.valid) { point in
            BarMark(x: .value("Segundo", Double(point.id * 2 - 1)),
                    y: .value(series.rawValue, series.value(point)),
                    width: .fixed(previous == nil ? 13 : 8))
                .position(by: .value("Medición", name))
                .foregroundStyle(color)
                .accessibilityLabel("\(name), intervalo \(point.id)")
        }
    }
}

private struct DiagnosisNetworkResults: View {
    let network: ConnectionCheck
    let previous: ConnectionCheck?

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Label("Internet · \(network.errors) errores de 5", systemImage: "network").font(.headline)
                Spacer()
                Text("Ruta por defecto · \(network.interface ?? "Sin lectura")")
            }
            if network.tunnel {
                Text("Tu tráfico sale por un túnel VPN según la ruta por defecto. Este destino podría usar otra ruta.")
                    .foregroundStyle(Theme.amber)
            }
            Grid(alignment: .leading, horizontalSpacing: 20, verticalSpacing: 5) {
                GridRow {
                    Text("Fase")
                    if previous != nil { Text("Antes") }
                    Text("Ahora · mediana / máximo · n")
                }
                .font(.caption.bold()).foregroundStyle(Theme.textSecondary)
                ForEach(network.rows, id: \.0) { row in
                    GridRow {
                        Text(row.0)
                        if let previous {
                            Text(previous.rows.first { $0.0 == row.0 }?.1 ?? "Sin lectura")
                        }
                        Text(row.1)
                    }
                }
            }
            .monospacedDigit()
            Text("Una conexión reutilizada puede omitir fases. El primer byte incluye la respuesta del servidor.")
                .font(.caption).foregroundStyle(Theme.textSecondary)
        }
        .diagnosisCard()
    }
}
