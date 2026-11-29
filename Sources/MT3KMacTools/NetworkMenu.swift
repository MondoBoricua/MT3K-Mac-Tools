// Menu bar — medidor de red (subida/bajada) y su popover.
import AppKit
import SwiftUI

struct NetworkMenuLabel: View {
    @ObservedObject private var monitor = NetworkMonitor.shared

    var body: some View {
        Image(nsImage: labelImage)
            .renderingMode(.original)
            .accessibilityLabel("Red: baja \(NetworkFormat.rate(monitor.rate.downBytesPerSec)), sube \(NetworkFormat.rate(monitor.rate.upBytesPerSec))")
    }

    private var labelImage: NSImage {
        NetworkFormat.menuBarImage(up: monitor.rate.upBytesPerSec, down: monitor.rate.downBytesPerSec)
    }
}

struct NetworkMenuContent: View {
    @ObservedObject private var monitor = NetworkMonitor.shared

    /// Historial normalizado al pico visible, porque `HistoryArea` dibuja porcentajes.
    private var normalizedHistory: [Double] {
        let top = max(monitor.downHistory.max() ?? 0, 1)
        return monitor.downHistory.map { $0 / top * 100 }
    }

    var body: some View {
        MetricPopoverFrame(title: "Network", symbol: "network") {
            HStack(spacing: 10) {
                rateTile(title: "Download", symbol: "arrow.down", value: monitor.rate.downBytesPerSec, color: Theme.blue)
                rateTile(title: "Upload", symbol: "arrow.up", value: monitor.rate.upBytesPerSec, color: Theme.amber)
            }
            HistoryArea(values: normalizedHistory, color: Theme.blue, height: 90)
            Text("Bajada de los últimos \(Int(Double(NetworkMonitor.maxHistorySamples) * NetworkMonitor.sampleInterval / 60)) minutos, escalada a su pico (\(NetworkFormat.rate(monitor.downHistory.max() ?? 0)))")
                .font(.caption2)
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
            SectionTitle("Details")
            MetricRows(rows: [
                .plain("Local IP:", monitor.localIP),
                .plain("Interfaces:", monitor.interfaceNames.isEmpty ? "—" : monitor.interfaceNames.joined(separator: ", ")),
                .swatch("Peak download:", NetworkFormat.rate(monitor.peakDownBytesPerSec), Theme.blue),
                .swatch("Peak upload:", NetworkFormat.rate(monitor.peakUpBytesPerSec), Theme.amber),
                .plain("Downloaded (session):", NetworkFormat.bytes(Double(monitor.sessionReceived))),
                .plain("Uploaded (session):", NetworkFormat.bytes(Double(monitor.sessionSent)))
            ])
        }
        .task { monitor.refreshLocalIP() }
    }

    private func rateTile(title: String, symbol: String, value: Double, color: Color) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Label(title, systemImage: symbol)
                .font(.system(size: 11, weight: .semibold, design: .rounded))
                .foregroundStyle(.secondary)
            Text(NetworkFormat.rate(value))
                .font(.system(size: 17, weight: .bold, design: .rounded))
                .monospacedDigit()
                .foregroundStyle(color)
                .lineLimit(1)
                .minimumScaleFactor(0.7)
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.secondary.opacity(0.12))
        .clipShape(.rect(cornerRadius: 8))
    }
}
