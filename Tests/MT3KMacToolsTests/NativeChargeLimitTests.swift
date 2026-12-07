import Foundation
import Testing
@testable import MT3KMacTools

/// Fixture sintético: clase local con NSSecureCoding archivada como "ChargeCtrlPolicy"
/// para reproducir la forma del plist de powerd sin usar datos reales de ninguna Mac.
/// `@objc` da un nombre de runtime estable, requerido por NSCoding bajo Swift 6.
@objc(MT3KSyntheticChargePolicy)
private final class SyntheticChargePolicy: NSObject, NSSecureCoding {
    static var supportsSecureCoding: Bool { true }

    let reason: String
    let soclimit: Int
    let terminated: Bool

    init(reason: String, soclimit: Int, terminated: Bool = false) {
        self.reason = reason
        self.soclimit = soclimit
        self.terminated = terminated
        super.init()
    }

    init?(coder: NSCoder) {
        guard let reason = coder.decodeObject(of: NSString.self, forKey: "reason") as String? else { return nil }
        self.reason = reason as String
        self.soclimit = coder.decodeInteger(forKey: "soclimit")
        self.terminated = coder.decodeBool(forKey: "terminated")
    }

    func encode(with coder: NSCoder) {
        coder.encode(reason, forKey: "reason")
        coder.encode(soclimit, forKey: "soclimit")
        coder.encode(terminated, forKey: "terminated")
    }
}

private func syntheticPoliciesData(root: Any) -> Data {
    NSKeyedArchiver.setClassName("ChargeCtrlPolicy", for: SyntheticChargePolicy.self)
    let policies = try! NSKeyedArchiver.archivedData(withRootObject: root, requiringSecureCoding: false)
    let outer: [String: Any] = ["bootSessionUUID": UUID().uuidString, "policies": policies]
    return try! PropertyListSerialization.data(fromPropertyList: outer, format: .binary, options: 0)
}

private func makePreferencesData(soclimit: Int, terminated: Bool, reason: String = "manualChargeLimit") -> Data {
    syntheticPoliciesData(root: SyntheticChargePolicy(reason: reason, soclimit: soclimit, terminated: terminated))
}

@Suite("Charge Limit nativo de macOS")
struct NativeChargeLimitTests {

    @Test("isSupported: tabla de versiones y arquitectura")
    func supportTable() {
        let cases: [(major: Int, minor: Int, silicon: Bool, expected: Bool)] = [
            (26, 3, true, false),   // anterior a 26.4
            (26, 4, true, true),    // primera versión con Charge Limit nativo
            (26, 9, true, true),
            (27, 2, true, true),    // versión de la Mac de pruebas
            (26, 4, false, false),  // Intel: nunca
            (27, 2, false, false)
        ]
        for (index, scenario) in cases.enumerated() {
            let os = OperatingSystemVersion(majorVersion: scenario.major, minorVersion: scenario.minor, patchVersion: 0)
            #expect(NativeChargeLimit.isSupported(os: os, isAppleSilicon: scenario.silicon) == scenario.expected, "Caso \(index + 1)")
        }
    }

    @Test("Parser: fixture sintético con límite 80")
    func parsesSyntheticPolicy() {
        let data = makePreferencesData(soclimit: 80, terminated: false)
        #expect(NativeChargeLimit.limit(fromChargingPreferences: data) == 80)
    }

    @Test("Parser: política terminada devuelve nil")
    func terminatedPolicyReturnsNil() {
        let data = makePreferencesData(soclimit: 80, terminated: true)
        #expect(NativeChargeLimit.limit(fromChargingPreferences: data) == nil)
    }

    @Test("Parser: reason ajena a manualChargeLimit devuelve nil")
    func foreignReasonReturnsNil() {
        let data = makePreferencesData(soclimit: 90, terminated: false, reason: "otraPolitica")
        #expect(NativeChargeLimit.limit(fromChargingPreferences: data) == nil)
    }

    @Test("Parser: sin llave policies devuelve nil")
    func missingPoliciesReturnsNil() {
        let outer: [String: Any] = ["bootSessionUUID": UUID().uuidString]
        let data = try! PropertyListSerialization.data(fromPropertyList: outer, format: .binary, options: 0)
        #expect(NativeChargeLimit.limit(fromChargingPreferences: data) == nil)
    }

    @Test("Parser: datos basura devuelven nil")
    func garbageDataReturnsNil() {
        #expect(NativeChargeLimit.limit(fromChargingPreferences: Data("no es un plist".utf8)) == nil)
        #expect(NativeChargeLimit.limit(fromChargingPreferences: Data()) == nil)
    }

    @Test("Parser: dos políticas con soclimit distinto es ambiguo → nil")
    func ambiguousPoliciesReturnNil() {
        let data = syntheticPoliciesData(root: [
            SyntheticChargePolicy(reason: "manualChargeLimit", soclimit: 80, terminated: false),
            SyntheticChargePolicy(reason: "manualChargeLimit", soclimit: 90, terminated: false)
        ])
        #expect(NativeChargeLimit.limit(fromChargingPreferences: data) == nil)
    }

    @Test("Parser: dos políticas con el mismo soclimit devuelven el valor")
    func duplicatePoliciesReturnValue() {
        let data = syntheticPoliciesData(root: [
            SyntheticChargePolicy(reason: "manualChargeLimit", soclimit: 80, terminated: false),
            SyntheticChargePolicy(reason: "manualChargeLimit", soclimit: 80, terminated: false)
        ])
        #expect(NativeChargeLimit.limit(fromChargingPreferences: data) == 80)
    }

