import Foundation
import UserNotifications
import Observation

/// La ventana y el menú pueden aparecer y desaparecer independientemente.
/// Ambos usan la misma consulta diaria y la misma selección de la hoja.
@MainActor
final class UpdateChecker: ObservableObject {
    static let downloadURL = URL(string: "https://www.patreon.com/MT3K")!
    static let enabledKey = "updateCheckEnabled"
    static let shared: UpdateFeed = {
        let feed = UpdateFeed()
        Task.detached(priority: .utility) { UpdateInstaller.sweep() }
        feed.start()
        return feed
    }()

    func checkIfDue() async {
        Self.shared.start()
    }

    nonisolated static func tagName(fromReleaseJSON data: Data) -> String? {
        (try? JSONDecoder().decode(UpdateRelease.self, from: data))?.tag_name
    }

    nonisolated static func normalized(_ version: String) -> String {
        version.hasPrefix("v") ? String(version.dropFirst()) : version
    }

    /// Compara versiones numéricas por componentes ("1.10" > "1.9", "1.1" == "1.1.0").
    /// Devuelve false si alguna no es una versión numérica válida.
    nonisolated static func isNewer(_ remote: String, than local: String) -> Bool {
        func parts(_ v: String) -> [Int]? {
            let pieces = normalized(v).split(separator: ".", omittingEmptySubsequences: false)
            guard pieces.allSatisfy({ $0.utf8.allSatisfy { (48...57).contains($0) } }) else { return nil }
            let numbers = pieces.compactMap { Int($0) }
            return numbers.count == pieces.count && !numbers.isEmpty ? numbers : nil
        }
        guard let r = parts(remote), let l = parts(local) else { return false }
        for i in 0..<max(r.count, l.count) {
            let a = i < r.count ? r[i] : 0, b = i < l.count ? l[i] : 0
            if a != b { return a > b }
        }
        return false
    }
}

@MainActor @Observable
final class UpdateFeed {
    private let latestURL = URL(string: "https://api.github.com/repos/\(UpdatePolicy.repository)/releases/latest")!
    private let defaults = UserDefaults.standard
    private let cacheKey = "updateCheckRelease"
    private let lastCheckKey = "updateCheckLastDate"
    private let notifiedKey = "updateNotifiedVersions"
    private let notifications = UpdateNotifications()
    private var loop: Task<Void, Never>?
    private(set) var available: UpdateRelease?
    var selection: UpdateRelease?
    let current = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? ""

    private var enabled: Bool {
        defaults.object(forKey: UpdateChecker.enabledKey) as? Bool ?? true
    }

    func start() {
        guard enabled, loop == nil else { return }
        loop = Task {
            while !Task.isCancelled && enabled {
                let last = defaults.object(forKey: lastCheckKey) as? Date ?? .distantPast
                let delay = last.timeIntervalSinceNow + 86_400
                if delay <= 0 || delay > 86_400 {
                    defaults.set(Date(), forKey: lastCheckKey)
                    await refresh()
                }
                guard enabled, !Task.isCancelled else { return }
                await publishCachedRelease()
                try? await Task.sleep(for: .seconds(delay > 0 && delay <= 86_400 ? delay : 86_400))
            }
        }
    }

    func settingsChanged() {
        if enabled {
            start()
        } else {
            loop?.cancel()
            loop = nil
            available = nil
        }
    }

    private func refresh() async {
        var request = URLRequest(url: latestURL, timeoutInterval: 10)
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        let config = URLSessionConfiguration.ephemeral
        config.urlCredentialStorage = nil
        config.httpCookieStorage = nil
        let session = URLSession(configuration: config)
        defer { session.invalidateAndCancel() }
        guard let (data, response) = try? await session.data(for: request),
              (response as? HTTPURLResponse)?.statusCode == 200, response.url == latestURL,
              let release = try? JSONDecoder().decode(UpdateRelease.self, from: data),
              let encoded = try? JSONEncoder().encode(release), enabled, !Task.isCancelled else { return }
        defaults.set(encoded, forKey: cacheKey)
    }

    private func publishCachedRelease() async {
        guard let data = defaults.data(forKey: cacheKey),
              let release = try? JSONDecoder().decode(UpdateRelease.self, from: data),
              UpdateChecker.isNewer(release.tag_name, than: current) else {
            available = nil
            return
        }
        available = release
        let sent = defaults.stringArray(forKey: notifiedKey) ?? []
        guard Self.shouldNotify(release.id, current: current, sent: sent, enabled: enabled),
              Bundle.main.bundleURL.pathExtension == "app",
              await notifications.authorize(), enabled, !Task.isCancelled else { return }
        if await notifications.post(version: release.id) {
            defaults.set(Self.history(sent, adding: release.id), forKey: notifiedKey)
        }
    }

    nonisolated static func history(_ versions: [String], adding version: String) -> [String] {
        Array(versions.suffix(31)) + [version]
    }

    nonisolated static func shouldNotify(_ version: String, current: String, sent: [String], enabled: Bool) -> Bool {
        enabled && !sent.contains(version) && UpdateChecker.isNewer(version, than: current)
    }
}

private final class UpdateNotifications: NSObject, UNUserNotificationCenterDelegate, Sendable {
    func authorize() async -> Bool {
        let center = UNUserNotificationCenter.current()
        center.delegate = self
        switch await center.notificationSettings().authorizationStatus {
        case .notDetermined:
            guard !Task.isCancelled else { return false }
            return (try? await center.requestAuthorization(options: [.alert])) == true
        case .authorized, .provisional:
            return true
        default:
            return false
        }
    }

    func post(version: String) async -> Bool {
        let content = UNMutableNotificationContent()
        content.title = "MT3K Mac Tools v\(version) disponible"
        content.body = "Abre la app para ver las novedades y las opciones de actualización."
        let request = UNNotificationRequest(identifier: "update-\(version)", content: content, trigger: nil)
        do {
            try await UNUserNotificationCenter.current().add(request)
            return true
        } catch {
            return false
        }
    }

    func userNotificationCenter(_ center: UNUserNotificationCenter,
                                willPresent notification: UNNotification) async -> UNNotificationPresentationOptions {
        [.banner, .list]
    }
}
