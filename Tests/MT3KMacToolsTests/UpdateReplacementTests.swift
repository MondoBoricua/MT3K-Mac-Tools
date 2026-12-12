import Foundation
import Testing
@testable import MT3KMacTools

@Suite("Intercambio de la actualización")
struct UpdateReplacementTests {
    let files = FileManager.default
    let identity = UpdateIdentity(bundleID: "org.example.tools", teamID: "TEST123456", version: "1")

    private func pair(in root: URL) throws -> (URL, URL) {
        let old = root.appending(path: "Installed.app")
        let new = root.appending(path: "New.app")
        for (url, version) in [(old, "1"), (new, "2")] {
            try files.createDirectory(at: url.appending(path: "Contents"), withIntermediateDirectories: true)
            let info = ["CFBundleIdentifier": identity.bundleID, "CFBundleShortVersionString": version]
            try PropertyListEncoder().encode(info).write(to: url.appending(path: "Contents/Info.plist"))
        }
        return (old, new)
    }

    @Test("Intercambio atómico y Papelera después del cambio, sin necesitar URL de retorno")
    func swap() async throws {
        let root = try UpdateInstaller.privateDirectory()
        defer { try? files.removeItem(at: root) }
        let (old, new) = try pair(in: root)
        let installer = UpdateInstaller(identity: identity, destination: old)
        try await installer.checkLocation(root)
        var restarted = false
        let trash = root.appending(path: "Trash")
        try UpdateInstaller.replace(old, with: new, verify: {
            try installer.checkInstalledVersion()
        }, trash: { previous in
            #expect(restarted)
            #expect(try UpdateVerification.metadata(old).version == "2")
            #expect(try UpdateVerification.metadata(previous).version == "1")
            try files.moveItem(at: previous, to: trash)
        }, restart: {
            restarted = true
            return nil
        })
        #expect(try UpdateVerification.metadata(old).version == "2")
        #expect(try UpdateVerification.metadata(trash).version == "1")
        #expect(!files.fileExists(atPath: new.path))
    }

