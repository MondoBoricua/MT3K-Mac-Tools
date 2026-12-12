import Foundation
import Testing
@testable import MT3KMacTools

@Suite("Diagnóstico · indicios y titulares")
struct DiagnosisAdviceTests {
    private func process(_ pid: Int32, _ cpu: Double, _ rss: Int) -> DiagnosisProcess.Usage {
        .init(id: .init(pid: pid, start: "hoy"), name: "Privado-\(pid)", cpu: cpu, rss: rss)
    }

    private func point(_ id: Int, cpu: Double = 20, pressure: Int = 1, swap: Double = 0, outs: UInt64 = 0,
                       disk: Double = 60, rows: [DiagnosisProcess.Usage]? = nil) -> DiagnosisInterval {
        .init(id: id, elapsed: 2, cpu: cpu, pressure: pressure, swap: .init(ins: 0, outs: outs), occupied: swap,
              thermal: 0, disk: disk, processes: rows ?? [process(1, 20, 32), process(2, 5, 1024), process(3, 10, 512)])
    }

    private func capture(_ mode: DiagnosisMode = .mac, _ make: (Int) -> DiagnosisInterval) -> DiagnosisWindow {
        .init(target: .init(mode: mode), intervals: (1...15).map(make), marks: [])
    }

    @Test func coordinatorScenario() {
        let result = DiagnosisRules(capture { point($0, cpu: 62.8, pressure: 2, swap: 10.62, disk: 92) })
        #expect(result.findings.filter { $0.level == .medium }.count == 2)
        #expect(result.conclusion == nil)
        #expect(!result.markdown().contains("Privado"))
        #expect(result.findings.map(\.kind) == [.busy, .tight, .disk])
        #expect(result.headline.text.contains("muy ocupada y con la memoria justa"))
        #expect(result.headline.text.contains("Privado-1"))
        #expect(result.findings.first?.observed.contains("62.8") == true)
        #expect(result.findings[1].observed.contains("10.62"))
        #expect(result.findings[1].details?.contains("residente") == true)
        #expect(result.findings[1].details?.contains("Privado-2") == true)
        #expect(result.residents.map(\.name) == ["Privado-2", "Privado-3", "Privado-1"])
    }

    @Test func healthyHeadline() {
        let report = DiagnosisRules(capture { point($0) })
        #expect(report.findings.isEmpty)
        #expect(report.headline.level == .info)
        #expect(report.headline.text.contains("No pude aislar"))
        #expect(report.headline.excluded?.contains("calor") == true)
    }

    @Test func distributedLoad() {
        let low = DiagnosisRules(capture { point($0, cpu: $0 <= 11 ? 99 : 59.9) })
        #expect(low.findings.isEmpty)
        let busy = DiagnosisRules(capture { point($0, cpu: $0 <= 12 ? 60 : 20) })
        #expect(busy.findings.first?.level == .medium)
        #expect(busy.headline.text.contains("muy ocupada"))
        #expect(busy.headline.check.contains("Pausa"))
        let heavy = DiagnosisRules(capture { point($0, cpu: $0 <= 12 ? 85 : 20) })
        #expect(heavy.headline.level == .high)
        let single = DiagnosisRules(capture { point($0, cpu: 99, rows: [process(1, 81, 20)]) })
        #expect(single.findings.map(\.kind) == [.process])
    }

    @Test func tightAndActiveMemory() {
        let tight = DiagnosisRules(capture { point($0, pressure: $0 <= 12 ? 2 : 1) })
        #expect(tight.headline.level == .medium)
        #expect(tight.headline.text.contains("memoria está justa"))
        #expect(tight.headline.text.contains("Privado-2"))
        let brief = DiagnosisRules(capture { point($0, pressure: $0 <= 11 ? 4 : 1) })
        #expect(brief.findings.isEmpty)
        let once = DiagnosisRules(capture { point($0, pressure: 2, swap: 1, outs: $0 == 1 ? 1 : 0) })
        #expect(once.findings.map(\.kind) == [.occupied])
        #expect(once.headline.excluded?.contains("repetidas") == true)
        let active = DiagnosisRules(capture { point($0, pressure: 2, swap: 1, outs: $0 <= 2 ? 1 : 0) })
        #expect(active.findings.map(\.kind) == [.memory])
        let critical = DiagnosisRules(capture { point($0, pressure: $0 <= 12 ? 4 : 1) })
        #expect(critical.headline.level == .high)
        let mixed = DiagnosisRules(capture { point($0, pressure: $0 <= 12 ? 2 : 1, outs: $0 == 15 ? 1 : 0) })
        #expect(mixed.findings.isEmpty)
    }

