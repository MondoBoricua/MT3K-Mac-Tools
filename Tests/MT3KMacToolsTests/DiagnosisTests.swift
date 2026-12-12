import Foundation
import Testing
@testable import MT3KMacTools

@Suite("Diagnóstico · ventanas y reglas")
struct DiagnosisTests {
    private func point(_ id: Int, cpu: Double = 5, pressure: Int = 1, outs: UInt64 = 0,
                       occupied: Double = 0, thermal: Int = 0, disk: Double = 60,
                       start: String = "hoy", missing: [String] = []) -> DiagnosisInterval {
        let process = DiagnosisProcess.Usage(id: .init(pid: 78901, start: start),
            name: "/Users/ejemplo/NombreSecreto", cpu: cpu, rss: 1024)
        return DiagnosisInterval(id: id, elapsed: 2, cpu: 20, pressure: pressure,
                                 swap: DiagnosisSwap(ins: 0, outs: outs), occupied: occupied,
                                 thermal: thermal, disk: disk, processes: [process], missing: missing)
    }

    private func window(_ make: (Int) -> DiagnosisInterval) -> DiagnosisWindow {
        DiagnosisWindow(target: .init(mode: .mac), intervals: (1...15).map(make), marks: [7.5])
    }

    @Test func healthy() {
        let result = DiagnosisRules(window { point($0) })
        #expect(result.findings.isEmpty)
        #expect(result.conclusion?.contains("No pude aislar") == true)
        #expect(result.markSummary?.contains("20 %") == true)
    }

    @Test func memory() {
        let result = DiagnosisRules(window { point($0, pressure: 2, outs: 4, occupied: 2) })
        #expect(result.findings.map(\.kind) == [.memory])
        #expect(result.findings.first?.level == .high)
        let noOverlap = DiagnosisRules(window { point($0, pressure: $0 < 8 ? 2 : 1, outs: $0 < 8 ? 0 : 9) })
        #expect(noOverlap.findings.isEmpty)
    }

    @Test func occupiedIsContext() {
        let result = DiagnosisRules(window { point($0, pressure: 2, occupied: 1.2) })
        #expect(result.findings.map(\.kind) == [.occupied])
        #expect(result.findings.first?.level == .info)
        #expect(result.conclusion != nil)
    }

    @Test func sustainedOrSpike() {
        let sustained = DiagnosisRules(window { point($0, cpu: $0 <= 12 ? 81 : 30) })
        #expect(sustained.findings.map(\.kind) == [.process])
        let spike = DiagnosisRules(window { point($0, cpu: $0 == 4 ? 240 : 80) })
        #expect(spike.findings.isEmpty)
        #expect(spike.ranks.first?.peak == 240)
    }

    @Test func reusedPID() {
        let result = DiagnosisRules(window { point($0, cpu: 110, start: $0 < 9 ? "A" : "B") })
        #expect(result.findings.isEmpty)
        #expect(result.ranks.count == 2)
    }

    @Test func insufficient() {
        let result = DiagnosisRules(window { point($0, cpu: 120, thermal: 3, missing: $0 <= 4 ? ["Error"] : []) })
        #expect(result.findings.map(\.kind) == [.insufficient])
        #expect(result.markSummary?.contains("sin lectura") == true)
    }

    @Test func heatAndDisk() {
        let result = DiagnosisRules(window { point($0, thermal: $0 <= 12 ? 2 : 1, disk: 92) })
        #expect(result.findings.map(\.kind) == [.thermal, .disk])
        #expect(result.findings.last?.level == .info)
        #expect(DiagnosisRules(window { point($0, thermal: $0 > 11 ? 3 : 0) }).findings.isEmpty)
    }

    @Test func priority() {
        let all = DiagnosisRules(window { point($0, cpu: 95, pressure: 4, outs: 5, thermal: 2, disk: 99) })
        #expect(all.findings.map(\.kind) == [.memory, .thermal, .process])
    }

