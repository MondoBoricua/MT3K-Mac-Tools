// MT3K Flow — vista principal y contenido del menu bar.
import AppKit
import ApplicationServices
import AVFoundation
import IOKit.hid
import Security
import SwiftUI
import UniformTypeIdentifiers

struct FlowView: View {
    @EnvironmentObject var flow: FlowState
    @AppStorage("flowProvider") private var provider: FlowProvider = .local
    @AppStorage("flowLanguage") private var language: FlowLanguage = .automatic
    @AppStorage("flowCleanupEnabled") private var cleanupEnabled = true
    @AppStorage("flowMenuBarEnabled") private var flowEnabled = false
    @AppStorage("flowLocalModelID") private var localModelID = "argmaxinc/whisperkit-coreml"
    @AppStorage("flowGroqModel") private var groqModel = FlowProvider.groqDefaultModel
    @AppStorage("flowOpenAIModel") private var openAIModel = FlowProvider.openAIDefaultModel
    @State private var cloudAPIKey = ""
    @State private var capturingHotkey = false
    @State private var hotkeyMonitor: Any?
    @State private var selectedHistoryID: String?
    @State private var correctionText = ""
    @State private var historySearch = ""
    @State private var historyLimit = FlowView.historyPageSize
    @State private var newReplacementFrom = ""
    @State private var newReplacementTo = ""
    @State private var fileDropTargeted = false

