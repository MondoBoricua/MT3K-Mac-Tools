import Foundation
import Testing
@testable import MT3KMacTools

@Suite("Extracción de actualizaciones")
struct UpdateArchiveTests {
    let files = FileManager.default

    @Test("El monitor suma archivos anidados y mata al proceso que sigue activo")
    func monitor() async throws {
        let root = try UpdateInstaller.privateDirectory()
        defer { try? files.removeItem(at: root) }
        let folder = root.appending(path: "A.app")
        try files.createDirectory(at: folder, withIntermediateDirectories: false)
        try Data(count: 60).write(to: root.appending(path: "a"))
        try Data(count: 60).write(to: folder.appending(path: "b"))
        try UpdateArchive.checkTree(root, limit: 120)
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sleep")
        process.arguments = ["2"]
        try process.run()
        await #expect(throws: UpdateError.expansion) {
            try await UpdateTool.monitor(process) { try UpdateArchive.checkTree(root, limit: 119) }
        }
        #expect(!process.isRunning && process.terminationReason == .uncaughtSignal)
        #expect(process.terminationStatus == SIGKILL)
    }

    @Test("La espera de una herramienta colgada termina y recoge al hijo")
    func timeout() async throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sleep")
        process.arguments = ["2"]
        try process.run()
        await #expect(throws: UpdateError.timeout) {
            try await UpdateTool.monitor(process, timeout: .milliseconds(30)) {}
        }
        #expect(!process.isRunning && process.terminationStatus == SIGKILL)
    }

    @Test("ditto recibe un ZIP que declara un byte y expande más que el límite real")
    func forgedSize() async throws {
        let root = try UpdateInstaller.privateDirectory()
        defer { try? files.removeItem(at: root) }
        let input = root.appending(path: "payload")
        let zip = root.appending(path: "input.zip")
        let output = root.appending(path: "out")
        try files.createDirectory(at: output, withIntermediateDirectories: false)
        try Data(count: 2_000_000).write(to: input)
        _ = try await runShell(executable: "/usr/bin/ditto", args: ["-c", "-k", input.path, zip.path])
        var data = try Data(contentsOf: zip)
        let central = try #require(data.range(of: Data([0x50, 0x4b, 1, 2]))?.lowerBound)
        for offset in [22, central + 24] {
            data.replaceSubrange(offset ..< offset + 4, with: [1, 0, 0, 0])
        }
        try UpdateArchive.preflight(data)
        try data.write(to: zip)
        await #expect(throws: UpdateError.expansion) {
            _ = try await UpdateArchive.extract(zip, into: output, limit: 1_000)
        }
    }

    @Test("Comprueba la ruta local y central, el prefijo y los puntos")
    func paths() async throws {
        let root = try UpdateInstaller.privateDirectory()
        defer { try? files.removeItem(at: root) }
        let file = root.appending(path: "abcde")
        let zip = root.appending(path: "input.zip")
        try Data("data".utf8).write(to: file)
        _ = try await runShell(executable: "/usr/bin/ditto", args: ["-c", "-k", file.path, zip.path])
        let data = try Data(contentsOf: zip)
        try UpdateArchive.preflight(data)
        #expect(throws: UpdateError.archive) { try UpdateArchive.preflight(Data("prefix".utf8) + data) }
        let name = Data("abcde".utf8)
        var altered = data
        while let index = altered.range(of: name) {
            altered.replaceSubrange(index, with: "../xx".utf8)
        }
        #expect(throws: UpdateError.archive) { try UpdateArchive.preflight(altered) }
        var dotted = data
        while let index = dotted.range(of: name) {
            dotted.replaceSubrange(index, with: "./abc".utf8)
        }
        try UpdateArchive.preflight(dotted)
    }

    @Test("Tolera __MACOSX sin admitir dos apps en la raíz")
    func finderMetadata() throws {
        let root = try UpdateInstaller.privateDirectory()
        defer { try? files.removeItem(at: root) }
        for name in ["A.app", "__MACOSX"] {
            try files.createDirectory(at: root.appending(path: name), withIntermediateDirectories: false)
        }
        #expect(try UpdateArchive.rootApp(in: root).lastPathComponent == "A.app")
        try files.createDirectory(at: root.appending(path: "B.app"), withIntermediateDirectories: false)
        #expect(throws: UpdateError.archive) { _ = try UpdateArchive.rootApp(in: root) }
    }
}
