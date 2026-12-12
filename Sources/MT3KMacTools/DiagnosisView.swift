import SwiftUI
import AppKit

struct DiagnosisView: View {
    @State private var session = DiagnosisSession()
    @State private var mode = DiagnosisMode.mac
    @State private var apps: [NSRunningApplication] = []
    @State private var selected: Int32?
    @State private var destination = "https://" + ConnectionCheck.presets[0]
    @State private var custom = ""

    private var target: DiagnosisTarget? {
        switch mode {
        case .mac:
            return DiagnosisTarget(mode: mode)
        case .app:
            guard let app = apps.first(where: { $0.processIdentifier == selected }),
                  let launch = app.launchDate else { return nil }
            return DiagnosisTarget(mode: mode, pid: selected, launch: launch)
        case .internet:
            guard let url = ConnectionCheck.destination(destination.isEmpty ? custom : destination) else { return nil }
            return DiagnosisTarget(mode: mode, url: url)
        }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                controls
                if let error = session.error {
                    Label(error, systemImage: "exclamationmark.triangle").foregroundStyle(Theme.amber)
                }
                if let sample = session.deep {
                    VStack(alignment: .leading, spacing: 6) {
                        Label("Hilo principal · Experimental", systemImage: "waveform").font(.headline)
                        Text(sample.summary)
                        Text("Estimación por símbolos, independiente de la medición de 30 s. Puede incluir esperas no reconocidas.")
                            .foregroundStyle(Theme.textSecondary)
                    }
                    .diagnosisCard()
                }
                if !session.running {
                    if let report = session.result {
                        DiagnosisResults(report: report, previous: session.previous,
                                         repeatAction: { session.start(report.window.target, comparing: true) },
                                         save: session.export)
                    } else {
                        instructions
                    }
                }
            }
            .padding(20)
        }
        .onAppear(perform: autostart)
        .onDisappear { session.cancel() }
        .onChange(of: mode) {
            session.clear()
            if mode == .app && !session.running { refreshApps() }
        }
        .onChange(of: selected) { session.clear() }
        .onChange(of: destination) { session.clear() }
        .onChange(of: custom) { session.clear() }
    }

    private func autostart() {
        guard let request = session.takeAutostart() else { return }
        var sample = false
        switch request {
        case .system:
            mode = .mac
        case .internet:
            mode = .internet
            destination = "https://" + ConnectionCheck.presets[0]
        case .app(let bundle, let deep):
            mode = .app
            refreshApps()
            guard let app = apps.first(where: { $0.bundleIdentifier == bundle }) else { return }
            selected = app.processIdentifier
            sample = deep
        }
        guard let target else { return }
        if sample {
            session.profile(target)
        } else {
            session.start(target)
        }
    }

    private var controls: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 12) {
                Image(systemName: "waveform.path.ecg")
                    .font(.system(size: 32)).foregroundStyle(Theme.gradient)
                VStack(alignment: .leading, spacing: 2) {
                    Text("DIAGNÓSTICO").font(.caption.bold()).tracking(1).foregroundStyle(Theme.accent)
                    Text("¿Por qué va lenta?").font(.title2.bold())
                }
                Spacer()
                if !session.running {
                    Button { if let target { session.start(target) } } label: {
                        Label("Medir 30 s", systemImage: "play.fill")
                    }
                    .buttonStyle(.borderedProminent).controlSize(.large)
                    .disabled(target == nil)
                }
            }
            VStack(alignment: .leading, spacing: 10) {
                Picker("Qué medir", selection: $mode) {
                    ForEach(DiagnosisMode.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }
                .pickerStyle(.segmented).labelsHidden()
                if mode == .app { appSelector }
                if mode == .internet { internetSelector }
            }
            .disabled(session.running)
            if session.running { progress }
        }
        .diagnosisCard()
    }

    private func refreshApps() {
        apps = NSWorkspace.shared.runningApplications.filter {
            $0.activationPolicy == .regular && !$0.isTerminated && $0.launchDate != nil
        }.sorted { ($0.localizedName ?? "").localizedStandardCompare($1.localizedName ?? "") == .orderedAscending }
        if !apps.contains(where: { $0.processIdentifier == selected }) { selected = nil }
    }

    private var appSelector: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Picker("Aplicación", selection: $selected) {
                    Text("Elige una app abierta").tag(Int32?.none)
                    ForEach(apps, id: \.processIdentifier) { app in
                        HStack {
                            if let icon = app.icon {
                                Image(nsImage: icon).resizable().frame(width: 16, height: 16)
                            }
                            Text(app.localizedName ?? "App").lineLimit(1)
                        }
                        .tag(Optional(app.processIdentifier))
                    }
                }
                .labelsHidden()
                Button("Actualizar lista", systemImage: "arrow.clockwise", action: refreshApps)
                    .labelStyle(.iconOnly).help("Actualizar apps abiertas")
                Button("Muestra profunda (10 s)") {
                    if let target { session.profile(target) }
                }
                .disabled(target == nil)
            }
            Text("Experimental · La muestra profunda analiza el hilo principal mientras usas la app. El archivo temporal se elimina al terminar.")
                .font(.callout).foregroundStyle(Theme.textSecondary)
        }
    }

    private var internetSelector: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Picker("Destino", selection: $destination) {
                    ForEach(ConnectionCheck.presets, id: \.self) { Text($0).tag("https://" + $0) }
                    Text("Otro sitio…").tag("")
                }
                .frame(maxWidth: 320)
                if destination.isEmpty {
                    TextField("https://ejemplo.com", text: $custom).textFieldStyle(.roundedBorder)
                }
            }
            if let url = target?.url {
                Text("Se enviarán 5 solicitudes HEAD a \(url.absoluteString)").textSelection(.enabled)
            } else {
                Text("Usa una URL HTTPS pública sin credenciales, con el puerto estándar.").foregroundStyle(Theme.amber)
            }
        }
    }

    private var progress: some View {
        VStack(alignment: .leading, spacing: 10) {
            if !session.sampling { ProgressView(value: Double(session.progress), total: 15) }
            HStack {
                if session.sampling {
                    ProgressView().controlSize(.small)
                    Text("Usa la app mientras se analiza el hilo principal…")
                } else {
                    Text(session.progress == 15 ? "Preparando el resumen…" : "Midiendo · \(session.progress * 2) de 30 s")
                        .monospacedDigit()
                    if !session.marks.isEmpty {
                        Label("\(session.marks.count)", systemImage: "flag.fill").foregroundStyle(Theme.amber)
                    }
                    Spacer()
                    Button("Lo noté ahora", systemImage: "flag") { session.mark() }
                        .disabled(session.progress == 15)
                }
                Button("Cancelar", role: .cancel) { session.cancel() }.keyboardShortcut(.cancelAction)
            }
        }
    }

    private var instructions: some View {
        VStack(alignment: .leading, spacing: 12) {
            Label("Reproduce la pausa", systemImage: "clock").font(.headline)
            Text("Inicia la medición y trabaja como de costumbre. Pulsa «Lo noté ahora» si vuelve a ocurrir.")
            Divider()
            Label("Compara un solo cambio", systemImage: "arrow.left.arrow.right").font(.headline)
            Text("Verás CPU, presión de memoria y actividad de swap. Después podrás repetir la prueba y comparar ambas ventanas.")
            Text("Los resultados se quedan en memoria. Solo se guarda un resumen si lo exportas.")
                .foregroundStyle(Theme.textSecondary)
        }
        .diagnosisCard()
    }
}

extension View {
    func diagnosisCard() -> some View {
        padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Theme.bgCard, in: .rect(cornerRadius: 12))
            .overlay(RoundedRectangle(cornerRadius: 12).stroke(Theme.border, lineWidth: 1))
    }
}
