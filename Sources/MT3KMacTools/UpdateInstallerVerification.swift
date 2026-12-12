import Foundation
import Security

enum UpdateVerification {
    // Developer ID Application: exigimos tanto la CA intermedia como la extensión de la hoja.
    static let developerID = "anchor apple generic and certificate 1[field.1.2.840.113635.100.6.2.6] exists"
        + " and certificate leaf[field.1.2.840.113635.100.6.1.13] exists"

    static func runningIdentity() -> UpdateIdentity? {
        var code: SecCode?
        var disk: SecStaticCode?
        var info: CFDictionary?
        guard let id = Bundle.main.bundleIdentifier,
              let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String,
              SecCodeCopySelf([], &code) == errSecSuccess, let code,
              let requirement = requirement(developerID),
              SecCodeCheckValidity(code, [], requirement) == errSecSuccess,
              SecCodeCopyStaticCode(code, [], &disk) == errSecSuccess, let disk,
              SecCodeCopySigningInformation(disk, SecCSFlags(rawValue: kSecCSSigningInformation), &info) == errSecSuccess,
              let fields = info as? [String: Any], fields[kSecCodeInfoIdentifier as String] as? String == id,
              let team = fields[kSecCodeInfoTeamIdentifier as String] as? String else { return nil }
        return UpdateIdentity(bundleID: id, teamID: team, version: version)
    }

    static func requirement(_ expression: String) -> SecRequirement? {
        var result: SecRequirement?
        guard SecRequirementCreateWithString(expression as CFString, [], &result) == errSecSuccess else { return nil }
        return result
    }

    static func metadata(_ app: URL) throws -> (id: String?, version: String?) {
        let plist = app.appending(path: "Contents/Info.plist")
        guard let data = try? Data(contentsOf: plist),
              let fields = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any]
        else { throw UpdateError.archive }
        return (fields["CFBundleIdentifier"] as? String, fields["CFBundleShortVersionString"] as? String)
    }

    static func verify(_ app: URL, identity: UpdateIdentity, release: String) async throws {
        try verifySignature(app, identity: identity, release: release)
        try await UpdateTool.run("/usr/sbin/spctl", ["--assess", "--type", "execute", app.path], failure: .assessment)
    }

    static func verifySignature(_ app: URL, identity: UpdateIdentity, release: String) throws {
        let values = try metadata(app)
        try UpdatePolicy.checkBundle(id: values.id, version: values.version, identity: identity, release: release)
        var code: SecStaticCode?
        let flags = SecCSFlags(rawValue: kSecCSCheckAllArchitectures | kSecCSStrictValidate | kSecCSCheckNestedCode)
        guard let expression = identity.requirement, let required = requirement(expression),
              SecStaticCodeCreateWithPath(app as CFURL, [], &code) == errSecSuccess, let code,
              SecStaticCodeCheckValidity(code, flags, required) == errSecSuccess else { throw UpdateError.signature }
        guard let notarized = requirement(developerID + " and notarized"),
              SecStaticCodeCheckValidity(code, [], notarized) == errSecSuccess
        else { throw UpdateError.assessment }
    }
}

enum UpdateTool {
    static func run(_ executable: String, _ arguments: [String], output: FileHandle = .nullDevice,
                    failure: UpdateError, check: @Sendable () throws -> Void = {}) async throws {
        try Task.checkCancellation()
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        do {
            try process.run()
        } catch {
            throw failure
        }
        try await monitor(process, check: check)
        guard process.terminationStatus == 0 else { throw failure }
    }

    static func monitor(_ process: Process, timeout: Duration = .seconds(120),
                        check: @Sendable () throws -> Void) async throws {
        let deadline = ContinuousClock.now.advanced(by: timeout)
        do {
            while process.isRunning {
                guard ContinuousClock.now < deadline else { throw UpdateError.timeout }
                try check()
                try await Task.sleep(for: .milliseconds(10))
            }
            try check()
        } catch {
            if process.isRunning {
                _ = kill(process.processIdentifier, SIGKILL)
                process.waitUntilExit()
            }
            throw error
        }
    }

}

enum UpdateArchive {
    static func extract(_ zip: URL, into directory: URL,
                        limit: Int = UpdatePolicy.maximumExpandedBytes) async throws -> URL {
        let data = try Data(contentsOf: zip, options: .mappedIfSafe)
        try UpdatePolicy.checkSize(Int64(data.count))
        try preflight(data)
        try await UpdateTool.run("/usr/bin/ditto", ["-x", "-k", zip.path, directory.path], failure: .archive) {
            try checkTree(directory, limit: limit)
        }
        return try rootApp(in: directory)
    }

    static func rootApp(in directory: URL) throws -> URL {
        let entries = try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
        let candidates = entries.filter { $0.lastPathComponent != "__MACOSX" }
        guard candidates.count == 1, let app = candidates.first, app.pathExtension == "app",
              try app.resourceValues(forKeys: [.isDirectoryKey]).isDirectory == true else { throw UpdateError.archive }
        return app
    }

    static func checkTree(_ directory: URL, limit: Int) throws {
        let keys: Set<URLResourceKey> = [.isSymbolicLinkKey, .isDirectoryKey, .isRegularFileKey, .fileSizeKey]
        var pending = [directory]
        var remaining = limit
        while let folder = pending.popLast() {
            let entries = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: Array(keys))
            for url in entries {
                let values = try url.resourceValues(forKeys: keys)
                guard values.isSymbolicLink == false else { throw UpdateError.archive }
                if values.isDirectory == true {
                    pending.append(url)
                } else {
                    guard values.isRegularFile == true, let size = values.fileSize else { throw UpdateError.archive }
                    guard size <= remaining else { throw UpdateError.expansion }
                    remaining -= size
                }
            }
        }
    }

    // EOCD sin comentario, entradas de directorio central de 46 bytes y cabeceras locales de 30.
    static func preflight(_ data: Data) throws {
        let end = data.count - 22
        guard end >= 0, data.number(0, 4) == 0x04034b50,
              data.number(end, 4) == 0x06054b50, data.number(end + 20) == 0 else {
            throw UpdateError.archive
        }
        var offset = data.number(end + 16, 4)
        var expanded = 0
        for _ in 0..<data.number(end + 10) {
            guard offset + 46 <= end, data.number(offset, 4) == 0x02014b50 else { throw UpdateError.archive }
            let length = data.number(offset + 28)
            let local = data.number(offset + 42, 4)
            let kind = data.number(offset + 40) & 0xf000
            expanded += data.number(offset + 24, 4)
            guard expanded <= UpdatePolicy.maximumExpandedBytes, [0, 0x4000, 0x8000].contains(kind),
                  offset + 46 + length <= end, local + 30 + length <= end,
                  data.number(local, 4) == 0x04034b50, data.number(local + 26) == length,
                  data.number(local + 6) & 1 == 0,
                  data[local + 30 ..< local + 30 + length] == data[offset + 46 ..< offset + 46 + length],
                  let name = String(data: data[offset + 46 ..< offset + 46 + length], encoding: .utf8),
                  !name.isEmpty, !name.hasPrefix("/"), !name.contains("\\"), !name.contains("\0"),
                  !name.split(separator: "/").contains("..") else { throw UpdateError.archive }
            offset += 46 + length + data.number(offset + 30) + data.number(offset + 32)
        }
        guard offset == end else { throw UpdateError.archive }
    }
}

private extension Data {
    func number(_ offset: Int, _ count: Int = 2) -> Int {
        self[offset ..< offset + count].reversed().reduce(0) { ($0 << 8) | Int($1) }
    }
}
