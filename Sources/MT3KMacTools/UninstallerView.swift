// Desinstalador — lista de apps y restos, con confirmación antes de mover a la Papelera.
import AppKit
import SwiftUI

struct UninstallerView: View {
    @EnvironmentObject var brew: BrewState
    @StateObject private var state = UninstallerState()
    @State private var query = ""
    @State private var confirming = false

    private var visibleApps: [InstalledApp] {
        let needle = query.trimmingCharacters(in: .whitespaces)
        guard !needle.isEmpty else { return state.apps }
        return state.apps.filter {
            $0.name.localizedCaseInsensitiveContains(needle) || $0.bundleID.localizedCaseInsensitiveContains(needle)
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            header
            HStack(alignment: .top, spacing: 16) {
                appList
                detail
            }
        }
        .padding(20)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .task { await state.loadApps() }
        .confirmationDialog(confirmTitle, isPresented: $confirming, titleVisibility: .visible) {
            Button("Mover a la Papelera", role: .destructive) {
                Task { await state.uninstall(brewPath: brew.brewPath) }
            }
            Button("Cancelar", role: .cancel) {}
        } message: {
            Text(confirmMessage)
        }
    }

    private var header: some View {
        HStack(alignment: .top, spacing: 14) {
            Image(systemName: "trash.square.fill")
                .font(.system(size: 34))
                .foregroundStyle(Theme.gradient)
            VStack(alignment: .leading, spacing: 4) {
                Text("DESINSTALADOR")
                    .font(.system(size: 11, weight: .bold))
                    .tracking(1)
                    .foregroundStyle(Theme.accent)
                Text("Quita una app y lo que deja atrás")
                    .font(.title2).bold()
                Text("Busca cachés, preferencias, contenedores y logs de la app en ~/Library. Todo va a la Papelera, así que se puede recuperar.")
                    .font(.subheadline)
                    .foregroundStyle(Theme.textSecondary)
            }
            Spacer()
        }
        .padding(20)
        .background(Theme.bgCard)
        .overlay(Rectangle().frame(width: 4).foregroundStyle(Theme.accent), alignment: .leading)
        .clipShape(.rect(cornerRadius: 12))
    }

