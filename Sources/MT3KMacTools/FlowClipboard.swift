// MT3K Flow — portapapeles del pegado: escribe el dictado y devuelve al usuario
// lo que tenía, sin pisar copias ajenas ni perderlas entre dictados seguidos.
import AppKit

/// Portapapeles mínimo que usa Flow, abstraído para probar la restauración con
/// un doble: NSPasteboard ya cumple estas firmas exactas.
@MainActor
protocol FlowPasteboard: AnyObject {
    var changeCount: Int { get }
    var pasteboardItems: [NSPasteboardItem]? { get }
    func string(forType type: NSPasteboard.PasteboardType) -> String?
    func clearContents() -> Int
    func setString(_ string: String, forType type: NSPasteboard.PasteboardType) -> Bool
    func writeObjects(_ objects: [any NSPasteboardWriting]) -> Bool
}

extension NSPasteboard: FlowPasteboard {}

/// Decisiones puras de la restauración del portapapeles de Flow (testeables sin
/// AppKit): la copia del usuario sólo vuelve si nadie más escribió desde nuestra
/// escritura y la espera no fue cancelada por un dictado más nuevo.
enum FlowClipboardRestore {
    static func shouldRestore(ourChangeCount: Int, currentChangeCount: Int, cancelled: Bool) -> Bool {
        !cancelled && ourChangeCount > 0 && currentChangeCount == ourChangeCount
    }

    /// ¿Sigue vigente la generación escrita por Flow? Se comprueba antes de
    /// enviar Cmd+V (pegaríamos el contenido ajeno que nos ganó el portapapeles)
    /// y antes de decidir qué contenido es "lo que el usuario tenía".
    static func ownsClipboard(ourChangeCount: Int, currentChangeCount: Int) -> Bool {
        ourChangeCount > 0 && currentChangeCount == ourChangeCount
    }
}

/// Materializa todos los tipos, en orden, antes de tocar el portapapeles.
/// Una lista vacía es válida. Si falta un elemento o tipo, se aborta el pegado.
@MainActor
struct FlowClipboardSnapshot {
    let items: [NSPasteboardItem]

    init?(from pasteboard: FlowPasteboard) {
        guard let source = pasteboard.pasteboardItems else { return nil }
        var copies: [NSPasteboardItem] = []
        for item in source {
            let types = item.types
            guard !types.isEmpty else { return nil }
            let copy = NSPasteboardItem()
            for type in types {
                if let data = item.data(forType: type) {
                    guard copy.setData(data, forType: type) else { return nil }
                } else if type == .string, let text = item.string(forType: type) {
                    guard copy.setString(text, forType: type) else { return nil }
                } else {
                    return nil
                }
            }
            copies.append(copy)
        }
        items = copies
    }

    /// Si el servidor rechaza la escritura, reintenta una vez solo mientras
    /// la generación siga siendo la que acabamos de vaciar.
    func write(to pasteboard: FlowPasteboard) -> Bool {
        let generation = pasteboard.clearContents()
        guard !items.isEmpty else { return true }
        for _ in 0..<2 {
            guard pasteboard.changeCount == generation else { return false }
            if pasteboard.writeObjects(items) { return true }
        }
        return false
    }
}

/// Coordinador del pegado de Flow: guarda lo que el usuario tenía, escribe el
/// dictado y lo restaura después. Conserva el ORIGINAL del usuario aunque llegue
/// otro dictado en cadena (el segundo pegado re-arma la espera con la nueva
/// generación sin descartar la copia inicial).
@MainActor
final class FlowClipboardCoordinator {
    struct PendingRestore {
        let snapshot: FlowClipboardSnapshot
        let generation: Int
    }

    private let pasteboard: FlowPasteboard
    /// Retardo antes de restaurar (900 ms en producción; corto en tests).
    var restoreDelay: Duration = .milliseconds(900)
    private(set) var pending: PendingRestore?
    var onRestoreFailure: (() -> Void)?
    private var restoreTask: Task<Void, Never>?

    init(pasteboard: FlowPasteboard = NSPasteboard.general) {
        self.pasteboard = pasteboard
    }

    /// Escribe `text` para el pegado inminente y devuelve la generación de
    /// nuestra escritura, o nil si NO somos dueños del portapapeles (otra app
    /// copió en medio: Flow no envía Cmd+V para no pegar su contenido).
    @discardableResult
    func writeForPaste(_ text: String) -> Int? {
        restoreTask?.cancel()
        let initial = pasteboard.changeCount
        let snapshot: FlowClipboardSnapshot
        if let pending, pending.generation == initial {
            snapshot = pending.snapshot
        } else {
            pending = nil
            guard let captured = FlowClipboardSnapshot(from: pasteboard) else { return nil }
            snapshot = captured
        }

        // La materialización de datos diferidos puede coincidir con una copia ajena.
        guard pasteboard.changeCount == initial else {
            pending = nil
            return nil
        }
        let generation = pasteboard.clearContents()
        pending = PendingRestore(snapshot: snapshot, generation: generation)
        guard pasteboard.changeCount == generation, pasteboard.setString(text, forType: .string) else {
            finishRestore(generation: generation)
            return nil
        }
        guard FlowClipboardRestore.ownsClipboard(
            ourChangeCount: generation, currentChangeCount: pasteboard.changeCount) else {
            pending = nil
            return nil
        }
        return generation
    }

    /// Agenda la restauración del contenido original después del Cmd+V.
    func scheduleRestore() {
        guard let pending else { return }
        let generation = pending.generation
        let delay = restoreDelay
        restoreTask = Task { [weak self] in
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled, let self else { return }
            self.finishRestore(generation: generation)
        }
    }

    func waitForRestore() async {
        await restoreTask?.value
    }

    private func finishRestore(generation: Int) {
        // Sólo la restauración de la ÚLTIMA generación decide: si un dictado más
        // nuevo la re-armó, esta quedó obsoleta y no toca el portapapeles.
        guard let pending, pending.generation == generation else { return }
        defer { self.pending = nil }
        guard FlowClipboardRestore.shouldRestore(
            ourChangeCount: generation,
            currentChangeCount: pasteboard.changeCount,
            cancelled: false) else { return }
        if !pending.snapshot.write(to: pasteboard) { onRestoreFailure?() }
    }
}

extension FlowClipboardCoordinator {
    /// Escribe el dictado en el portapapeles y envía Cmd+V. Devuelve false si el
    /// portapapeles se perdió (falló la escritura o una copia ajena nos ganó
    /// entre la escritura y el chequeo): en ese caso NO se pega nada.
    func paste(_ text: String, targetPID: pid_t?) -> Bool {
        let source = CGEventSource(stateID: .hidSystemState)
        let keyDown = CGEvent(keyboardEventSource: source, virtualKey: 0x09, keyDown: true)
        let keyUp = CGEvent(keyboardEventSource: source, virtualKey: 0x09, keyDown: false)
        guard let keyDown, let keyUp, writeForPaste(text) != nil else { return false }
        keyDown.flags = .maskCommand
        keyUp.flags = .maskCommand
        if let targetPID {
            keyDown.postToPid(targetPID)
            keyUp.postToPid(targetPID)
        } else {
            keyDown.post(tap: .cghidEventTap)
            keyUp.post(tap: .cghidEventTap)
        }

        // El coordinador conserva el contenido ORIGINAL aunque un dictado más
        // nuevo re-escriba el portapapeles antes de que esta espera termine.
        scheduleRestore()
        return true
    }
}