    private static let historyPageSize = 8

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                header
                statusGrid
                statsPanel
                quickStartPanel
                filePanel
                settingsPanel
                providerPanel
                historyPanel
                dictionaryPanel
            }
            .padding(20)
            .frame(maxWidth: .infinity, alignment: .topLeading)
        }
        .task {
            flow.refreshPermissions()
            flow.cleanupEnabled = cleanupEnabled
            flow.configureTranscription(provider: provider, model: provider == .groq ? groqModel : openAIModel, language: language)
            flow.applyProvider(provider)
            flow.setFlowActive(flowEnabled)
            flow.loadHistory()
        }
        .onDisappear { stopHotkeyCapture() }
        .onChange(of: cleanupEnabled) { flow.cleanupEnabled = cleanupEnabled }
        .onChange(of: provider) {
            cloudAPIKey = ""
            flow.configureTranscription(provider: provider, model: provider == .groq ? groqModel : openAIModel, language: language)
            flow.applyProvider(provider)
        }
        .onChange(of: language) {
            flow.configureTranscription(provider: provider, model: provider == .groq ? groqModel : openAIModel, language: language)
        }
        .onChange(of: groqModel) {
            flow.configureTranscription(provider: provider, model: provider == .groq ? groqModel : openAIModel, language: language)
        }
        .onChange(of: openAIModel) {
            flow.configureTranscription(provider: provider, model: provider == .groq ? groqModel : openAIModel, language: language)
        }
        .onChange(of: flowEnabled) {
            flow.setFlowActive(flowEnabled)
        }
    }

    private var header: some View {
        HStack(alignment: .top, spacing: 16) {
            FlowIconMark(size: 76)
            VStack(alignment: .leading, spacing: 6) {
                Text("MT3K FLOW")
                    .font(.system(size: 11, weight: .bold))
                    .tracking(1)
                    .foregroundStyle(Theme.accent)
                Text("Dictado nativo para macOS")
                    .font(.title2)
                    .bold()
                Text("Hotkey, captura de audio, transcripción local/cloud, limpieza y pegado cross-app desde la suite.")
                    .foregroundStyle(Theme.textSecondary)
                    .font(.subheadline)
            }
            Spacer()
            Button {
                flowEnabled.toggle()
                flow.setFlowActive(flowEnabled)
            } label: {
                Label(flowEnabled ? "Flow activo" : "Activar Flow", systemImage: flowEnabled ? "mic.fill" : "mic")
                    .font(.system(size: 12, weight: .bold))
                    .padding(.horizontal, 10)
                    .padding(.vertical, 7)
                    .foregroundStyle(flowEnabled ? Theme.green : Theme.accent)
                    .background((flowEnabled ? Theme.green : Theme.accent).opacity(0.13))
                    .clipShape(.rect(cornerRadius: 8))
                    .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder((flowEnabled ? Theme.green : Theme.accent).opacity(0.35)))
            }
            .buttonStyle(.plain)
            .help(flowEnabled ? "Ocultar Flow del menu bar" : "Mostrar Flow en el menu bar para dictar")
            FlowStatusBadge(title: flow.permissionsReady ? "Permisos listos" : "Permisos pendientes",
                            symbol: flow.permissionsReady ? "checkmark.shield.fill" : "exclamationmark.triangle.fill",
                            color: flow.permissionsReady ? Theme.green : Theme.amber)
        }
        .padding(20)
        .background(Theme.bgCard)
        .overlay(Rectangle().frame(width: 4).foregroundStyle(Theme.accent), alignment: .leading)
        .clipShape(.rect(cornerRadius: 12))
    }

    private var statusGrid: some View {
        Group {
            if flow.permissionsReady {
                FlowPanel(title: "Permisos", symbol: "checkmark.shield.fill") {
                    HStack(spacing: 8) {
                        FlowMiniPermission(title: "Mic", ok: true)
                        FlowMiniPermission(title: "AX", ok: true)
                        FlowMiniPermission(title: "Input", ok: true)
                        Spacer()
                        Button("Revisar permisos") {
                            flow.refreshPermissions()
                        }
                        .buttonStyle(.borderless)
                        .font(.caption)
                    }
                }
            } else {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 210), spacing: 10)], spacing: 10) {
                    FlowPermissionCard(
                        title: "Micrófono",
                        detail: flow.micPermission.rawValue,
                        symbol: "mic.fill",
                        state: flow.micPermission,
                        request: { Task { await flow.requestMicrophone() } },
                        openSettings: { flow.openPrivacyPane(.microphone) }
                    )
                    FlowPermissionCard(
                        title: "Accessibility",
                        detail: flow.accessibilityPermission.rawValue,
                        symbol: "cursorarrow.motionlines",
                        state: flow.accessibilityPermission,
                        request: { flow.requestAccessibility() },
                        openSettings: { flow.openPrivacyPane(.accessibility) }
                    )
                    FlowPermissionCard(
                        title: "Input Monitoring",
                        detail: flow.inputMonitoringPermission.rawValue,
                        symbol: "keyboard.fill",
                        state: flow.inputMonitoringPermission,
                        request: { flow.requestInputMonitoring() },
                        openSettings: { flow.openPrivacyPane(.inputMonitoring) }
                    )
                }
            }
        }
    }

    private var quickStartPanel: some View {
        FlowPanel(title: "Prueba de captura", symbol: "waveform") {
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 14) {
                    ZStack(alignment: .leading) {
                        RoundedRectangle(cornerRadius: 8)
                            .fill(Color.white.opacity(0.08))
                        RoundedRectangle(cornerRadius: 8)
                            .fill(Theme.accent)
                            .frame(width: max(8, 240 * flow.micLevel))
                    }
                    .frame(width: 240, height: 14)

                    Text(flow.isRecording ? "Grabando..." : flow.lastClipDuration)
                        .font(.system(size: 13, weight: .semibold, design: .rounded))
                        .monospacedDigit()
                        .foregroundStyle(flow.isRecording ? Theme.accent : Theme.textSecondary)

                    Spacer()
                }

                Text(flow.status)
                    .font(.caption)
                    .foregroundStyle(Theme.textSecondary)

                LazyVGrid(columns: [GridItem(.adaptive(minimum: 180), spacing: 10)], spacing: 10) {
                    FlowActionButton(
                        title: flow.isRecording ? "Detener prueba" : "Probar micrófono",
                        symbol: flow.isRecording ? "stop.fill" : "record.circle",
                        color: flow.isRecording ? .red : Theme.accent,
                        action: { flow.toggleMicTest() }
                    )

                    FlowActionButton(
                        title: "Mostrar archivo",
                        symbol: "folder.fill",
                        color: Theme.blue,
                        action: { flow.revealLastClip() }
                    )
                    .disabled(flow.lastClipPath.isEmpty)
                }
            }
        }
    }

    private var settingsPanel: some View {
        FlowPanel(title: "Configuración", symbol: "slider.horizontal.3") {
            Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 12) {
                GridRow {
                    Text("Provider").foregroundStyle(Theme.textSecondary)
                    Picker("Provider", selection: $provider) {
                        ForEach(FlowProvider.allCases) { item in
                            Text(item.rawValue).tag(item)
                        }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                }

                GridRow {
                    Text("Idioma").foregroundStyle(Theme.textSecondary)
                    Picker("Idioma", selection: $language) {
                        ForEach(FlowLanguage.allCases) { item in
                            Text(item.rawValue).tag(item)
                        }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                }

                GridRow {
                    Text("Hotkey").foregroundStyle(Theme.textSecondary)
                    HStack(spacing: 10) {
                        Text(capturingHotkey ? "Presiona una combinación..." : flow.currentHotkey.display)
                            .font(.system(size: 13, weight: .semibold, design: .rounded))
                            .monospaced()
                            .frame(minWidth: 180, alignment: .leading)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 7)
                            .background(Color.white.opacity(0.06))
                            .clipShape(.rect(cornerRadius: 8))
                        Button(capturingHotkey ? "Cancel" : "Cambiar") {
                            capturingHotkey ? stopHotkeyCapture() : startHotkeyCapture()
                        }
                        .buttonStyle(.bordered)
                    }
                }

                GridRow {
                    Text("Opciones").foregroundStyle(Theme.textSecondary)
                    HStack(spacing: 14) {
                        Toggle("Limpieza con gemma3:1b (Ollama)", isOn: $cleanupEnabled)
                        Toggle("Activar Flow en menu bar", isOn: $flowEnabled)
                    }
                }
            }
            .font(.system(size: 13, weight: .medium))

            Text(flow.hotkeyStatus)
                .font(.caption)
                .foregroundStyle(Theme.textSecondary)
        }
    }

    private func startHotkeyCapture() {
        stopHotkeyCapture()
        capturingHotkey = true
        flow.hotkeyStatus = "Presiona la nueva combinación de teclas."
        hotkeyMonitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown]) { event in
            guard let hotkey = FlowHotkey.from(event: event) else { return nil }
            flow.updateHotkey(hotkey, flowActive: flowEnabled)
            stopHotkeyCapture()
            return nil
        }
    }

    private func stopHotkeyCapture() {
        capturingHotkey = false
        if let hotkeyMonitor {
            NSEvent.removeMonitor(hotkeyMonitor)
            self.hotkeyMonitor = nil
        }
    }

    @ViewBuilder
    private var providerPanel: some View {
        if provider == .local {
            localKitPanel
        } else {
            cloudProviderPanel
        }
    }

    private var localKitPanel: some View {
        FlowPanel(title: "Provider local", symbol: "externaldrive.badge.person.crop") {
            VStack(alignment: .leading, spacing: 12) {
                HStack(alignment: .firstTextBaseline, spacing: 12) {
                    Text("Flow transcribe local con WhisperKit (\(flow.localModelVariant)) y limpia con gemma3:1b. 100% offline. Se activa al elegir el provider Local.")
                        .font(.caption)
                        .foregroundStyle(Theme.textSecondary)
                    Spacer()
                }

                Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 10) {
                    GridRow {
                        Text("Hugging Face").foregroundStyle(Theme.textSecondary)
                        TextField("argmaxinc/whisperkit-coreml", text: $localModelID)
                            .textFieldStyle(.roundedBorder)
                            .frame(maxWidth: 360)
                    }
                }
                .font(.system(size: 13, weight: .medium))

                Text(flow.localModelStatus)
                    .font(.caption)
                    .foregroundStyle(Theme.textSecondary)

                LazyVGrid(columns: [GridItem(.adaptive(minimum: 190), spacing: 10)], spacing: 10) {
                    FlowActionButton(title: "Abrir modelo", symbol: "arrow.up.right.square.fill", color: Theme.blue) {
                        flow.openHuggingFaceModel(localModelID)
                    }
                    FlowActionButton(
                        title: flow.localModelLoading ? "Descargando…" : "Descargar modelo",
                        symbol: flow.localModelLoading ? "arrow.triangle.2.circlepath" : "arrow.down.circle.fill",
                        color: Theme.green
                    ) {
                        Task { await flow.preloadLocalModel() }
                    }
                    .disabled(flow.localModelLoading)
                }
            }
        }
    }

    private var cloudProviderPanel: some View {
        FlowPanel(title: "Provider cloud", symbol: "cloud.fill") {
            VStack(alignment: .leading, spacing: 12) {
                FlowStatusBadge(
                    title: provider.rawValue,
                    symbol: provider == .groq ? "bolt.fill" : "sparkles",
                    color: provider == .groq ? Theme.amber : Theme.blue
                )

                Text(flow.providerStatus)
                    .font(.caption)
                    .foregroundStyle(Theme.textSecondary)

                Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 10) {
                    GridRow {
                        Text("Modelo").foregroundStyle(Theme.textSecondary)
                        TextField(provider == .groq ? FlowProvider.groqDefaultModel : FlowProvider.openAIDefaultModel, text: cloudModelBinding)
                            .textFieldStyle(.roundedBorder)
                            .frame(maxWidth: 320)
                    }
                    GridRow {
                        Text("API key").foregroundStyle(Theme.textSecondary)
                        VStack(alignment: .leading, spacing: 6) {
                            SecureField(apiKeyPlaceholder, text: $cloudAPIKey)
                                .textFieldStyle(.roundedBorder)
                                .frame(maxWidth: 360)
                            Text(apiKeyStatus)
                                .font(.caption)
                                .foregroundStyle(apiKeySaved ? Theme.green : Theme.textSecondary)
                        }
                    }
                }
                .font(.system(size: 13, weight: .medium))

                LazyVGrid(columns: [GridItem(.adaptive(minimum: 190), spacing: 10)], spacing: 10) {
                    FlowActionButton(title: "Guardar API key", symbol: "lock.fill", color: Theme.green) {
                        flow.saveAPIKey(cloudAPIKey, for: provider)
                        cloudAPIKey = ""
                    }
                    FlowActionButton(title: "Abrir API keys", symbol: "key.fill", color: Theme.blue) {
                        flow.openProviderConsole(provider)
                    }
                    FlowActionButton(title: "Borrar API key", symbol: "trash.fill", color: .red) {
                        flow.deleteAPIKey(for: provider)
                    }
                    .disabled(!apiKeySaved)
                    FlowActionButton(title: "Usar local", symbol: "externaldrive.fill", color: Theme.green) {
                        provider = .local
                    }
                }
            }
        }
    }

    private var cloudModelBinding: Binding<String> {
        Binding(
            get: { provider == .groq ? groqModel : openAIModel },
            set: { value in
                if provider == .groq {
                    groqModel = value
                } else {
                    openAIModel = value
                }
            }
        )
    }

    private var apiKeySaved: Bool {
        provider == .groq ? flow.groqKeySaved : flow.openAIKeySaved
    }

    private var apiKeyStatus: String {
        if apiKeySaved {
            return "\(provider.rawValue) API key guardada en Keychain."
        }
        return "Pega aquí la API key de \(provider.rawValue). No se muestra ni se guarda en texto plano."
    }

    private var apiKeyPlaceholder: String {
        provider == .groq ? "gsk_..." : "sk-..."
    }

    private var statsPanel: some View {
        let stats = FlowStats.compute(flow.history)
        return FlowPanel(title: "Tu dictado", symbol: "chart.bar.fill") {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 190), spacing: 10)], spacing: 10) {
                FlowStatTile(value: "\(stats.todayWords)", label: "palabras hoy", detail: "\(stats.todayDictations) dictados", color: Theme.accent)
                FlowStatTile(value: "\(stats.words)", label: "palabras en history", detail: "\(stats.dictations) dictados", color: Theme.blue)
                FlowStatTile(value: stats.wordsPerMinute > 0 ? "\(stats.wordsPerMinute)" : "—", label: "palabras por minuto", detail: "hablando", color: Theme.amber)
                FlowStatTile(
                    value: FlowStats.durationLabel(minutes: stats.savedMinutes),
                    label: "ahorrados",
                    detail: "frente a teclear a \(Int(FlowStats.typingWordsPerMinute)) ppm",
                    color: Theme.green
                )
            }
        }
    }

    private var filePanel: some View {
        FlowPanel(title: "Transcribir un archivo", symbol: "doc.badge.arrow.up.fill") {
            VStack(alignment: .leading, spacing: 10) {
                Text("Audio o video (notas de voz, grabaciones de OBS, reuniones). Usa el provider e idioma de arriba; el texto queda en history y en el portapapeles.")
                    .font(.caption)
                    .foregroundStyle(Theme.textSecondary)

                HStack(spacing: 10) {
                    if flow.fileTranscriptionBusy {
                        ProgressView().controlSize(.small)
                    }
                    Text(flow.fileTranscriptionStatus)
                        .font(.caption)
                        .foregroundStyle(Theme.textSecondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .padding(12)
                .background(Color.white.opacity(fileDropTargeted ? 0.12 : 0.045))
                .clipShape(.rect(cornerRadius: 10))
                .overlay(
                    RoundedRectangle(cornerRadius: 10)
                        .strokeBorder(style: StrokeStyle(lineWidth: 1, dash: [5, 4]))
                        .foregroundStyle(fileDropTargeted ? Theme.accent : Theme.border.opacity(0.6))
                )

                LazyVGrid(columns: [GridItem(.adaptive(minimum: 180), spacing: 10)], spacing: 10) {
                    if flow.fileTranscriptionBusy {
                        FlowActionButton(title: "Cancelar", symbol: "xmark.circle.fill", color: .red) {
                            flow.cancelFileTranscription()
                        }
                    } else {
                        FlowActionButton(title: "Elegir archivo…", symbol: "folder.badge.plus", color: Theme.accent) {
                            chooseFileToTranscribe()
                        }
                    }
                }
            }
        }
        .dropDestination(for: URL.self) { urls, _ in
            guard let url = urls.first, !flow.fileTranscriptionBusy else { return false }
            flow.transcribeFile(url)
            return true
        } isTargeted: { fileDropTargeted = $0 }
    }

    private func chooseFileToTranscribe() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.audio, .movie]
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        panel.prompt = "Transcribir"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        flow.transcribeFile(url)
    }

    private var filteredHistory: [FlowHistoryEntry] {
        FlowHistoryQuery.filter(flow.history, matching: historySearch)
    }

    private var historyPanel: some View {
        let matches = filteredHistory
        return FlowPanel(title: "History y aprendizaje", symbol: "clock.arrow.circlepath") {
            VStack(alignment: .leading, spacing: 12) {
                Text("Corrige el texto final cuando Flow se equivoque. La corrección se guarda en history y aprende pares para reemplazos futuros.")
                    .font(.caption)
                    .foregroundStyle(Theme.textSecondary)

                HStack(spacing: 10) {
                    TextField("Buscar en \(flow.history.count) dictados", text: $historySearch)
                        .textFieldStyle(.roundedBorder)
                        .frame(maxWidth: 320)
                        .onChange(of: historySearch) { historyLimit = Self.historyPageSize }
                    Spacer()
                    Button {
                        exportHistory()
                    } label: {
                        Label("Exportar Markdown", systemImage: "square.and.arrow.up")
                    }
                    .buttonStyle(.bordered)
                    .disabled(flow.history.isEmpty)
                }

                Text(flow.historyStatus)
                    .font(.caption)
                    .foregroundStyle(Theme.textSecondary)

                if flow.history.isEmpty {
                    ContentUnavailableView("Sin dictados todavía", systemImage: "text.bubble", description: Text("Cuando Flow transcriba, las entradas aparecerán aquí para corregir palabras."))
                        .frame(maxWidth: .infinity, minHeight: 120)
                } else if matches.isEmpty {
                    Text("Ningún dictado contiene \"\(historySearch)\".")
                        .font(.caption)
                        .foregroundStyle(Theme.textSecondary)
                } else {
                    LazyVStack(spacing: 8) {
                        ForEach(matches.prefix(historyLimit)) { entry in
                            FlowHistoryRow(
                                entry: entry,
                                isSelected: selectedHistoryID == entry.id,
                                correctionText: selectedHistoryID == entry.id ? $correctionText : .constant(entry.cleaned),
                                select: {
                                    selectedHistoryID = entry.id
                                    correctionText = entry.cleaned
                                },
                                save: {
                                    flow.updateHistoryCorrection(entry, cleaned: correctionText)
                                },
                                copy: { flow.copyToClipboard(entry) },
                                delete: {
                                    flow.deleteHistoryEntry(entry)
                                    if selectedHistoryID == entry.id {
                                        selectedHistoryID = nil
                                        correctionText = ""
                                    }
                                }
                            )
                        }
                    }
                    if matches.count > historyLimit {
                        Button("Ver \(min(Self.historyPageSize * 3, matches.count - historyLimit)) más (\(matches.count - historyLimit) ocultos)") {
                            historyLimit += Self.historyPageSize * 3
                        }
                        .buttonStyle(.borderless)
                        .font(.caption)
                    }
                }
            }
        }
    }

    private func exportHistory() {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "mt3k-flow-dictados.md"
        panel.allowedContentTypes = [.plainText]
        panel.allowsOtherFileTypes = true
        guard panel.runModal() == .OK, let url = panel.url else { return }
        flow.exportHistory(to: url)
    }

    private var dictionaryPanel: some View {
        FlowPanel(title: "Diccionario", symbol: "character.book.closed.fill") {
            VStack(alignment: .leading, spacing: 12) {
                Text("Reemplazos que Flow aplica a cada dictado: nombres propios, siglas, marcas. Se aprenden al corregir en history o los escribes aquí.")
                    .font(.caption)
                    .foregroundStyle(Theme.textSecondary)

                HStack(spacing: 8) {
                    TextField("Cuando oiga…", text: $newReplacementFrom)
                        .textFieldStyle(.roundedBorder)
                        .frame(maxWidth: 220)
                    Image(systemName: "arrow.right")
                        .foregroundStyle(Theme.textSecondary)
                    TextField("escribe…", text: $newReplacementTo)
                        .textFieldStyle(.roundedBorder)
                        .frame(maxWidth: 220)
                        .onSubmit { addReplacement() }
                    Button("Añadir") { addReplacement() }
                        .buttonStyle(.bordered)
                        .disabled(newReplacementFrom.trimmingCharacters(in: .whitespaces).isEmpty
                                  || newReplacementTo.trimmingCharacters(in: .whitespaces).isEmpty)
                    Spacer()
                }

                if flow.learnedReplacements.isEmpty {
                    Text("Todavía no hay reemplazos.")
                        .font(.caption)
                        .foregroundStyle(Theme.textSecondary)
                } else {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 200), spacing: 8)], spacing: 8) {
                        ForEach(flow.learnedReplacements.reversed()) { replacement in
                            FlowReplacementChip(replacement: replacement) {
                                flow.removeReplacement(replacement)
                            }
                        }
                    }
                }
            }
        }
    }

    private func addReplacement() {
        flow.addReplacement(from: newReplacementFrom, to: newReplacementTo)
        newReplacementFrom = ""
        newReplacementTo = ""
    }
}