    private var appList: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                TextField("Buscar entre \(state.apps.count) apps", text: $query)
                    .textFieldStyle(.roundedBorder)
                Button {
                    Task { await state.loadApps() }
                } label: {
                    Image(systemName: "arrow.clockwise")
                }
                .buttonStyle(.borderless)
                .help("Volver a leer las apps instaladas")
            }
            if state.loadingApps && state.apps.isEmpty {
                ProgressView().frame(maxWidth: .infinity, minHeight: 120)
            }
            ScrollView {
                LazyVStack(spacing: 2) {
                    ForEach(visibleApps) { app in
                        UninstallerAppRow(app: app, isSelected: state.selected == app) {
                            state.select(app)
                        }
                    }
                }
            }
        }
        .padding(14)
        .frame(width: 300)
        .frame(maxHeight: .infinity, alignment: .top)
        .background(Theme.bgCard)
        .clipShape(.rect(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(Theme.border.opacity(0.45)))
    }

    private var detail: some View {
        VStack(alignment: .leading, spacing: 12) {
            if let app = state.selected {
                selectedHeader(app)
                Divider().background(Theme.border)
                if state.scanning {
                    ProgressView("Midiendo…").frame(maxWidth: .infinity, minHeight: 120)
                } else {
                    leftoverList
                }
                Spacer(minLength: 0)
                footer(app)
            } else {
                ContentUnavailableView("Ninguna app elegida", systemImage: "app.dashed", description: Text(state.status))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(Theme.bgCard)
        .clipShape(.rect(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(Theme.border.opacity(0.45)))
    }

    private func selectedHeader(_ app: InstalledApp) -> some View {
        HStack(spacing: 12) {
            Image(nsImage: NSWorkspace.shared.icon(forFile: app.url.path))
                .resizable()
                .frame(width: 44, height: 44)
            VStack(alignment: .leading, spacing: 2) {
                Text(app.name).font(.title3).bold()
                Text(app.bundleID).font(.caption.monospaced()).foregroundStyle(Theme.textSecondary)
            }
            Spacer()
            if let token = app.caskToken {
                Label("Homebrew · \(token)", systemImage: "shippingbox.fill")
                    .font(.caption.bold())
                    .foregroundStyle(Theme.amber)
                    .help("Se desinstala con brew uninstall --cask para que Homebrew no la siga contando")
            }
            Button {
                NSWorkspace.shared.activateFileViewerSelecting([app.url])
            } label: {
                Image(systemName: "folder")
            }
            .buttonStyle(.borderless)
            .help("Mostrar en Finder")
        }
    }

    private var leftoverList: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 4) {
                ForEach(state.leftovers) { item in
                    HStack(spacing: 8) {
                        Toggle("", isOn: Binding(
                            get: { state.chosen.contains(item.id) },
                            set: { isOn in
                                if isOn { state.chosen.insert(item.id) } else { state.chosen.remove(item.id) }
                            }
                        ))
                        .labelsHidden()
                        VStack(alignment: .leading, spacing: 1) {
                            Text(item.url.lastPathComponent)
                                .font(.system(size: 12, weight: .semibold))
                                .lineLimit(1)
                                .truncationMode(.middle)
                            Text("~/Library/\(item.location)")
                                .font(.caption2)
                                .foregroundStyle(Theme.textSecondary)
                        }
                        Spacer()
                        Text(AppLeftovers.sizeLabel(item.bytes))
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(Theme.textSecondary)
                        Button {
                            NSWorkspace.shared.activateFileViewerSelecting([item.url])
                        } label: {
                            Image(systemName: "magnifyingglass")
                        }
                        .buttonStyle(.borderless)
                        .help("Mostrar en Finder")
                    }
                    .padding(.vertical, 3)
                }
            }
        }
    }

    private func footer(_ app: InstalledApp) -> some View {
        HStack(spacing: 10) {
            Text(state.status)
                .font(.caption)
                .foregroundStyle(Theme.textSecondary)
                .lineLimit(2)
            Spacer()
            if state.working { ProgressView().controlSize(.small) }
            Button(role: .destructive) {
                confirming = true
            } label: {
                Label("Desinstalar · \(AppLeftovers.sizeLabel(state.chosenBytes))", systemImage: "trash.fill")
            }
            .buttonStyle(.borderedProminent)
            .tint(.red)
            .disabled(state.scanning || state.working)
        }
    }

    private var confirmTitle: String {
        "¿Desinstalar \(state.selected?.name ?? "")?"
    }

    private var confirmMessage: String {
        let count = state.leftovers.filter { state.chosen.contains($0.id) }.count
        let how = state.selected?.caskToken == nil ? "La app va a la Papelera" : "Homebrew desinstala la app"
        return "\(how) junto con \(count) restos de ~/Library (\(AppLeftovers.sizeLabel(state.chosenBytes)) en total). Los restos se pueden recuperar desde la Papelera."
    }
}

private struct UninstallerAppRow: View {
    let app: InstalledApp
    let isSelected: Bool
    let select: () -> Void

    var body: some View {
        Button(action: select) {
            HStack(spacing: 8) {
                Image(nsImage: NSWorkspace.shared.icon(forFile: app.url.path))
                    .resizable()
                    .frame(width: 22, height: 22)
                Text(app.name)
                    .font(.system(size: 13, weight: isSelected ? .semibold : .regular))
                    .lineLimit(1)
                Spacer()
                if app.caskToken != nil {
                    Image(systemName: "shippingbox.fill")
                        .font(.caption2)
                        .foregroundStyle(Theme.amber)
                }
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 5)
            .background(isSelected ? Theme.accent.opacity(0.22) : Color.clear)
            .clipShape(.rect(cornerRadius: 7))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}
