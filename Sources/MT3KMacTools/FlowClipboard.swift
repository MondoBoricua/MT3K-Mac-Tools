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

/// Copia en memoria del contenido COMPLETO del portapapeles mientras dura la
/// operación de pegado de Flow: todos los elementos y sus tipos (imágenes,
/// texto enriquecido, varios elementos), no sólo el texto plano. Un tipo que no
/// dé data (o texto declarado perezosamente) se captura con su string como
/// UTF-8; lo que no se pueda leer ni reescribir se documenta como pérdida
/// parcial (mejor esfuerzo: se conserva el resto).
struct FlowClipboardSnapshot: Equatable {
    private struct Item: Equatable {
        let dataByType: [NSPasteboard.PasteboardType: Data]
    }

    private let items: [Item]

    init(items: [[NSPasteboard.PasteboardType: Data]]) {
        self.items = items.map(Item.init(dataByType:))
    }

    /// Lee el portapapeles actual (sólo desde el MainActor: AppKit).
    @MainActor init(from pasteboard: FlowPasteboard) {
        self.init(items: Self.readItems(from: pasteboard.pasteboardItems ?? []))
    }

    /// Lectura testeable: data si el elemento la da; para texto declarado
    /// perezosamente, el string como UTF-8.
    @MainActor static func readItems(from source: [NSPasteboardItem]) -> [[NSPasteboard.PasteboardType: Data]] {
        source.map { item in
            var dataByType: [NSPasteboard.PasteboardType: Data] = [:]
            for type in item.types {
                if let data = item.data(forType: type) {
                    dataByType[type] = data
                } else if type == .string, let text = item.string(forType: type) {
                    dataByType[type] = Data(text.utf8)
                }
            }
            return dataByType.filter { !$0.value.isEmpty }
        }
    }

    /// No había nada (o nada legible) que devolver después del pegado.
    var isEmpty: Bool {
        items.allSatisfy { $0.dataByType.isEmpty }
    }

    /// Devuelve la instantánea al portapapeles (mejor esfuerzo; sólo MainActor):
    /// cada elemento se vuelve a publicar con sus tipos; el tipo que no se pueda
    /// escribir se pierde sin romper el resto.
    @MainActor func write(to pasteboard: FlowPasteboard) {
        pasteboard.clearContents()
        let objects: [any NSPasteboardWriting] = items.compactMap { item -> NSPasteboardItem? in
            let fresh = NSPasteboardItem()
            var wroteAny = false
            for (type, data) in item.dataByType {
                if fresh.setData(data, forType: type) { wroteAny = true }
            }
            return wroteAny ? fresh : nil
        }
        if !objects.isEmpty {
            pasteboard.writeObjects(objects)
        }
    }
}

/// Coordinador del pegado de Flow: guarda lo que el usuario tenía, escribe el
/// dictado y lo restaura después. Conserva el ORIGINAL del usuario aunque llegue
/// otro dictado en cadena (el segundo pegado re-arma la espera con la nueva
/// generación sin descartar la copia inicial).
@MainActor
final class FlowClipboardCoordinator {
    struct PendingRestore: Equatable {
        let snapshot: FlowClipboardSnapshot
        let generation: Int
    }

    private let pasteboard: FlowPasteboard
    /// Retardo antes de restaurar (900 ms en producción; corto en tests).
    var restoreDelay: Duration = .milliseconds(900)
    private(set) var pending: PendingRestore?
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

        // Contenido a devolver después: mientras la última generación de Flow
        // siga vigente, el original del usuario vive en `pending` (lo que hay en
        // el portapapeles es el dictado ANTERIOR, no una copia del usuario); si
        // alguien más copió, lo que hay ahora ES del usuario y se relee.
        let snapshot: FlowClipboardSnapshot
        if let pending, FlowClipboardRestore.ownsClipboard(
            ourChangeCount: pending.generation,
            currentChangeCount: pasteboard.changeCount) {
            snapshot = pending.snapshot
        } else {
            snapshot = FlowClipboardSnapshot(from: pasteboard)
        }

        // La generación se captura con el RETORNO de clearContents (atómico con
        // la escritura): leer `changeCount` después de setString podría recoger
        // la generación de una copia ajena intercalada y restaurar encima de ella.
        let generation = pasteboard.clearContents()
        let wrote = pasteboard.setString(text, forType: .string)
        pending = snapshot.isEmpty ? nil : PendingRestore(snapshot: snapshot, generation: generation)

        guard wrote else { return nil }
        guard FlowClipboardRestore.ownsClipboard(
            ourChangeCount: generation,
            currentChangeCount: pasteboard.changeCount) else {
            // Una copia ajena nos ganó el portapapeles entre la escritura y el
            // chequeo: no pegamos y tampoco la pisaremos con la restauración.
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
            guard let self else { return }
            self.finishRestore(generation: generation)
        }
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
        pending.snapshot.write(to: pasteboard)
    }
}