    @Test("mode: combinaciones de control del helper y soporte nativo")
    func controlModes() {
        #expect(NativeChargeLimit.mode(hasGuardControl: true, nativeSupported: true) == .guardAvailable)
        #expect(NativeChargeLimit.mode(hasGuardControl: true, nativeSupported: false) == .guardAvailable)
        #expect(NativeChargeLimit.mode(hasGuardControl: false, nativeSupported: true) == .nativeOnly)
        #expect(NativeChargeLimit.mode(hasGuardControl: false, nativeSupported: false) == .unavailable)
    }

    @Test("isHolding: retención en el límite")
    func holdingCases() {
        #expect(NativeChargeLimit.isHolding(percent: 80, onAC: true, isCharging: false, limit: 80))
        #expect(NativeChargeLimit.isHolding(percent: 85, onAC: true, isCharging: false, limit: 80))
        #expect(!NativeChargeLimit.isHolding(percent: 60, onAC: true, isCharging: false, limit: 80))
        #expect(!NativeChargeLimit.isHolding(percent: 80, onAC: true, isCharging: true, limit: 80))
        #expect(!NativeChargeLimit.isHolding(percent: 80, onAC: false, isCharging: false, limit: 80))
        #expect(!NativeChargeLimit.isHolding(percent: 95, onAC: true, isCharging: false, limit: 100))
        #expect(!NativeChargeLimit.isHolding(percent: 80, onAC: true, isCharging: false, limit: nil))
    }

    @Test("loopPlan: en nativeOnly solo refresca cada 60 s")
    func loopPlanNativeOnly() {
        let plan = BatteryGuardState.loopPlan(guardEnabled: true, daemonAutonomous: false, nativeOnly: true)
        #expect(!plan.evaluate)
        #expect(plan.interval == 60)

        // Sin nativeOnly el comportamiento previo queda intacto (parámetro con valor por defecto).
        let legacy = BatteryGuardState.loopPlan(guardEnabled: true, daemonAutonomous: false)
        #expect(legacy.evaluate)
        #expect(legacy.interval == 30)
    }

    @Test("mode: sin probe real el modo es unavailable")
    func modeWithoutProbeIsUnavailable() {
        #expect(NativeChargeLimit.mode(hasGuardControl: false, nativeSupported: true, probeSucceeded: false) == .unavailable)
        #expect(NativeChargeLimit.mode(hasGuardControl: false, nativeSupported: false, probeSucceeded: false) == .unavailable)
        #expect(NativeChargeLimit.mode(hasGuardControl: true, nativeSupported: true, probeSucceeded: false) == .unavailable)
    }

    @Test("Parser: soclimit true (CFBoolean) no puentea a Int 1")
    func boolSoclimitIsRejected() {
        let objects: [Any] = ["$null", "manualChargeLimit", ["soclimit": true, "terminated": false]]
        #expect(NativeChargeLimit.manualSocLimit(in: objects) == nil)
    }

    @Test("Parser: soclimit <true/> sobrevive el ida y vuelta del plist y se rechaza")
    func boolSoclimitInPlistIsRejected() throws {
        let objects: [Any] = ["$null", "manualChargeLimit", ["soclimit": true, "terminated": false]]
        let policiesData = try PropertyListSerialization.data(fromPropertyList: ["$objects": objects], format: .binary, options: 0)
        let data = try PropertyListSerialization.data(fromPropertyList: ["policies": policiesData], format: .binary, options: 0)
        #expect(NativeChargeLimit.limit(fromChargingPreferences: data) == nil)
    }

    @Test("Parser: bordes de rango de soclimit")
    func soclimitRangeEdges() {
        #expect(NativeChargeLimit.limit(fromChargingPreferences: makePreferencesData(soclimit: 0, terminated: false)) == nil)
        #expect(NativeChargeLimit.limit(fromChargingPreferences: makePreferencesData(soclimit: 101, terminated: false)) == nil)
        #expect(NativeChargeLimit.limit(fromChargingPreferences: makePreferencesData(soclimit: 1, terminated: false)) == 1)
        #expect(NativeChargeLimit.limit(fromChargingPreferences: makePreferencesData(soclimit: 100, terminated: false)) == 100)
    }

    @Test("Parser: terminated 1 (Int) cuenta como terminado; sin la clave se acepta")
    func terminatedVariants() {
        let terminatedAsInt: [Any] = ["manualChargeLimit", ["soclimit": 80, "terminated": 1]]
        #expect(NativeChargeLimit.manualSocLimit(in: terminatedAsInt) == nil)
        let withoutKey: [Any] = ["manualChargeLimit", ["soclimit": 80]]
        #expect(NativeChargeLimit.manualSocLimit(in: withoutKey) == 80)
    }

    @Test("Parser: manual vigente junto a otra política vigente con otro límite → nil")
    func mixedActivePoliciesReturnNil() {
        let data = syntheticPoliciesData(root: [
            SyntheticChargePolicy(reason: "manualChargeLimit", soclimit: 80, terminated: false),
            SyntheticChargePolicy(reason: "optimizedCharging", soclimit: 90, terminated: false)
        ])
        #expect(NativeChargeLimit.limit(fromChargingPreferences: data) == nil)
    }

    @Test("nativeOnlyStatus: texto con límite y sin límite")
    func nativeOnlyStatusTexts() {
        let withLimit = NativeChargeLimit.nativeOnlyStatus(limit: 80)
        #expect(withLimit.contains("80"))
        let withoutLimit = NativeChargeLimit.nativeOnlyStatus(limit: nil)
        #expect(!withoutLimit.isEmpty)
        #expect(withoutLimit.contains("Charge Limit"))
    }
}
