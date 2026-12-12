import Testing
import Foundation
@testable import MT3KMacTools

// Regresiones de la auditoría macOS 27 (2026-12-12). Cada suite cubre un fix;
// la lógica bajo test es la parte pura extraída de cada arreglo.
@Suite("Flow: restauración del portapapeles tras un dictado")
struct FlowClipboardRestoreTests {
    @Test("Restaura si nadie escribió después de nuestra escritura")
    func restoresWhenUntouched() {
        #expect(FlowClipboardRestore.shouldRestore(ourChangeCount: 42, currentChangeCount: 42, cancelled: false))
    }

    @Test("No restaura si el usuario copió algo en medio (changeCount distinto)")
    func skipsWhenUserCopied() {
        #expect(!FlowClipboardRestore.shouldRestore(ourChangeCount: 42, currentChangeCount: 43, cancelled: false))
    }

    @Test("No restaura si otro dictado canceló la espera")
    func skipsWhenCancelled() {
        #expect(!FlowClipboardRestore.shouldRestore(ourChangeCount: 42, currentChangeCount: 42, cancelled: true))
    }

    @Test("No restaura con un changeCount degenerado de nuestra escritura")
    func skipsWhenOurCountIsZero() {
        #expect(!FlowClipboardRestore.shouldRestore(ourChangeCount: 0, currentChangeCount: 0, cancelled: false))
    }
}
