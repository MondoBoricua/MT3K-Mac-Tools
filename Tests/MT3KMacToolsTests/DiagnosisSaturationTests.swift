import Foundation
import Testing
@testable import MT3KMacTools

@Suite("Diagnóstico · saturación")
struct DiagnosisSaturationTests {
    private func processes(_ count: Int, cpu: Double = 2.6) -> [DiagnosisProcess.Usage] {
        (1...count).map { id in
            DiagnosisProcess.Usage(id: .init(pid: Int32(id), start: "Hoy"), name: "node", cpu: cpu, rss: id * 1024)
        }
    }

    private func point(_ id: Int, seconds: Double = 2, load: Double? = nil, cpu: Double = 20,
                       system: Double? = 0, rows: [DiagnosisProcess.Usage]? = nil) -> DiagnosisInterval {
        .init(id: id, elapsed: seconds, cpu: cpu, systemCPU: system, pressure: 1, swap: .init(ins: 0, outs: 0),
              occupied: 0, thermal: 0, disk: 50, processes: rows ?? processes(1),
              load: load, processCount: 1525)
    }

    private func inspect(_ points: [DiagnosisInterval]) -> DiagnosisRules {
        DiagnosisRules(.init(target: .init(mode: .mac), intervals: points, marks: [6], cores: 12))
    }

    @Test func elapsedTimeAndSuspension() throws {
        let id = DiagnosisProcess.ID(pid: 1, start: "A")
        let base = DiagnosisProcess(id: id, parent: 0, seconds: 5, rss: 10, name: "Demo", recentCPU: 0)
        for seconds in [1.0, 2, 5, 9, 12] {
            let end = DiagnosisProcess(id: id, parent: 0, seconds: 5 + seconds / 2, rss: 10, name: "Demo", recentCPU: 0)
            let rate = try #require(DiagnosisProcess.usage(from: [base], to: [end], elapsed: seconds).first)
            #expect(rate.cpu == 50)
            #expect(point(1, seconds: seconds).valid)
        }
        #expect(!point(1, seconds: 0.9).valid)
        #expect(!point(1, seconds: 30).valid)
        let run = inspect((1...10).map { point($0, seconds: $0 == 2 ? 30 : 2) })
        #expect(run.window.valid.count == 9)
        #expect(run.markSummary?.contains("sin lectura") == true)
        #expect(run.markSummary?.contains("1 marca ·") == true)
        #expect(run.window.medianDuration == 2)
    }

    @Test func adaptiveWindow() {
        #expect(DiagnosisCadence.next(after: 0, now: 0.4, count: 0) == 2)
        #expect(DiagnosisCadence.next(after: 2, now: 7, count: 1) == 7.5)
        #expect(DiagnosisCadence.next(after: 7, now: 7.2, count: 2) == 9)
        #expect(DiagnosisCadence.next(after: 73, now: 74, count: 9) == nil)
        #expect(DiagnosisCadence.next(after: 30, now: 31, count: 15) == nil)
        let points = (1...9).map { point($0, seconds: $0 == 9 ? 11 : 8, cpu: $0 <= 8 ? 60 : 0) }
        let run = inspect(points)
        #expect(run.window.duration == 75)
        #expect(run.window.medianDuration == 8)
        #expect(run.window.slowMeasurement?.contains("a todo") == false)
        #expect(run.window.slowMeasurement?.contains("8.0 s") == true)
        #expect(run.sustained == 8)
        #expect(run.findings.first?.kind == .busy)
        #expect(run.markSummary?.contains("60 %") == true)
        #expect(!run.window.comparable(to: run.window))
        #expect(inspect(Array(points.prefix(7))).findings.first?.kind == .insufficient)
        #expect(inspect(Array(points.prefix(8))).findings.first?.kind == .busy)
        #expect(inspect((1...9).map { point($0, cpu: $0 <= 7 ? 60 : 0) }).findings.isEmpty)
    }