    @Test func comparison() {
        let before = window { point($0) }
        let gap = window { point($0, missing: $0 == 9 ? ["Error"] : []) }
        #expect(before.comparable(to: before))
        #expect(!gap.comparable(to: before))
        #expect(before.comparison(gap).contains("no comparables"))
    }

    @Test func exportPrivacy() {
        let target = DiagnosisTarget(mode: .internet, pid: 78901,
                                     url: URL(string: "https://example.org/secret?key=X"))
        let network = ConnectionCheck(interface: "utun9-192.168.0.1-privateMac", timings: [])
        let capture = DiagnosisWindow(target: target, intervals: window { point($0, cpu: 108) }.intervals,
                                      marks: [12], network: network)
        let result = DiagnosisRules(capture)
        #expect(result.findings.map(\.kind) == [.process, .tunnel])
        let output = result.markdown(previous: capture)
        for forbidden in ["78901", "/Users/", "NombreSecreto", "192.168", "privateMac", "https:", "secret", "example.org"] {
            #expect(!output.contains(forbidden))
        }
        #expect(output.contains("Proceso 1"))
        #expect(output.contains("pico"))
    }

    @Test func failedMetric() {
        let reading = MetricReading<SystemMetricsCollector.CPUSnapshot>(nil, "Fallo de captura")
        #expect(reading.value == nil)
        #expect(reading.reason == "Fallo de captura")
        #expect(reading.idle < 0)
    }
}

@Suite("Diagnóstico · parsers")
struct DiagnosisParserTests {
    private let row = "42 1 Thu Dec 10 20:28:38 2026 01:02.50 512 9.4 /Applications/Mi App"

    @Test func cpuTime() {
        #expect(DiagnosisProcess.cpuTime("01:02.50") == 62.5)
        #expect(DiagnosisProcess.cpuTime("2:03:04") == 7384)
        #expect(DiagnosisProcess.cpuTime("0:61") == nil)
        #expect(DiagnosisProcess.cpuTime("0:bad") == nil)
    }

    @Test func processTable() throws {
        let first = DiagnosisProcess.parse(row)
        let process = try #require(first.first)
        #expect(process.name == "Mi App")
        #expect(process.seconds == 62.5)
        #expect(process.rss == 512)
        let later = DiagnosisProcess.parse(row.replacingOccurrences(of: "02.50", with: "05.50"))
        #expect(DiagnosisProcess.usage(from: first, to: later, elapsed: 2).first?.cpu == 150)
        #expect(DiagnosisProcess.usage(from: first, to: [], elapsed: 2).isEmpty)
        let recycled = DiagnosisProcess.parse(row.replacingOccurrences(of: "Thu", with: "Fri"))
        #expect(DiagnosisProcess.usage(from: first, to: recycled, elapsed: 2).isEmpty)
        #expect(DiagnosisProcess.usage(from: later, to: first, elapsed: 2).isEmpty)
    }

    @Test func descendants() throws {
        let child = row.replacingOccurrences(of: "42 1 ", with: "43 42 ")
        let grandchild = row.replacingOccurrences(of: "42 1 ", with: "44 43 ")
        let rows = DiagnosisProcess.parse([row, child, grandchild].joined(separator: "\n"))
        let root = try #require(rows.first?.id)
        #expect(DiagnosisProcess.family(rows, root: root).count == 3)
        #expect(DiagnosisProcess.family(Array(rows.dropFirst()), root: root).isEmpty)
    }

    @Test func memoryMissingOrZero() throws {
        let vm = """
        Mach Virtual Memory Statistics: (page size of 4096 bytes)
        Pages active: 0.
        Pages wired down: 12.
        Pages occupied by compressor: 3.
        """
        let result = try #require(StatsParsers.measuredMemory(vm))
        #expect(result.appGB == 0)
        #expect(result.usedGB == 15 * 4096.0 / 1_073_741_824)
        #expect(StatsParsers.measuredMemory(vm.replacingOccurrences(of: "4096", with: "bad")) == nil)
        #expect(StatsParsers.measuredMemory(vm.replacingOccurrences(of: "12.", with: "-")) == nil)
        #expect(StatsParsers.measuredCycles("") == nil)
    }

