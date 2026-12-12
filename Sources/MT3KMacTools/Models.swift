import Foundation
import SwiftUI
import Security
import Darwin

// MARK: - Log Store

@MainActor
final class LogStore: ObservableObject {
    @Published private(set) var entries: [LogEntry] = []

    enum Level: String {
        case info, success, warn, error
    }

    struct LogEntry: Identifiable {
        let id = UUID()
        let timestamp: Date
        let level: Level
        let message: String

        var timeString: String {
            let f = DateFormatter()
            f.dateFormat = "HH:mm:ss"
            return f.string(from: timestamp)
        }
    }

    func append(_ message: String, level: Level = .info) {
        entries.append(LogEntry(timestamp: Date(), level: level, message: message))
        if entries.count > 300 {
            entries.removeFirst(entries.count - 300)
        }
    }

    func clear() { entries.removeAll() }
}

// MARK: - Brew outdated (formato JSON v2 compartido por menu bar y panel Apps)

/// Un paquete desactualizado según `brew outdated --json`. La identidad es
/// tipo + token: una fórmula y un cask con el mismo nombre no se funden.
struct BrewOutdatedEntry: Hashable, Sendable {
    enum Kind: String, Sendable { case formula, cask }
    let kind: Kind
    let token: String
}

enum BrewOutdated {
    private struct Payload: Decodable {
        struct Row: Decodable {
            let name: String?
            let token: String?
        }
        let formulae: [Row]?
        let casks: [Row]?
    }

    /// Parsea la salida de `brew outdated --json`. Devuelve nil si el JSON no es
    /// válido, le faltan los dos arreglos o alguna fila viene SIN identificador
    /// (respuesta truncada o corrupta): un fallo nunca se cuenta como
    /// "0 actualizaciones". Los duplicados se eliminan por clave tipo + token.
    static func entries(fromJSON data: Data) -> [BrewOutdatedEntry]? {
        guard let payload = try? JSONDecoder().decode(Payload.self, from: data),
              let formulae = payload.formulae,
              let casks = payload.casks else { return nil }
        var seen = Set<String>()
        var entries: [BrewOutdatedEntry] = []
        // Homebrew reciente usa "name" en ambos arreglos; "token" era la clave
        // de los casks en versiones viejas del JSON v2.
        for (kind, rows) in [(BrewOutdatedEntry.Kind.formula, formulae), (.cask, casks)] {
            for row in rows {
                guard let token = row.name ?? row.token, !token.isEmpty else {
                    // Fila sin identidad: la respuesta está corrupta y el conteo
                    // entero no se puede creer (jamás 0 por descarte de filas).
                    return nil
                }
                if seen.insert("\(kind.rawValue)/\(token)").inserted {
                    entries.append(BrewOutdatedEntry(kind: kind, token: token))
                }
            }
        }
        return entries
    }

    /// Conteo único compartido por el badge del menu bar y el panel Apps.
    static func count(fromJSON data: Data) -> Int? {
        entries(fromJSON: data)?.count
    }

    /// El JSON se lee como bytes hasta EOF. Los avisos de brew van al dispositivo nulo.
    static func runStdout(executable: String, args: [String], extraEnv: [String: String] = [:]) async -> Data? {
        var env = ["HOMEBREW_NO_AUTO_UPDATE": "1", "HOMEBREW_NO_ENV_HINTS": "1"]
        env.merge(extraEnv) { _, new in new }
        guard let data = try? await runShellData(executable: executable, args: args, extraEnv: env, mergeErrors: false),
              !data.isEmpty else { return nil }
        return data
    }

    /// `brew outdated --json --greedy`: una sola llamada, la misma política del
    /// badge del menu bar y del panel Apps. Devuelve nil si brew falló o no hubo
    /// salida; los avisos en stderr no invalidan un JSON válido.
    static func fetchOutdatedJSON(brewPath: String) async -> Data? {
        await runStdout(executable: brewPath, args: ["outdated", "--json", "--greedy"])
    }
}

