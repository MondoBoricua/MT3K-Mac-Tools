// Desinstalador — localiza los restos que una app deja en ~/Library y los manda a la Papelera.
import AppKit
import Foundation

struct InstalledApp: Identifiable, Hashable, Sendable {
    let url: URL
    let name: String
    let bundleID: String
    /// Token del cask si Homebrew gestiona la app.
    let caskToken: String?

    var id: String { url.path }
}

struct AppLeftover: Identifiable, Hashable, Sendable {
    let url: URL
    /// Carpeta de ~/Library donde está ("Caches", "Preferences"…).
    let location: String
    let bytes: Int64

    var id: String { url.path }
}

struct UninstallReport: Equatable, Sendable {
    var removed = 0
    var bytes: Int64 = 0
    var failures: [String] = []
}

enum AppLeftovers {
    struct Location: Sendable {
        let folder: String
        /// En estas carpetas las apps también guardan cosas bajo su nombre visible.
        let matchesAppName: Bool
    }

    static let locations: [Location] = [
        Location(folder: "Application Support", matchesAppName: true),
        Location(folder: "Caches", matchesAppName: true),
        Location(folder: "Logs", matchesAppName: true),
        Location(folder: "Preferences", matchesAppName: false),
        Location(folder: "Saved Application State", matchesAppName: false),
        Location(folder: "Containers", matchesAppName: false),
        Location(folder: "Group Containers", matchesAppName: false),
        Location(folder: "Application Scripts", matchesAppName: false),
        Location(folder: "HTTPStorages", matchesAppName: false),
        Location(folder: "WebKit", matchesAppName: false),
        Location(folder: "Cookies", matchesAppName: false),
        Location(folder: "LaunchAgents", matchesAppName: false)
    ]

    static let minimumAppNameLength = 3

    /// Un identificador con menos de tres partes ("com.google") es prefijo de demasiadas cosas:
    /// con él sólo se aceptan coincidencias exactas.
    static func allowsFamilyMatch(bundleID: String) -> Bool {
        let parts = bundleID.split(separator: ".", omittingEmptySubsequences: false)
        return parts.count >= 3 && parts.allSatisfy { !$0.isEmpty }
    }

    static func isProtected(bundleID: String, ownBundleID: String?) -> Bool {
        bundleID.isEmpty || bundleID.lowercased().hasPrefix("com.apple.") || bundleID == ownBundleID
    }

    /// ¿Pertenece `itemName` (un hijo directo de una carpeta de ~/Library) a esta app?
    /// `otherBundleIDs` son las demás apps instaladas: lo que es de otra app nunca coincide.
    static func matches(itemName: String, bundleID: String, appName: String,
                        matchesAppName: Bool, otherBundleIDs: Set<String>) -> Bool {
        let item = itemName.lowercased()
        let id = bundleID.lowercased()
        guard !id.isEmpty else { return false }
        if belongsToAnother(item: item, otherBundleIDs: otherBundleIDs, own: id) { return false }
        if item == id || item == id + ".plist" || item == id + ".savedstate" || item == id + ".binarycookies" {
            return true
        }
        if allowsFamilyMatch(bundleID: id), item.hasPrefix(id + ".") || item.hasSuffix("." + id) {
            return true
        }
        return matchesAppName && appName.count >= minimumAppNameLength && item == appName.lowercased()
    }

    private static func belongsToAnother(item: String, otherBundleIDs: Set<String>, own: String) -> Bool {
        otherBundleIDs.contains { other in
            let other = other.lowercased()
            // Sólo importa una app distinta cuyo id sea más específico que el nuestro.
            guard other != own, other.count > own.count else { return false }
            return item == other || item.hasPrefix(other + ".") || item.hasSuffix("." + other)
        }
    }

