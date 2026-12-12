import SwiftUI

struct UpdateNotice: View {
    var inMenu = false
    @Environment(\.openWindow) private var openWindow
    @Bindable private var feed = UpdateChecker.shared

    var body: some View {
        if inMenu {
            notice
        } else {
            notice.sheet(item: $feed.selection) { release in
                UpdateSheet(release: release, current: feed.current)
            }
        }
    }

    @ViewBuilder private var notice: some View {
        if let release = feed.available {
            Button {
                if inMenu {
                    openWindow(id: "main")
                    NSApp.activate()
                }
                if feed.selection == nil { feed.selection = release }
            } label: {
                Label("v\(release.id) disponible", systemImage: "arrow.down.circle.fill")
                    .font(.caption)
                    .foregroundStyle(Theme.amber)
                    .lineLimit(1)
            }
            .buttonStyle(.plain)
            .help("Ver novedades y opciones de actualización")
        }
    }
}

private struct UpdateSheet: View {
    let release: UpdateRelease
    let current: String
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL
    @State private var model = UpdateSheetModel()

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Label("Actualización disponible", systemImage: "arrow.down.circle")
                .font(.title2.bold())
            Text("MT3K Mac Tools   v\(current) → v\(release.id)")
                .font(.headline.monospacedDigit())
            Divider()
            ScrollView {
                Text(verbatim: release.notes)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(height: 170)
            if model.checked {
                actions
            } else {
                ProgressView("Comprobando la firma…")
            }
        }
        .frame(width: 440, alignment: .leading)
        .padding(24)
        .interactiveDismissDisabled(!model.phase.canDismiss)
        .task { await model.checkSignature() }
    }

    @ViewBuilder private var actions: some View {
        let action = release.action(developerID: model.identity != nil)
        switch action {
        case .source:
            Text("Compilaste la app desde el código: actualiza con git pull y ./bundle.sh")
                .textSelection(.enabled)
        case .patreon:
            Text("Este release no trae instalador automático.")
                .foregroundStyle(.secondary)
        case .install:
            status
        }
        HStack {
            Spacer()
            if model.phase.canCancel {
                Button(model.phase == .verifying ? "Cancelar verificación" : "Cancelar descarga") {
                    model.cancel()
                    if model.phase == .verifying { dismiss() }
                }
                .keyboardShortcut(.cancelAction)
            } else if model.phase.canDismiss {
                Button("Cerrar") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                if action == .install && !model.phase.busy {
                    Button("Instalar y reiniciar") { model.install(release) }
                        .buttonStyle(.borderedProminent)
                } else if action == .patreon {
                    Button("Conseguirla en Patreon") { openURL(UpdateChecker.downloadURL) }
                        .buttonStyle(.borderedProminent)
                }
            }
        }
    }

    @ViewBuilder private var status: some View {
        switch model.phase {
        case .idle:
            Text("La app se cerrará y volverá a abrirse después de verificar la descarga.")
                .foregroundStyle(.secondary)
        case let .downloading(bytes, total):
            let label = "Descargando… \(ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file))"
            if let total, total > 0 {
                ProgressView(label, value: Double(bytes), total: Double(total))
            } else {
                ProgressView(label)
            }
        case .verifying: ProgressView("Verificando la actualización…")
        case .installing: ProgressView("Instalando…")
        case .restarting: Text("Actualización instalada. Si no se reinicia en un minuto, cierra y abre la app.")
        case let .failed(message):
            Label(message, systemImage: "exclamationmark.triangle").foregroundStyle(Theme.amber)
        }
    }
}

@MainActor @Observable
private final class UpdateSheetModel {
    private(set) var identity: UpdateIdentity?
    private(set) var checked = false
    private(set) var phase = UpdatePhase.idle
    private var task: Task<Void, Never>?

    func checkSignature() async {
        identity = await Task.detached { UpdateVerification.runningIdentity() }.value
        checked = true
    }

    func cancel() {
        if phase.canCancel { task?.cancel() }
    }

    func install(_ release: UpdateRelease) {
        guard task == nil, let identity, !phase.busy else { return }
        let installer = UpdateInstaller(identity: identity, destination: Bundle.main.bundleURL)
        phase = phase.next(.downloading(received: 0, total: release.installer?.size))
        task = Task {
            defer { task = nil }
            do {
                try await installer.install(release) { next in
                    if Task.isCancelled { return }
                    self.phase = self.phase.next(next)
                }
                NSApp.terminate(nil)
            } catch {
                let message = (error as? UpdateError ?? .disk).localizedDescription
                phase = phase.next(Task.isCancelled ? .idle : .failed(message))
            }
        }
    }
}
