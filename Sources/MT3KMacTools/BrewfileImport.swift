// Apps — importar un Brewfile eligiendo qué instalar.
import AppKit
import SwiftUI
import UniformTypeIdentifiers

struct BrewfileEntry: Identifiable, Equatable, Sendable {
    enum Kind: String, Sendable {
        case tap, brew, cask, mas, vscode
    }

    let kind: Kind
    let name: String
    /// Comentario que `brew bundle dump --describe` deja encima de cada línea.
    let detail: String

    var id: String { "\(kind.rawValue):\(name)" }

    /// Mismo id que usa la búsqueda de Homebrew, para leer el estado de la cola.
    var catalogID: String? {
        switch kind {
        case .cask: return "brew-cask:\(name)"
        case .brew: return "brew-formula:\(name)"
        default: return nil
        }
    }
}

struct BrewfileRow: Identifiable, Equatable, Sendable {
    enum State: Equatable, Sendable {
        case installable
        case installed
        case unsupported(String)
    }

    let entry: BrewfileEntry
    let state: State

    var id: String { entry.id }
}

enum Brewfile {
    /// Lee las líneas `tap|brew|cask|mas|vscode "nombre"`; ignora opciones (`args:`, `link:`) y
    /// todo lo que no reconoce. El comentario inmediatamente anterior describe la entrada.
    static func parse(_ text: String) -> [BrewfileEntry] {
        var entries: [BrewfileEntry] = []
        var seen = Set<String>()
        var pendingComment = ""
        for rawLine in text.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline) {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("#") {
                pendingComment = line.dropFirst().trimmingCharacters(in: .whitespaces)
                continue
            }
            defer { pendingComment = "" }
            guard let space = line.firstIndex(of: " "),
                  let kind = BrewfileEntry.Kind(rawValue: String(line[..<space])),
                  let name = quotedValue(line[space...]) else { continue }
            let entry = BrewfileEntry(kind: kind, name: name, detail: String(pendingComment.prefix(140)))
            if seen.insert(entry.id).inserted { entries.append(entry) }
        }
        return entries
    }

    private static func quotedValue(_ text: Substring) -> String? {
        let trimmed = text.trimmingCharacters(in: .whitespaces)
        guard let quote = trimmed.first, quote == "\"" || quote == "'" else { return nil }
        let rest = trimmed.dropFirst()
        guard let end = rest.firstIndex(of: quote) else { return nil }
        let value = String(rest[..<end])
        return value.isEmpty ? nil : value
    }

    /// Clasifica cada entrada: instalable desde aquí, ya instalada, o fuera de alcance con el motivo.
    /// Con el índice vacío (brew recién instalado) no se puede comprobar la existencia y se confía
    /// en la forma del nombre.
    static func plan(_ entries: [BrewfileEntry], installed: Set<String>,
                     knownCasks: Set<String>, knownFormulae: Set<String>) -> [BrewfileRow] {
        entries.map { entry in
            BrewfileRow(entry: entry, state: state(of: entry, installed: installed,
                                                   knownCasks: knownCasks, knownFormulae: knownFormulae))
        }
    }

    private static func state(of entry: BrewfileEntry, installed: Set<String>,
                              knownCasks: Set<String>, knownFormulae: Set<String>) -> BrewfileRow.State {
        switch entry.kind {
        case .tap: return .unsupported("tap: se añade solo al instalar sus paquetes con brew bundle")
        case .mas: return .unsupported("Mac App Store: instálala desde la tienda")
        case .vscode: return .unsupported("extensión de VS Code")
        case .brew, .cask: break
        }
        if entry.name.contains("/") {
            return installed.contains(entry.name.components(separatedBy: "/").last ?? entry.name)
                ? .installed : .unsupported("de un tap de terceros: usa Restaurar Brewfile en Dev")
        }
        guard HomebrewSearch.isValidPackageName(entry.name) else { return .unsupported("nombre no válido") }
        if installed.contains(entry.name) { return .installed }
        let known = entry.kind == .cask ? knownCasks : knownFormulae
        if !known.isEmpty, !known.contains(entry.name) { return .unsupported("ya no existe en Homebrew") }
        return .installable
    }

    static func summary(_ rows: [BrewfileRow]) -> String {
        let installable = rows.filter { $0.state == .installable }.count
        let installed = rows.filter { $0.state == .installed }.count
        let other = rows.count - installable - installed
        return "\(installable) por instalar · \(installed) ya instalados · \(other) fuera de alcance"
    }
}

struct BrewfileImportSheet: View {
    @EnvironmentObject var brew: BrewState
    @EnvironmentObject var log: LogStore
    @EnvironmentObject var installer: InstallCoordinator
    @Environment(\.dismiss) private var dismiss

    let fileURL: URL

    @State private var rows: [BrewfileRow] = []
    @State private var selected = Set<String>()
    @State private var loading = true
    @State private var resolving = false
    @State private var message = ""
    @State private var showOther = false