    @Test func slowMedian() {
        let fast = inspect((1...8).map { point($0, seconds: $0 <= 4 ? 3 : 5) })
        #expect(fast.window.medianDuration == 4)
        #expect(fast.window.slowMeasurement == nil)
        let slow = inspect((1...8).map { point($0, seconds: $0 <= 4 ? 3 : 6) })
        #expect(slow.window.medianDuration == 4.5)
        #expect(slow.markdown().contains("4.5 s por toma"))
    }

    @Test func loadBoundaries() {
        func report(_ load: Double, _ n: Int) -> DiagnosisRules {
            inspect((1...15).map { point($0, load: $0 <= n ? load : 10, cpu: 50) })
        }
        #expect(report(23.99, 15).findings.isEmpty)
        #expect(report(24, 11).findings.isEmpty)
        #expect(report(24, 12).findings.first?.level == .medium)
        #expect(report(59.9, 15).findings.first?.level == .medium)
        #expect(report(60, 12).findings.first?.level == .high)
        #expect(inspect((1...15).map { point($0) }).window.loadRatio == nil)
    }

    @Test func distributedPrograms() throws {
        let rows = processes(119) + [DiagnosisProcess.Usage(id: .init(pid: 200, start: "Hoy"),
                                                          name: "Demo", cpu: 55, rss: 200)]
        let run = inspect((1...15).map { point($0, load: 480, cpu: 70, rows: rows) })
        let top = try #require(run.programs.first)
        #expect(top.count == 119)
        #expect(top.name == "node")
        #expect(top.maxRSS == 119 * 1024)
        #expect(abs(top.average - 309.4) < 0.01)
        #expect(run.findings.map(\.kind) == [.load, .program, .busy])
        #expect(run.headline.text.contains("40.0 veces"))
        #expect(run.headline.text.contains("node ×119"))
        #expect(run.findings.first?.observed.contains("1525 procesos") == true)
        #expect(run.findings.last?.details?.contains("node ×119") == true)
        #expect(!run.markdown().contains("node"))
        #expect(run.ranks.first?.name == "Demo")
    }

    @Test func groupThreshold() {
        func run(_ n: Int, _ cpu: Double, _ high: Int) -> DiagnosisRules {
            inspect((1...10).map { point($0, cpu: 65, rows: processes(n, cpu: $0 <= high ? cpu : 0)) })
        }
        #expect(run(2, 50, 10).findings.map(\.kind) == [.busy])
        #expect(run(2, 51, 7).findings.map(\.kind) == [.busy])
        #expect(run(2, 51, 8).findings.first?.kind == .program)
        #expect(run(1, 110, 10).findings.map(\.kind) == [.process])
        #expect(run(119, 0.5, 10).headline.text.contains("node ×119"))
    }

    @Test func attributionUsesAllProcessesAndLogicalCores() throws {
        let rows = (1...10).map { id in
            DiagnosisProcess.Usage(id: .init(pid: Int32(id), start: "A"), name: "privado\(id)", cpu: 15, rss: 1)
        }
        let run = inspect((1...8).map { point($0, load: 480, cpu: 97, rows: rows) })
        let coverage = try #require(run.coverage)
        #expect(abs(coverage.fraction - 150 / 1164.0) < 0.0001)
        let note = try #require(coverage.notice)
        #expect(note.contains("12.9 %"))
        #expect(run.headline.check.contains("compilación"))
        #expect(note.contains("procesos de vida corta"))
        #expect(run.findings.compactMap(\.coverageNote) == [note])
        #expect(run.markdown().contains(note))
        #expect(!run.markdown().contains("privado"))
        let boundary = processes(10, cpu: 24)
        let half = inspect((1...8).map { point($0, cpu: 40, rows: boundary) })
        #expect(half.coverage?.fraction == 0.5)
        #expect(half.coverage?.notice == nil)
        #expect(inspect((1...8).map { point($0, cpu: 40.01, rows: boundary) }).coverage?.notice != nil)
        #expect(inspect((1...8).map { point($0, cpu: 39.99, rows: boundary) }).coverage?.notice == nil)
    }

