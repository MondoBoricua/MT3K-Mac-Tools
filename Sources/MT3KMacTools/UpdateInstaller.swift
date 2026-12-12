import Foundation
import Darwin

struct UpdateInstaller: Sendable {
    let identity: UpdateIdentity
    let destination: URL

    func install(_ release: UpdateRelease, progress: @escaping @MainActor @Sendable (UpdatePhase) -> Void) async throws {
        guard let asset = release.installer else { throw UpdateError.host }
        let work = try Self.privateDirectory()
        defer { try? FileManager.default.removeItem(at: work) }
        let archive = work.appending(path: "update.zip")
        try await UpdateDownload.fetch(asset, to: archive) { phase in
            Task { @MainActor in progress(phase) }
        }
        await progress(.verifying)
        try Task.checkCancellation()
        try await installArchive(archive, release: release.id, progress: progress)
    }

    static func privateDirectory() throws -> URL {
        let files = FileManager.default
        let url = files.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        try files.createDirectory(at: url, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        return url
    }

    func installArchive(_ archive: URL, release: String, progress: @MainActor @Sendable (UpdatePhase) -> Void) async throws {
        let staging = try Self.privateDirectory()
        defer { try? FileManager.default.removeItem(at: staging) }
        let app = try await UpdateArchive.extract(archive, into: staging)
        try await UpdateVerification.verify(app, identity: identity, release: release)
        try await checkLocation(staging)
        guard removexattr(app.path, "com.apple.quarantine", XATTR_NOFOLLOW) == 0 || errno == ENOATTR else {
            throw UpdateError.quarantine
        }
        await progress(.installing)
        try Task.checkCancellation()
        let installed = try UpdateVerification.metadata(destination)
        guard installed.id == identity.bundleID, installed.version == identity.version else { throw UpdateError.changed }
        try Self.replace(destination, with: app) {
            try Self.scheduleRestart(destination)
        }
        await progress(.restarting)
    }

    private func checkLocation(_ staging: URL) async throws {
        let files = FileManager.default
        let resolved = destination.resolvingSymlinksInPath()
        guard destination.pathExtension == "app", !UpdatePolicy.isTranslocated(resolved),
              files.isWritableFile(atPath: destination.path),
              files.isWritableFile(atPath: destination.deletingLastPathComponent().path),
              let volume = try? resolved.resourceValues(forKeys: [.volumeIsReadOnlyKey, .volumeURLKey]),
              volume.volumeIsReadOnly == false, let mount = volume.volume,
              let temporaryVolume = try? staging.resourceValues(forKeys: [.volumeURLKey]).volume,
              mount == temporaryVolume,
              try await !Self.isDiskImage(mount) else { throw UpdateError.location }
    }

    private static func isDiskImage(_ mount: URL) async throws -> Bool {
        guard let text = try? await runShell(executable: "/usr/bin/hdiutil", args: ["info", "-plist"]),
              let plist = try? PropertyListSerialization.propertyList(from: Data(text.utf8), format: nil) as? [String: Any],
              let images = plist["images"] as? [[String: Any]] else { throw UpdateError.location }
        return images.contains { image in
            let entities = image["system-entities"] as? [[String: Any]] ?? []
            return entities.contains { $0["mount-point"] as? String == mount.path }
        }
    }

    // RENAME_EXCL evita sobrescribir una ruta que reaparezca y no copia a medias entre volúmenes.
    static func replace(_ destination: URL, with app: URL, restart: () throws -> Void) throws {
        var trashed: NSURL?
        do {
            try FileManager.default.trashItem(at: destination, resultingItemURL: &trashed)
        } catch {
            throw UpdateError.location
        }
        guard let previous = trashed as URL? else { throw UpdateError.restore }
        let placed = renamex_np(app.path, destination.path, UInt32(RENAME_EXCL)) == 0
        do {
            guard placed else { throw UpdateError.replace }
            try restart()
        } catch {
            if placed && renamex_np(destination.path, app.path, UInt32(RENAME_EXCL)) != 0 {
                throw UpdateError.restore
            }
            guard renamex_np(previous.path, destination.path, UInt32(RENAME_EXCL)) == 0 else {
                throw UpdateError.restore
            }
            throw error
        }
    }

    // Programa local constante. La ruta y el PID solo se pasan como argumentos.
    static let relaunch = """
        while kill -0 "$1" 2>/dev/null
        do
            /bin/sleep 0.2
        done
        exec /usr/bin/open -n "$2"
        """

    private static func scheduleRestart(_ app: URL) throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = ["-c", relaunch, "restart", String(getpid()), app.path]
        process.environment = ["PATH": "/usr/bin:/bin"]
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        do {
            try process.run()
        } catch {
            throw UpdateError.restart
        }
    }
}
