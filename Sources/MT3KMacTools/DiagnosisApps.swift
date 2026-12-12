import AppKit
import Darwin

struct DiagnosisApp: Identifiable {
    let id: Int32
    let bundle: String?
    let launch: Date?
    var name = "App"
    var icon: NSImage?

    var target: DiagnosisTarget? {
        guard let launch else { return nil }
        return DiagnosisTarget(mode: .app, pid: id, launch: launch)
    }

    // Finder puede estar abierto sin launchDate. Conservar la misma identidad
    // desde el selector hasta la validación posterior al muestreo.
    static func startTime(pid: Int32) -> Date? {
        var info = proc_bsdinfo()
        let size = Int32(MemoryLayout.size(ofValue: info))
        guard pid > 0, proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size,
              info.pbi_start_tvsec > 0 else { return nil }
        return Date(timeIntervalSince1970: Double(info.pbi_start_tvsec) + Double(info.pbi_start_tvusec) / 1e6)
    }

    @MainActor static func running(including requested: String? = nil) -> [Self] {
        NSWorkspace.shared.runningApplications.compactMap { app -> Self? in
            let matches = requested.map { app.bundleIdentifier?.caseInsensitiveCompare($0) == .orderedSame } ?? false
            guard !app.isTerminated, app.activationPolicy == .regular || matches else { return nil }
            let pid = app.processIdentifier
            let launch = app.launchDate ?? startTime(pid: pid)
            guard launch != nil || matches else { return nil }
            return Self(id: pid, bundle: app.bundleIdentifier, launch: launch, name: app.localizedName ?? "App", icon: app.icon)
        }.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }
}

struct DiagnosisAppRequest {
    let bundle: String
    let sample: Bool

    enum Resolution: Equatable {
        case pending
        case error(String)
        case start(DiagnosisTarget, sample: Bool)
    }

    func resolve(in apps: [DiagnosisApp]?) -> Resolution {
        guard let apps else { return .pending }
        let matches = apps.filter { $0.bundle?.caseInsensitiveCompare(bundle) == .orderedSame }
        guard !matches.isEmpty else { return .error("La app \(bundle) no está abierta") }
        guard let target = matches.compactMap(\.target).first else {
            return .error("No se pudo identificar el inicio de la app \(bundle). Actualiza la lista.")
        }
        return .start(target, sample: sample)
    }
}
