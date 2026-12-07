// UI del Charge Limit nativo de macOS: se muestra cuando el helper SMC no puede
// controlar la carga y macOS (26.4+, Apple silicon) ya lleva el límite por su cuenta.
// También hostea BatteryActionCard para mantener BatteryGuardView bajo el límite de líneas.
import SwiftUI

/// Sección que sustituye a los controles de Battery Guard en modo `nativeOnly`:
/// muestra el límite de macOS, abre Ajustes de Batería y ofrece quitar el helper
/// permanente si quedó instalado.
struct NativeChargeLimitSection: View {
    let limit: Int?
    let daemonInstalled: Bool
    let busy: Bool
    let onOpenSettings: () -> Void
    let onRemoveHelper: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .center, spacing: 16) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(limit.map { "\($0)%" } ?? "—")
                        .font(.system(size: 42, weight: .bold, design: .rounded))
                    Text("Límite de carga de macOS")
                        .font(.caption)
                        .foregroundColor(Theme.textSecondary)
                }
                Spacer()
                BadgePill(text: "Charge Limit nativo", color: Theme.blue)
            }

            Text("macOS gestiona el límite de carga por su cuenta y las llaves SMC que usaba Battery Guard ya no existen en este equipo, así que el Guard no se ofrece aquí.")
                .font(.caption)
                .foregroundColor(Theme.textSecondary)

            if daemonInstalled {
                Text("El helper permanente de MT3K quedó instalado pero ya no hace falta; puedes removerlo.")
                    .font(.caption)
                    .foregroundColor(Theme.textSecondary)
            }

            LazyVGrid(columns: [GridItem(.adaptive(minimum: 220), spacing: 10)], spacing: 10) {
                BatteryActionCard(
                    title: "Ajustes de Batería",
                    detail: "Abre el panel nativo de Apple con Charge Limit y Optimized Battery Charging.",
                    symbol: "gearshape.fill",
                    color: Theme.blue,
                    busy: false
                ) {
                    onOpenSettings()
                }
                if daemonInstalled {
                    BatteryActionCard(
                        title: "Remover helper",
                        detail: "Quita el helper permanente de MT3K: macOS ya lleva el límite sin él.",
                        symbol: "trash.fill",
                        color: Theme.sevCritical,
                        busy: busy
                    ) {
                        onRemoveHelper()
                    }
                }
            }
        }
    }
}

extension BatteryGuardView {
    /// Texto del badge de control; en `nativeOnly` indica que el límite lo lleva macOS.
    var controlBadgeText: String {
        switch state.controlMode {
        case .nativeOnly:
            return "Límite de macOS"
        case .guardAvailable, .unavailable:
            return state.probe.hasModernControl ? "Control compatible" : (state.probe.bclm ? "Límite legacy" : "Sin control")
        }
    }

    var controlBadgeColor: Color {
        switch state.controlMode {
        case .nativeOnly:
            return Theme.blue
        case .guardAvailable, .unavailable:
            return state.probe.hasModernControl || state.probe.bclm ? Theme.green : Theme.amber
        }
    }

    /// Tarjeta "Control de carga" del panel Estado; en `nativeOnly` el control lo lleva macOS.
    var chargeControlCard: BatteryMetricCard {
        if state.controlMode == .nativeOnly {
            return BatteryMetricCard(
                title: "Control de carga",
                value: "macOS",
                detail: "Charge Limit nativo",
                color: Theme.blue,
                symbol: "bolt.slash.fill"
            )
        }
        return BatteryMetricCard(
            title: "Control de carga",
            value: state.probe.chargeInhibit ? "OK" : "No",
            detail: state.probe.chargingInhibited ? "Carga pausada" : "Carga permitida",
            color: state.probe.chargeInhibit ? Theme.green : Theme.amber,
            symbol: "bolt.slash.fill"
        )
    }

    /// Tarjeta "Límite legacy" del panel Estado; en `nativeOnly` no aplica en este equipo.
    var legacyLimitCard: BatteryMetricCard {
        if state.controlMode == .nativeOnly {
            return BatteryMetricCard(
                title: "Límite legacy",
                value: "No aplica",
                detail: "No aplica en este equipo",
                color: Theme.textSecondary,
                symbol: "cpu.fill"
            )
        }
        return BatteryMetricCard(
            title: "Límite legacy",
            value: state.probe.bclm ? "\(state.probe.bclmValue)%" : "No aplica",
            detail: state.probe.bclm ? "Intel antiguo" : "Apple Silicon usa control SMC",
            color: state.probe.bclm ? Theme.green : Theme.textSecondary,
            symbol: "cpu.fill"
        )
    }
}

/// Card de acción del panel Battery (la usan BatteryGuardView y NativeChargeLimitSection).
struct BatteryActionCard: View {
    let title: String
    let detail: String
    let symbol: String
    let color: Color
    let busy: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(alignment: .top, spacing: 10) {
                if busy {
                    ProgressView().controlSize(.small).tint(color)
                        .frame(width: 26)
                } else {
                    Image(systemName: symbol)
                        .font(.title3)
                        .foregroundColor(color)
                        .frame(width: 26)
                }
                VStack(alignment: .leading, spacing: 3) {
                    Text(title)
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundColor(.primary)
                        .lineLimit(2)
                        .minimumScaleFactor(0.86)
                        .frame(height: 34, alignment: .topLeading)
                    Text(detail)
                        .font(.caption2)
                        .foregroundColor(Theme.textSecondary)
                        .lineLimit(3)
                        .truncationMode(.tail)
                        .frame(height: 42, alignment: .topLeading)
                }
                Spacer(minLength: 0)
            }
            .padding(12)
            .frame(maxWidth: .infinity, minHeight: 108, maxHeight: 108, alignment: .topLeading)
            .background(color.opacity(0.10))
            .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(color.opacity(0.30)))
            .clipShape(.rect(cornerRadius: 8))
        }
        .buttonStyle(.plain)
        .disabled(busy)
    }
}
