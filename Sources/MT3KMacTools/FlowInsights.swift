// MT3K Flow — lógica pura sobre dictados: filtro de silencio, estadísticas, búsqueda y export.
import Foundation

/// Decide si un clip merece transcribirse y si el texto devuelto es una alucinación de Whisper.
enum FlowSpeechGuard {
    /// Potencia media máxima (dBFS) por debajo de la cual el clip se considera silencio.
    static let silenceThresholdDB: Float = -50
    /// Por debajo de este nivel una frase típica de alucinación se descarta; por encima se respeta.
    static let quietThresholdDB: Float = -30
    static let minimumDurationSecs = 0.3

    /// Frases que Whisper inventa sobre silencio o ruido y que nadie dicta de verdad.
    static let alwaysHallucinated: [String] = [
        "subtitulos realizados por la comunidad de amara org",
        "subtitulos por la comunidad de amara org",
        "subtitles by the amara org community",
        "subtitulos creados por la comunidad de amara org"
    ]

    /// Frases que Whisper inventa sobre silencio pero que también pueden ser un dictado real.
    static let hallucinatedWhenQuiet: [String] = [
        "gracias por ver el video",
        "gracias por ver",
        "muchas gracias por ver el video",
        "suscribete al canal",
        "thanks for watching",
        "thank you for watching",
        "thank you",
        "gracias",
        "you"
    ]

    static func isSilent(peakDB: Float, durationSecs: Double) -> Bool {
        durationSecs < minimumDurationSecs || peakDB < silenceThresholdDB
    }

    /// `peakDB == nil` significa que no hay medida de nivel (un archivo importado): sólo se
    /// descartan las frases que nunca son un dictado real.
    static func isHallucination(_ text: String, peakDB: Float?) -> Bool {
        let phrase = normalized(text)
        guard !phrase.isEmpty else { return true }
        if alwaysHallucinated.contains(phrase) { return true }
        guard let peakDB, peakDB < quietThresholdDB else { return false }
        return hallucinatedWhenQuiet.contains(phrase)
    }

    /// Minúsculas, sin tildes ni puntuación, espacios colapsados.
    static func normalized(_ text: String) -> String {
        let folded = text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
        let cleaned = folded.unicodeScalars.map { scalar -> Character in
            CharacterSet.alphanumerics.contains(scalar) ? Character(scalar) : " "
        }
        return String(cleaned).split(separator: " ").joined(separator: " ")
    }
}

/// Resumen de uso calculado sobre el history.
struct FlowStats: Equatable {
    /// Velocidad media de escritura con la que se estima el tiempo ahorrado.
    static let typingWordsPerMinute = 40.0

    var dictations = 0
    var words = 0
    var spokenSecs = 0.0
    var todayDictations = 0
    var todayWords = 0

    /// Minutos que habría costado teclear lo dictado, menos lo que se tardó en decirlo.
    var savedMinutes: Double {
        max(0, Double(words) / Self.typingWordsPerMinute - spokenSecs / 60)
    }

    var wordsPerMinute: Int {
        spokenSecs > 0 ? Int((Double(words) / (spokenSecs / 60)).rounded()) : 0
    }

    static func compute(_ entries: [FlowHistoryEntry], now: Date = Date(), calendar: Calendar = .current) -> FlowStats {
        entries.filter { !$0.isError }.reduce(into: FlowStats()) { stats, entry in
            let count = wordCount(entry.cleaned)
            stats.dictations += 1
            stats.words += count
            stats.spokenSecs += entry.durationSecs
            if calendar.isDate(entry.createdAt, inSameDayAs: now) {
                stats.todayDictations += 1
                stats.todayWords += count
            }
        }
    }

    static func wordCount(_ text: String) -> Int {
        text.split { $0.isWhitespace || $0.isNewline }.count
    }

    static func durationLabel(minutes: Double) -> String {
        if minutes < 1 { return "\(Int((minutes * 60).rounded())) s" }
        if minutes < 60 { return "\(Int(minutes.rounded())) min" }
        let hours = Int(minutes) / 60
        let rest = Int(minutes) % 60
        return rest == 0 ? "\(hours) h" : "\(hours) h \(rest) min"
    }
}

extension FlowHistoryEntry {
    /// Las transcripciones fallidas se guardan con este prefijo para poder reintentar el audio.
    var isError: Bool { raw.hasPrefix("Error: ") }
}

enum FlowHistoryQuery {
    /// Entradas cuyo texto contiene todas las palabras de la búsqueda, sin distinguir tildes ni mayúsculas.
    static func filter(_ entries: [FlowHistoryEntry], matching query: String) -> [FlowHistoryEntry] {
        let terms = FlowSpeechGuard.normalized(query).split(separator: " ").map(String.init)
        guard !terms.isEmpty else { return entries }
        return entries.filter { entry in
            let haystack = FlowSpeechGuard.normalized(entry.cleaned + " " + entry.raw)
            return terms.allSatisfy { haystack.contains($0) }
        }
    }

    static func markdown(_ entries: [FlowHistoryEntry], now: Date = Date()) -> String {
        let stamp = ISO8601DateFormatter()
        let rows = entries.filter { !$0.isError }.map { entry in
            "## \(stamp.string(from: entry.createdAt)) · \(String(format: "%.1f", entry.durationSecs)) s\n\n\(entry.cleaned)\n"
        }
        let header = "# MT3K Flow — dictados\n\nExportado: \(stamp.string(from: now)) · \(rows.count) entradas\n"
        return ([header] + rows).joined(separator: "\n")
    }
}
