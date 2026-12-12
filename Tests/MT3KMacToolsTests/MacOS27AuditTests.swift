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

@Suite("Homebrew: parser y conteo de outdated (JSON v2)")
struct BrewOutdatedTests {
    private let oneFormulaOneCask = """
    {"formulae":[{"name":"wget","installed_versions":["1.21"],"current_version":"1.22","pinned":false,"pinned_version":null}],
     "casks":[{"name":"firefox","installed_versions":["160.0"],"current_version":"161.0","pinned":false,"pinned_version":null}]}
    """

    @Test("Una fórmula + un cask cuentan 2, no 3")
    func countsFormulaPlusCaskAsTwo() {
        let entries = BrewOutdated.entries(fromJSON: Data(oneFormulaOneCask.utf8))
        #expect(entries?.count == 2)
        #expect(BrewOutdated.count(fromJSON: Data(oneFormulaOneCask.utf8)) == 2)
        #expect(entries?.contains(BrewOutdatedEntry(kind: .formula, token: "wget")) == true)
        #expect(entries?.contains(BrewOutdatedEntry(kind: .cask, token: "firefox")) == true)
    }

    @Test("Fórmula y cask con el mismo nombre no se funden (clave tipo + token)")
    func keepsFormulaAndCaskDistinct() {
        let json = """
        {"formulae":[{"name":"speedtest"}],"casks":[{"name":"speedtest"}]}
        """
        #expect(BrewOutdated.count(fromJSON: Data(json.utf8)) == 2)
    }

    @Test("Duplicados del mismo tipo se eliminan")
    func deduplicatesSameKind() {
        let json = """
        {"formulae":[{"name":"wget"},{"name":"wget"}],"casks":[]}
        """
        #expect(BrewOutdated.count(fromJSON: Data(json.utf8)) == 1)
    }

    @Test("JSON vacío válido cuenta 0 actualizaciones")
    func countsEmptyAsZero() {
        let json = """
        {"formulae":[],"casks":[]}
        """
        #expect(BrewOutdated.count(fromJSON: Data(json.utf8)) == 0)
    }

    @Test("Un fallo de brew no cuenta como 0: el parser devuelve nil")
    func rejectsMalformedJSON() {
        #expect(BrewOutdated.count(fromJSON: Data("ok".utf8)) == nil)
        #expect(BrewOutdated.count(fromJSON: Data("".utf8)) == nil)
        #expect(BrewOutdated.entries(fromJSON: Data("Error: fetch failed".utf8)) == nil)
    }

    @Test("JSON truncado (arreglo faltante) devuelve nil")
    func rejectsTruncatedJSON() {
        let json = """
        {"formulae":[{"name":"wget"}]}
        """
        #expect(BrewOutdated.count(fromJSON: Data(json.utf8)) == nil)
    }

    @Test("Casks viejos con \"token\" también se aceptan")
    func acceptsLegacyCaskToken() {
        let json = """
        {"formulae":[{"name":"wget"}],"casks":[{"token":"firefox"}]}
        """
        #expect(BrewOutdated.count(fromJSON: Data(json.utf8)) == 2)
    }
}

@Suite("Flow: nombre del modelo local efectivo")
struct FlowEffectiveModelTests {
    @Test("La carpeta descargada manda sobre el nombre pedido")
    func folderNameWins() {
        #expect(FlowLocalTranscriber.resolveEffectiveModel(
            folderLastComponent: "openai_whisper-base", requested: "large-v3_turbo") == "openai_whisper-base")
    }

    @Test("Sin carpeta conocida se muestra el nombre pedido")
    func fallsBackToRequested() {
        #expect(FlowLocalTranscriber.resolveEffectiveModel(
            folderLastComponent: nil, requested: "large-v3_turbo") == "large-v3_turbo")
        #expect(FlowLocalTranscriber.resolveEffectiveModel(
            folderLastComponent: "", requested: "large-v3_turbo") == "large-v3_turbo")
    }
}
