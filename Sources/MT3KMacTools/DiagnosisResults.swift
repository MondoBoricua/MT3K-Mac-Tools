import SwiftUI
import Charts
import AppKit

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
            header
            DiagnosisHeadlineView(headline: report.headline)
            if let warning = window.slowMeasurement {
                Label(warning, systemImage: "clock.badge.exclamationmark").foregroundStyle(Theme.amber)
            }
            if let summary = report.markSummary {
                Label(summary, systemImage: "flag.fill").foregroundStyle(Theme.amber)
            }
            if let previous {
                Text(window.comparison(previous)).monospacedDigit()
                    .foregroundStyle(baseline == nil ? Theme.amber : .primary)
                    .diagnosisCard()
            }
            if let network = window.network {
                DiagnosisNetworkResults(network: network, previous: baseline?.network)
            }
            if !report.sampleOnly, let app = window.appSummary {
                Text(app).font(.headline).monospacedDigit()
                if let prior = baseline?.appSummary { Text("Antes · " + prior).foregroundStyle(Theme.textSecondary) }
            }
            if let note = report.coverage?.notice, !report.findings.contains(where: { $0.coverageNote != nil }) {
                Label(note, systemImage: "info.circle").fixedSize(horizontal: false, vertical: true)
            }
            ForEach(report.findings) { DiagnosisFindingView(finding: $0) }
            if let deep = report.deep, !report.findings.contains(where: { $0.kind == .sample }) {
                VStack(alignment: .leading, spacing: 6) {
                    Label("Hilo principal · Muestra independiente de 10 s", systemImage: "waveform").font(.headline)
                    Text(deep.summary)
                    Text("Estimación por símbolos. Puede incluir esperas no reconocidas.")
                        .foregroundStyle(Theme.textSecondary)
                }
                .diagnosisCard()
            }
            if !report.sampleOnly {
                series
                programTable
                processes
                residentProcesses
            }
        }
    }

    private var header: some View {
        HStack {
            Text("Resultados").font(.title3.bold())
            if report.sampleOnly {
                Text("Muestra de 10 s").foregroundStyle(Theme.textSecondary)
            } else {
                Text("\(window.valid.count)/15 intervalos").foregroundStyle(Theme.textSecondary)
            }
            Spacer()
            if !report.sampleOnly {
                Button("Repetir y comparar", systemImage: "arrow.triangle.2.circlepath", action: repeatAction)
            }
            Button("Exportar resumen", systemImage: "square.and.arrow.up", action: save)
                .help("Guardar Markdown sin nombres, PID, rutas ni direcciones")
        }
    }

    private var series: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text(String(format: "Ventana de %.1f s", window.duration)).font(.headline)
                Spacer()
                if baseline != nil {
                    Label("Antes", systemImage: "square.fill").foregroundStyle(Theme.textSecondary)
                    Label("Ahora", systemImage: "square.fill").foregroundStyle(Theme.blue)
                }
            }
            if window.intervals.count < DiagnosisCadence.intervals {
                Text("Ventana recortada al llegar al límite de 75 s.").foregroundStyle(Theme.amber)
            }
            if window.valid.count < window.intervals.count {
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

    private var residentProcesses: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Memoria residente · Última lectura").font(.headline)
            if report.residents.isEmpty { Text("Sin lectura") }
            ForEach(report.residents) { row in
                HStack {
                    DiagnosisProcessLabel(id: row.id, name: row.name)
                    Spacer()
                    Text(StatsParsers.formatBytes(Double(row.rss) * 1024)).monospacedDigit()
                }
            }
            Text("Hasta cinco procesos. Las cifras pueden incluir memoria compartida.")
                .font(.caption).foregroundStyle(Theme.textSecondary)
        }
        .diagnosisCard()
    }

    private var programTable: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Programas · CPU conjunta en porcentaje de un núcleo").font(.headline)
            if let note = report.coverage?.notice {
                Label(note, systemImage: "info.circle").font(.callout).fixedSize(horizontal: false, vertical: true)
            }
            Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 7) {
                GridRow {
                    Text("Ejecutable").frame(maxWidth: .infinity, alignment: .leading)
                    Text("Procesos")
                    Text("Media")
                    Text("Pico")
                    Text("RSS máx.")
                }
                .font(.caption.bold()).foregroundStyle(Theme.textSecondary)
                ForEach(report.programs.prefix(8)) { group in
                    GridRow {
                        Text(group.name).lineLimit(1).truncationMode(.middle).help(group.name)
                        Text("\(group.count)")
                        Text(DiagnosisRules.percent(group.average))
                        Text(DiagnosisRules.percent(group.peak))
                        Text(StatsParsers.formatBytes(Double(group.maxRSS) * 1024))
                    }
                }
            }
            .monospacedDigit()
            Text("Máximo de procesos simultáneos y mayor memoria residente individual. Los nombres pueden coincidir entre apps.")
                .font(.caption).foregroundStyle(Theme.textSecondary)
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
                        DiagnosisProcessLabel(id: rank.id, name: rank.name)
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

