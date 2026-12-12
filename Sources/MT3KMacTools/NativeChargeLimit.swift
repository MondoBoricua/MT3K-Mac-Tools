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

struct BatteryReading {
    var percent: Int = 0
    var chargingState: String = "unknown"
    var powerSource: String = "unknown"
    var hasBattery = false

    var adapterConnected: Bool {
        powerSource.localizedCaseInsensitiveContains("AC")
    }
}

struct BatterySMCProbe {
    var chargeInhibit = false
    var forceDischarge = false
    var bclm = false
    var chargingInhibited = false
    var forceDischarging = false
    var bclmValue: String = "unavailable"

    var hasModernControl: Bool { chargeInhibit }
}

/// Parser puro del probe del daemon y del helper (testeable sin AppKit). El helper
/// SIEMPRE emite `chargeInhibit`/`forceDischarge`/`bclm` (MT3KBatteryHelper/main.swift):
/// si falta uno la respuesta está vacía o truncada → nil ("sin probe"), nunca un
/// struct por defecto que falsee "no soportado".
enum BatteryProbeParser {
    static let requiredKeys: Set<String> = ["chargeInhibit", "forceDischarge", "bclm"]

    static func parse(_ raw: String) -> BatterySMCProbe? {
        var probe = BatterySMCProbe()
        var seen: Set<String> = []
        for line in raw.split(whereSeparator: \.isNewline) {
            let parts = line.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false).map(String.init)
            guard parts.count == 2, !parts[0].isEmpty else { return nil }
            let key = parts[0]
            let value = parts[1].trimmingCharacters(in: .whitespacesAndNewlines)
            guard !value.isEmpty else { return nil }
            // Una clave reconocida dos veces (o un booleano cortado a media
            // palabra) delata una lectura corrupta: se rechaza COMPLETA, porque
            // registrarla como campo presente + falso activaría nativeOnly con
            // una respuesta truncada.
            guard !seen.contains(key) else { return nil }
            switch key {
            case "chargeInhibit":
                guard let flag = Bool(value) else { return nil }
                probe.chargeInhibit = flag
            case "forceDischarge":
                guard let flag = Bool(value) else { return nil }
                probe.forceDischarge = flag
            case "bclm":
                guard let flag = Bool(value) else { return nil }
                probe.bclm = flag
            case "chargingInhibited":
                guard let flag = Bool(value) else { return nil }
                probe.chargingInhibited = flag
            case "forceDischarging":
                guard let flag = Bool(value) else { return nil }
                probe.forceDischarging = flag
            case "bclmValue":
                guard value == "unavailable" || UInt8(value) != nil else { return nil }
                probe.bclmValue = value
            default:
                // Clave desconocida (helper futuro): se ignora sin rastrear duplicados.
                continue
            }
            seen.insert(key)
        }
        guard requiredKeys.isSubset(of: seen) else { return nil }
        return probe
    }
}
