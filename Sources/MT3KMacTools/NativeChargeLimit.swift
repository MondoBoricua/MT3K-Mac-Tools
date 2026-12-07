// Charge Limit nativo de macOS (System Settings → Battery → Charging; macOS 26.4+, Apple silicon).
// Lógica pura sin UI: soporte, lectura del límite que powerd publica y modo de control.
import Darwin
import Foundation

/// Modo de control de carga disponible para el panel Battery.
enum ChargeControlMode: Equatable {
    /// El helper SMC puede inhibir o ajustar la carga: Battery Guard opera normal.
    case guardAvailable
    /// Sin llaves SMC útiles, pero macOS trae Charge Limit nativo: la app lo muestra y se aparta.
    case nativeOnly
    /// Ni control por helper ni Charge Limit nativo: solo diagnóstico.
    case unavailable
}

enum NativeChargeLimit {
    /// Plist que powerd publica con la política de carga activa (root:wheel 0644: legible sin root).
    static let chargingPreferencesPath = "/Library/Preferences/com.apple.powerd.charging.plist"

    /// Valor de `reason` que marca la política del ajuste manual del usuario.
    private static let manualReason = "manualChargeLimit"

    // MARK: Soporte

    /// Charge Limit nativo existe desde macOS 26.4 y solo en Apple silicon.
    static func isSupported(os: OperatingSystemVersion, isAppleSilicon: Bool) -> Bool {
        guard isAppleSilicon else { return false }
        return os.majorVersion > 26 || (os.majorVersion == 26 && os.minorVersion >= 4)
    }

    /// Soporte en esta máquina; `hw.optional.arm64` refleja el hardware incluso bajo Rosetta.
    static func supportedNow() -> Bool {
        isSupported(os: ProcessInfo.processInfo.operatingSystemVersion, isAppleSilicon: isAppleSilicon())
    }

    static func isAppleSilicon() -> Bool {
        var value: Int = 0
        var size = MemoryLayout<Int>.size
        return sysctlbyname("hw.optional.arm64", &value, &size, nil, 0) == 0 && value == 1
    }

    // MARK: Lectura del límite

    /// Límite de carga vigente publicado por powerd; nil si no se puede leer o parsear.
    static func current() -> Int? {
        guard let data = FileManager.default.contents(atPath: chargingPreferencesPath) else { return nil }
        return limit(fromChargingPreferences: data)
    }

    /// Igual que `current()`, con la lectura y el parseo fuera del MainActor.
    static func currentOffMain() async -> Int? {
        await Task.detached(priority: .utility) { current() }.value
    }

    /// Plist externo → `policies` (Data) → plist interno del keyed archive → `soclimit`.
    /// `ChargeCtrlPolicy` es una clase privada de Apple: se parsea con PropertyListSerialization,
    /// nunca con NSKeyedUnarchiver. Cualquier forma inesperada devuelve nil (nunca lanza).
    static func limit(fromChargingPreferences data: Data) -> Int? {
        guard let outer = try? PropertyListSerialization.propertyList(from: data, options: [], format: nil) as? [String: Any],
              let policiesData = outer["policies"] as? Data,
              let policies = try? PropertyListSerialization.propertyList(from: policiesData, options: [], format: nil) as? [String: Any],
              let objects = policies["$objects"] as? [Any] else { return nil }
        return manualSocLimit(in: objects)
    }

    /// Busca en `$objects` la política del límite manual vigente y devuelve su `soclimit`.
    /// Las referencias `reason: UID(n)` del keyed archive llegan como tipos CF opacos
    /// (CFKeyedArchiverUID) sin accessor público, así que se usa la regla: `$objects`
    /// contiene el string `manualChargeLimit` y hay un dict vigente con `soclimit`
    /// entero en 1...100. Limitación documentada de no poder resolver `reason`:
    /// dos políticas vigentes con límites distintos dan nil, y una manual terminada
    /// junto a otra vigente reporta la vigente.
    static func manualSocLimit(in objects: [Any]) -> Int? {
        let strings = Set(objects.compactMap { $0 as? String })
        guard strings.contains(manualReason) else { return nil }

        var candidates: Set<Int> = []
        for object in objects {
            guard let policy = object as? [String: Any],
                  let rawLimit = policy["soclimit"],
                  // Un CFBoolean (`soclimit: true`) puentea a Int 1: se rechaza por tipo antes del cast.
                  CFGetTypeID(rawLimit as CFTypeRef) != CFBooleanGetTypeID(),
                  let soclimit = rawLimit as? Int,
                  (1...100).contains(soclimit) else { continue }
            if isTerminated(policy["terminated"]) { continue }
            candidates.insert(soclimit)
        }
        return candidates.count == 1 ? candidates.first : nil
    }

    /// `terminated` cuenta como terminado si es true o el número 1; ausente o cualquier
    /// otro valor se considera política vigente.
    private static func isTerminated(_ raw: Any?) -> Bool {
        guard let value = raw as? Int else { return false }
        return value == 1
    }

    // MARK: Modo de control y retención

    /// Con control del helper → Battery Guard; sin control y con Charge Limit nativo → nativeOnly.
    /// Con `probeSucceeded` false el probe no se pudo leer (ni daemon ni helper): no se
    /// midió nada, el modo es `unavailable` y la preferencia de Guard no se toca.
    static func mode(hasGuardControl: Bool, nativeSupported: Bool, probeSucceeded: Bool = true) -> ChargeControlMode {
        guard probeSucceeded else { return .unavailable }
        if hasGuardControl { return .guardAvailable }
        return nativeSupported ? .nativeOnly : .unavailable
    }

    /// El Mac está sostenido en el límite: enchufado, sin cargar, límite conocido < 100 y batería ≥ límite.
    static func isHolding(percent: Int, onAC: Bool, isCharging: Bool, limit: Int?) -> Bool {
        guard onAC, !isCharging, let limit, limit < 100 else { return false }
        return percent >= limit
    }

    // MARK: Estado

    /// Mensaje de estado del panel cuando el límite lo lleva macOS.
    static func nativeOnlyStatus(limit: Int?) -> String {
        if let limit {
            return "macOS ya limita la carga a \(limit)% con Charge Limit; Battery Guard no se ofrece en este equipo."
        }
        return "macOS ya gestiona el límite de carga con Charge Limit; Battery Guard no se ofrece en este equipo."
    }
}