/// Qué mostrar en la interfaz para el estado de updates de Homebrew (panel Apps
/// y badge del menu bar). Puro y testeable: distingue "sin verificar", éxito y
/// "último dato conocido"; un fallo jamás se presenta como 0 actualizaciones.
enum BrewUpdatesDisplay: Equatable {
    /// Todavía no corrió ningún chequeo exitoso y el último intento no falló.
    case pending
    /// Éxito vigente (dentro del TTL y sin fallo después): el conteo es real.
    case current(count: Int)
    /// Hubo éxito antes, pero el dato venció o el último intento falló:
    /// la cifra es "último dato conocido", no un resultado fresco.
    case stale(count: Int, ageMinutes: Int?)
    /// Falló y nunca hubo un éxito previo: no hay cifra honesta que mostrar.
    case failed

    func detail(lastCheckFailed: Bool) -> String {
        switch self {
        case .pending:
            return "Sin verificar: toca Re-verificar para buscar updates vía Homebrew."
        case .current(let count):
            return count > 0 ? "\(count) items tienen update vía Homebrew" : "Todo lo detectado está al día"
        case .stale(let count, let ageMinutes):
            let base = count > 0 ? "\(count) con actualización" : "todo al día"
            let age = ageMinutes.map { " (hace \($0) min)" } ?? ""
            let failure = lastCheckFailed ? " El último chequeo falló." : ""
            return "Último dato conocido · \(base)\(age).\(failure)"
        case .failed:
            return "No se pudo verificar Homebrew (falló brew outdated). Reintenta con Re-verificar."
        }
    }

    var menuSubtitle: String? {
        switch self {
        case .pending, .current(0):
            return nil
        case .failed:
            return "Sin verificar · falló el chequeo de brew"
        case .current(let count):
            return count == 1 ? "1 paquete con update" : "\(count) paquetes con update"
        case .stale(let count, let ageMinutes):
            let packages = count == 1 ? "1 paquete" : "\(count) paquetes"
            let age = ageMinutes.map { " (hace \($0) min)" } ?? ""
            return "Último dato conocido · \(packages)\(age)"
        }
    }

    static let defaultTTL: TimeInterval = 15 * 60

    static func make(
        count: Int,
        checkedAt: Date?,
        lastCheckFailed: Bool,
        ttl: TimeInterval = BrewUpdatesDisplay.defaultTTL,
        now: Date
    ) -> BrewUpdatesDisplay {
        guard let checkedAt else { return lastCheckFailed ? .failed : .pending }
        let age = now.timeIntervalSince(checkedAt)
        let ageMinutes = age < 0 ? 0 : Int(age / 60)
        if lastCheckFailed || age >= ttl {
            return .stale(count: count, ageMinutes: ageMinutes)
        }
        return .current(count: count)
    }
}

// MARK: - Brew preflight state

@MainActor
final class BrewState: ObservableObject {
    @Published var brewInstalled: Bool = false
    @Published var brewPath: String = ""
    @Published var nodeInstalled: Bool = false
    @Published var nodePath: String = ""
    @Published var isRefreshing: Bool = false
    @Published var installedPackages: Set<String> = []
    @Published var outdatedPackages: Set<BrewOutdatedEntry> = []
    /// El último chequeo de `brew outdated` falló (o el JSON vino truncado):
    /// NO equivale a "0 actualizaciones"; el conteo anterior se conserva.
    @Published var outdatedCheckFailed: Bool = false
    /// Fecha del último chequeo EXITOSO. Un fallo no la toca: así el TTL largo
    /// sólo difiere re-chequeos tras un éxito y un fallo se puede reintentar en
    /// el siguiente ciclo.
    @Published private(set) var outdatedCheckedAt: Date?
    /// Nombres de los bundles en /Applications. Se lee una vez por refresh para que
    /// las filas del catálogo no consulten el disco en cada render.
    @Published var applications: Set<String> = []
    private var installObserver: NSObjectProtocol?

