import SwiftUI

enum AgentTrigger { case timer, open, manual }

@MainActor
final class AgentLimitsState: ObservableObject {
    static let shared = AgentLimitsState(preview: ProcessInfo.processInfo.environment["MT3K_AGENT_LIMITS_PREVIEW"])

    struct Reading {
        var rows = [AgentWindow]()
        var attempted: Date?
        var success: Date?
        var failed = false
    }

    @Published private(set) var accounts = [AgentAccount]()
    @Published private(set) var readings = [String: Reading]()
    @Published private(set) var now: Date
    @Published private(set) var missing = [String]()
    @Published private var jobs = [String: Task<Void, Never>]()
    private var timer: Task<Void, Never>?
    private var defaults = [AgentAccount]()
    private var extras = [AgentAccount]()
    private var enabled = false
    private var panelOpen = false
    private var generation = UUID()
    private let clock: () -> Date
    private let fetch: @Sendable (AgentAccount) async -> Data?
    private var previewWindow: NSWindow?
    private let preview: String?
    private var sample: Bool { preview == "sample" || preview == "alert" }
    var busy: Bool { !jobs.isEmpty }

    init(preview: String? = nil, clock: @escaping () -> Date = Date.init,
         fetch: @escaping @Sendable (AgentAccount) async -> Data? = { account in
             await AgentCommand.resolve(account, in: AgentCommand.directories())?.run()
         }) {
        self.preview = preview
        self.clock = clock
        self.fetch = fetch
        now = clock()
    }

    func configure(enabled: Bool, extras: Data) {
        if sample {
            if previewWindow == nil { populateSample(); showPreview() }
            return
        }
        guard enabled || preview == "live" else {
            if timer != nil || self.enabled { stop() }
            return
        }
        self.extras = AgentAccount.extras(extras)
        if self.enabled {
            updateAccounts(defaults + self.extras)
            return
        }
        // If discovery is still running it will pick up the latest extras.
        guard timer == nil else { return }
        let token = generation
        timer = Task {
            let installed = await Task.detached(priority: .utility) {
                let dirs = AgentCommand.directories()
                let defaults = AgentKind.allCases.map { AgentAccount(kind: $0, name: $0.title, id: $0.rawValue) }
                let found = defaults.filter { AgentCommand.resolve($0, in: dirs) != nil }
                let unsupported = ["opencode", "hermes"].filter { name in
                    dirs.contains { FileManager.default.isExecutableFile(atPath: $0 + "/" + name) }
                }.map { $0 == "opencode" ? "OpenCode" : "Hermes" }
                return (found, unsupported)
            }.value
            guard token == generation else { return }
            start(installed.0)
            missing = installed.1
            if preview == "live" && previewWindow == nil { showPreview() }
            refresh(panelOpen || preview == "live" ? .open : .timer)
            while !Task.isCancelled {
                do { try await Task.sleep(for: .seconds(30)) } catch { return }
                refresh(.timer)
            }
        }
    }

    func start(_ list: [AgentAccount]) {
        enabled = true
        defaults = list
        accounts = defaults + extras
    }

    private func updateAccounts(_ list: [AgentAccount]) {
        guard accounts != list else { return }
        let previous = Set(accounts)
        let kept = Set(list)
        for account in accounts where !kept.contains(account) {
            jobs.removeValue(forKey: account.id)?.cancel()
            readings.removeValue(forKey: account.id)
        }
        accounts = list
        let added = list.filter { !previous.contains($0) }
        if !added.isEmpty { refresh(panelOpen ? .open : .timer, only: added) }
    }

    func stop() {
        generation = UUID()
        enabled = false
        timer?.cancel()
        timer = nil
        jobs.values.forEach { $0.cancel() }
        jobs.removeAll()
        defaults = []
        extras = []
        accounts = []
        readings = [:]
        missing = []
    }

    func setOpen(_ open: Bool) {
        panelOpen = open
        if open { refresh(.open) }
    }

    func notUpdated(_ account: AgentAccount) -> Bool {
        jobs[account.id] == nil && (readings[account.id]?.failed == true || windows(account).isEmpty)
    }

