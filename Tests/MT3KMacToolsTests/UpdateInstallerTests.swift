import Foundation
import Testing
@testable import MT3KMacTools

@Suite("Actualización de MT3K Mac Tools")
struct UpdateInstallerTests {
    private let identity = UpdateIdentity(bundleID: "org.example.tools", teamID: "TEST123456", version: "1.2")
    private let name = "MT3K-Mac-Tools-v1.3-arm64.zip"

    private func release(url: String = "https://github.com/MondoBoricua/MT3K-Mac-Tools/releases/download/v1.3/tools.zip") throws -> UpdateRelease {
        let json = """
        {"tag_name":"v1.3","body":"**Nuevo**","assets":[
          {"name":"otro-arm64.zip","browser_download_url":"https://github.com/otro.zip"},
          {"name":"\(name)","browser_download_url":"\(url)","size":1200}]}
        """
        return try JSONDecoder().decode(UpdateRelease.self, from: Data(json.utf8))
    }

    @Test("Elige el ZIP arm64 y conserva el cuerpo como texto")
    func releaseWithAsset() throws {
        let update = try release()
        #expect(update.id == "1.3")
        #expect(update.installer?.name == name)
        #expect(update.installer?.size == 1200)
        #expect(update.notes == "**Nuevo**")
        #expect(update.action(developerID: true) == .install)
        #expect(update.action(developerID: false) == .source)
    }

