import Foundation

struct UpdateRelease: Codable, Identifiable, Sendable {
    struct Asset: Codable, Sendable {
        let name: String
        let browser_download_url: String
        let size: Int64?

        var downloadURL: URL? {
            guard name.hasPrefix("MT3K-Mac-Tools-"), name.hasSuffix("-arm64.zip"),
                  !name.contains("/"), let url = URL(string: browser_download_url),
                  UpdatePolicy.allowsAsset(url) else { return nil }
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
    static let repository = "MondoBoricua/MT3K-Mac-Tools"
    static let maximumBytes: Int64 = 200_000_000
    static let maximumExpandedBytes = 1_000_000_000

    static func allowsAsset(_ url: URL) -> Bool {
        guard allows(url), url.host?.lowercased() == "github.com" else { return false }
        let path = url.path(percentEncoded: true)
        let prefix = "/\(repository)/releases/download/"
        guard path.hasPrefix(prefix) else { return false }
        let parts = path.dropFirst(prefix.count).split(separator: "/", omittingEmptySubsequences: false)
        return parts.count == 2 && parts.allSatisfy {
            guard let value = String($0).removingPercentEncoding else { return false }
            return !value.isEmpty && value != "." && value != ".." && !value.contains("/") && !value.contains("\\")
        }
    }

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

    var canDismiss: Bool { !busy || self == .restarting }

    var canCancel: Bool {
        switch self {
        case .downloading, .verifying: true
        default: false
        }
    }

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
             (.verifying, .idle), (.verifying, .installing), (.installing, .restarting),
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
    case expansion = "El contenido del ZIP supera 1 GB. Se canceló la extracción."
    case timeout = "La comprobación tardó demasiado. Se canceló la actualización."
    case installed = "No se pudo leer la información de la app instalada."
    case administrator = "La app pertenece a root y no tienes permiso para sustituirla. Pide ayuda al administrador."
    case volume = "La app y la carpeta temporal deben estar en el mismo volumen. Mueve la app a /Applications."
    case trash = "No se pudo enviar la copia anterior a la Papelera. Se deshizo el cambio."
    case identifier = "El identificador de la app no coincide."
    case version = "La versión no coincide con el release o no es más reciente."
    case signature = "La firma de la app no es válida o pertenece a otro equipo."
    case assessment = "macOS no pudo confirmar la notarización de la app."
    case location = "Mueve la app a /Applications y vuelve a intentarlo"
    case disk = "No se pudo guardar la actualización. Comprueba el espacio y los permisos."
    case quarantine = "No se pudo quitar la cuarentena de la copia verificada."
    case replace = "No se pudo sustituir la app. Se conservó la versión anterior."
    case restore = "No se pudo deshacer el intercambio. Se conservó la carpeta de recuperación."
    case restart = "No se pudo preparar el reinicio de la app."
    case changed = "La app instalada cambió. Vuelve a abrirla antes de actualizar."

    var errorDescription: String? { rawValue }
}