    func refresh(_ trigger: AgentTrigger, only subset: [AgentAccount]? = nil) {
        guard enabled else { return }
        let instant = clock()
        // A closed panel only needs a time update when a displayed window expires.
        if instant != now && (panelOpen || readings.values.contains(where: { reading in
            reading.rows.contains { $0.current(now) && !$0.current(instant) }
        })) {
            now = instant
        }
        for account in subset ?? accounts {
            let id = account.id
            guard jobs[id] == nil, trigger != .timer || account.kind.periodic else { continue }
            var reading = readings[id] ?? Reading()
            let delay: TimeInterval = trigger == .manual ? 15 : trigger == .timer ? 300 : 60
            if let last = reading.attempted, instant.timeIntervalSince(last) < delay { continue }
            reading.attempted = instant
            readings[id] = reading
            jobs[id] = Task { [fetch, generation] in
                guard !Task.isCancelled else { return }
                let data = await fetch(account)
                let date = clock()
                let rows = await Task.detached(priority: .utility) {
                    data.flatMap { AgentReader.read(account.kind, $0, now: date) }
                }.value
                guard !Task.isCancelled, generation == self.generation else { return }
                now = clock()
                if let rows {
                    readings[id]?.rows = rows
                    readings[id]?.success = date
                }
                readings[id]?.failed = rows == nil
                jobs[id] = nil
            }
        }
    }

    func windows(_ account: AgentAccount) -> [AgentWindow] {
        readings[account.id]?.rows.filter { $0.current(now) } ?? []
    }

    var worst: (AgentAccount, AgentWindow)? {
        accounts.flatMap { account in
            windows(account).filter { $0.badge != .normal }.map { (account, $0) }
        }.max { $0.1.percent < $1.1.percent }
    }

    var status: String {
        if busy { return "Reading…" }
        guard let date = readings.values.compactMap(\.success).max() else { return "Not updated" }
        let age = Int(now.timeIntervalSince(date) / 60)
        return age < 1 ? "Read just now" : "Read \(age)m ago"
    }

    private func populateSample() {
        func row(_ used: Int, _ left: Int, _ name: String = "Weekly") -> AgentWindow {
            AgentWindow(name: name, percent: used, minutes: name == "5h" ? 300 : 10080,
                        reset: now.addingTimeInterval(Double(left * 60)), model: name == "Fable")
        }
        func add(_ kind: AgentKind, _ rows: [AgentWindow], _ name: String? = nil) {
            let account = AgentAccount(kind: kind, name: name ?? kind.title)
            accounts.append(account)
            readings[account.id] = Reading(rows: rows, success: now)
        }
        let alert = preview == "alert"
        add(.claude, alert ? [row(93, 72, "5h"), row(61, 4500), row(40, 4500, "Fable")]
            : [row(8, 9360), row(0, 9360, "Fable")])
        add(.codex, [alert ? row(82, 1800) : row(2, 9900)])
        add(.antigravity, [row(alert ? 35 : 8, 201, "5h"), row(alert ? 22 : 2, 9660)])
        add(.grok, [row(alert ? 47 : 1, 9780)])
        missing = ["OpenCode"]
        if !alert {
            add(.cursor, [row(1, 9780)])
            add(.claude, [row(0, 247, "5h"), row(0, 7440)], "Claude 2")
            add(.antigravity, [row(0, 299, "5h"), row(0, 10020)], "Antigravity 2")
            missing.append("Hermes")
        }
    }

    private func showPreview() {
        let host = NSHostingController(rootView: AgentLimitsPanel(state: self)
            .onGeometryChange(for: CGSize.self) { $0.size } action: { [weak self] size in
                self?.previewWindow?.setContentSize(size)
            })
        host.sizingOptions = [.preferredContentSize, .intrinsicContentSize]
        let window = NSWindow(contentViewController: host)
        window.styleMask = [.borderless]
        window.isOpaque = false
        window.backgroundColor = .clear
        window.isReleasedWhenClosed = false
        window.setContentSize(host.view.fittingSize)
        window.center()
        window.orderFrontRegardless()
        previewWindow = window
    }
}