    @Test("Sin binario ofrece Patreon o instrucciones para compilar")
    func notesOnly() throws {
        let json = Data(#"{"tag_name":"v1.3","body":null,"assets":[]}"#.utf8)
        let update = try JSONDecoder().decode(UpdateRelease.self, from: json)
        #expect(update.installer == nil)
        #expect(update.action(developerID: true) == .patreon)
        #expect(update.action(developerID: false) == .source)
        let long = UpdateRelease(tag_name: "v2", body: String(repeating: "a", count: 2001), assets: [])
        #expect(long.notes.count == 2001 && long.notes.hasSuffix("…"))
    }

    @Test("Rechaza el mismo nombre en HTTP o un dominio ajeno", arguments: [
        "http://github.com/file", "https://github.com.example.org/file", "https://example.org/file",
        "https://github.com@evil.example/file", "https://github.com:8080/file",
        "https://github.com/org/tools/releases/download/v1.3/tools.zip",
        "https://github.com/MondoBoricua/MT3K-Mac-Tools/releases/download/%2e%2e/tools.zip",
        "https://objects.githubusercontent.com/MondoBoricua/MT3K-Mac-Tools/releases/download/v1.3/f.zip"
    ])
    func badAsset(_ url: String) throws {
        let update = try release(url: url)
        #expect(update.installer == nil)
    }

    @Test("Cada redirección necesita HTTPS y el host exacto")
    func redirects() {
        #expect(UpdatePolicy.allows(URL(string: "https://objects.githubusercontent.com/file")))
        #expect(UpdatePolicy.allows(URL(string: "https://release-assets.githubusercontent.com/file?sig=123")))
        #expect(!UpdatePolicy.allows(URL(string: "https://release-assets.githubusercontent.com.host.test/file")))
        #expect(!UpdatePolicy.allows(URL(string: "http://objects.githubusercontent.com/file")))
        #expect(!UpdatePolicy.allows(nil))
    }

    @Test("El límite se aplica al declarar el tamaño y al acumular bytes")
    func sizeLimit() async throws {
        try UpdatePolicy.checkSize(200_000_000)
        #expect(throws: UpdateError.size) { try UpdatePolicy.checkSize(200_000_001) }
        let url = try #require(release().installer?.browser_download_url)
        let asset = UpdateRelease.Asset(name: name, browser_download_url: url, size: 200_000_001)
        let root = try UpdateInstaller.privateDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let file = root.appending(path: "unwritten.zip")
        await #expect(throws: UpdateError.size) { try await UpdateDownload.fetch(asset, to: file) { _ in } }
        #expect(!FileManager.default.fileExists(atPath: file.path))
    }

    @Test("Rechaza reinstalaciones, retrocesos y discrepancias")
    func bundleMetadata() throws {
        for version in ["1.2", "1.2.0", "1.1", "v+2", "2.-1"] {
            #expect(throws: UpdateError.version) {
                try UpdatePolicy.checkBundle(id: identity.bundleID, version: version, identity: identity, release: version)
            }
        }
        #expect(throws: UpdateError.version) {
            try UpdatePolicy.checkBundle(id: identity.bundleID, version: "1.4", identity: identity, release: "1.3")
        }
        #expect(throws: UpdateError.identifier) {
            try UpdatePolicy.checkBundle(id: "org.other", version: "1.3", identity: identity, release: "1.3")
        }
        try UpdatePolicy.checkBundle(id: identity.bundleID, version: "1.3", identity: identity, release: "1.3")
    }

    @Test("Security acepta la sintaxis y el requisito usa la identidad recibida")
    func requirement() throws {
        let expression = try #require(identity.requirement)
        #expect(expression == #"anchor apple generic and identifier "org.example.tools" and certificate leaf[subject.OU] = "TEST123456""#)
        #expect(UpdateVerification.requirement(expression) != nil)
        #expect(UpdateVerification.requirement(UpdateVerification.developerID + " and notarized") != nil)
        #expect(UpdateIdentity(bundleID: "bad\"id", teamID: "TEAM", version: "1").requirement == nil)
    }

    @Test("Detecta translocación por componente de ruta")
    func translocation() {
        #expect(UpdatePolicy.isTranslocated(URL(fileURLWithPath: "/private/var/folders/x/AppTranslocation/id/d/A.app")))
        #expect(!UpdatePolicy.isTranslocated(URL(fileURLWithPath: "/Applications/AppTranslocationTest.app")))
    }

    @Test("La instalación exige verificación y se puede cancelar o reintentar la descarga")
    func phases() {
        let downloading = UpdatePhase.downloading(received: 0, total: nil)
        let failed = UpdatePhase.failed("error")
        #expect(UpdatePhase.idle.next(.installing) == .idle)
        #expect(UpdatePhase.idle.next(downloading) == downloading)
        #expect(downloading.next(.installing) == downloading)
        #expect(downloading.next(.idle) == .idle)
        #expect(downloading.next(.verifying).next(.installing).next(.restarting) == .restarting)
        #expect(UpdatePhase.verifying.next(failed).next(downloading) == downloading)
        #expect(UpdatePhase.installing.next(.idle) == .installing)
        #expect(UpdatePhase.restarting.next(downloading) == .restarting)
        #expect(UpdatePhase.restarting.canDismiss && UpdatePhase.restarting.busy)
        #expect(!UpdatePhase.installing.canDismiss)
    }

    @Test("Un ZIP de ditto con una app sin firmar falla en Security sin tocar el destino")
    func unsignedArchive() async throws {
        let files = FileManager.default
        let root = try UpdateInstaller.privateDirectory()
        defer { try? files.removeItem(at: root) }
        #expect(try files.attributesOfItem(atPath: root.path)[.posixPermissions] as? Int == 0o700)
        let destination = root.appending(path: "Installed.app")
        try files.createDirectory(at: destination, withIntermediateDirectories: false)
        let marker = destination.appending(path: "marker")
        try Data("original".utf8).write(to: marker)
        let app = root.appending(path: "Test.app")
        let bin = app.appending(path: "Contents/MacOS/Test")
        try files.createDirectory(at: bin.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("unsigned".utf8).write(to: bin)
        try files.setAttributes([.posixPermissions: 0o755], ofItemAtPath: bin.path)
        let info = ["CFBundleIdentifier": identity.bundleID, "CFBundleShortVersionString": "1.3",
                    "CFBundleExecutable": "Test", "CFBundlePackageType": "APPL"]
        try PropertyListEncoder().encode(info).write(to: app.appending(path: "Contents/Info.plist"))
        let zip = root.appending(path: "Test.zip")
        _ = try await runShell(executable: "/usr/bin/ditto", args: ["-c", "-k", "--keepParent", app.path, zip.path])
        let installer = UpdateInstaller(identity: identity, destination: destination)
        await #expect(throws: UpdateError.signature) {
            try await installer.installArchive(zip, release: "1.3") { _ in Issue.record("Instalación prematura") }
        }
        #expect(try files.contentsOfDirectory(atPath: destination.path) == ["marker"])
        #expect(try Data(contentsOf: marker) == Data("original".utf8))
    }

    @Test("Rechaza enlaces en el ZIP antes de extraer")
    func symlinkArchive() async throws {
        let files = FileManager.default
        let root = try UpdateInstaller.privateDirectory()
        defer { try? files.removeItem(at: root) }
        let app = root.appending(path: "Test.app")
        try files.createDirectory(at: app, withIntermediateDirectories: false)
        try files.createSymbolicLink(atPath: app.appending(path: "link").path, withDestinationPath: "../outside")
        let zip = root.appending(path: "Test.zip")
        _ = try await runShell(executable: "/usr/bin/ditto", args: ["-c", "-k", "--keepParent", app.path, zip.path])
        let data = try Data(contentsOf: zip)
        #expect(throws: UpdateError.archive) { try UpdateArchive.preflight(data) }
        #expect(throws: UpdateError.archive) { try UpdateArchive.preflight(Data(data.prefix(15))) }
    }

    @Test("Si falla el movimiento o el reinicio vuelve la copia temporal anterior", arguments: [true, false])
    func rollback(missing: Bool) throws {
        let files = FileManager.default
        let root = try UpdateInstaller.privateDirectory()
        defer { try? files.removeItem(at: root) }
        let destination = root.appending(path: "\(UUID().uuidString).app")
        let staged = root.appending(path: "new.app")
        try files.createDirectory(at: destination, withIntermediateDirectories: false)
        let marker = destination.appending(path: "original")
        try Data("original".utf8).write(to: marker)
        if !missing { try files.createDirectory(at: staged, withIntermediateDirectories: false) }
        #expect(throws: missing ? UpdateError.replace : UpdateError.restart) {
            try UpdateInstaller.replace(destination, with: staged, verify: {}) { throw UpdateError.restart }
        }
        #expect(try Data(contentsOf: marker) == Data("original".utf8))
    }
}