private struct DiagnosisProcessLabel: View {
    let id: DiagnosisProcess.ID
    let name: String
    @State private var icon: NSImage?

    var body: some View {
        HStack(spacing: 6) {
            if let icon { Image(nsImage: icon).resizable().frame(width: 18, height: 18) }
            Text(name).lineLimit(1).truncationMode(.middle).help(name)
        }
        .onAppear {
            guard let app = NSRunningApplication(processIdentifier: id.pid),
                  app.activationPolicy == .regular, app.executableURL?.lastPathComponent == name else { return }
            icon = app.icon
        }
    }
}

private extension DiagnosisFinding.Level {
    var tint: Color {
        switch self {
        case .high: Theme.orange
        case .medium: Theme.amber
        case .info: Theme.blue
        }
    }
}

private struct DiagnosisHeadlineView: View {
    let headline: DiagnosisHeadline

    var body: some View {
        let tint = headline.level.tint
        VStack(alignment: .leading, spacing: 10) {
            Label(headline.level.rawValue, systemImage: headline.level == .info ? "info.circle.fill" : "exclamationmark.circle.fill")
                .font(.callout.bold()).foregroundStyle(tint)
            Text(headline.text).font(.title2.bold()).fixedSize(horizontal: false, vertical: true)
            if let excluded = headline.excluded {
                Text(excluded).foregroundStyle(Theme.textSecondary)
            }
            Text("**Qué probar primero:** \(headline.check)").fixedSize(horizontal: false, vertical: true)
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(tint.opacity(0.10), in: .rect(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).stroke(tint.opacity(0.5), lineWidth: 1))
    }
}

private struct DiagnosisFindingView: View {
    let finding: DiagnosisFinding
    private var tint: Color { finding.level.tint }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(finding.title).font(.headline).fixedSize(horizontal: false, vertical: true)
                if finding.kind == .process, let process = finding.processName { Text(process).lineLimit(1).truncationMode(.middle) }
                Spacer()
                Text(finding.level.rawValue).font(.caption.bold()).foregroundStyle(tint)
                    .padding(.horizontal, 9).padding(.vertical, 4).background(tint.opacity(0.12), in: Capsule())
                    .fixedSize()
            }
            Text(finding.observed).monospacedDigit()
            if let note = finding.coverageNote {
                Text(note).fixedSize(horizontal: false, vertical: true)
            }
            if let details = finding.details { Text(details).font(.callout.bold()).monospacedDigit() }
            Text("En contra · \(finding.against)").foregroundStyle(Theme.textSecondary)
            Label(finding.check, systemImage: "arrow.uturn.backward.circle").font(.callout)
        }
        .diagnosisCard()
    }
}

private enum DiagnosisSeries: String, CaseIterable {
    case cpu = "CPU total (%)"
    case load = "Carga de 1 min"
    case pressure = "Presión de memoria"
    case swap = "Swap (páginas)"

    func value(_ point: DiagnosisInterval) -> Double {
        switch self {
        case .cpu: point.cpu ?? 0
        case .load: point.load ?? 0
        case .pressure: point.pressure == 4 ? 3 : Double(point.pressure ?? 0)
        case .swap: Double(point.swap?.ins ?? 0) + Double(point.swap?.outs ?? 0)
        }
    }

    func summary(_ window: DiagnosisWindow) -> String {
        guard !window.valid.isEmpty else { return "Sin lectura" }
        switch self {
        case .cpu: return window.cpuAverage + " de media"
        case .load:
            guard let ratio = window.loadRatio, let cores = window.cores else { return "Sin lectura" }
            return String(format: "%.1f por núcleo · %d núcleos", ratio, cores)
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
        case .load, .swap: max(1, (current.valid + (previous?.valid ?? [])).map(series.value).max() ?? 1)
        }
    }

    private var span: Double { max(1, current.duration, previous?.duration ?? 0) }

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
            .chartXScale(domain: 0.0...span)
            .chartYScale(domain: 0.0...upper)
            .chartXAxis { AxisMarks(values: .automatic(desiredCount: 6)) }
            .frame(height: 88)
            .accessibilityLabel("\(series.rawValue) durante \(Int(current.duration)) segundos")
        }
    }

    @ChartContentBuilder
    private func bars(_ window: DiagnosisWindow, name: String, color: Color) -> some ChartContent {
        ForEach(window.valid.filter { series != .load || $0.load != nil }) { point in
            BarMark(x: .value("Segundo", window.midpoint(point)),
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
                Label("Internet · \(network.errors) errores de \(network.timings.count)", systemImage: "network").font(.headline)
                Spacer()
                Text("Ruta por defecto · \(network.interface ?? "Sin lectura")")
            }
            if network.rejectedPeer {
                Label(ConnectionCheck.unverifiedMessage, systemImage: "exclamationmark.triangle")
                    .foregroundStyle(Theme.amber)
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