    private var installable: [BrewfileRow] { rows.filter { $0.state == .installable } }
    private var others: [BrewfileRow] { rows.filter { $0.state != .installable } }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 10) {
                Image(systemName: "shippingbox.and.arrow.backward.fill").foregroundColor(Theme.accent)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Importar Brewfile").font(.headline)
                    Text(fileURL.path).font(.caption).foregroundColor(Theme.textSecondary).lineLimit(1).truncationMode(.middle)
                }
                Spacer()
                Button("Cerrar") { dismiss() }.keyboardShortcut(.cancelAction)
            }

            if loading {
                ProgressView("Leyendo Brewfile…").frame(maxWidth: .infinity, minHeight: 200)
            } else if rows.isEmpty {
                ContentUnavailableView("Sin entradas", systemImage: "doc.text.magnifyingglass",
                                       description: Text("No encontré líneas brew, cask, tap, mas o vscode en ese archivo."))
                    .frame(maxWidth: .infinity, minHeight: 200)
            } else {
                Text(Brewfile.summary(rows)).font(.caption).foregroundColor(Theme.textSecondary)
                HStack(spacing: 8) {
                    Button("Marcar todos") { selected = Set(installable.map(\.id)) }
                    Button("Ninguno") { selected.removeAll() }
                    Spacer()
                }
                .buttonStyle(.borderless)
                .font(.caption)
                .disabled(installable.isEmpty || installer.isRunningQueue)

                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 4) {
                        ForEach(installable) { row in
                            installableRow(row)
                        }
                        if !others.isEmpty {
                            DisclosureGroup("Ya instalados o fuera de alcance (\(others.count))", isExpanded: $showOther) {
                                ForEach(others) { row in
                                    otherRow(row)
                                }
                            }
                            .font(.caption)
                            .padding(.top, 8)
                        }
                    }
                    .padding(.trailing, 6)
                }
                .frame(minHeight: 260, maxHeight: 420)

                HStack(spacing: 10) {
                    Text(message).font(.caption).foregroundColor(Theme.textSecondary).lineLimit(2)
                    Spacer()
                    if resolving { ProgressView().controlSize(.small) }
                    Button("Instalar \(selected.count) seleccionados") {
                        Task { await installSelected() }
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(selected.isEmpty || resolving || installer.isRunningQueue)
                }
            }
        }
        .padding(20)
        .frame(width: 620)
        .background(Theme.bgCard)
        .preferredColorScheme(.dark)
        .task { await load() }
    }

    private func installableRow(_ row: BrewfileRow) -> some View {
        let status = row.entry.catalogID.flatMap { installer.statuses[$0] } ?? .idle
        return HStack(alignment: .firstTextBaseline, spacing: 8) {
            Toggle("", isOn: Binding(
                get: { selected.contains(row.id) },
                set: { isOn in
                    if isOn { selected.insert(row.id) } else { selected.remove(row.id) }
                }
            ))
            .labelsHidden()
            .disabled(installer.isRunningQueue)
            VStack(alignment: .leading, spacing: 1) {
                HStack(spacing: 6) {
                    Text(row.entry.name).font(.system(size: 13, weight: .semibold))
                    Text(row.entry.kind == .cask ? "cask" : "brew")
                        .font(.caption2.monospaced())
                        .foregroundColor(Theme.textSecondary)
                }
                if !row.entry.detail.isEmpty {
                    Text(row.entry.detail).font(.caption).foregroundColor(Theme.textSecondary).lineLimit(1)
                }
            }
            Spacer()
            Text(Self.label(for: status))
                .font(.caption)
                .foregroundColor(Self.color(for: status))
                .lineLimit(1)
        }
        .padding(.vertical, 3)
    }

    private func otherRow(_ row: BrewfileRow) -> some View {
        HStack(spacing: 8) {
            Image(systemName: row.state == .installed ? "checkmark.circle.fill" : "minus.circle")
                .foregroundColor(row.state == .installed ? Theme.green : Theme.textSecondary)
            Text(row.entry.name).font(.system(size: 12, weight: .medium))
            Spacer()
            Text(Self.reason(row.state)).font(.caption2).foregroundColor(Theme.textSecondary).lineLimit(1)
        }
        .padding(.vertical, 2)
    }

    static func reason(_ state: BrewfileRow.State) -> String {
        switch state {
        case .installable: return ""
        case .installed: return "ya instalado"
        case .unsupported(let why): return why
        }
    }

    static func label(for status: InstallCoordinator.Status) -> String {
        switch status {
        case .idle: return ""
        case .queued: return "En cola"
        case .running(let phase, _): return phase
        case .terminal: return "En Terminal"
        case .success: return "Listo"
        case .failed: return "Falló (ver log)"
        }
    }

    static func color(for status: InstallCoordinator.Status) -> Color {
        switch status {
        case .success: return Theme.green
        case .failed: return .red
        case .running, .terminal: return Theme.amber
        default: return Theme.textSecondary
        }
    }

    private func load() async {
        defer { loading = false }
        guard let text = try? String(contentsOf: fileURL, encoding: .utf8) else {
            message = "No pude leer el archivo."
            return
        }
        let (casks, formulae) = await HomebrewSearch.indexNames()
        rows = Brewfile.plan(Brewfile.parse(text), installed: brew.installedPackages,
                             knownCasks: Set(casks), knownFormulae: Set(formulae))
        selected = Set(installable.map(\.id))
    }

    private func installSelected() async {
        let chosen = installable.filter { selected.contains($0.id) }
        resolving = true
        message = "Consultando \(chosen.count) paquetes en Homebrew…"
        let items = await HomebrewSearch.resolve(
            brewPath: brew.brewPath,
            casks: chosen.filter { $0.entry.kind == .cask }.map(\.entry.name),
            formulae: chosen.filter { $0.entry.kind == .brew }.map(\.entry.name))
        resolving = false
        let dropped = chosen.count - items.count
        guard !items.isEmpty else {
            message = "Homebrew no devolvió ningún paquete instalable."
            return
        }
        message = dropped > 0
            ? "Instalando \(items.count); \(dropped) omitidos (deprecados o deshabilitados en Homebrew)."
            : "Instalando \(items.count) paquetes. El detalle va al log del panel Apps."
        await installer.installQueue(items, log: log)
        await brew.refresh()
        message = "Cola terminada."
    }
}
