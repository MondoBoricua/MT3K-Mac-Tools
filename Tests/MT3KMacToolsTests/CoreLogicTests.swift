import Testing
import Foundation
@testable import MT3KMacTools

@Suite("Dominios de preferencias del sistema")
struct SystemPreferenceTests {
    @Test("Cada ajuste consulta su dominio y clave correspondientes")
    func preferenceLocations() {
        let expected: [(SystemSnapshot.Preference, String, String)] = [
            (.showHiddenFiles, "com.apple.finder", "AppleShowAllFiles"),
            (.showExtensions, "NSGlobalDomain", "AppleShowAllExtensions"),
            (.showPathBar, "com.apple.finder", "ShowPathbar"),
            (.showStatusBar, "com.apple.finder", "ShowStatusBar"),
            (.dockAutohide, "com.apple.dock", "autohide"),
            (.screenshotType, "com.apple.screencapture", "type")
        ]
        for (preference, domain, key) in expected {
            let location = SystemSnapshot.preferenceLocation(preference)
            #expect(location.domain == domain)
            #expect(location.key == key)
        }
    }
}

// MARK: - OllamaState.isCloudModel

@Suite("Detección de modelos Ollama Cloud")
struct OllamaCloudModelTests {
    @Test("Tag literal :cloud", arguments: ["glm-4.7:cloud", "qwen3-coder-next:cloud"])
    func literalCloudTag(name: String) {
        #expect(OllamaState.isCloudModel(name))
    }

    @Test("Tag con tamaño + -cloud", arguments: ["gemma4:31b-cloud", "gpt-oss:120b-cloud"])
    func sizedCloudTag(name: String) {
        #expect(OllamaState.isCloudModel(name))
    }

    @Test("Modelos locales no son cloud", arguments: ["llama3:8b", "gemma3:1b", "mistral", "cloudy:latest"])
    func localModels(name: String) {
        #expect(!OllamaState.isCloudModel(name))
    }
}

// MARK: - Catalog

@Suite("Integridad del catálogo de apps")
struct CatalogTests {
    @Test("Los ids del catálogo son únicos (un dup corrompe InstallCoordinator.statuses)")
    func uniqueIDs() {
        let ids = Catalog.items.map(\.id)
        let dupes = Dictionary(grouping: ids, by: { $0 }).filter { $1.count > 1 }.keys.sorted()
        #expect(dupes.isEmpty, "ids duplicados: \(dupes)")
    }

    @Test("Los presets solo referencian ids que existen en el catálogo")
    @MainActor
    func presetIDsExist() {
        let catalogIDs = Set(Catalog.items.map(\.id))
        let orphanIDs = Set(AppsView.presets.flatMap(\.itemIDs)).subtracting(catalogIDs).sorted()
        #expect(orphanIDs.isEmpty, "ids huérfanos: \(orphanIDs)")
    }

    @Test("Todo appName termina en .app (detección en /Applications)")
    func appNamesWellFormed() {
        for item in Catalog.items {
            if let appName = item.appName {
                #expect(appName.hasSuffix(".app"), "\(item.id): appName '\(appName)' sin sufijo .app")
            }
        }
    }
}

// MARK: - FlowTextCleaner.stripPreamble

@Suite("Limpieza de preámbulos del LLM")
struct StripPreambleTests {
    @Test("Preámbulo con dos puntos")
    func colonPreamble() {
        #expect(FlowTextCleaner.stripPreamble("Here's the cleaned text: hola mundo") == "hola mundo")
    }

    @Test("Preámbulo Output:")
    func outputPreamble() {
        #expect(FlowTextCleaner.stripPreamble("Output: hola mundo") == "hola mundo")
    }

    @Test("Comillas envolventes")
    func wrappingQuotes() {
        #expect(FlowTextCleaner.stripPreamble("\"hola mundo\"") == "hola mundo")
    }

    @Test("Texto normal queda intacto")
    func plainTextUntouched() {
        let text = "El deploy quedó listo para mañana."
        #expect(FlowTextCleaner.stripPreamble(text) == text)
    }

    @Test("Head largo tras 'Here is' (>20 chars antes del colon) no se recorta")
    func longHeadNotStripped() {
        let text = "Here is a very long introductory clause that keeps going: body"
        #expect(FlowTextCleaner.stripPreamble(text) == text)
    }
}

// MARK: - StatsParsers

@Suite("Parser de ciclos de batería (ioreg)")
struct CycleCountTests {
    @Test("Ignora DesignCycleCount y encuentra CycleCount exacto")
    func exactKeyWins() {
        let ioreg = """
              "DesignCycleCount9C" = 1000
              "CycleCount" = 187
              "BatterySerialNumber" = "F8Y2..."
        """
        #expect(StatsParsers.cycleCount(fromIoreg: ioreg) == 187)
    }

    @Test("Ignora el CycleCount embebido en BatteryData")
    func embeddedInBatteryData() {
        let raw = """
              "BatteryData" = {"Ra03"=38,"CycleCount"=137,"Voltage"=12431}
              "IsCharging" = No
              "CycleCount" = 137
        """
        #expect(StatsParsers.cycleCount(fromIoreg: raw) == 137)
    }

    @Test("pmset: 'not charging' y 'discharging' no cuentan como cargando")
    func chargingState() {
        #expect(!StatsParsers.isCharging(fromPmset: "80%; AC attached; not charging present: true"))
        #expect(!StatsParsers.isCharging(fromPmset: "64%; discharging; 3:10 remaining"))
        #expect(StatsParsers.isCharging(fromPmset: "64%; charging; 1:02 remaining"))
        #expect(StatsParsers.isCharging(fromPmset: "100%; charged; 0:00 remaining"))
    }

    @Test("Salida sin CycleCount devuelve 0")
    func missingKey() {
        #expect(StatsParsers.cycleCount(fromIoreg: "\"DesignCycleCount9C\" = 1000") == 0)
    }
}

