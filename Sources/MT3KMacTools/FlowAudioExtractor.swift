// MT3K Flow — extrae la pista de audio de un archivo (audio o video) a un .m4a temporal.
import AVFoundation
import Foundation

enum FlowAudioExtractor {
    /// Límite de subida de los endpoints de transcripción de Groq y OpenAI.
    static let cloudUploadLimitBytes = 25 * 1024 * 1024

    struct Clip: Sendable {
        let url: URL
        let durationSecs: Double
        let bytes: Int
    }

    enum ExtractError: LocalizedError {
        case noAudioTrack
        case exportUnavailable
        case tooLargeForCloud(bytes: Int)

        var errorDescription: String? {
            switch self {
            case .noAudioTrack:
                return "El archivo no tiene pista de audio."
            case .exportUnavailable:
                return "macOS no puede convertir este formato."
            case .tooLargeForCloud(let bytes):
                let megabytes = Double(bytes) / 1_048_576
                return String(format: "El audio pesa %.0f MB y el límite cloud es 25 MB. Cambia el provider a Local para archivos largos.", megabytes)
            }
        }
    }

    static func extract(from source: URL) async throws -> Clip {
        let asset = AVURLAsset(url: source)
        guard try await !asset.loadTracks(withMediaType: .audio).isEmpty else { throw ExtractError.noAudioTrack }
        let duration = try await asset.load(.duration).seconds
        guard let session = AVAssetExportSession(asset: asset, presetName: AVAssetExportPresetAppleM4A) else {
            throw ExtractError.exportUnavailable
        }
        let output = FileManager.default.temporaryDirectory
            .appendingPathComponent("mt3k-flow-file-\(UUID().uuidString).m4a")
        session.outputURL = output
        session.outputFileType = .m4a
        await session.export()
        if let error = session.error {
            try? FileManager.default.removeItem(at: output)
            throw error
        }
        guard session.status == .completed else {
            try? FileManager.default.removeItem(at: output)
            throw session.status == .cancelled ? CancellationError() : ExtractError.exportUnavailable
        }
        let bytes = (try? output.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
        return Clip(url: output, durationSecs: duration.isFinite ? duration : 0, bytes: bytes)
    }
}
