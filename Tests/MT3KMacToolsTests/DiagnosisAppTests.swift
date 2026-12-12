import AppKit
import Testing
@testable import MT3KMacTools

struct DiagnosisAppTests {
    @Test func resolvesBothActionsAfterLoading() {
        let launch = Date(timeIntervalSince1970: 100)
        let apps = [
            DiagnosisApp(id: 10, bundle: "com.example.other", launch: launch),
            DiagnosisApp(id: 11, bundle: "com.example.X", launch: nil),
            DiagnosisApp(id: 12, bundle: "com.example.X", launch: launch)
        ]
        for sample in [false, true] {
            let request = DiagnosisAppRequest(bundle: "com.example.x", sample: sample)
            #expect(request.resolve(in: nil) == .pending)
            #expect(request.resolve(in: []) == .error("La app com.example.x no está abierta"))
            #expect(request.resolve(in: [apps[0]]) == .error("La app com.example.x no está abierta"))
            #expect(request.resolve(in: [apps[1]]) ==
                .error("No se pudo identificar el inicio de la app com.example.x. Actualiza la lista."))
            #expect(request.resolve(in: apps) == .start(.init(mode: .app, pid: 12, launch: launch), sample: sample))
        }
    }

    @Test @MainActor func requestWaitsAndMissingAppErrorPersists() {
        let session = DiagnosisSession()
        session.queueApp(.init(bundle: "net.whatsapp.WhatsApp", sample: true))
        #expect(session.startQueuedApp(in: nil) == nil)
        #expect(session.pendingApp != nil)
        #expect(session.error == nil)
        #expect(session.startQueuedApp(in: []) == nil)
        #expect(session.pendingApp == nil)
        #expect(!session.running)
        #expect(session.error == "La app net.whatsapp.WhatsApp no está abierta")
        #expect(session.startQueuedApp(in: []) == nil)
        #expect(session.error == "La app net.whatsapp.WhatsApp no está abierta")
    }

    @Test @MainActor func reusedPIDDoesNotStart() {
        let session = DiagnosisSession()
        let pid = ProcessInfo.processInfo.processIdentifier
        let old = DiagnosisApp(id: pid, bundle: "com.example.old", launch: .distantPast)
        session.queueApp(.init(bundle: "com.example.old", sample: false))
        #expect(session.startQueuedApp(in: [old]) == pid)
        #expect(!session.running)
        #expect(session.error != nil)
    }

    @Test func readsProcessBirthTime() throws {
        let pid = ProcessInfo.processInfo.processIdentifier
        let birth = try #require(DiagnosisApp.startTime(pid: pid))
        #expect(DiagnosisApp.startTime(pid: pid) == birth)
        #expect(DiagnosisApp.startTime(pid: -1) == nil)
    }
}