struct FlowMenuBarContent: View {
    @EnvironmentObject var flow: FlowState
    @Environment(\.openWindow) private var openWindow
    @AppStorage("flowMenuBarEnabled") private var flowEnabled = false
    @AppStorage("flowProvider") private var provider: FlowProvider = .local
    @AppStorage("flowLanguage") private var language: FlowLanguage = .automatic
    @AppStorage("flowGroqModel") private var groqModel = FlowProvider.groqDefaultModel
    @AppStorage("flowOpenAIModel") private var openAIModel = FlowProvider.openAIDefaultModel

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                FlowIconMark(size: 24)
                Text("MT3K Flow")
                    .font(.headline)
                Spacer()
            }

            Text(flow.status)
                .font(.caption)
                .foregroundStyle(Theme.textSecondary)
                .lineLimit(2)

            HStack(spacing: 8) {
                FlowMiniPermission(title: "Mic", ok: flow.micPermission.ok)
                FlowMiniPermission(title: "AX", ok: flow.accessibilityPermission.ok)
                FlowMiniPermission(title: "Keys", ok: flow.inputMonitoringPermission.ok)
            }

            Divider()

            Picker("Modo", selection: $language) {
                ForEach(FlowLanguage.allCases) { item in
                    Text(item.rawValue).tag(item)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .controlSize(.small)
            .onChange(of: language) {
                configureFlowLanguage()
            }

            Button {
                flow.toggleMicTest()
            } label: {
                Label(flow.isRecording ? "Detener prueba" : "Probar micrófono",
                      systemImage: flow.isRecording ? "stop.fill" : "record.circle")
            }

            Button {
                flow.copyLastDictation()
            } label: {
                Label("Copiar último dictado", systemImage: "doc.on.doc")
            }
            .disabled(flow.history.isEmpty)

            Button {
                openWindow(id: "main")
                NSApp.activate(ignoringOtherApps: true)
            } label: {
                Label("Abrir Flow", systemImage: "macwindow")
            }

            Button {
                flowEnabled = false
                flow.setFlowActive(false)
            } label: {
                Label("Desactivar Flow", systemImage: "xmark.circle")
            }
        }
        .padding(12)
        .frame(width: 290)
        .task {
            configureFlowLanguage()
        }
    }

    private func configureFlowLanguage() {
        flow.configureTranscription(
            provider: provider,
            model: provider == .groq ? groqModel : openAIModel,
            language: language
        )
    }
}

struct FlowMenuBarLabel: View {
    let isRecording: Bool
    let permissionsReady: Bool

    var body: some View {
        Image(systemName: symbolName)
            .font(.system(size: 17, weight: .semibold))
            .symbolRenderingMode(.monochrome)
            .foregroundStyle(iconColor)
        .frame(width: 22, height: 20)
        .contentShape(Rectangle())
        .fixedSize()
    }

    private var symbolName: String {
        isRecording ? "waveform.circle.fill" : "waveform"
    }

    private var iconColor: Color {
        if isRecording { return .red }
        if !permissionsReady { return Theme.amber }
        return .white.opacity(0.94)
    }
}

