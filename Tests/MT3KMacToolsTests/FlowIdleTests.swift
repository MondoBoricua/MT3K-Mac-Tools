import Testing
@testable import MT3KMacTools

struct FlowIdleTests {
    @Test func switchingBackToLocalPreservesDownloadState() {
        let downloaded = FlowLocalModelPresentation.idleStatus(effective: "openai_whisper-base", ready: false)
        #expect(downloaded.contains("descargado"))
        #expect(!downloaded.contains("listo"))
        let unknown = FlowLocalModelPresentation.idleStatus(effective: nil, ready: false)
        #expect(!unknown.contains("sin descargar"))
        #expect(!unknown.contains("listo"))
    }
}