@Suite("Parsers de stats del sistema")
struct StatsParsersTests {
    @Test("CPU por delta de ticks incluye nice en user")
    func cpuFromTicks() throws {
        let cpu = try #require(StatsParsers.cpuUsage(
            fromTicks: (user: 130, sys: 220, idle: 340, nice: 20),
            previous: (user: 100, sys: 200, idle: 300, nice: 10)))
        #expect(cpu.user == 40)
        #expect(cpu.sys == 20)
        #expect(cpu.idle == 40)
    }

    @Test("CPU sin avance de ticks devuelve nil")
    func cpuTicksUnchanged() {
        #expect(StatsParsers.cpuUsage(fromTicks: (100, 200, 300, 10),
                                     previous: (100, 200, 300, 10)) == nil)
    }

    @Test("CPU con delta completamente idle")
    func cpuTicksIdle() throws {
        let cpu = try #require(StatsParsers.cpuUsage(fromTicks: (100, 200, 400, 10),
                                                    previous: (100, 200, 300, 10)))
        #expect(cpu.user == 0)
        #expect(cpu.sys == 0)
        #expect(cpu.idle == 100)
    }

    @Test("Tabla de procesos: orden, rutas con espacios y límite")
    func processTable() {
        let raw = """
        10 2.0 100 /usr/bin/first
        20 80.5 200 /Applications/My App.app/Contents/MacOS/My App
        basura sin columnas válidas
        30 10.0 900 /usr/bin/third
        40 50.0 300 /usr/bin/fourth
        50 0.0 500 /usr/bin/fifth
        """
        let table = StatsParsers.processTable(fromPS: raw, limit: 3)
        #expect(table.count == 5)
        #expect(table.topCPU.map(\.pid) == ["20", "40", "30"])
        #expect(table.topRAM.map(\.pid) == ["30", "50", "40"])
        #expect(table.topCPU.first?.name == "My App")
        #expect(table.topCPU.first?.id == "20-My App")
        #expect(table.topCPU.first?.value == "80.5%")
        #expect(table.topRAM.first?.value == StatsParsers.formatBytes(900 * 1024))
        #expect(StatsParsers.processTable(fromPS: raw, limit: 10).topCPU.count == 5)
        #expect(StatsParsers.processTable(fromPS: raw, limit: 0).topRAM.isEmpty)
    }

    @Test("CPU desde top -l 1")
    func cpuFromTop() throws {
        let top = """
        Processes: 512 total, 2 running, 510 sleeping, 2543 threads
        CPU usage: 7.89% user, 12.34% sys, 79.77% idle
        SharedLibs: 240M resident, 40M data, 20M linkedit.
        """
        let cpu = try #require(StatsParsers.cpuUsage(fromTop: top))
        #expect(cpu.user == 7.89)
        #expect(cpu.sys == 12.34)
        #expect(cpu.idle == 79.77)
    }

    @Test("Salida de top sin línea CPU devuelve nil")
    func cpuMissingLine() {
        #expect(StatsParsers.cpuUsage(fromTop: "Processes: 512 total") == nil)
    }

    @Test("Memoria desde vm_stat (page size 16384)")
    func memoryFromVMStat() {
        let vmStat = """
        Mach Virtual Memory Statistics: (page size of 16384 bytes)
        Pages free:                              100000.
        Pages active:                            200000.
        Pages inactive:                          150000.
        Pages wired down:                         50000.
        Pages occupied by compressor:             25000.
        """
        let memory = StatsParsers.memory(fromVMStat: vmStat)
        let gb = 1_073_741_824.0
        #expect(abs(memory.appGB - 200000 * 16384 / gb) < 0.001)
        #expect(abs(memory.wiredGB - 50000 * 16384 / gb) < 0.001)
        #expect(abs(memory.compressedGB - 25000 * 16384 / gb) < 0.001)
        #expect(abs(memory.usedGB - 275000 * 16384 / gb) < 0.001)
    }

    @Test("Swap desde sysctl vm.swapusage")
    func swapFromSysctl() throws {
        let raw = "vm.swapusage: total = 2048.00M  used = 512.00M  free = 1536.00M  (encrypted)"
        let swap = try #require(StatsParsers.swapGB(fromSysctl: raw))
        #expect(swap.total == 2.0)
        #expect(swap.used == 0.5)
    }

    @Test("Disco desde df -k (usa used/(used+free), no used/total)")
    func diskFromDF() throws {
        let df = """
        Filesystem    1024-blocks      Used Available Capacity iused ifree %iused  Mounted on
        /dev/disk3s5    482797652 120699413 361048239    26% 1000000 4000000   20%   /System/Volumes/Data
        """
        let disk = try #require(StatsParsers.disk(fromDF: df))
        #expect(abs(disk.totalGB - 482797652 / 1_048_576.0) < 0.01)
        #expect(abs(disk.freeGB - 361048239 / 1_048_576.0) < 0.01)
        let expectedPercent = 120699413.0 / (120699413.0 + 361048239.0) * 100
        #expect(abs(disk.usedPercent - expectedPercent) < 0.01)
    }

    @Test("Load averages desde sysctl vm.loadavg")
    func loadFromSysctl() throws {
        let load = try #require(StatsParsers.loadAverages(fromSysctl: "{ 1.23 2.34 3.45 }"))
        #expect(load.l1 == 1.23)
        #expect(load.l5 == 2.34)
        #expect(load.l15 == 3.45)
    }
}

@Suite("Parser de pmset -g batt (BatteryGuardState)")
struct BatteryReadingParserTests {
    @Test("Descargando en batería NO reporta 'charging' (bug del substring)")
    func dischargingIsNotCharging() {
        let raw = """
        Now drawing from 'Battery Power'
         -InternalBattery-0 (id=34930787)\t78%; discharging; 3:37 remaining present: true
        """
        let reading = BatteryGuardState.parseBattery(raw)
        #expect(reading.hasBattery)
        #expect(reading.percent == 78)
        #expect(reading.chargingState == "discharging")
        #expect(!reading.adapterConnected)
    }

    @Test("Cargando en AC reporta 'charging'")
    func chargingOnAC() {
        let raw = """
        Now drawing from 'AC Power'
         -InternalBattery-0 (id=34930787)\t65%; charging; 1:12 remaining present: true
        """
        let reading = BatteryGuardState.parseBattery(raw)
        #expect(reading.chargingState == "charging")
        #expect(reading.adapterConnected)
    }

    @Test("Inhibido por Guard: 'AC attached; not charging'")
    func inhibitedNotCharging() {
        let raw = """
        Now drawing from 'Battery Power'
         -InternalBattery-0 (id=34930787)\t80%; AC attached; not charging present: true
        """
        let reading = BatteryGuardState.parseBattery(raw)
        #expect(reading.chargingState == "not charging")
    }