    init() {
        installObserver = NotificationCenter.default.addObserver(
            forName: .mt3kBrewStateChanged, object: nil, queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in self?.rescanApplications() }
        }
        rescanApplications()
    }

    func appExists(_ appName: String?) -> Bool {
        guard let appName else { return false }
        return applications.contains(appName)
    }

    func rescanApplications() {
        let found = Set((try? FileManager.default.contentsOfDirectory(atPath: "/Applications")) ?? [])
        if found != applications { applications = found }
    }

    func refresh() async {
        isRefreshing = true
        defer { isRefreshing = false }
        rescanApplications()
        async let brew = detect("brew")
        async let node = detect("node")
        let (b, n) = await (brew, node)
        brewPath = b
        brewInstalled = !b.isEmpty
        nodePath = n
        nodeInstalled = !n.isEmpty
        installedPackages = brewInstalled ? await detectInstalled(brewPath: b) : []
        if let outdated = await detectOutdated(brewPath: b) {
            outdatedPackages = outdated
            outdatedCheckFailed = false
            outdatedCheckedAt = Date()
        } else {
            // Fallo de brew o JSON truncado: se conserva el conteo anterior y se
            // marca. `outdatedCheckedAt` NO se toca, así el reintento no espera el TTL.
            outdatedCheckFailed = true
        }
    }

    func isOutdated(_ method: InstallMethod) -> Bool {
        guard let name = method.brewPackageName else { return false }
        // Un `.brewTap` del catálogo puede ser fórmula o cask según el tap: como
        // el catálogo no fija el tipo, se busca en ambos (igual que en main, por
        // nombre cualificado y corto). Antes el `default` los descartaba y Apps
        // dejaba de ofrecer su update.
        let kinds: [BrewOutdatedEntry.Kind]
        switch method {
        case .brewCask: kinds = [.cask]
        case .brewFormula: kinds = [.formula]
        case .brewTap: kinds = [.formula, .cask]
        default: return false
        }
        let aliases = [name, name.components(separatedBy: "/").last ?? name]
        return aliases.contains { alias in
            kinds.contains { kind in
                outdatedPackages.contains(BrewOutdatedEntry(kind: kind, token: alias))
            }
        }
    }

    func isInstalled(_ method: InstallMethod) -> Bool {
        guard let name = method.brewPackageName else { return false }
        return installedPackages.contains(name) || installedPackages.contains(name.components(separatedBy: "/").last ?? name)
    }

    private nonisolated func detect(_ command: String) async -> String {
        let candidates = ["/opt/homebrew/bin/\(command)", "/usr/local/bin/\(command)", "/usr/bin/\(command)"]
        if let path = candidates.first(where: { FileManager.default.isExecutableFile(atPath: $0) }) {
            return path
        }
        let out = (try? await runShell(executable: "/bin/zsh",
            args: ["-l", "-c", "command -v \(command) 2>/dev/null || true"]))?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return FileManager.default.isExecutableFile(atPath: out) ? out : ""
    }

    private nonisolated func detectOutdated(brewPath: String) async -> Set<BrewOutdatedEntry>? {
        guard !brewPath.isEmpty else { return nil }
        // Una sola llamada --json --greedy: la misma política del badge del menu
        // bar. Antes eran dos pases en texto plano que además duplicaban los casks
        // en el badge (`outdated --quiet` ya incluía los casks). Sólo stdout:
        // los avisos que brew manda a stderr no invalidan el JSON.
        guard let json = await BrewOutdated.fetchOutdatedJSON(brewPath: brewPath),
              let entries = BrewOutdated.entries(fromJSON: json) else {
            return nil
        }
        return Set(entries)
    }

    private nonisolated func detectInstalled(brewPath: String) async -> Set<String> {
        guard !brewPath.isEmpty else { return [] }
        let command = """
        HOMEBREW_NO_AUTO_UPDATE=1 HOMEBREW_NO_ENV_HINTS=1 "\(brewPath)" list --formula --quiet 2>/dev/null || true
        HOMEBREW_NO_AUTO_UPDATE=1 HOMEBREW_NO_ENV_HINTS=1 "\(brewPath)" list --cask --quiet 2>/dev/null || true
        """
        let output = (try? await runShell(executable: "/bin/zsh", args: ["-lc", command])) ?? ""
        let names = output
            .split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        return Set(names)
    }
}

// MARK: - Admin Authorization (session-long)

enum AdminError: LocalizedError {
    case createFailed(OSStatus)
    case userDenied
    case symbolMissing
    case execFailed(OSStatus)
    case scriptNotFound(String)
    case notAllowed(String)

