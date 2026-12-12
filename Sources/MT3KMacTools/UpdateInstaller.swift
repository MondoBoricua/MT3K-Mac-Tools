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
        let worker = Task.detached(priority: .userInitiated) {
            try await installArchive(archive, release: release.id, progress: progress)
        }
        try await withTaskCancellationHandler {
            try await worker.value
        } onCancel: {
            worker.cancel()
        }
    }

    static func privateDirectory(in parent: URL = FileManager.default.temporaryDirectory) throws -> URL {
        let files = FileManager.default
        let name = "mt3k-update.\(getpid()).\(UUID().uuidString)"
        let url = parent.appending(path: name, directoryHint: .isDirectory)
        try files.createDirectory(at: url, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        return url
    }

    static func sweep(in parent: URL = FileManager.default.temporaryDirectory) {
        let files = FileManager.default
        guard let items = try? files.contentsOfDirectory(at: parent, includingPropertiesForKeys: nil) else { return }
        for item in items {
            let parts = item.lastPathComponent.components(separatedBy: ".")
            guard parts.count == 3, parts[0] == "mt3k-update", UUID(uuidString: parts[2]) != nil,
                  let pid = pid_t(parts[1]), pid > 0, kill(pid, 0) == -1, errno == ESRCH,
                  let attrs = try? files.attributesOfItem(atPath: item.path),
                  attrs[.type] as? FileAttributeType == .typeDirectory,
                  attrs[.ownerAccountID] as? UInt32 == getuid(),
                  !files.fileExists(atPath: item.appending(path: ".recovery").path) else { continue }
            try? files.removeItem(at: item)
        }
    }

    func installArchive(_ archive: URL, release: String, progress: @MainActor @Sendable (UpdatePhase) -> Void) async throws {
        let staging = try Self.privateDirectory()
        var preserve = false
        defer {
            if !preserve { try? FileManager.default.removeItem(at: staging) }
        }
        let app = try await UpdateArchive.extract(archive, into: staging)
        try Task.checkCancellation()
        try await UpdateVerification.verify(app, identity: identity, release: release)
        try Task.checkCancellation()
        try await checkLocation(staging)
        try Task.checkCancellation()
        guard removexattr(app.path, "com.apple.quarantine", XATTR_NOFOLLOW) == 0 || errno == ENOATTR else {
            throw UpdateError.quarantine
        }
        await progress(.installing)
        try Task.checkCancellation()
        try checkInstalledVersion()
        do {
            try Self.replace(destination, with: app, verify: {
                try UpdateVerification.verifySignature(app, identity: identity, release: release)
            }, restart: {
                try Self.scheduleRestart(destination)
            })
        } catch UpdateError.restore {
            preserve = true
            try Data().write(to: staging.appending(path: ".recovery"))
            throw UpdateError.restore
        }
        await progress(.restarting)
    }

    func checkInstalledVersion() throws {
        guard let installed = try? UpdateVerification.metadata(destination) else { throw UpdateError.installed }
        guard installed.id == identity.bundleID, installed.version == identity.version else { throw UpdateError.changed }
    }

    func checkLocation(_ staging: URL) async throws {
        let resolved = destination.resolvingSymlinksInPath()
        guard destination.pathExtension == "app", !UpdatePolicy.isTranslocated(destination),
              !UpdatePolicy.isTranslocated(resolved), Self.isDirectory(destination),
              let volume = try? resolved.resourceValues(forKeys: [.volumeIsReadOnlyKey, .volumeURLKey]),
              volume.volumeIsReadOnly == false, let mount = volume.volume,
              try await !Self.isDiskImage(mount) else { throw UpdateError.location }
        guard let temporaryVolume = try? staging.resourceValues(forKeys: [.volumeURLKey]).volume,
              mount == temporaryVolume else { throw UpdateError.volume }
        try Self.probeParent(of: destination)
    }

    static func probeParent(of destination: URL) throws {
        let parent = destination.deletingLastPathComponent()
        let probe = parent.appending(path: ".mt3k-probe-\(UUID().uuidString)")
        guard mkdir(probe.path, 0o700) == 0 else { throw permissionError(for: destination) }
        guard rmdir(probe.path) == 0 else { throw UpdateError.disk }
    }

    private static func permissionError(for destination: URL) -> UpdateError {
        let attrs = try? FileManager.default.attributesOfItem(atPath: destination.path)
        return permissionError(owner: attrs?[.ownerAccountID] as? UInt32)
    }

    static func permissionError(owner: UInt32?) -> UpdateError {
        owner == 0 ? .administrator : .location
    }

    private static func isDiskImage(_ mount: URL) async throws -> Bool {
        let root = try privateDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let output = root.appending(path: "images.plist")
        guard FileManager.default.createFile(atPath: output.path, contents: nil) else { throw UpdateError.disk }
        let handle = try FileHandle(forWritingTo: output)
        defer { try? handle.close() }
        try await UpdateTool.run("/usr/bin/hdiutil", ["info", "-plist"], output: handle, failure: .location)
        guard let data = try? Data(contentsOf: output),
              let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
              let images = plist["images"] as? [[String: Any]] else { throw UpdateError.location }
        return images.contains { image in
            let entities = image["system-entities"] as? [[String: Any]] ?? []
            return entities.contains { $0["mount-point"] as? String == mount.path }
        }
    }

    // attributesOfItem inspecciona el enlace mismo. Un destino symlink nunca es sustituible.
    private static func isDirectory(_ url: URL) -> Bool {
        let attrs = try? FileManager.default.attributesOfItem(atPath: url.path)
        return attrs?[.type] as? FileAttributeType == .typeDirectory
    }

    // Se conserva la versión vieja en staging hasta preparar el reinicio.
    // No dependemos de que la Papelera devuelva una URL de recuperación.
    static func replace(_ destination: URL, with app: URL, verify: () throws -> Void,
                        trash: (URL) throws -> Void = { try FileManager.default.trashItem(at: $0, resultingItemURL: nil) },
                        restart: () throws -> Process?) throws {
        guard isDirectory(destination) else { throw UpdateError.location }
        try verify()
        try Task.checkCancellation()
        guard renamex_np(app.path, destination.path, UInt32(RENAME_SWAP)) == 0 else {
            if errno == EACCES || errno == EPERM { throw permissionError(for: destination) }
            throw UpdateError.replace
        }
        var waiter: Process?
        do {
            waiter = try restart()
            do {
                try trash(app)
            } catch {
                throw UpdateError.trash
            }
        } catch {
            if let waiter, waiter.isRunning { waiter.terminate() }
            guard renamex_np(app.path, destination.path, UInt32(RENAME_SWAP)) == 0 else {
                throw UpdateError.restore
            }
            throw error as? UpdateError ?? .replace
        }
    }

    // El PID, la ruta y el plazo son argumentos, nunca fragmentos del programa.
    static let relaunch = """
        SECONDS=0
        deadline=$(( $3 > 1 ? $3 - 1 : $3 ))
        ticks=$(( $3 * 5 ))
        while kill -0 "$1" 2>/dev/null
        do
            [ "$ticks" -gt 0 ] && [ "$SECONDS" -lt "$deadline" ] || exit 0
            /bin/sleep 0.2
            ticks=$((ticks - 1))
        done
        [ "$SECONDS" -lt "$deadline" ] || exit 0
        exec /usr/bin/open -n "$2"
        """

    private static func scheduleRestart(_ app: URL) throws -> Process {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/bash")
        process.arguments = ["-c", relaunch, "restart", String(getpid()), app.path, "60"]
        process.environment = ["PATH": "/usr/bin:/bin"]
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        do {
            try process.run()
            return process
        } catch {
            throw UpdateError.restart
        }
    }
}