    @Test("Terminando la carga: 'finishing charge'")
    func finishingCharge() {
        let raw = """
        Now drawing from 'AC Power'
         -InternalBattery-0 (id=34930787)\t99%; finishing charge; 0:05 remaining present: true
        """
        let reading = BatteryGuardState.parseBattery(raw)
        #expect(reading.chargingState == "finishing charge")
    }

    @Test("Cargado en AC sin actividad: 'charged' cae en idle")
    func chargedIdle() {
        let raw = """
        Now drawing from 'AC Power'
         -InternalBattery-0 (id=34930787)\t100%; charged; 0:00 remaining present: true
        """
        let reading = BatteryGuardState.parseBattery(raw)
        #expect(reading.chargingState == "idle")
        #expect(reading.adapterConnected)
    }

    @Test("Mac sin batería interna")
    func noBattery() {
        let reading = BatteryGuardState.parseBattery("Now drawing from 'AC Power'\n")
        #expect(!reading.hasBattery)
    }
}

@Suite("Configuración del daemon de Battery Guard")
struct BatteryGuardConfigTests {
    @Test("El daemon posee el límite con config y control moderno")
    func daemonOwnsModernLimit() {
        #expect(BatteryGuardState.daemonOwnsLimit(config: (true, 80, 75), hasModernControl: true))
    }

    @Test("Solo BCLM conserva la evaluación de la app cada 30 s")
    func bclmKeepsAppLoop() {
        let autonomous = BatteryGuardState.daemonOwnsLimit(config: (true, 80, 75), hasModernControl: false)
        #expect(!autonomous)
        let plan = BatteryGuardState.loopPlan(guardEnabled: true, daemonAutonomous: autonomous)
        #expect(plan.evaluate)
        #expect(plan.interval == 30)
    }

    @Test("Sin config el daemon no posee el límite")
    func missingConfigKeepsAppOwnership() {
        #expect(!BatteryGuardState.daemonOwnsLimit(config: nil, hasModernControl: true))
    }

    @Test("Config actual con top-up")
    func parseCurrentConfig() throws {
        let config = try #require(BatteryGuardState.parseConfig("enabled=true limit=80 resume=75 topUp=false"))
        #expect(config.enabled)
        #expect(config.limit == 80)
        #expect(config.resume == 75)
    }

    @Test("Config antigua sin top-up")
    func parseOldConfig() throws {
        let config = try #require(BatteryGuardState.parseConfig("enabled=false limit=90 resume=85"))
        #expect(!config.enabled)
        #expect(config.limit == 90)
        #expect(config.resume == 85)
    }

    @Test("Rechaza config inválida", arguments: [
        "", "basura", "enabled=true limit=80", "enabled=yes limit=80 resume=75",
        "enabled=true limit=abc resume=75", "enabled=true limit=80 resume=abc",
        "enabled=true enabled=false limit=80 resume=75"
    ])
    func parseInvalidConfig(raw: String) {
        #expect(BatteryGuardState.parseConfig(raw) == nil)
    }

    @Test("Solo sincroniza config conocida cuando la app está activa")
    func configSyncDecision() {
        let cases: [(app: Bool, daemon: (enabled: Bool, limit: Int, resume: Int)?, expected: Bool)] = [
            (true, (true, 80, 75), false),
            (true, (false, 80, 75), true),
            (true, (true, 90, 75), true),
            (true, (true, 80, 70), true),
            (true, (false, 90, 70), true),
            (true, nil, false),
            (false, (true, 90, 70), false),
            (false, (false, 80, 75), false),
            (false, nil, false)
        ]
        for (index, scenario) in cases.enumerated() {
            #expect(BatteryGuardState.configSyncNeeded(
                appEnabled: scenario.app, appLimit: 80, appResume: 75, daemon: scenario.daemon
            ) == scenario.expected, "Caso \(index + 1)")
        }
    }
}

@Suite("Plan del loop de Battery Guard")
struct BatteryGuardLoopPlanTests {
    @Test("Daemon autónomo con guard activo")
    func autonomousEnabled() {
        let plan = BatteryGuardState.loopPlan(guardEnabled: true, daemonAutonomous: true)
        #expect(!plan.evaluate)
        #expect(plan.interval == 60)
    }

    @Test("Daemon autónomo con guard inactivo")
    func autonomousDisabled() {
        let plan = BatteryGuardState.loopPlan(guardEnabled: false, daemonAutonomous: true)
        #expect(!plan.evaluate)
        #expect(plan.interval == 60)
    }

    @Test("Daemon legacy con guard activo")
    func legacyEnabled() {
        let plan = BatteryGuardState.loopPlan(guardEnabled: true, daemonAutonomous: false)
        #expect(plan.evaluate)
        #expect(plan.interval == 30)
    }

    @Test("Daemon legacy con guard inactivo")
    func legacyDisabled() {
        let plan = BatteryGuardState.loopPlan(guardEnabled: false, daemonAutonomous: false)
        #expect(!plan.evaluate)
        #expect(plan.interval == 30)
    }
}

@Suite("Lecturas nativas del sistema")
struct SystemInfoTests {
    @Test func physicalMemory() {
        #expect(SystemInfo.physicalMemoryGB > 1)
    }

    @Test func bootTime() throws {
        let boot = try #require(SystemInfo.bootTime)
        #expect(boot < Date())
        #expect(boot > Date(timeIntervalSince1970: 946684800))
    }

    @Test func swapUsage() throws {
        let swap = try #require(SystemInfo.swapUsage)
        #expect(swap.totalGB >= swap.usedGB)
    }

    @Test func loadAverages() throws {
        let load = try #require(SystemInfo.loadAverages)
        #expect(load.l1 >= 0)
    }

    @Test func thermalLevel() {
        #expect((0...3).contains(SystemInfo.thermalLevel.state))
    }

    @Test func memoryPressure() {
        #expect(["Normal", "Warning", "Critical"].contains(SystemInfo.memoryPressure.label))
    }
}

@Suite("Ejecución de shell")
struct ShellRunnerTests {
    @Test("Drena stdout y stderr mayores al buffer del pipe")
    func drainsLargeOutput() async throws {
        let output = try await runShell(executable: "/bin/zsh", args: ["-c", """
        for ((i=0; i<10000; i++)); do
            print -r -- 'stdout-payload'
            print -ru2 -- 'stderr-payload'
        done
        """])
        #expect(output.components(separatedBy: "stdout-payload").count - 1 == 10000)
        #expect(output.components(separatedBy: "stderr-payload").count - 1 == 10000)
    }

