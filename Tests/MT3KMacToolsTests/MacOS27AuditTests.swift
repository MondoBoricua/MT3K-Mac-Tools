import Testing
import Foundation
import AppKit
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

    @Test("ownsClipboard: la generación nuestra sigue vigente si nadie escribió")
    func ownershipTracksOurGeneration() {
        #expect(FlowClipboardRestore.ownsClipboard(ourChangeCount: 43, currentChangeCount: 43))
        #expect(!FlowClipboardRestore.ownsClipboard(ourChangeCount: 43, currentChangeCount: 44))
        #expect(!FlowClipboardRestore.ownsClipboard(ourChangeCount: 0, currentChangeCount: 0))
    }
}

/// Doble de portapapeles para probar la restauración sin tocar NSPasteboard.
/// Almacena elementos como diccionarios tipo→data y simula copias ajenas durante la lectura o escritura.
@MainActor
private final class FlowPasteboardDouble: FlowPasteboard {
    private(set) var count = 0
    private(set) var items: [[NSPasteboard.PasteboardType: Data]] = []
    var shouldFailSetString = false
    var copyDuringRead = false
    var copyDuringSet = false
    var unavailable = false
    var failuresRemaining = 0
    var orderedItem: NSPasteboardItem?
    var writtenTypes: [NSPasteboard.PasteboardType] = []

    /// Texto plano del primer elemento con tipo .string (conveniencia para asserts).
    var text: String? {
        items.first?[.string].flatMap { String(data: $0, encoding: .utf8) }
    }

    var changeCount: Int { count }

    /// El usuario (u otra app) copía algo: generación nueva + contenido nuevo.
    func foreignWrite(_ text: String) {
        count += 1
        items = [[.string: Data(text.utf8)]]
    }

    func seed(_ text: String) {
        count += 1
        items = [[.string: Data(text.utf8)]]
    }

    /// Siembra elementos arbitrarios (imagen, RTF, varios elementos...).
    func seed(items: [[NSPasteboard.PasteboardType: Data]]) {
        count += 1
        self.items = items
    }

    var pasteboardItems: [NSPasteboardItem]? {
        if unavailable { return nil }
        if let orderedItem { return [orderedItem] }
        defer { if copyDuringRead { foreignWrite("B") } }
        return items.map { dataByType in
            let item = NSPasteboardItem()
            for (type, data) in dataByType { item.setData(data, forType: type) }
            return item
        }
    }

    func string(forType type: NSPasteboard.PasteboardType) -> String? {
        items.first?[type].flatMap { String(data: $0, encoding: .utf8) }
    }

    func clearContents() -> Int {
        count += 1
        items = []
        return count
    }

    func setString(_ string: String, forType type: NSPasteboard.PasteboardType) -> Bool {
        defer { if copyDuringSet { foreignWrite("B") } }
        if shouldFailSetString { return false }
        items = [[type: Data(string.utf8)]]
        return true
    }

    func writeObjects(_ objects: [any NSPasteboardWriting]) -> Bool {
        if failuresRemaining > 0 {
            failuresRemaining -= 1
            return false
        }
        writtenTypes = (objects.first as? NSPasteboardItem)?.types ?? []
        items = objects.compactMap { object in
            guard let item = object as? NSPasteboardItem else { return nil }
            var dataByType: [NSPasteboard.PasteboardType: Data] = [:]
            for type in item.types {
                if let data = item.data(forType: type) { dataByType[type] = data }
            }
            return dataByType.isEmpty ? nil : dataByType
        }
        return true
    }
}

@Suite("Flow: pegado y restauración con doble de portapapeles")
@MainActor
struct FlowClipboardCoordinatorTests {
    private func makeCoordinator(_ double: FlowPasteboardDouble) -> FlowClipboardCoordinator {
        let coordinator = FlowClipboardCoordinator(pasteboard: double)
        coordinator.restoreDelay = .milliseconds(10)
        return coordinator
    }

    @Test("Una copia ajena intercalada entre la escritura y el chequeo aborta el pegado")
    func foreignWriteBetweenWriteAndOwnershipCheckPreventsPaste() {
        let double = FlowPasteboardDouble()
        double.seed("A")
        let coordinator = makeCoordinator(double)
        // Otra app copia B tras setString, antes del chequeo de propiedad.
        double.copyDuringSet = true

        let generation = coordinator.writeForPaste("D1")

        #expect(generation == nil)           // no se envía Cmd+V: pegaría B
        #expect(double.text == "B")          // la copia ajena queda intacta
        #expect(coordinator.pending == nil)  // y no se restaurará A encima de B
    }

