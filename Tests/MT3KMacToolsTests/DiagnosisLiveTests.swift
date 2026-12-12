import Foundation
import Testing
@testable import MT3KMacTools

@Suite("Diagnóstico en vivo", .enabled(if: ProcessInfo.processInfo.environment["MT3K_TEST_DIAGNOSIS"] == "1"))
struct DiagnosisLiveTests {
    @Test @MainActor func captureAndCancel() async throws {
        let session = DiagnosisSession()
        let target = DiagnosisTarget(mode: .mac)
        session.start(target)
        session.mark()
        for _ in 0..<40 where session.running {
            try await Task.sleep(for: .seconds(1))
        }
        let run = try #require(session.result)
        #expect(run.window.valid.count == 15)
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
