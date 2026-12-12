import Foundation
import Testing
@testable import MT3KMacTools

struct DiagnosisTimingTests {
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

    @Test func lateCaptureLeavesRoomForTheNextPair() {
        #expect(DiagnosisCadence.next(after: 0, now: 3.2, count: 1, psFinished: 3) == 4)
        #expect(DiagnosisCadence.next(after: 0, now: 4, count: 1, psFinished: 3) == 4.5)
        #expect(DiagnosisCadence.next(after: 70, now: 74.6, count: 10, psFinished: 74) == nil)
    }

    @Test func delayedPSAlignsUsageTicksAndCoverage() throws {
        let start = ContinuousClock.now
        func reading(_ offset: Double, latency: Double, work: Double, ticks: StatsParsers.CPUTicks) -> DiagnosisReading {
            let row = DiagnosisProcess(id: .init(pid: 42, start: "A"), parent: 1,
                                       seconds: work, rss: 1, name: "test", recentCPU: 0)
            return DiagnosisReading(startedAt: start.advanced(by: .seconds(offset)),
                snapshot: .init(finishedAt: start.advanced(by: .seconds(offset + latency)),
                                ticks: ticks, rows: MetricReading([row], "ps")),
                swap: MetricReading(.init(ins: 0, outs: 0), "swap"), occupied: MetricReading(0, "swap"),
                disk: MetricReading(.init(free: 100, total: 200, usedPercent: 50), "df"),
                pressure: MetricReading(1, "presión"), thermal: MetricReading(0, "térmica"), load: 1)
        }
        let base = reading(0, latency: 0.2, work: 0, ticks: (0, 0, 0, 0))
        let slow = reading(4, latency: 3, work: 3.4, ticks: (60, 20, 20, 0))
        let fast = reading(8, latency: 0.2, work: 4, ticks: (100, 30, 70, 0))
        let first = slow.interval(1, from: base, root: nil)
        let second = fast.interval(2, from: slow, root: nil)
        #expect(abs(first.elapsed - 6.8) < 0.001)
        #expect(abs(second.elapsed - 1.2) < 0.001)
        #expect(first.systemCPU == 20)
        for point in [first, second] {
            let row = try #require(point.processes?.first)
            #expect(abs(row.cpu - 50) < 0.001)
        }
        let points = Array(repeating: [first, second], count: 4).flatMap { $0 }
        let window = DiagnosisWindow(target: .init(mode: .mac), intervals: points, marks: [], cores: 1)
        #expect(abs(window.meanFamilyCPU - 50) < 0.001)
        #expect(abs((window.meanCPU ?? 0) - 75.5) < 0.001)
        let ratio = try #require(DiagnosisCoverage(window)?.fraction)
        #expect(abs(ratio - 400.0 / (80 * 6.8 + 50 * 1.2)) < 0.001)
    }
}
