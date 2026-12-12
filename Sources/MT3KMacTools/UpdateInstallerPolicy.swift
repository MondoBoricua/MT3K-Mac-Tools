import Foundation

struct UpdateRelease: Codable, Identifiable, Sendable {
    struct Asset: Codable, Sendable {
        let name: String
        let browser_download_url: String
        let size: Int64?

        var downloadURL: URL? {
            guard name.hasPrefix("MT3K-Mac-Tools-"), name.hasSuffix("-arm64.zip"),
                  !name.contains("/"), let url = URL(string: browser_download_url),
                  UpdatePolicy.allows(url) else { return nil }
            return url
        }
    }

    let tag_name: String
    let body: String?
    let assets: [Asset]

    var id: String { UpdateChecker.normalized(tag_name) }
    var installer: Asset? { assets.first { $0.downloadURL != nil } }

    var notes: String {
        let text = (body ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        if text.isEmpty { return "Sin notas de versión." }
        return String(text.prefix(2_000)) + (text.count > 2_000 ? "…" : "")
    }

    enum Action { case install, patreon, source }

    func action(developerID: Bool) -> Action {
        guard developerID else { return .source }
        return installer == nil ? .patreon : .install
    }
}

enum UpdatePolicy {
    static let maximumBytes: Int64 = 200_000_000

    static func allows(_ url: URL?) -> Bool {
        guard let url, url.scheme?.lowercased() == "https",
              url.user == nil, url.password == nil, url.port == nil || url.port == 443,
              let host = url.host?.lowercased() else { return false }
        return ["github.com", "objects.githubusercontent.com", "release-assets.githubusercontent.com"].contains(host)
    }

    static func checkSize(_ bytes: Int64) throws {
        guard (0...maximumBytes).contains(bytes) else { throw UpdateError.size }
    }

    static func checkBundle(id: String?, version: String?, identity: UpdateIdentity, release: String) throws {
        guard id == identity.bundleID else { throw UpdateError.identifier }
        guard version == release, UpdateChecker.isNewer(release, than: identity.version) else {
            throw UpdateError.version
        }
    }

    static func isTranslocated(_ url: URL) -> Bool {
        url.pathComponents.contains("AppTranslocation")
    }
}

struct UpdateIdentity: Sendable {
    let bundleID: String
    let teamID: String
    let version: String

    var requirement: String? {
        let valid = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789.-")
        guard !bundleID.isEmpty, !teamID.isEmpty,
              bundleID.unicodeScalars.allSatisfy(valid.contains),
              teamID.unicodeScalars.allSatisfy(valid.contains) else { return nil }
        return #"anchor apple generic and identifier "\#(bundleID)" and certificate leaf[subject.OU] = "\#(teamID)""#
    }
}

enum UpdatePhase: Equatable, Sendable {
    case idle
    case downloading(received: Int64, total: Int64?)
    case verifying
    case installing
    case restarting
    case failed(String)

    var busy: Bool {
        switch self {
        case .idle, .failed: false
        default: true
        }
    }

    func next(_ phase: Self) -> Self {
        switch (self, phase) {
        case (.idle, .downloading), (.failed, .downloading),
             (.downloading, .downloading), (.downloading, .idle), (.downloading, .verifying),
             (.verifying, .installing), (.installing, .restarting),
             (.downloading, .failed), (.verifying, .failed), (.installing, .failed):
            phase
        default:
            self
        }
    }
}

enum UpdateError: String, LocalizedError {
    case host = "La descarga o su redirección apunta a una dirección no permitida."
    case download = "No se pudo descargar el archivo completo. Vuelve a intentarlo."
    case size = "El tamaño del archivo no es válido o supera los 200 MB."
    case archive = "El ZIP debe contener una sola app válida en la raíz."
    case identifier = "El identificador de la app no coincide."
    case version = "La versión no coincide con el release o no es más reciente."
    case signature = "La firma de la app no es válida o pertenece a otro equipo."
    case assessment = "macOS no pudo confirmar la notarización de la app."
    case location = "Mueve la app a /Applications y vuelve a intentarlo"
    case disk = "No se pudo guardar la actualización. Comprueba el espacio y los permisos."
    case quarantine = "No se pudo quitar la cuarentena de la copia verificada."
    case replace = "No se pudo sustituir la app. Se restauró la versión anterior."
    case restore = "No se pudo restaurar la app. Recupera la versión anterior de la Papelera."
    case restart = "No se pudo preparar el reinicio de la app."
    case changed = "La app instalada cambió. Vuelve a abrirla antes de actualizar."

    var errorDescription: String? { rawValue }
}
