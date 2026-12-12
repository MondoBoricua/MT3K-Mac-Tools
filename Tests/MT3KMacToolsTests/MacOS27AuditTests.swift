import Testing
import Foundation
@testable import MT3KMacTools

// Regresiones de la auditoría macOS 27 (2026-12-12). Cada suite cubre un fix;
// la lógica bajo test es la parte pura extraída de cada arreglo.
@Suite("Flow: restauración del portapapeles tras un dictado")
struct FlowClipboardRestoreTests {
    @Test("Restaura si nadie escribió después de nuestra escritura")
    func restoresWhenUntouched() {
        #expect(FlowClipboardRestore.shouldRestore(ourChangeCount: 42, currentChangeCount: 42, cancelled: false))
    }

    @Test("No restaura si el usuario copió algo en medio (changeCount distinto)")
    func skipsWhenUserCopied() {
        #expect(!FlowClipboardRestore.shouldRestore(ourChangeCount: 42, currentChangeCount: 43, cancelled: false))
    }

    @Test("No restaura si otro dictado canceló la espera")
    func skipsWhenCancelled() {
        #expect(!FlowClipboardRestore.shouldRestore(ourChangeCount: 42, currentChangeCount: 42, cancelled: true))
    }

    @Test("No restaura con un changeCount degenerado de nuestra escritura")
    func skipsWhenOurCountIsZero() {
        #expect(!FlowClipboardRestore.shouldRestore(ourChangeCount: 0, currentChangeCount: 0, cancelled: false))
    }
}

@Suite("Batería: parser del probe del helper")
struct BatteryProbeParserTests {
    @Test("Respuesta completa del helper se parsea con todos los campos")
    func parsesFullResponse() {
        // Salida real medida del probe (helper de /Applications en esta Mac).
        let raw = """
        chargeInhibit=false
        forceDischarge=true
        bclm=false
        chargingInhibited=false
        forceDischarging=false
        bclmValue=unavailable
        """
        let probe = BatteryProbeParser.parse(raw)
        #expect(probe != nil)
        #expect(probe?.chargeInhibit == false)
        #expect(probe?.forceDischarge == true)
        #expect(probe?.bclm == false)
        #expect(probe?.chargingInhibited == false)
        #expect(probe?.forceDischarging == false)
        #expect(probe?.bclmValue == "unavailable")
        #expect(probe?.hasModernControl == false)
    }

    @Test("«ok» sin campos no cuenta como probe válido")
    func rejectsOkWithoutFields() {
        #expect(BatteryProbeParser.parse("ok") == nil)
    }

    @Test("Cadena vacía no cuenta como probe válido")
    func rejectsEmptyString() {
        #expect(BatteryProbeParser.parse("") == nil)
    }

    @Test("Respuesta truncada (sin bclm) no cuenta como probe válido")
    func rejectsTruncatedResponse() {
        let raw = """
        chargeInhibit=false
        forceDischarge=true
        chargingInhibited=false
        """
        #expect(BatteryProbeParser.parse(raw) == nil)
    }

    @Test("Respuesta con control moderno mantiene hasModernControl")
    func parsesModernControl() {
        let raw = """
        chargeInhibit=true
        forceDischarge=false
        bclm=false
        chargingInhibited=true
        forceDischarging=false
        bclmValue=unavailable
        """
        let probe = BatteryProbeParser.parse(raw)
        #expect(probe?.hasModernControl == true)
    }
}
