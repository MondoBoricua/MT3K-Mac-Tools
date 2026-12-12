import Testing
@testable import MT3KMacTools

struct BatteryProbeTailTests {
    @Test @MainActor func unmeasuredPanelHasNoHardwareVerdict() {
        let state = BatteryGuardState()
        #expect(state.probeUnavailableText == "Sin lectura")
    }

    @Test func truncatedTailInvalidatesProbe() {
        let prefix = "chargeInhibit=false\nforceDischarge=true\nbclm=false\n"
        for tail in ["chargingInhibited=", "forceDischarging=", "bclmValue=", "bclmValue=unav", "chargingInhib"] {
            #expect(BatteryProbeParser.parse(prefix + tail) == nil)
        }
        #expect(BatteryProbeParser.parse(prefix + "bclmValue=80")?.bclmValue == "80")
        #expect(BatteryProbeParser.parse(prefix + "future=ignored") != nil)
    }
}