    @Test func swapCounters() throws {
        let sample = try #require(DiagnosisSwap.parse("Swapins:   101.\nSwapouts:    202.\n"))
        let old = DiagnosisSwap(ins: 99, outs: 199)
        #expect(sample.delta(from: old) == DiagnosisSwap(ins: 2, outs: 3))
        #expect(old.delta(from: sample) == nil)
        #expect(DiagnosisSwap.parse("Swapins: 10.") == nil)
        #expect(DiagnosisSwap.parse("Swapins: 1.\nSwapouts: bad.") == nil)
    }

    // Recorte anonimizado. Los hermanos conservan su peso, sin direcciones ni rutas.
    @Test func mainThread() throws {
        let fixture = """
        Call graph:
            2244 Thread_1: Main Thread   DispatchQueue_<multiple>
            + 2244 start  (in dyld)
            +   2244 _CFRunLoopRunSpecificWithOptions  (in CoreFoundation)
            +     2163 __CFRunLoopRun  (in CoreFoundation)
            +     ! 2163 __CFRunLoopServiceMachPort  (in CoreFoundation)
            +     !   2163 mach_msg2_trap  (in libsystem_kernel.dylib)
            +     66 -[UIKBRTIPartner _queued_performTextOperations:resultHandler:]  (in UIKitCore)
            +     ! 66 -[UIKBRTIPartner documentStateChanged:]  (in UIKitCore)
            +     10 layoutSubviews  (in UIKitCore)
            +     5 draw  (in QuartzCore)
            2244 Thread_2: com.apple.NSEventThread
            + 2244 write (in libsystem_kernel.dylib)
        """
        let parsed = try #require(DiagnosisSample.parse(fixture))
        #expect(parsed.busy == 81)
        #expect(parsed.total == 2244)
        #expect(parsed.weights[.input] == 66)
        #expect(parsed.weights[.layout] == 10)
        #expect(parsed.weights[.drawing] == 5)
        #expect(parsed.weights[.disk] == nil)
        #expect(DiagnosisSample.parse("sin grafo") == nil)
        #expect(DiagnosisSample.parse(fixture.replacingOccurrences(of: "2163 mach", with: "1 mach")) == nil)
    }

    @Test func route() {
        #expect(ConnectionCheck.route("gateway: 1\n  interface: utun6\n flags: UP") == "utun6")
        #expect(ConnectionCheck.route("interface: en0") == "en0")
        #expect(ConnectionCheck.route("gateway: unknown") == nil)
    }

    @Test func invalidDestinations() {
        let inputs = ["http://example.org", "https://u:p@example.org", "https://user@example.org",
                      "https://localhost", "https://x.localhost", "https://printer.local", "https://intranet",
                      "https://127.1", "https://2130706433", "https://0x7f000001", "https://127.0.0.1",
                      "https://10.0.0.1", "https://172.17.0.1", "https://192.168.2.1", "https://169.254.1.1",
                      "https://100.64.1.1", "https://[::1]", "https://[fd00::1]", "https://[fe80::2]",
                      "https://[::ffff:127.0.0.1]", "https://example.org:444", "https://example.org\\@localhost"]
        for input in inputs { #expect(ConnectionCheck.destination(input) == nil) }
    }

    @Test func publicDestinations() {
        for host in ConnectionCheck.presets + ["example.org", "1.1.1.1", "[2606:4700:4700::1111]"] {
            #expect(ConnectionCheck.destination("https://" + host) != nil)
        }
    }

    @Test func timingSummary() {
        var measurements = [ConnectionCheck.Timing()]
        for value in [15.0, 40, 100, 20] {
            var measurement = ConnectionCheck.Timing()
            measurement.dns = value
            measurements.append(measurement)
        }
        let network = ConnectionCheck(interface: "en0", timings: measurements)
        #expect(network.summary(\.dns) == "30.0 / 100.0 ms · 4")
        #expect(network.summary(\.tls) == "Sin lectura")
    }
}