    /// Restos de la app bajo `libraryRoot`, de mayor a menor.
    static func scan(app: InstalledApp, libraryRoot: URL, otherBundleIDs: Set<String>) -> [AppLeftover] {
        let manager = FileManager.default
        var found: [AppLeftover] = []
        for location in locations {
            let folder = libraryRoot.appendingPathComponent(location.folder, isDirectory: true)
            guard let children = try? manager.contentsOfDirectory(
                at: folder, includingPropertiesForKeys: nil, options: []) else { continue }
            for child in children where matches(
                itemName: child.lastPathComponent, bundleID: app.bundleID, appName: app.name,
                matchesAppName: location.matchesAppName, otherBundleIDs: otherBundleIDs) {
                found.append(AppLeftover(url: child, location: location.folder, bytes: size(of: child)))
            }
        }
        return found.sorted { $0.bytes > $1.bytes }
    }

    static func size(of url: URL) -> Int64 {
        let keys: Set<URLResourceKey> = [.totalFileAllocatedSizeKey, .isRegularFileKey]
        if let values = try? url.resourceValues(forKeys: keys), values.isRegularFile == true {
            return Int64(values.totalFileAllocatedSize ?? 0)
        }
        guard let enumerator = FileManager.default.enumerator(
            at: url, includingPropertiesForKeys: Array(keys), options: [], errorHandler: nil) else { return 0 }
        var total: Int64 = 0
        for case let file as URL in enumerator {
            guard let values = try? file.resourceValues(forKeys: keys), values.isRegularFile == true else { continue }
            total += Int64(values.totalFileAllocatedSize ?? 0)
        }
        return total
    }

    /// Apps de terceros en las carpetas dadas (sin recursión), ordenadas por nombre.
    static func installedApps(in folders: [URL], caskTokens: [String: String], ownBundleID: String?) -> [InstalledApp] {
        let manager = FileManager.default
        var apps: [InstalledApp] = []
        for folder in folders {
            guard let children = try? manager.contentsOfDirectory(
                at: folder, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]) else { continue }
            for child in children where child.pathExtension == "app" {
                guard let bundleID = Bundle(url: child)?.bundleIdentifier,
                      !isProtected(bundleID: bundleID, ownBundleID: ownBundleID) else { continue }
                apps.append(InstalledApp(
                    url: child, name: child.deletingPathExtension().lastPathComponent,
                    bundleID: bundleID, caskToken: caskTokens[child.lastPathComponent]))
            }
        }
        return apps.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    /// "Foo.app" → token, leyendo qué apps guarda cada cask en el Caskroom.
    static func caskTokens(caskroom: URL) -> [String: String] {
        let manager = FileManager.default
        guard let tokens = try? manager.contentsOfDirectory(
            at: caskroom, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]) else { return [:] }
        var map: [String: String] = [:]
        for tokenFolder in tokens where HomebrewSearch.isValidPackageName(tokenFolder.lastPathComponent) {
            let versions = (try? manager.contentsOfDirectory(
                at: tokenFolder, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])) ?? []
            for version in versions {
                let entries = (try? manager.contentsOfDirectory(atPath: version.path)) ?? []
                for entry in entries where entry.hasSuffix(".app") {
                    map[entry] = tokenFolder.lastPathComponent
                }
            }
        }
        return map
    }

    /// Manda cada elemento a la Papelera con `trash`; lo que falle se anota y no detiene el resto.
    static func remove(_ items: [(url: URL, bytes: Int64)], trash: (URL) throws -> Void) -> UninstallReport {
        items.reduce(into: UninstallReport()) { report, item in
            do {
                try trash(item.url)
                report.removed += 1
                report.bytes += item.bytes
            } catch {
                report.failures.append("\(item.url.lastPathComponent): \(error.localizedDescription)")
            }
        }
    }

    static func sizeLabel(_ bytes: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }
}

@MainActor
final class UninstallerState: ObservableObject {
    @Published private(set) var apps: [InstalledApp] = []
    @Published private(set) var loadingApps = false
    @Published var selected: InstalledApp?
    @Published private(set) var leftovers: [AppLeftover] = []
    @Published private(set) var appBytes: Int64 = 0
    @Published private(set) var scanning = false
    @Published var chosen = Set<String>()
    @Published private(set) var working = false
    @Published private(set) var status = "Elige una app para ver qué deja en tu Mac."