    @Test("Propaga entorno y rechaza salida no cero")
    func environmentAndExitStatus() async throws {
        let output = try await runShell(executable: "/bin/zsh", args: ["-c", "print -rn -- $MT3K_TEST_VALUE"],
                                        extraEnv: ["MT3K_TEST_VALUE": "idle-check"])
        #expect(output == "idle-check")
        do {
            _ = try await runShell(executable: "/bin/zsh", args: ["-c", "exit 7"])
            Issue.record("Se esperaba error de salida")
        } catch {
            #expect((error as NSError).code == 7)
        }
    }
}

@Suite("Caché de métricas compartidas")
struct SystemMetricsCacheTests {
    @Test("Comparte captura en vuelo y reutiliza hasta vencer maxAge")
    @MainActor func sharedCapture() async {
        let cache = SystemMetricsCollector.MetricCache<Int>()
        var captures = 0
        var releaseCapture: CheckedContinuation<Void, Never>?
        let capture: @MainActor () async -> Int = {
            captures += 1
            if captures == 1 {
                await withCheckedContinuation { releaseCapture = $0 }
            }
            return captures
        }
        let first = Task { await cache.value(maxAge: 60, capture: capture) }
        while releaseCapture == nil { await Task.yield() }
        var secondStarted = false
        let second = Task {
            secondStarted = true
            return await cache.value(maxAge: 60, capture: capture)
        }
        while !secondStarted { await Task.yield() }
        releaseCapture?.resume()
        let values = await (first.value, second.value)
        #expect(values.0 == 1)
        #expect(values.1 == 1)
        #expect(await cache.value(maxAge: 60, capture: capture) == 1)
        #expect(await cache.value(maxAge: 0, capture: capture) == 2)
        #expect(captures == 2)
    }

    @Test("Una lectura sin caché no hereda una captura anterior")
    @MainActor func zeroAgeStartsFresh() async {
        let cache = SystemMetricsCollector.MetricCache<Int>()
        var release: CheckedContinuation<Void, Never>?
        let hold: @MainActor @Sendable () async -> Int = {
            await withCheckedContinuation { release = $0 }
            return 1
        }
        let old = Task { await cache.value(maxAge: 60, capture: hold) }
        while release == nil { await Task.yield() }
        let unblock = Task {
            try? await Task.sleep(for: .milliseconds(100))
            release?.resume()
        }
        let fresh = await cache.value(maxAge: 0) { 2 }
        await unblock.value
        #expect(await old.value == 1)
        #expect(fresh == 2)
        #expect(await cache.value(maxAge: 0) { 3 } == 3)
    }

    @Test("También cachea lecturas opcionales no disponibles")
    @MainActor func missingValue() async {
        let cache = SystemMetricsCollector.MetricCache<Int?>()
        var captures = 0
        let capture: @MainActor () async -> Int? = { captures += 1; return nil }
        #expect(await cache.value(maxAge: 60, capture: capture) == nil)
        #expect(await cache.value(maxAge: 60, capture: capture) == nil)
        #expect(captures == 1)
    }
}

@Suite("Modelo de la petición cloud de Flow")
struct FlowRequestModelTests {
    @Test("Usa el modelo configurado, o el default del provider si está vacío")
    func configuredOrDefault() {
        #expect(FlowProvider.requestModel(provider: .groq, translating: false, configured: "") == FlowProvider.groqDefaultModel)
        #expect(FlowProvider.requestModel(provider: .openAI, translating: false, configured: "") == FlowProvider.openAIDefaultModel)
        #expect(FlowProvider.requestModel(provider: .openAI, translating: false, configured: "custom") == "custom")
    }

    @Test("Traducir con OpenAI fuerza el modelo de traducción; Groq conserva el suyo")
    func translation() {
        #expect(FlowProvider.requestModel(provider: .openAI, translating: true, configured: "gpt-transcribe") == "whisper-1")
        #expect(FlowProvider.requestModel(provider: .groq, translating: true, configured: "whisper-large-v3") == "whisper-large-v3")
    }

    @Test("Traducción retirada por OpenAI: mensaje claro sólo para ese caso")
    func retiredTranslation() {
        func message(_ provider: FlowProvider, _ translating: Bool, _ code: Int, _ body: String) -> String? {
            FlowProvider.retiredTranslationMessage(
                provider: provider, translating: translating, statusCode: code, body: body)
        }
        #expect(message(.openAI, true, 404, "")?.contains("Groq") == true)
        #expect(message(.openAI, true, 410, "gone") != nil)
        #expect(message(.openAI, true, 400, #"{"error":{"code":"model_not_found"}}"#) != nil)
        #expect(message(.openAI, true, 400, "The model `whisper-1` has been deprecated") != nil)
        // Otros fallos se muestran tal cual: clave inválida, cuota, audio malo.
        #expect(message(.openAI, true, 401, "Incorrect API key") == nil)
        #expect(message(.openAI, true, 429, "quota") == nil)
        #expect(message(.openAI, true, 400, "Invalid file format") == nil)
        // Transcribir con OpenAI o traducir con Groq no se toca.
        #expect(message(.openAI, false, 404, "") == nil)
        #expect(message(.groq, true, 404, "") == nil)
    }
}

@Suite("Aviso de versión nueva")
struct UpdateCheckerTests {
    @Test("Comparación numérica por componentes")
    func comparison() {
        #expect(UpdateChecker.isNewer("v1.2", than: "1.1.1"))
        #expect(UpdateChecker.isNewer("1.10", than: "1.9"))
        #expect(UpdateChecker.isNewer("2.0", than: "1.99.9"))
        #expect(!UpdateChecker.isNewer("v1.1.1", than: "1.1.1"))
        #expect(!UpdateChecker.isNewer("1.1", than: "1.1.0"))
        #expect(!UpdateChecker.isNewer("1.0", than: "1.1"))
    }

    @Test("Versiones no numéricas nunca cuentan como nuevas")
    func invalid() {
        #expect(!UpdateChecker.isNewer("nightly", than: "1.1"))
        #expect(!UpdateChecker.isNewer("1.2-beta", than: "1.1"))
        #expect(!UpdateChecker.isNewer("1.2", than: "dev"))
        #expect(!UpdateChecker.isNewer("", than: "1.1"))
    }

