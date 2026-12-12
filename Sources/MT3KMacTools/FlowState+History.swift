import AppKit

extension FlowState {
    func loadHistory() {
        history = FlowHistoryStore.loadAndCleanup()
        learnedReplacements = FlowLearnedDictionary.load()
    }

    func appendHistory(raw: String, cleaned: String, durationSecs: Double, audioPath: String?) {
        do {
            _ = try FlowHistoryStore.append(raw: raw, cleaned: cleaned, durationSecs: durationSecs, audioPath: audioPath)
            loadHistory()
            historyStatus = "Entrada añadida al history."
        } catch {
            historyStatus = "No pude guardar history: \(error.localizedDescription)"
        }
    }

    func updateHistoryCorrection(_ entry: FlowHistoryEntry, cleaned: String) {
        var updated = entry
        updated.cleaned = cleaned
        do {
            try FlowHistoryStore.update(updated)
            let learned = try FlowLearnedDictionary.learn(before: entry.cleaned, after: cleaned)
            loadHistory()
            if learned.isEmpty {
                historyStatus = "Corrección guardada. No había pares claros para aprender."
            } else {
                let label = learned.map { "\($0.from) → \($0.to)" }.joined(separator: ", ")
                historyStatus = "Corrección guardada y aprendida: \(label)"
            }
        } catch {
            historyStatus = "No pude guardar corrección: \(error.localizedDescription)"
        }
    }

    func deleteHistoryEntry(_ entry: FlowHistoryEntry) {
        do {
            try FlowHistoryStore.delete(entry)
            loadHistory()
            historyStatus = "Entrada eliminada."
        } catch {
            historyStatus = "No pude eliminar entrada: \(error.localizedDescription)"
        }
    }

    // MARK: - History: copiar, exportar, diccionario

    func copyToClipboard(_ entry: FlowHistoryEntry) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(entry.cleaned, forType: .string)
        historyStatus = "Dictado copiado al portapapeles."
    }

    func copyLastDictation() {
        guard let last = history.first(where: { !$0.isError }) else {
            status = "Todavía no hay dictados que copiar."
            return
        }
        copyToClipboard(last)
        status = "Último dictado copiado al portapapeles."
    }

    func exportHistory(to url: URL) {
        do {
            try FlowHistoryQuery.markdown(history).write(to: url, atomically: true, encoding: .utf8)
            historyStatus = "History exportado a \(url.lastPathComponent)."
        } catch {
            historyStatus = "No pude exportar: \(error.localizedDescription)"
        }
    }

    func addReplacement(from: String, to: String) {
        do {
            let added = try FlowLearnedDictionary.add(from: from, to: to)
            learnedReplacements = FlowLearnedDictionary.load()
            historyStatus = added ? "Reemplazo añadido: \(from) → \(to)" : "Escribe dos textos distintos para crear un reemplazo."
        } catch {
            historyStatus = "No pude guardar el reemplazo: \(error.localizedDescription)"
        }
    }

    func removeReplacement(_ replacement: FlowLearnedReplacement) {
        do {
            try FlowLearnedDictionary.remove(replacement)
            learnedReplacements = FlowLearnedDictionary.load()
            historyStatus = "Reemplazo eliminado: \(replacement.from) → \(replacement.to)"
        } catch {
            historyStatus = "No pude eliminar el reemplazo: \(error.localizedDescription)"
        }
    }
}