    private var scanTask: Task<Void, Never>?

    private static let appFolders: [URL] = [
        URL(fileURLWithPath: "/Applications", isDirectory: true),
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Applications", isDirectory: true)
    ]
    private static let caskroom = URL(fileURLWithPath: "/opt/homebrew/Caskroom", isDirectory: true)
    private static let libraryRoot = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library", isDirectory: true)

    var chosenBytes: Int64 {
        leftovers.filter { chosen.contains($0.id) }.reduce(appBytes) { $0 + $1.bytes }
    }

    func loadApps() async {
        guard !loadingApps else { return }
        loadingApps = true
        let ownID = Bundle.main.bundleIdentifier
        let (folders, caskroom) = (Self.appFolders, Self.caskroom)
        apps = await Task.detached(priority: .userInitiated) {
            AppLeftovers.installedApps(
                in: folders, caskTokens: AppLeftovers.caskTokens(caskroom: caskroom), ownBundleID: ownID)
        }.value
        loadingApps = false
        if let selected, !apps.contains(selected) { select(nil) }
    }

    func select(_ app: InstalledApp?) {
        scanTask?.cancel()
        selected = app
        leftovers = []
        chosen = []
        appBytes = 0
        guard let app else {
            scanning = false
            return
        }
        scanning = true
        status = "Buscando restos de \(app.name)…"
        let others = Set(apps.map(\.bundleID)).subtracting([app.bundleID])
        let root = Self.libraryRoot
        scanTask = Task {
            let result = await Task.detached(priority: .userInitiated) {
                (AppLeftovers.scan(app: app, libraryRoot: root, otherBundleIDs: others), AppLeftovers.size(of: app.url))
            }.value
            guard !Task.isCancelled, selected == app else { return }
            leftovers = result.0
            appBytes = result.1
            chosen = Set(result.0.map(\.id))
            scanning = false
            status = result.0.isEmpty
                ? "\(app.name) no deja restos en ~/Library."
                : "\(result.0.count) restos en ~/Library. Desmarca lo que quieras conservar."
        }
    }

    func isRunning(_ app: InstalledApp) -> Bool {
        !NSRunningApplication.runningApplications(withBundleIdentifier: app.bundleID).isEmpty
    }

    /// Quita la app (con Homebrew si es un cask, a la Papelera si no) y los restos marcados.
    func uninstall(brewPath: String) async {
        guard let app = selected, !working else { return }
        guard !isRunning(app) else {
            status = "\(app.name) está abierta. Ciérrala y vuelve a intentarlo."
            return
        }
        working = true
        defer { working = false }

        if let token = app.caskToken, !brewPath.isEmpty {
            status = "Desinstalando \(app.name) con Homebrew…"
            let env = ["HOMEBREW_NO_AUTO_UPDATE": "1", "HOMEBREW_NO_ENV_HINTS": "1"]
            do {
                _ = try await runShell(executable: brewPath, args: ["uninstall", "--cask", token], extraEnv: env)
                NotificationCenter.default.post(name: .mt3kBrewStateChanged, object: nil)
            } catch {
                status = "Homebrew no pudo desinstalar \(app.name): \(error.localizedDescription). No toqué nada más."
                return
            }
        }

        var items = leftovers.filter { chosen.contains($0.id) }.map { (url: $0.url, bytes: $0.bytes) }
        if FileManager.default.fileExists(atPath: app.url.path) {
            items.insert((url: app.url, bytes: appBytes), at: 0)
        }
        let report = AppLeftovers.remove(items) { url in
            try FileManager.default.trashItem(at: url, resultingItemURL: nil)
        }
        let summary = "\(app.name): \(report.removed) elementos a la Papelera (\(AppLeftovers.sizeLabel(report.bytes)))."
        select(nil)
        await loadApps()
        status = report.failures.isEmpty
            ? summary + " Vacía la Papelera para recuperar el espacio."
            : summary + " No pude mover \(report.failures.count): \(report.failures.prefix(2).joined(separator: "; "))"
    }
}
