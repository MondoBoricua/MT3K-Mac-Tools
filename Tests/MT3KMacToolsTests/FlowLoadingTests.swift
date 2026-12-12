import Testing
@testable import MT3KMacTools

struct FlowLoadingTests {
    @Test func firstDictationUsesDownloadedFolder() {
        let text = FlowLocalModelPresentation.loadingStatus(effective: "openai_whisper-base", requested: "large-v3_turbo")
        #expect(text.contains("openai_whisper-base"))
        #expect(!text.contains("large-v3_turbo"))
        #expect(FlowLocalModelPresentation.loadingStatus(effective: nil, requested: "tiny").contains("tiny"))
    }
}