    @Test("El fallo de la Papelera revierte el intercambio")
    func trashFailure() throws {
        let root = try UpdateInstaller.privateDirectory()
        defer { try? files.removeItem(at: root) }
        let (old, new) = try pair(in: root)
        #expect(throws: UpdateError.trash) {
            try UpdateInstaller.replace(old, with: new, verify: {}, trash: { _ in
                throw CocoaError(.fileWriteNoPermission)
            }, restart: { nil })
        }
        #expect(try UpdateVerification.metadata(old).version == "1")
        #expect(try UpdateVerification.metadata(new).version == "2")
    }

    @Test("Se comprueba la firma de nuevo dentro del reemplazo y se rechaza la copia sin firmar")
    func recheck() throws {
        let root = try UpdateInstaller.privateDirectory()
        defer { try? files.removeItem(at: root) }
        let (old, new) = try pair(in: root)
        #expect(throws: UpdateError.signature) {
            try UpdateInstaller.replace(old, with: new, verify: {
                try UpdateVerification.verifySignature(new, identity: identity, release: "2")
            }, restart: {
                Issue.record("No debe preparar el reinicio")
                return nil
            })
        }
        #expect(try UpdateVerification.metadata(old).version == "1")
    }

    @Test("Se rechaza un destino symlink y se distingue un plist local ilegible")
    func symlink() async throws {
        let root = try UpdateInstaller.privateDirectory()
        defer { try? files.removeItem(at: root) }
        let (old, new) = try pair(in: root)
        let link = root.appending(path: "Alias.app")
        try files.createSymbolicLink(at: link, withDestinationURL: old)
        let installer = UpdateInstaller(identity: identity, destination: link)
        await #expect(throws: UpdateError.location) { try await installer.checkLocation(root) }
        #expect(throws: UpdateError.location) {
            try UpdateInstaller.replace(link, with: new, verify: {}, restart: { nil })
        }
        #expect(try files.destinationOfSymbolicLink(atPath: link.path) == old.path)
        #expect(throws: UpdateError.installed) {
            try UpdateInstaller(identity: identity, destination: root).checkInstalledVersion()
        }
    }

    @Test("Limpieza solo de temporales propios de procesos desaparecidos")
    func sweep() throws {
        let root = try UpdateInstaller.privateDirectory()
        defer { try? files.removeItem(at: root) }
        let active = try UpdateInstaller.privateDirectory(in: root)
        let names = (0..<3).map { _ in root.appending(path: "mt3k-update.2147483647.\(UUID().uuidString)") }
        let unrelated = root.appending(path: UUID().uuidString)
        for url in [names[0], names[1], unrelated] {
            try files.createDirectory(at: url, withIntermediateDirectories: false)
        }
        try Data().write(to: names[1].appending(path: ".recovery"))
        try files.createSymbolicLink(at: names[2], withDestinationURL: unrelated)
        UpdateInstaller.sweep(in: root)
        #expect(!files.fileExists(atPath: names[0].path))
        for url in [active, unrelated, names[1], names[2]] {
            #expect(files.fileExists(atPath: url.path))
        }
    }

    @Test("La espera termina sin abrir la ruta si el PID continúa vivo")
    func restartDeadline() async throws {
        let root = try UpdateInstaller.privateDirectory()
        defer { try? files.removeItem(at: root) }
        let args = ["-c", UpdateInstaller.relaunch, "restart", String(getpid()), root.appending(path: "Missing.app").path, "1"]
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/bash")
        process.arguments = args
        try process.run()
        try await UpdateTool.monitor(process, timeout: .seconds(5)) {}
        #expect(process.terminationStatus == 0)
    }

    @Test("spctl rechaza una app falsa en disco")
    func assessment() async throws {
        let root = try UpdateInstaller.privateDirectory()
        defer { try? files.removeItem(at: root) }
        let (_, new) = try pair(in: root)
        await #expect(throws: UpdateError.assessment) {
            try await UpdateTool.run("/usr/sbin/spctl", ["--assess", "--type", "execute", new.path], failure: .assessment)
        }
    }

    @Test("Se comprueba la escritura en el padre y se informa de la propiedad de root")
    func writableParent() throws {
        let root = try UpdateInstaller.privateDirectory()
        defer { try? files.removeItem(at: root) }
        let (old, _) = try pair(in: root)
        try files.setAttributes([.posixPermissions: 0o555], ofItemAtPath: old.path)
        defer { try? files.setAttributes([.posixPermissions: 0o755], ofItemAtPath: old.path) }
        try UpdateInstaller.probeParent(of: old)
        #expect(try files.contentsOfDirectory(atPath: root.path).count == 2)
        #expect(UpdateInstaller.permissionError(owner: 0) == .administrator)
        #expect(UpdateInstaller.permissionError(owner: 501) == .location)
        if getuid() != 0 {
            try files.setAttributes([.posixPermissions: 0o555], ofItemAtPath: root.path)
            defer { try? files.setAttributes([.posixPermissions: 0o700], ofItemAtPath: root.path) }
            #expect(throws: UpdateError.location) { try UpdateInstaller.probeParent(of: old) }
        }
    }

    @Test("Cancelar al verificar recoge el proceso y nunca llega al intercambio")
    func cancelVerification() async throws {
        #expect(UpdatePhase.verifying.canCancel)
        #expect(UpdatePhase.verifying.next(.idle) == .idle)
        #expect(!UpdatePhase.installing.canCancel)
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sleep")
        process.arguments = ["5"]
        try process.run()
        let task = Task.detached { try await UpdateTool.monitor(process) {} }
        task.cancel()
        await #expect(throws: CancellationError.self) { try await task.value }
        #expect(!process.isRunning && process.terminationStatus == SIGKILL)
        let root = try UpdateInstaller.privateDirectory()
        defer { try? files.removeItem(at: root) }
        let (old, new) = try pair(in: root)
        let replacement = Task.detached {
            try UpdateInstaller.replace(old, with: new, verify: {
                withUnsafeCurrentTask { $0?.cancel() }
            }, restart: {
                Issue.record("Intercambio tras cancelación")
                return nil
            })
        }
        await #expect(throws: CancellationError.self) { try await replacement.value }
        #expect(try UpdateVerification.metadata(old).version == "1")
    }
}