    @Test("Dos dictados en cadena terminan con la copia ORIGINAL del usuario")
    func chainedDictationsKeepTheOriginalCopy() async {
        let double = FlowPasteboardDouble()
        double.seed("A")
        let coordinator = makeCoordinator(double)

        #expect(coordinator.writeForPaste("D1") != nil)
        coordinator.scheduleRestore()
        // El segundo dictado llega antes de que la restauración de A dispare.
        #expect(coordinator.writeForPaste("D2") != nil)
        coordinator.scheduleRestore()

        try? await Task.sleep(for: .milliseconds(80))
        #expect(double.text == "A")   // no D1 ni D2: la copia inicial del usuario
        #expect(coordinator.pending == nil)
    }

    @Test("Una copia del usuario durante la espera gana: no se restaura encima")
    func userCopyDuringWaitWins() async {
        let double = FlowPasteboardDouble()
        double.seed("A")
        let coordinator = makeCoordinator(double)

        #expect(coordinator.writeForPaste("D1") != nil)
        coordinator.scheduleRestore()
        double.foreignWrite("B")      // el usuario copió B durante los 900 ms

        try? await Task.sleep(for: .milliseconds(80))
        #expect(double.text == "B")
        #expect(coordinator.pending == nil)
    }

    @Test("El portapapeles vacío vuelve a quedar vacío")
    func emptyClipboardReturnsToEmpty() async {
        let double = FlowPasteboardDouble()
        let coordinator = makeCoordinator(double)

        #expect(coordinator.writeForPaste("D1") != nil)
        coordinator.scheduleRestore()

        try? await Task.sleep(for: .milliseconds(80))
        #expect(double.items.isEmpty)
        #expect(coordinator.pending == nil)
    }

    @Test("Si la escritura falla se repone el original en el acto")
    func failedWriteDoesNotPaste() {
        let double = FlowPasteboardDouble()
        double.seed("A")
        let coordinator = makeCoordinator(double)
        double.shouldFailSetString = true

        #expect(coordinator.writeForPaste("D1") == nil)
        #expect(coordinator.pending == nil)
        #expect(double.text == "A")

        double.copyDuringSet = true
        #expect(coordinator.writeForPaste("D2") == nil)
        #expect(double.text == "B")
        #expect(coordinator.pending == nil)
    }

    @Test func copyDuringSnapshotWins() {
        let double = FlowPasteboardDouble()
        double.seed("A")
        double.copyDuringRead = true
        let coordinator = makeCoordinator(double)
        #expect(coordinator.writeForPaste("D1") == nil)
        #expect(double.text == "B")
        #expect(coordinator.pending == nil)
    }

    @Test("Un dictado que nunca pega no cancela la restauración pendiente")
    func dictationWithoutPasteKeepsPendingRestoreAlive() async {
        let double = FlowPasteboardDouble()
        double.seed("A")
        let coordinator = makeCoordinator(double)

        #expect(coordinator.writeForPaste("D1") != nil)
        coordinator.scheduleRestore()
        // Un segundo dictado empieza y termina SIN pegar: aquí no se llama a
        // writeForPaste ni scheduleRestore, así que la espera original sigue viva.

        try? await Task.sleep(for: .milliseconds(80))
        #expect(double.text == "A")   // la copia original vuelve igualmente
    }

    @Test func unreadableClipboardAbortsPaste() {
        let double = FlowPasteboardDouble()
        double.seed("original")
        double.unavailable = true
        #expect(makeCoordinator(double).writeForPaste("D") == nil)
        #expect(double.text == "original")
    }

    @Test func preservesEmptyMarkersAndOrder() async throws {
        let double = FlowPasteboardDouble()
        let marker = NSPasteboard.PasteboardType("org.nspasteboard.ConcealedType")
        let original = NSPasteboardItem()
        #expect(original.setData(Data(), forType: marker))
        #expect(original.setString("A", forType: .string))
        double.orderedItem = original
        let coordinator = makeCoordinator(double)
        #expect(coordinator.writeForPaste("D") != nil)
        coordinator.scheduleRestore()
        try await Task.sleep(for: .milliseconds(80))
        #expect(double.writtenTypes == original.types)
        #expect(double.items.first?[marker] == Data())
        #expect(double.text == "A")
    }