    @Test("Lee tag_name del JSON del release")
    func tagName() {
        let json = Data(#"{"tag_name":"v1.2","name":"x","assets":[]}"#.utf8)
        #expect(UpdateChecker.tagName(fromReleaseJSON: json) == "v1.2")
        #expect(UpdateChecker.tagName(fromReleaseJSON: Data("{}".utf8)) == nil)
    }
}

@Suite("Búsqueda en el índice de Homebrew")
struct HomebrewSearchTests {
    @Test("Exacto, luego prefijo, luego contenido; sin los ya curados y con límite")
    func ranking() {
        let casks = ["zed", "rectangle", "rectangle-pro", "hyperkey", "superkey", "keycastr", "key-codes"]
        let found = HomebrewSearch.ranked(query: "key", casks: casks, formulae: [], excluding: ["keycastr"], limit: 3)
        #expect(found.map(\.name) == ["key-codes", "hyperkey", "superkey"])
        #expect(HomebrewSearch.ranked(query: "rect", casks: casks, formulae: [], excluding: ["rectangle"], limit: 5)
            .map(\.name) == ["rectangle-pro"])
        #expect(HomebrewSearch.ranked(query: "x", casks: casks, formulae: ["x"], excluding: [], limit: 0).isEmpty)
    }

    @Test("Una fórmula con el nombre exacto no queda tapada por muchos casks")
    func exactFormulaWins() {
        let casks = (1...40).map { "ack-tool-\($0)" }
        let found = HomebrewSearch.ranked(query: "ack", casks: casks, formulae: ["ack", "tack"], excluding: [], limit: 8)
        #expect(found.first?.name == "ack")
        #expect(found.first?.isCask == false)
        #expect(found.count == 8)
    }

    @Test("El nombre visible pierde caracteres de control y se acota")
    func displayNames() {
        #expect(HomebrewSearch.displayName("Key\u{07}Castr\n", fallback: "x") == "KeyCastr")
        #expect(HomebrewSearch.displayName(nil, fallback: "token") == "token")
        #expect(HomebrewSearch.displayName(String(repeating: "a", count: 200), fallback: "x").count == 60)
    }

    @Test("Sólo acepta nombres con forma de paquete de Homebrew")
    func validNames() {
        #expect(HomebrewSearch.isValidPackageName("font-hack-nerd-font"))
        #expect(HomebrewSearch.isValidPackageName("python@3.14"))
        #expect(HomebrewSearch.isValidPackageName("0-ad"))
        #expect(!HomebrewSearch.isValidPackageName("--force"))
        #expect(!HomebrewSearch.isValidPackageName("foo; rm -rf ~"))
        #expect(!HomebrewSearch.isValidPackageName("Foo"))
        #expect(!HomebrewSearch.isValidPackageName(""))
    }