    @Test func attributionWeightsTimeAndSkipsInvalidOrScopedReadings() throws {
        let points = (1...9).map { id in
            point(id, seconds: id == 9 ? 30 : (id <= 4 ? 2 : 6), cpu: 10,
                  rows: processes(1, cpu: id <= 4 ? 120 : 0))
        }
        var window = inspect(points).window
        #expect(DiagnosisCoverage(window)?.fraction == 0.25)
        #expect(inspect(Array(points.prefix(7))).coverage == nil)
        #expect(inspect((1...8).map { point($0, cpu: 0) }).coverage == nil)
        let app = DiagnosisWindow(target: .init(mode: .app), intervals: points, marks: [], cores: 12)
        #expect(DiagnosisCoverage(app) == nil)
        window.cores = 0
        #expect(DiagnosisCoverage(window) == nil)
        window.cores = nil
        #expect(DiagnosisCoverage(window) == nil)
    }

    @Test func visibleTurnoverCountsReusedPIDAndUsesElapsedTime() throws {
        func row(_ pid: Int32, _ start: String) -> DiagnosisProcess {
            .init(id: .init(pid: pid, start: start), parent: 0, seconds: 1, rss: 1, name: "demo", recentCPU: 0)
        }
        let before = [row(1, "A"), row(2, "A")]
        let after = [row(1, "A"), row(2, "B"), row(3, "B")]
        let delta = try #require(DiagnosisTurnover(from: before, to: after))
        #expect(delta.appeared == 2)
        #expect(delta.disappeared == 1)
        #expect(DiagnosisTurnover(from: nil, to: after) == nil)
        let points = (1...9).map { id in
            var interval = point(id, seconds: id == 9 ? 30 : (id <= 4 ? 1 : 3), cpu: 97)
            interval.turnover = id == 9 ? nil : delta
            return interval
        }
        let note = try #require(inspect(points).coverage?.notice)
        #expect(note.contains("≈ 1.0 procesos nuevos por segundo"))
        #expect(note.contains("desaparecieron ≈ 0.5 por segundo"))
    }

    @Test func highLoadWithLittleCPU() {
        func measure(_ cpu: Double, _ process: Double) -> DiagnosisRules {
            inspect((1...10).map { point($0, load: 120, cpu: cpu, rows: processes(1, cpu: process)) })
        }
        let waiting = measure(10, 1)
        #expect(waiting.findings.first?.level == .info)
        #expect(waiting.headline.level == .info)
        #expect(measure(49.99, 30).findings.first?.level == .info)
        #expect(measure(50, 20).findings.first?.level == .high)
        #expect(measure(10, 90).findings.first?.kind == .process)
        #expect(!waiting.headline.text.contains("saturada"))
        #expect(waiting.headline.text.contains("disco"))
        #expect(!waiting.headline.text.contains("node"))
        #expect(waiting.findings.first?.details == nil)
        #expect(!measure(49.99, 30).headline.text.contains("saturada"))
        #expect(measure(50, 20).headline.text.contains("saturada"))
        #expect(measure(50, 20).headline.text.contains("node"))
        #expect(!measure(50, 19.99).headline.text.contains("node"))
    }

    @Test func globalLoadIsOnlyContextForAnApp() throws {
        for cpu in [1.0, 40, 90] {
            let points = (1...10).map { point($0, load: 480, cpu: 90, rows: processes(1, cpu: cpu)) }
            let run = DiagnosisRules(.init(target: .init(mode: .app), intervals: points, marks: [], cores: 12))
            let expected: DiagnosisFinding.Kind = cpu < 15 ? .appIdle : (cpu > 80 ? .appBusy : .appActivity)
            #expect(run.findings.first?.kind == expected)
            let load = try #require(run.findings.first { $0.kind == .load })
            #expect(load.level == .info)
            #expect(load.observed.contains("toda la Mac"))
            #expect(load.details == nil)
            #expect(!load.check.contains("Pausa"))
            #expect(!run.headline.text.contains("saturada"))
        }
    }