    @Test func retriesFailedRestoreWhileStillOwner() async throws {
        let double = FlowPasteboardDouble()
        double.seed("original")
        double.failuresRemaining = 1
        let coordinator = makeCoordinator(double)
        #expect(coordinator.writeForPaste("D") != nil)
        coordinator.scheduleRestore()
        try await Task.sleep(for: .milliseconds(80))
        #expect(double.text == "original")
    }

    @Test("Snapshot y reescritura en el doble conservan el texto")
    func snapshotRoundTrip() throws {
        let double = FlowPasteboardDouble()
        double.seed("texto del usuario")
        let snapshot = try #require(FlowClipboardSnapshot(from: double))
        #expect(!snapshot.items.isEmpty)

        _ = double.clearContents()
        #expect(snapshot.write(to: double))
        #expect(double.text == "texto del usuario")
    }

    @Test func isolatedPasteboardRoundTrip() async throws {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let marker = NSPasteboard.PasteboardType("org.nspasteboard.ConcealedType")
        let item = NSPasteboardItem()
        #expect(item.setData(Data(), forType: marker))
        #expect(item.setString("original", forType: .string))
        #expect(board.writeObjects([item]))
        let types = board.pasteboardItems?.first?.types
        let coordinator = FlowClipboardCoordinator(pasteboard: board)
        coordinator.restoreDelay = .milliseconds(10)
        #expect(coordinator.writeForPaste("D") != nil)
        coordinator.scheduleRestore()
        try await Task.sleep(for: .milliseconds(100))
        #expect(board.string(forType: .string) == "original")
        #expect(board.pasteboardItems?.first?.types == types)
        #expect(board.data(forType: marker) == Data())
    }

    @Test func repeatedRestoreFailureIsReported() async throws {
        let double = FlowPasteboardDouble()
        double.seed("original")
        double.failuresRemaining = 2
        let coordinator = makeCoordinator(double)
        var failed = false
        coordinator.onRestoreFailure = { failed = true }
        #expect(coordinator.writeForPaste("D") != nil)
        coordinator.scheduleRestore()
        try await Task.sleep(for: .milliseconds(80))
        #expect(failed)
        #expect(coordinator.pending == nil)
    }

    @Test("La restauración conserva imagen, texto enriquecido y varios elementos")
    func restorePreservesImageRtfAndMultipleItems() async {
        let png = Data([0x89, 0x50, 0x4E, 0x47])                       // firma PNG
        let rtf = Data("{\\rtf1 hola enriquecido}".utf8)
        let original: [[NSPasteboard.PasteboardType: Data]] = [
            [.png: png],
            [.rtf: rtf, .string: Data("texto plano".utf8)]
        ]
        let double = FlowPasteboardDouble()
        double.seed(items: original)
        let coordinator = makeCoordinator(double)

        #expect(coordinator.writeForPaste("D1") != nil)
        #expect(double.items == [[.string: Data("D1".utf8)]])   // el dictado reemplazó todo
        coordinator.scheduleRestore()

        try? await Task.sleep(for: .milliseconds(80))
        // Imagen, RTF y los dos elementos vuelven intactos, no sólo el texto.
        #expect(double.items == original)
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

    @Test("Booleano cortado a media palabra (bclm=tru) no cuenta como probe válido")
    func rejectsTruncatedValueInsideAField() {
        let raw = """
        chargeInhibit=false
        forceDischarge=true
        bclm=tru
        """
        #expect(BatteryProbeParser.parse(raw) == nil)
    }

    @Test("Campo obligatorio repetido con valores distintos no cuenta como probe válido")
    func rejectsDuplicatedField() {
        let raw = """
        chargeInhibit=false
        forceDischarge=true
        bclm=true
        bclm=false
        """
        #expect(BatteryProbeParser.parse(raw) == nil)
    }

    @Test("Booleano opcional truncado (chargingInhibited=tru) también rechaza la respuesta")
    func rejectsTruncatedOptionalBoolean() {
        let raw = """
        chargeInhibit=true
        forceDischarge=false
        bclm=false
        chargingInhibited=tru
        """
        #expect(BatteryProbeParser.parse(raw) == nil)
    }

    @Test("Con una respuesta truncada el modo es unavailable, nunca nativeOnly")
    func truncatedResponseDecidesUnavailableMode() {
        let truncated = """
        chargeInhibit=false
        forceDischarge=true
        bclm=tru
        """
        let probe = BatteryProbeParser.parse(truncated)
        // Sin probe válido no se midió nada: el modo no entra en nativeOnly y la
        // preferencia batteryGuardEnabled no se borra.
        #expect(probe == nil)
        #expect(NativeChargeLimit.mode(
            hasGuardControl: probe?.hasModernControl == true || probe?.bclm == true,
            nativeSupported: true,
            probeSucceeded: probe != nil) == .unavailable)
    }

    @Test("Respuestas válidas siguen decidiendo guardAvailable y nativeOnly")
    func validResponsesKeepModeDecision() {
        let withBclm = BatteryProbeParser.parse("chargeInhibit=false\nforceDischarge=true\nbclm=true")
        #expect(NativeChargeLimit.mode(
            hasGuardControl: withBclm?.hasModernControl == true || withBclm?.bclm == true,
            nativeSupported: true,
            probeSucceeded: withBclm != nil) == .guardAvailable)

        let withoutControl = BatteryProbeParser.parse("chargeInhibit=false\nforceDischarge=true\nbclm=false")
        #expect(NativeChargeLimit.mode(
            hasGuardControl: withoutControl?.hasModernControl == true || withoutControl?.bclm == true,
            nativeSupported: true,
            probeSucceeded: withoutControl != nil) == .nativeOnly)
    }
}