    @Test("Convierte brew info en filas: app, pkg → Terminal, descarta deshabilitados")
    func parsing() {
        let json = Data(#"""
        {"formulae":[{"name":"ripgrep","desc":"Search tool","deprecated":false,"disabled":false},
                     {"name":"oldtool","desc":"x","deprecated":true,"disabled":false}],
         "casks":[{"token":"keycastr","name":["KeyCastr"],"desc":"Keystroke visualiser","deprecated":false,"disabled":false,
                   "artifacts":[{"app":["KeyCastr.app"]},{"zap":[{"trash":["~/x"]}]}]},
                  {"token":"some-vpn","name":["Some VPN"],"desc":"VPN","deprecated":false,"disabled":false,
                   "artifacts":[{"pkg":["Some.pkg"]},{"uninstall":[{"pkgutil":"x"}]}]},
                  {"token":"renamed","name":["Renamed"],"desc":"x","deprecated":false,"disabled":false,
                   "artifacts":[{"app":["old.app",{"target":"New Name.app"}]}]},
                  {"token":"gone","name":["Gone"],"desc":"x","deprecated":false,"disabled":true,"artifacts":[]}]}
        """#.utf8)
        let items = HomebrewSearch.items(fromInfoJSON: json)
        #expect(items.map(\.id) == ["brew-cask:keycastr", "brew-cask:some-vpn", "brew-cask:renamed", "brew-formula:ripgrep"])
        #expect(items[0].appName == "KeyCastr.app")
        #expect(items[0].install == .brewCask("keycastr"))
        #expect(!items[0].requiresAdminInstall)
        #expect(items[1].requiresAdminInstall)
        #expect(items[1].appName == nil)
        #expect(items[2].appName == "New Name.app")
        #expect(items[3].install == .brewFormula("ripgrep"))
        #expect(HomebrewSearch.items(fromInfoJSON: Data("nope".utf8)).isEmpty)
    }
}

@Suite("Script de Terminal para casks con .pkg")
struct TerminalScriptTests {
    @Test("Un nombre o token con sintaxis de shell no se ejecuta")
    func hostileMetadataIsInert() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("mt3k-test-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let marker = dir.appendingPathComponent("pwned").path
        let script = InstallCoordinator.terminalScript(
            brew: "/usr/bin/true", action: "install",
            caskName: "demo; touch \(marker)",
            displayName: "Demo $(touch \(marker)) `touch \(marker)` '; touch \(marker); '",
            force: false)
        let file = dir.appendingPathComponent("run.command")
        try script.write(to: file, atomically: true, encoding: .utf8)
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/zsh")
        process.arguments = [file.path]
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try process.run()
        process.waitUntilExit()
        #expect(process.terminationStatus == 0)
        #expect(!FileManager.default.fileExists(atPath: marker))
    }
}

// MARK: - Flow: filtro de silencio, estadísticas, búsqueda, diccionario

private func flowEntry(_ cleaned: String, raw: String? = nil, secs: Double = 6, at date: Date = Date()) -> FlowHistoryEntry {
    FlowHistoryEntry(id: UUID().uuidString, createdAt: date, raw: raw ?? cleaned, cleaned: cleaned, durationSecs: secs, audioPath: nil)
}

@Suite("Flow: silencio y alucinaciones de Whisper")
struct FlowSpeechGuardTests {
    @Test("Un clip sin voz o demasiado corto no se transcribe")
    func silentClips() {
        #expect(FlowSpeechGuard.isSilent(peakDB: -160, durationSecs: 3))
        #expect(FlowSpeechGuard.isSilent(peakDB: -55, durationSecs: 3))
        #expect(FlowSpeechGuard.isSilent(peakDB: -20, durationSecs: 0.1))
        #expect(!FlowSpeechGuard.isSilent(peakDB: -49, durationSecs: 3))
        #expect(!FlowSpeechGuard.isSilent(peakDB: -12, durationSecs: 0.5))
    }

    @Test("Los créditos de subtítulos se descartan siempre")
    func subtitleCredits() {
        #expect(FlowSpeechGuard.isHallucination("Subtítulos realizados por la comunidad de Amara.org", peakDB: -10))
        #expect(FlowSpeechGuard.isHallucination(" subtitles by the amara.org community ", peakDB: nil))
        #expect(FlowSpeechGuard.isHallucination("  ", peakDB: -10))
    }

    @Test("Una frase de relleno sólo se descarta si el audio era casi silencio")
    func fillerDependsOnLevel() {
        #expect(FlowSpeechGuard.isHallucination("¡Gracias por ver el vídeo!", peakDB: -42))
        #expect(FlowSpeechGuard.isHallucination("Thank you.", peakDB: -35))
        #expect(!FlowSpeechGuard.isHallucination("¡Gracias por ver el vídeo!", peakDB: -14))
        #expect(!FlowSpeechGuard.isHallucination("Gracias", peakDB: nil))
        #expect(!FlowSpeechGuard.isHallucination("Gracias por ver el video de ayer, estuvo brutal", peakDB: -42))
    }
}

@Suite("Flow: estadísticas del history")
struct FlowStatsTests {
    @Test("Cuenta palabras y tiempo, e ignora las entradas de error")
    func totals() {
        let now = Date()
        let yesterday = now.addingTimeInterval(-36 * 3600)
        let entries = [
            flowEntry("uno dos tres cuatro", secs: 3, at: now),
            flowEntry("cinco seis", secs: 3, at: yesterday),
            flowEntry("Error: sin red", raw: "Error: sin red", secs: 9, at: now)
        ]
        let stats = FlowStats.compute(entries, now: now)
        #expect(stats.dictations == 2)
        #expect(stats.words == 6)
        #expect(stats.spokenSecs == 6)
        #expect(stats.todayDictations == 1)
        #expect(stats.todayWords == 4)
        #expect(stats.wordsPerMinute == 60)
    }

    @Test("El tiempo ahorrado nunca es negativo y se etiqueta legible")
    func savedTime() {
        #expect(FlowStats(dictations: 1, words: 400, spokenSecs: 120).savedMinutes == 8)
        #expect(FlowStats(dictations: 1, words: 2, spokenSecs: 600).savedMinutes == 0)
        #expect(FlowStats().wordsPerMinute == 0)
        #expect(FlowStats.durationLabel(minutes: 0.5) == "30 s")
        #expect(FlowStats.durationLabel(minutes: 12.4) == "12 min")
        #expect(FlowStats.durationLabel(minutes: 120) == "2 h")
        #expect(FlowStats.durationLabel(minutes: 135) == "2 h 15 min")
    }
}

@Suite("Flow: búsqueda, export y diccionario")
struct FlowHistoryQueryTests {
    @Test("La búsqueda ignora tildes y mayúsculas y exige todas las palabras")
    func search() {
        let entries = [flowEntry("Reunión con el equipo de diseño"), flowEntry("Comprar café"), flowEntry("limpio", raw: "reunion cruda")]
        #expect(FlowHistoryQuery.filter(entries, matching: "REUNION").count == 2)
        #expect(FlowHistoryQuery.filter(entries, matching: "reunión diseño").count == 1)
        #expect(FlowHistoryQuery.filter(entries, matching: "   ").count == 3)
        #expect(FlowHistoryQuery.filter(entries, matching: "nada").isEmpty)
    }

    @Test("El export en Markdown deja fuera los errores")
    func markdown() {
        let text = FlowHistoryQuery.markdown([flowEntry("hola mundo"), flowEntry("Error: x", raw: "Error: x")])
        #expect(text.contains("hola mundo"))
        #expect(text.contains("1 entradas"))
        #expect(!text.contains("Error: x"))
    }

    @Test("Los reemplazos aplican primero la frase más larga")
    func applyReplacements() {
        let pairs = [FlowLearnedReplacement(from: "em te", to: "X"), FlowLearnedReplacement(from: "em te tres ka", to: "MT3K")]
        #expect(FlowLearnedDictionary.apply(pairs, to: "bienvenidos a Em Te Tres Ka") == "bienvenidos a MT3K")
        #expect(FlowLearnedDictionary.apply([], to: "igual") == "igual")
        #expect(FlowLearnedDictionary.apply([FlowLearnedReplacement(from: "github", to: "GitHub")], to: "sube a Github") == "sube a GitHub")
    }

    @Test("Añadir un par a mano valida, recorta y sustituye al anterior")
    func addReplacement() {
        let base = [FlowLearnedReplacement(from: "cloud code", to: "Cloud Code")]
        #expect(FlowLearnedDictionary.adding(from: " ", to: "x", to: base) == nil)
        #expect(FlowLearnedDictionary.adding(from: "igual", to: "igual", to: base) == nil)
        let updated = FlowLearnedDictionary.adding(from: " Cloud Code ", to: "Claude Code", to: base)
        #expect(updated == [FlowLearnedReplacement(from: "Cloud Code", to: "Claude Code")])
        #expect(FlowLearnedDictionary.adding(from: "ok", to: "OK", to: base)?.count == 2)
    }
}

@Suite("Flow: extracción de audio de un archivo")
struct FlowAudioExtractorTests {
    private func tempDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("mt3k-audio-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    @Test("Convierte una grabación a m4a con duración y tamaño")
    func extractsSpeech() async throws {
        let dir = try tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let source = dir.appendingPathComponent("voz.aiff")
        let say = Process()
        say.executableURL = URL(fileURLWithPath: "/usr/bin/say")
        say.arguments = ["-o", source.path, "hola, esto es una prueba de dictado"]
        try say.run()
        say.waitUntilExit()
        // Sin voces instaladas (algunos runners) `say` no produce archivo: no hay nada que medir.
        guard say.terminationStatus == 0, FileManager.default.fileExists(atPath: source.path) else { return }

        let clip = try await FlowAudioExtractor.extract(from: source)
        defer { try? FileManager.default.removeItem(at: clip.url) }
        #expect(clip.url.pathExtension == "m4a")
        #expect(clip.durationSecs > 0.5)
        #expect(clip.bytes > 1000)
    }

    @Test("Un archivo que no es audio falla con un error, sin dejar temporales")
    func rejectsNonMedia() async throws {
        let dir = try tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let source = dir.appendingPathComponent("nota.txt")
        try "no soy audio".write(to: source, atomically: true, encoding: .utf8)
        await #expect(throws: (any Error).self) {
            _ = try await FlowAudioExtractor.extract(from: source)
        }
    }

    @Test("El error de tamaño manda a usar Local")
    func sizeMessage() {
        let message = FlowAudioExtractor.ExtractError.tooLargeForCloud(bytes: 40 * 1_048_576).localizedDescription
        #expect(message.contains("40 MB"))
        #expect(message.contains("Local"))
    }
}

@Suite("Red: contadores, velocidad y formato")
struct NetworkCountersTests {
    @Test("Sólo cuentan las interfaces físicas")
    func countedInterfaces() {
        #expect(NetworkCounters.isCounted(name: "en0", isLoopback: false))
        #expect(NetworkCounters.isCounted(name: "en12", isLoopback: false))
        #expect(!NetworkCounters.isCounted(name: "lo0", isLoopback: true))
        #expect(!NetworkCounters.isCounted(name: "utun4", isLoopback: false))
        #expect(!NetworkCounters.isCounted(name: "bridge0", isLoopback: false))
        #expect(!NetworkCounters.isCounted(name: "en", isLoopback: false))
        #expect(!NetworkCounters.isCounted(name: "en0", isLoopback: true))
    }

    @Test("La velocidad suma el delta de cada interfaz")
    func rates() {
        func counters(_ name: String, _ received: UInt64, _ sent: UInt64) -> NetworkInterfaceCounters {
            NetworkInterfaceCounters(name: name, received: received, sent: sent)
        }
        let rate = NetworkCounters.rate(
            previous: [counters("en0", 1000, 500), counters("en7", 0, 0)],
            current: [counters("en0", 4000, 1000), counters("en7", 1000, 500), counters("en9", 99_999, 99_999)],
            elapsed: 2)
        #expect(rate == NetworkRate(downBytesPerSec: 2000, upBytesPerSec: 500))
        #expect(NetworkCounters.rate(previous: [counters("en0", 0, 0)], current: [counters("en0", 9, 9)], elapsed: 0) == NetworkRate())
    }

    @Test("Un contador de 32 bits que da la vuelta sigue contando; un reinicio cuenta cero")
    func counterWrap() {
        let top = NetworkCounters.counterWrap
        #expect(NetworkCounters.delta(previous: 100, current: 350) == 250)
        #expect(NetworkCounters.delta(previous: top - 1000, current: 3000) == 4000)
        #expect(NetworkCounters.delta(previous: 9000, current: 100) == 0)
        #expect(NetworkCounters.delta(previous: top + 5000, current: 100) == 0)
    }

    @Test("Formato compacto y legible")
    func formats() {
        #expect(NetworkFormat.compact(0) == "0K")
        #expect(NetworkFormat.compact(860 * 1024) == "860K")
        #expect(NetworkFormat.compact(1.2 * 1024 * 1024) == "1.2M")
        #expect(NetworkFormat.compact(250 * 1024 * 1024) == "250M")
        #expect(NetworkFormat.compact(2.4 * 1024 * 1024 * 1024) == "2.4G")
        #expect(NetworkFormat.bytes(512) == "512 B")
        #expect(NetworkFormat.bytes(1536) == "1.50 KB")
        #expect(NetworkFormat.rate(20 * 1024 * 1024) == "20.0 MB/s")
    }

    @Test("La lectura real devuelve interfaces físicas con contadores")
    func liveRead() {
        let interfaces = NetworkCounters.read()
        #expect(interfaces.allSatisfy { NetworkCounters.isCounted(name: $0.name, isLoopback: false) })
        #expect(!interfaces.isEmpty)
    }
}

@Suite("Importar Brewfile")
struct BrewfileTests {
    private let sample = """
    tap "sst/tap"
    # Resource monitor
    brew "btop"
    brew "php", link: false
    # Terminal emulator
    cask "ghostty"
    cask 'sst/tap/opencode'
    mas "Xcode", id: 497799835
    vscode "ms-python.python"
    brew "btop"
    brew
    cask "roto
    nonsense "x"
    """

    @Test("Lee tipo, nombre y el comentario anterior; ignora duplicados y líneas rotas")
    func parse() {
        let entries = Brewfile.parse(sample)
        #expect(entries.map(\.id) == [
            "tap:sst/tap", "brew:btop", "brew:php", "cask:ghostty", "cask:sst/tap/opencode", "mas:Xcode", "vscode:ms-python.python"
        ])
        #expect(entries[1].detail == "Resource monitor")
        #expect(entries[2].detail.isEmpty)
        #expect(entries[3].detail == "Terminal emulator")
        #expect(entries[3].catalogID == "brew-cask:ghostty")
        #expect(entries[1].catalogID == "brew-formula:btop")
        #expect(entries[0].catalogID == nil)
    }

    @Test("Clasifica: instalable, instalado o fuera de alcance")
    func plan() {
        let rows = Brewfile.plan(Brewfile.parse(sample), installed: ["btop", "opencode"],
                                 knownCasks: ["ghostty"], knownFormulae: ["btop"])
        let states = Dictionary(uniqueKeysWithValues: rows.map { ($0.id, $0.state) })
        #expect(states["brew:btop"] == .installed)
        #expect(states["cask:ghostty"] == .installable)
        #expect(states["brew:php"] == .unsupported("ya no existe en Homebrew"))
        #expect(states["cask:sst/tap/opencode"] == .installed)
        #expect(states["mas:Xcode"] != .installable)
        #expect(states["tap:sst/tap"] != .installable)
        #expect(Brewfile.summary(rows) == "1 por instalar · 2 ya instalados · 4 fuera de alcance")
    }

    @Test("Sin índice local se confía en la forma del nombre, y un nombre hostil nunca es instalable")
    func planWithoutIndex() {
        let entries = Brewfile.parse("brew \"php\"\ncask \"x; rm -rf ~\"\ncask \"otro/tap/cosa\"")
        let rows = Brewfile.plan(entries, installed: [], knownCasks: [], knownFormulae: [])
        #expect(rows.map(\.state) == [
            .installable, .unsupported("nombre no válido"),
            .unsupported("de un tap de terceros: usa Restaurar Brewfile en Dev")
        ])
    }

    @Test("El Brewfile real del equipo, si existe, se lee sin perder entradas brew ni cask")
    func realFile() throws {
        let url = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Brewfile")
        guard let text = try? String(contentsOf: url, encoding: .utf8) else { return }
        let expected = text.split(whereSeparator: \.isNewline)
            .filter { $0.hasPrefix("brew \"") || $0.hasPrefix("cask \"") }.count
        let parsed = Brewfile.parse(text).filter { $0.kind == .brew || $0.kind == .cask }.count
        #expect(parsed == Set(text.split(whereSeparator: \.isNewline)
            .filter { $0.hasPrefix("brew \"") || $0.hasPrefix("cask \"") }).count)
        #expect(parsed <= expected)
    }
}

@Suite("Desinstalador: restos de una app")
struct AppLeftoversTests {
    private func matches(_ item: String, id: String = "com.acme.Rocket", name: String = "Rocket",
                         byName: Bool = false, others: Set<String> = []) -> Bool {
        AppLeftovers.matches(itemName: item, bundleID: id, appName: name, matchesAppName: byName, otherBundleIDs: others)
    }

    @Test("Coincide por identificador, sus derivados y el contenedor de grupo")
    func bundleIDMatches() {
        #expect(matches("com.acme.Rocket"))
        #expect(matches("com.acme.rocket.plist"))
        #expect(matches("com.acme.Rocket.savedState"))
        #expect(matches("com.acme.Rocket.helper"))
        #expect(matches("ABCDE12345.com.acme.Rocket"))
        #expect(!matches("com.acme.RocketPro"))
        #expect(!matches("com.acme"))
        #expect(!matches("Rocket"))
    }

    @Test("El nombre visible sólo cuenta donde las apps lo usan, y nunca si es muy corto")
    func appNameMatches() {
        #expect(matches("Rocket", byName: true))
        #expect(matches("rocket", byName: true))
        #expect(!matches("Rocket Backups", byName: true))
        #expect(!matches("Go", id: "com.acme.go", name: "Go", byName: true))
    }

    @Test("Un identificador de dos partes sólo acepta coincidencias exactas")
    func shortBundleID() {
        #expect(!AppLeftovers.allowsFamilyMatch(bundleID: "com.google"))
        #expect(AppLeftovers.allowsFamilyMatch(bundleID: "com.google.Chrome"))
        #expect(matches("com.google.plist", id: "com.google"))
        #expect(!matches("com.google.Chrome", id: "com.google"))
    }

    @Test("Lo que pertenece a otra app instalada no se toca")
    func otherAppsAreSafe() {
        let others: Set<String> = ["com.acme.Rocket.Studio"]
        #expect(!matches("com.acme.Rocket.Studio", others: others))
        #expect(!matches("com.acme.Rocket.Studio.plist", others: others))
        #expect(matches("com.acme.Rocket.plist", others: others))
    }

    @Test("Las apps de Apple y la propia app quedan protegidas")
    func protectedApps() {
        #expect(AppLeftovers.isProtected(bundleID: "com.apple.Safari", ownBundleID: nil))
        #expect(AppLeftovers.isProtected(bundleID: "com.mt3k.mac-tools", ownBundleID: "com.mt3k.mac-tools"))
        #expect(AppLeftovers.isProtected(bundleID: "", ownBundleID: nil))
        #expect(!AppLeftovers.isProtected(bundleID: "com.acme.Rocket", ownBundleID: "com.mt3k.mac-tools"))
    }

    @Test("Escanea una Library de prueba y sólo devuelve lo de la app")
    func scanFakeLibrary() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("mt3k-lib-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let files = [
            "Application Support/Rocket/data.bin", "Application Support/Other/data.bin",
            "Caches/com.acme.Rocket/cache.db", "Preferences/com.acme.Rocket.plist",
            "Preferences/com.other.App.plist", "Containers/com.acme.Rocket.Studio/x",
            "Documents/Rocket/keep.txt"
        ]
        for file in files {
            let url = root.appendingPathComponent(file)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(repeating: 7, count: 5000).write(to: url)
        }
        let app = InstalledApp(url: URL(fileURLWithPath: "/Applications/Rocket.app"), name: "Rocket",
                               bundleID: "com.acme.Rocket", caskToken: nil)
        let found = AppLeftovers.scan(app: app, libraryRoot: root, otherBundleIDs: ["com.acme.Rocket.Studio"])
        #expect(Set(found.map { "\($0.location)/\($0.url.lastPathComponent)" }) == [
            "Application Support/Rocket", "Caches/com.acme.Rocket", "Preferences/com.acme.Rocket.plist"
        ])
        #expect(found.allSatisfy { $0.bytes >= 4096 })
    }

    @Test("Borrar sigue aunque un elemento falle, y cuenta sólo lo movido")
    func removeReportsFailures() {
        struct Denied: Error {}
        let items: [(url: URL, bytes: Int64)] = [
            (URL(fileURLWithPath: "/tmp/a"), 100), (URL(fileURLWithPath: "/tmp/locked"), 900), (URL(fileURLWithPath: "/tmp/b"), 50)
        ]
        var trashed: [String] = []
        let report = AppLeftovers.remove(items) { url in
            if url.lastPathComponent == "locked" { throw Denied() }
            trashed.append(url.lastPathComponent)
        }
        #expect(trashed == ["a", "b"])
        #expect(report.removed == 2)
        #expect(report.bytes == 150)
        #expect(report.failures.count == 1)
    }

    @Test("Lee qué app pertenece a cada cask del Caskroom")
    func caskTokens() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("mt3k-cask-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        for path in ["rocket/1.2/Rocket.app", "cli-only/3.0/bin", "bad name/1/Evil.app"] {
            try FileManager.default.createDirectory(at: root.appendingPathComponent(path), withIntermediateDirectories: true)
        }
        #expect(AppLeftovers.caskTokens(caskroom: root) == ["Rocket.app": "rocket"])
    }
}