    @Test func unassignedSystemTimeIsNotShortLivedWork() throws {
        func run(_ total: Double, _ system: Double?) -> DiagnosisRules {
            inspect((1...8).map {
                point($0, load: 120, cpu: total, system: system, rows: processes(2, cpu: 60))
            })
        }
        #expect(run(29.99, 0).coverage?.notice == nil)
        #expect(run(30, 0).coverage?.notice?.contains("vida corta") == true)
        let system = run(80, 70)
        let notice = try #require(system.coverage?.notice)
        #expect(notice.contains("kernel_task"))
        #expect(!notice.contains("vida corta"))
        #expect(!system.headline.check.contains("compilación"))
        #expect(run(80, nil).coverage?.notice?.contains("vida corta") == false)
        #expect(run(80, 60).coverage?.notice?.contains("vida corta") == false)
        #expect(run(80, 30).coverage?.notice?.contains("vida corta") == false)
        #expect(run(80, 29).coverage?.notice?.contains("vida corta") == true)
    }

    @Test func ignoresOwnReadersForTurnover() throws {
        func row(_ pid: Int32, _ parent: Int32, _ name: String) -> DiagnosisProcess {
            .init(id: .init(pid: pid, start: "A"), parent: parent, seconds: 1, rss: 1, name: name, recentCPU: 0)
        }
        let own = ProcessInfo.processInfo.processIdentifier
        let before = [row(1, own, "ps"), row(2, own, "df"), row(3, own, "vm_stat"), row(4, 0, "job")]
        let after = [row(5, own, "ps"), row(6, 0, "ps"), row(7, 0, "new")]
        let change = try #require(DiagnosisTurnover(from: before, to: after))
        #expect(change.appeared == 2)
        #expect(change.disappeared == 1)
        #expect(inspect((1...8).map { point($0, cpu: 5) }).coverage?.notice == nil)
    }

    @Test func peerDecisionSeparatesConnectionErrorsFromUnverifiedResponses() {
        #expect(!ConnectionCheck.rejectsPeer(nil, failed: true))
        #expect(ConnectionCheck.rejectsPeer(nil, failed: false))
        for failed in [true, false] {
            #expect(ConnectionCheck.rejectsPeer("127.0.0.1", failed: failed))
            #expect(!ConnectionCheck.rejectsPeer("1.1.1.1", failed: failed))
        }
    }

    @Test func repeatedConnectionErrorsProduceNetworkFinding() {
        var window = inspect((1...15).map { point($0) }).window
        let rejected = ConnectionCheck.rejectsPeer(nil, failed: true)
        window.network = ConnectionCheck(interface: nil, timings: Array(repeating: .init(failed: true), count: 5),
                                         rejectedPeer: rejected)
        let report = DiagnosisRules(window)
        #expect(report.headline.text == "Fallaron varias consultas al destino.")
        #expect(report.findings.first?.observed == "5 de 5 consultas fallaron.")
        #expect(!report.markdown().contains("No pude verificar el destino"))
    }

    @Test func remoteValidation() {
        #expect(ConnectionCheck.rejectsPeer("127.0.0.1", failed: false))
        #expect(ConnectionCheck.rejectsPeer("[::1]", failed: false))
        #expect(ConnectionCheck.rejectsPeer("fe80::1", failed: false))
        #expect(!ConnectionCheck.rejectsPeer("1.1.1.1", failed: false))
        #expect(ConnectionCheck.rejectsPeer(nil, failed: false))
        #expect(ConnectionCheck.rejectsPeer("", failed: false))
        #expect(ConnectionCheck.rejectsPeer("sin dirección", failed: false))
        #expect(ConnectionCheck.Failure.unresolved.message.contains("conexión"))
        #expect(ConnectionCheck.Failure.privateDestination.message.contains("público"))
        let result = ConnectionCheck(interface: nil, timings: [.init(failed: true)], rejectedPeer: true)
        #expect(result.errors == 1)
        var window = inspect((1...15).map { point($0) }).window
        window.network = result
        let report = DiagnosisRules(window)
        #expect(report.headline.text.contains("No pude verificar el destino"))
        #expect(report.markdown().contains("No pude verificar el destino"))
        #expect(!report.markdown().contains("no era pública"))
    }
}