    var errorDescription: String? {
        switch self {
        case .createFailed(let s): return "AuthorizationCreate falló (\(s))"
        case .userDenied: return "Permisos denegados o cancelado por el usuario"
        case .symbolMissing: return "AuthorizationExecuteWithPrivileges no disponible"
        case .execFailed(let s): return "Ejecución privilegiada falló (\(s))"
        case .scriptNotFound(let p): return "Script no encontrado: \(p)"
        case .notAllowed(let n): return "Script no permitido: \(n)"
        }
    }
}

@MainActor
final class AdminAuth: ObservableObject {
    @Published private(set) var hasSession: Bool = false
    private var authRef: AuthorizationRef?

    func acquire(prompt: String) throws {
        if authRef != nil { return }

        var auth: AuthorizationRef?
        let createStatus = AuthorizationCreate(nil, nil, [], &auth)
        guard createStatus == errAuthorizationSuccess, let auth = auth else {
            throw AdminError.createFailed(createStatus)
        }

        let result = "system.privilege.admin".withCString { (cName: UnsafePointer<CChar>) -> OSStatus in
            var item = AuthorizationItem(
                name: cName,
                valueLength: 0,
                value: nil,
                flags: 0
            )
            return withUnsafeMutablePointer(to: &item) { itemPtr -> OSStatus in
                var rights = AuthorizationRights(count: 1, items: itemPtr)
                let flags: AuthorizationFlags = [.interactionAllowed, .preAuthorize, .extendRights]
                return AuthorizationCopyRights(auth, &rights, nil, flags, nil)
            }
        }

        guard result == errAuthorizationSuccess else {
            AuthorizationFree(auth, [.destroyRights])
            throw AdminError.userDenied
        }

        authRef = auth
        hasSession = true
    }

    /// Run a script with admin privileges. Caches auth for ~5 min (macOS default).
    func runPrivileged(scriptPath: String, args: [String] = []) async throws -> String {
        guard let auth = authRef else { throw AdminError.userDenied }

        typealias ExecFn = @convention(c) (
            AuthorizationRef,
            UnsafePointer<CChar>,
            AuthorizationFlags,
            UnsafePointer<UnsafeMutablePointer<CChar>?>,
            UnsafeMutablePointer<UnsafeMutablePointer<FILE>?>?
        ) -> OSStatus

        let RTLD_DEFAULT_PTR = UnsafeMutableRawPointer(bitPattern: -2)
        guard let sym = dlsym(RTLD_DEFAULT_PTR, "AuthorizationExecuteWithPrivileges") else {
            throw AdminError.symbolMissing
        }
        let exec = unsafeBitCast(sym, to: ExecFn.self)

        // Allocate C strings for args + null terminator
        let cArgs: [UnsafeMutablePointer<CChar>?] = args.map { strdup($0) } + [nil]
        defer { for ptr in cArgs { if let ptr { free(ptr) } } }

        var pipe: UnsafeMutablePointer<FILE>?
        let status: OSStatus = scriptPath.withCString { pathPtr in
            cArgs.withUnsafeBufferPointer { argsBuf in
                exec(auth, pathPtr, [], argsBuf.baseAddress!, &pipe)
            }
        }

        guard status == errAuthorizationSuccess, let outPipe = pipe else {
            throw AdminError.execFailed(status)
        }

        return await Task.detached(priority: .userInitiated) { () -> String in
            var output = ""
            let bufSize = 4096
            let buf = UnsafeMutablePointer<CChar>.allocate(capacity: bufSize)
            defer {
                buf.deallocate()
                fclose(outPipe)
            }
            while true {
                let n = fread(buf, 1, bufSize, outPipe)
                if n == 0 { break }
                let data = Data(bytes: buf, count: n)
                if let s = String(data: data, encoding: .utf8) {
                    output += s
                }
            }
            return output
        }.value
    }

    func release() {
        if let auth = authRef {
            AuthorizationFree(auth, [.destroyRights])
            authRef = nil
            hasSession = false
        }
    }

    // No deinit: macOS reclaims the AuthorizationRef on process exit.
    // Call release() explicitly to invalidate the session early.
}

extension Notification.Name {
    static let mt3kBrewStateChanged = Notification.Name("mt3kBrewStateChanged")
}