@Suite("Batería: estado del panel con probe no medible")
struct BatteryProbeStatusTests {
    @Test("Con daemon accesible y respuesta vacía no se dice «no expone llaves SMC»")
    func unmeasuredProbeIsNotIncompatibleHardware() {
        let message = BatteryGuardState.statusMessage(
            hasBattery: true,
            controlMode: .unavailable,
            helperAvailable: true,
            daemonReachable: true,
            daemonInstalled: true,
            probeMeasured: false,
            probe: BatterySMCProbe(),
            nativeLimit: nil
        )
        #expect(message == BatteryGuardState.unmeasuredProbeStatus)
        #expect(!message.contains("no expone llaves SMC"))
    }

    @Test("Probe medido sin control SMC sigue describiendo el hardware como incompatible")
    func measuredWithoutControlKeepsHardwareMessage() {
        let message = BatteryGuardState.statusMessage(
            hasBattery: true,
            controlMode: .unavailable,
            helperAvailable: true,
            daemonReachable: true,
            daemonInstalled: true,
            probeMeasured: true,
            probe: BatterySMCProbe(),
            nativeLimit: nil
        )
        #expect(message == "Este Mac no expone llaves SMC compatibles para control nativo.")
    }

    @Test("Helper que no responde sigue pidiendo reinstalación, no culpa del hardware")
    func unreachableDaemonKeepsInstallMessage() {
        let message = BatteryGuardState.statusMessage(
            hasBattery: true,
            controlMode: .unavailable,
            helperAvailable: true,
            daemonReachable: false,
            daemonInstalled: true,
            probeMeasured: false,
            probe: BatterySMCProbe(),
            nativeLimit: nil
        )
        #expect(message.contains("Reinstálalo"))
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

    @Test("Los taps del catálogo cuentan como updates (fórmula y cask de tap)")
    @MainActor
    func consumerMatchesTapPackages() {
        func matches(_ entries: [BrewOutdatedEntry], _ method: InstallMethod) -> Bool {
            let state = BrewState()
            state.outdatedPackages = Set(entries)
            return state.isOutdated(method)
        }
        // Los dos casos del revisor: fórmula de tap (speedtest) y cask de tap (pear-desktop).
        #expect(matches([.init(kind: .formula, token: "speedtest")], .brewTap("teamookla/speedtest/speedtest")))
        #expect(matches([.init(kind: .cask, token: "pear-desktop")], .brewTap("pear-devs/pear/pear-desktop")))
        // Tipos explícitos siguen funcionando.
        #expect(matches([.init(kind: .formula, token: "wget")], .brewFormula("wget")))
        #expect(matches([.init(kind: .cask, token: "firefox")], .brewCask("firefox")))
        // Métodos no-brew no se marcan.
        #expect(matches([.init(kind: .formula, token: "speedtest")], .npm("speedtest")) == false)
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

    @Test("Fila sin identificador invalida el chequeo completo, nunca cuenta 0")
    func rejectsRowsWithoutIdentity() {
        #expect(BrewOutdated.count(fromJSON: Data(#"{"formulae":[{}],"casks":[]}"#.utf8)) == nil)
        #expect(BrewOutdated.count(fromJSON: Data(#"{"formulae":[],"casks":[{"name":""}]}"#.utf8)) == nil)
        #expect(BrewOutdated.count(fromJSON: Data(#"{"formulae":[{}],"casks":[{"token":""}]}"#.utf8)) == nil)
    }

    @Test("Una fila válida junto a una inválida también invalida el conteo")
    func rejectsValidRowNextToInvalidRow() {
        let json = """
        {"formulae":[{"name":"wget"},{"installed_versions":["1.0"]}],"casks":[]}
        """
        #expect(BrewOutdated.count(fromJSON: Data(json.utf8)) == nil)
    }

    @Test("Dos arreglos realmente vacíos siguen contando 0")
    func keepsZeroForTrulyEmptyArrays() {
        let json = """
        {"formulae":[],"casks":[]}
        """
        #expect(BrewOutdated.count(fromJSON: Data(json.utf8)) == 0)
    }
}

@Suite("Homebrew: stdout y stderr separados al correr brew")
struct BrewStdoutTests {
    @Test("Un aviso en stderr no invalida un JSON válido en stdout")
    func stderrWarningDoesNotInvalidateJSON() async {
        let data = await BrewOutdated.runStdout(
            executable: "/bin/sh",
            args: ["-c", "echo Warning: caskadopt >&2; printf '{\"formulae\":[{\"name\":\"speedtest\"}],\"casks\":[]}'"]
        )
        #expect(data != nil)
        #expect(BrewOutdated.count(fromJSON: data ?? Data()) == 1)
    }

    @Test("Stdout limpio sigue parseando igual que antes")
    func cleanStdoutStillParses() async {
        let data = await BrewOutdated.runStdout(
            executable: "/bin/sh",
            args: ["-c", #"printf '{"formulae":[{"name":"wget"}],"casks":[{"name":"firefox"}]}'"#]
        )
        #expect(BrewOutdated.count(fromJSON: data ?? Data()) == 2)
    }

    @Test("Exit != 0 devuelve nil aunque hubiera salida")
    func failingExitReturnsNil() async {
        let data = await BrewOutdated.runStdout(
            executable: "/bin/sh",
            args: ["-c", "echo '{\"formulae\":[],\"casks\":[]}'; exit 3"]
        )
        #expect(data == nil)
    }
}

@Suite("Homebrew: estados sin verificar, vigente y último dato conocido")
struct BrewUpdatesDisplayTests {
    private func display(
        count: Int, checkedAt: Date?, failed: Bool, age: TimeInterval = 60, ttl: TimeInterval = 15 * 60
    ) -> BrewUpdatesDisplay {
        BrewUpdatesDisplay.make(
            count: count, checkedAt: checkedAt, lastCheckFailed: failed, ttl: ttl,
            now: (checkedAt ?? Date()).addingTimeInterval(age)
        )
    }

    @Test("Primer fallo sin éxito previo es failed, nunca «todo al día»")
    func firstFailureIsFailedNotZero() {
        #expect(display(count: 0, checkedAt: nil, failed: true) == .failed)
    }

    @Test("Antes de correr el primer chequeo el estado es pending")
    func initialCheckIsPending() {
        #expect(display(count: 0, checkedAt: nil, failed: false) == .pending)
    }

    @Test("Éxito vacío sí es un 0 real (current)")
    func emptySuccessIsCurrentZero() {
        #expect(display(count: 0, checkedAt: Date(), failed: false) == .current(count: 0))
    }

    @Test("Éxito con updates es current con el conteo")
    func successfulCountIsCurrent() {
        #expect(display(count: 5, checkedAt: Date(), failed: false) == .current(count: 5))
    }

    @Test("Fallo tras un éxito previo muestra el último dato conocido con edad")
    func failureAfterSuccessIsStale() {
        #expect(display(count: 5, checkedAt: Date(), failed: true, age: 120) == .stale(count: 5, ageMinutes: 2))
        #expect(display(count: 0, checkedAt: Date(), failed: true) == .stale(count: 0, ageMinutes: 1))
    }

    @Test("Éxito viejo (fuera del TTL) también se muestra como último dato conocido")
    func expiredSuccessIsStale() {
        #expect(display(count: 3, checkedAt: Date(), failed: false, age: 20 * 60) == .stale(count: 3, ageMinutes: 20))
        #expect(display(count: 3, checkedAt: Date(), failed: false, age: 5 * 60) == .current(count: 3))
    }
}

@Suite("Homebrew: BrewState arranca sin verificar")
struct BrewStateInitialTests {
    @Test("El estado inicial de BrewState es pendiente, no «todo al día»")
    @MainActor
    func brewStateStartsPending() {
        let state = BrewState()
        #expect(state.outdatedCheckedAt == nil)
        #expect(state.outdatedCheckFailed == false)
        #expect(BrewUpdatesDisplay.make(
            count: 0, checkedAt: state.outdatedCheckedAt,
            lastCheckFailed: state.outdatedCheckFailed, now: Date()) == .pending)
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

@Suite("Flow: presentación del modelo local en el panel")
struct FlowLocalModelPresentationTests {
    @Test("Éxito: encabezado y estado nombran el modelo cargado")
    func successShowsEffectiveModel() {
        let effective = FlowLocalTranscriber.resolveEffectiveModel(
            folderLastComponent: "openai_whisper-large-v3_turbo", requested: "large-v3_turbo")
        let header = FlowLocalModelPresentation.header(effective: effective)
        let status = FlowLocalModelPresentation.statusAfterLoad(effective: effective)
        #expect(header.contains("openai_whisper-large-v3_turbo"))
        #expect(status == "Modelo local openai_whisper-large-v3_turbo listo.")
    }

    @Test("Alternativa (fallback): el panel muestra el EFECTIVO, nunca el pedido")
    func fallbackShowsEffectiveNotRequested() {
        let effective = FlowLocalTranscriber.resolveEffectiveModel(
            folderLastComponent: "openai_whisper-base", requested: "large-v3_turbo")
        let header = FlowLocalModelPresentation.header(effective: effective)
        let status = FlowLocalModelPresentation.statusAfterLoad(effective: effective)
        #expect(header.contains("openai_whisper-base"))
        #expect(!header.contains("large-v3_turbo"))
        #expect(status.contains("openai_whisper-base"))
        #expect(!status.contains("large-v3_turbo"))
    }

    @Test("Fallo total: sin carga confirmada el encabezado no nombra ningún modelo")
    func totalFailureMakesNoModelClaim() {
        let header = FlowLocalModelPresentation.header(effective: nil)
        #expect(!header.contains("large-v3_turbo"))
        #expect(header.contains("WhisperKit"))
        // Y el estado en reposo no dice «Preparando» si nada se está cargando.
        let idle = FlowLocalModelPresentation.idleStatus(effective: nil, ready: false)
        #expect(!idle.contains("Preparando"))
        #expect(idle.contains("sin verificar"))
    }

    @Test("Reintento exitoso: el estado «listo» sobrescribe el error anterior")
    func successfulRetryOverwritesPreviousError() {
        // Estado tras un fallo total: mensaje de error y sin modelo efectivo.
        let previousStatus = "No se pudo cargar el modelo local: red caída"
        // La carga confirmada posterior produce un estado limpio con el efectivo.
        let retried = FlowLocalModelPresentation.statusAfterLoad(effective: "openai_whisper-base")
        #expect(retried.contains("listo"))
        #expect(!retried.contains("No se pudo"))
        #expect(retried != previousStatus)
    }

    @Test("Con un modelo ya cargado el estado en reposo sigue siendo «listo»")
    func idleStatusWithLoadedModelStaysReady() {
        #expect(FlowLocalModelPresentation.idleStatus(effective: "openai_whisper-base", ready: true)
            == "Modelo local openai_whisper-base listo.")
    }

    @Test("Descarga exitosa sin carga: dice «descargado», nunca «listo»")
    func preloadOnlyStatesDownloadNotReady() {
        let status = FlowLocalModelPresentation.statusAfterPreload(model: "large-v3_turbo")
        #expect(status.contains("descargado"))
        #expect(!status.contains("listo"))
        #expect(status.contains("primer dictado"))
    }

    @Test("Descarga con fallback: el nombre mostrado es el efectivo")
    func preloadWithFallbackNamesEffective() {
        let effective = FlowLocalTranscriber.resolveEffectiveModel(
            folderLastComponent: "openai_whisper-base", requested: "large-v3_turbo")
        let status = FlowLocalModelPresentation.statusAfterPreload(model: effective)
        #expect(status.contains("openai_whisper-base"))
        #expect(!status.contains("large-v3_turbo"))
        #expect(!status.contains("listo"))
    }
}
