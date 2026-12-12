import Foundation
import Testing
@testable import MT3KMacTools

@Suite("Diagnóstico en vivo", .enabled(if: ProcessInfo.processInfo.environment["MT3K_TEST_DIAGNOSIS"] == "1"))
struct DiagnosisLiveTests {
    @Test @MainActor func systemUnderLoad() async throws {
        let session = DiagnosisSession()
        session.start(.init(mode: .mac))
        for _ in 0..<85 where session.running {
            try await Task.sleep(for: .seconds(1))
        }
        let report = try #require(session.result)
        let window = report.window
        let median = try #require(window.medianDuration)
        let durations = window.intervals.map { String(format: "%.3f", $0.elapsed) }
        let entries = report.findings.map { "\($0.level.rawValue) · \($0.title) · \($0.observed)" }
        let summary = [
            "valid=\(window.valid.count)/\(window.intervals.count) median=\(median) total=\(window.duration)",
            "coverage=\(report.coverage?.fraction ?? -1) \(report.coverage?.activity ?? "sin tasas")",
            "notice=\(report.coverage?.notice ?? "sin aviso")",
            "timings=\(durations.joined(separator: ","))",
            "headline=\(report.headline.text)", "check=\(report.headline.check)"
        ] + entries
        FileHandle.standardOutput.write(Data((summary.joined(separator: "\n") + "\n").utf8))
        #expect(window.valid.count >= DiagnosisRules.minimumValid)
        #expect(window.intervals.count <= DiagnosisCadence.intervals)
        #expect(!report.programs.isEmpty)
        #expect(window.cores == ProcessInfo.processInfo.processorCount)
        #expect(window.valid.allSatisfy { $0.processCount != nil && $0.load != nil && $0.turnover != nil })
        if let ratio = window.loadRatio, ratio >= 5, window.valid.allSatisfy({ ($0.load ?? 0) >= 5 * Double(window.cores ?? 1) }) {
            #expect(report.headline.text.contains("saturada"))
        }
    }

    @Test @MainActor func captureAndCancel() async throws {
        let session = DiagnosisSession()
        let target = DiagnosisTarget(mode: .mac)
        session.start(target)
        session.mark()
        for _ in 0..<85 where session.running {
            try await Task.sleep(for: .seconds(1))
        }
        let run = try #require(session.result)
        #expect(run.window.valid.count >= DiagnosisRules.minimumValid)
        #expect(run.window.marks.count == 1)
        #expect(!run.ranks.isEmpty)
        #expect(!session.running)
        session.start(target, comparing: true)
        try await Task.sleep(for: .seconds(1))
        session.cancel()
        try await Task.sleep(for: .seconds(2))
        #expect(!session.running)
        #expect(session.progress == 0)
        #expect(session.previous == nil)
    }
}

@Suite("Lectores opcionales", .enabled(if: ProcessInfo.processInfo.environment["MT3K_TEST_READERS"] == "1"))
struct DiagnosisReaderTests {
    @Test func headRequests() async throws {
        let url = try #require(ConnectionCheck.destination("https://apple.com"))
        let reading = try #require(try await ConnectionCheck.run(url))
        #expect(reading.timings.count == 5)
        #expect(reading.errors == 0)
        #expect(reading.timings.contains { $0.firstByte != nil })
        #expect(reading.interface != nil)
    }

    @Test func ownProcess() async throws {
        let sample = try await DiagnosisProfiler.measure(pid: ProcessInfo.processInfo.processIdentifier)
        #expect(sample.total > 0)
        #expect(sample.busy <= sample.total)
        #expect(sample.weights.values.reduce(0, +) == sample.busy)
    }
}

@Suite("Inicio demorado", .enabled(if: ProcessInfo.processInfo.environment["MT3K_TEST_LATE_START"] == "1"))
struct DiagnosisDelayedStartTests {
    // Solo bloquea el actor de este ejecutable de pruebas, nunca la aplicación.
    @MainActor private func delayFirstTurn() {
        Thread.sleep(forTimeInterval: 31.25)
    }

    @Test @MainActor func delayedFirstTurn() async throws {
        let session = DiagnosisSession()
        session.start(.init(mode: .mac))
        delayFirstTurn()
        for _ in 0..<80 where session.running {
            try await Task.sleep(for: .seconds(1))
        }
        let report = try #require(session.result)
        let count = report.window.valid.count
        let gaps = Set(report.window.intervals.flatMap(\.missing))
        FileHandle.standardOutput.write(Data("valid=\(count) gaps=\(gaps.sorted())\n".utf8))
        #expect(count >= 8)
    }
}