    @Test func swapShareAndDiskBoundary() {
        var window = capture { point($0, swap: 4, disk: 90) }
        window.ramGiB = 16
        let report = DiagnosisRules(window)
        #expect(report.findings.last?.observed.contains("equivale a 25 % de tu RAM") == true)
        #expect(report.findings.first?.check.contains("panel Sistema") == true)
        window.ramGiB = 17
        #expect(DiagnosisRules(window).findings.last?.observed.contains("equivale") == false)
        func disk(_ used: Double, _ free: Double) -> DiagnosisFinding.Level? {
            DiagnosisRules(capture { id in
                var row = point(id, disk: used)
                row.freeGiB = free
                return row
            }).findings.first?.level
        }
        #expect(disk(90, 10) == .info)
        #expect(disk(90, 9.99) == .medium)
        #expect(disk(89.99, 8) == nil)
    }

    @Test func appThresholds() {
        func app(_ cpu: Double, count: Int = 15) -> DiagnosisRules {
            DiagnosisRules(capture(.app) { id in
                point(id, rows: [process(1, 5, 20), process(2, id <= count ? cpu : 0, 50)])
            })
        }
        #expect(app(76, count: 12).findings.map(\.kind) == [.appBusy])
        #expect(app(76, count: 11).findings.isEmpty)
        #expect(app(75).findings.isEmpty)
        #expect(app(10).findings.isEmpty)
        #expect(app(9.9).findings.map(\.kind) == [.appIdle])
        #expect(app(9.9).headline.text.contains("casi no usó CPU"))
        #expect(app(9.9).headline.check.contains("Muestra profunda"))
    }

    @Test func samples() {
        let window = DiagnosisWindow(target: .init(mode: .app), intervals: [], marks: [])
        let small = DiagnosisSample(total: 1000, busy: 299, weights: [.input: 299])
        #expect(DiagnosisRules(window, deep: small).findings.isEmpty)
        let checks: [DiagnosisSample.Category: String] = [
            .input: "Correct spelling automatically", .analysis: "Show inline predictive text",
            .drawing: "Reduce motion", .layout: "Reduce transparency", .network: "Internet",
            .disk: "espacio libre", .web: "pestañas", .own: "desarrollador"
        ]
        for (category, expected) in checks {
            let deep = DiagnosisSample(total: 100, busy: 30, weights: [category: 30])
            let result = DiagnosisRules(window, deep: deep, appName: "Privado")
            #expect(result.findings.map(\.kind) == [.sample])
            #expect(result.headline.text.contains("Privado estuvo ocupado el 30 %"))
            #expect(result.headline.text.contains(category.rawValue))
            #expect(result.headline.check.contains(expected))
            #expect(!result.markdown().contains("Privado"))
            #expect(!result.markdown().contains("15 intervalos"))
        }
    }

    private func internet(_ interface: String, _ dns: Double, _ connect: Double, _ ttfb: Double) -> DiagnosisRules {
        var window = capture(.internet) { point($0) }
        var sample = ConnectionCheck.Timing()
        sample.dns = dns
        sample.connect = connect
        sample.firstByte = ttfb
        var peak = sample
        peak.dns = 1000
        peak.connect = 1000
        peak.firstByte = 2000
        window.network = ConnectionCheck(interface: interface, timings: [sample, sample, sample, peak, .init()])
        return DiagnosisRules(window)
    }

    @Test func internetThresholds() {
        #expect(internet("en0", 150, 151, 800).findings.isEmpty)
        #expect(internet("utun2", 150, 150, 800).findings.map(\.kind) == [.tunnel])
        let report = internet("utun2", 151, 151, 801)
        #expect(report.findings.map(\.kind) == [.firstByte, .dns, .connection])
        #expect(report.findings.last?.against.contains("No se ha probado") == true)
        #expect(report.headline.level == .medium)
        #expect(report.conclusion == nil)
    }

    @Test func highestSeverityFirst() {
        let report = DiagnosisRules(capture { point($0, cpu: 60, pressure: 4, swap: 3, disk: 95) })
        #expect(report.findings.map(\.kind) == [.tight, .busy, .disk])
        #expect(report.headline.level == .high)
        #expect(report.headline.check.contains("residente"))
    }

    @Test func lastResidentSnapshot() {
        var window = capture { point($0) }
        window.lastResidents = (10...15).map { DiagnosisResident(id: .init(pid: Int32($0), start: "A"),
                                                                name: "Nuevo", rss: $0) }
        #expect(DiagnosisRules(window).residents.map(\.rss) == [15, 14, 13, 12, 11])
    }

    @Test func autostart() {
        #expect(DiagnosisAutostart(nil) == nil)
        for invalid in ["", "0", "app", "sample:", "sample:a:b", "app:a..b", "app: x", "internet:https://apple.com"] {
            #expect(DiagnosisAutostart(invalid) == nil)
        }
        #expect(DiagnosisAutostart("1") == .system)
        #expect(DiagnosisAutostart("system") == .system)
        #expect(DiagnosisAutostart("internet") == .internet)
        #expect(DiagnosisAutostart("app:com.example.X") == .app("com.example.X", sample: false))
        #expect(DiagnosisAutostart("sample:com.example.X") == .app("com.example.X", sample: true))
    }
}
