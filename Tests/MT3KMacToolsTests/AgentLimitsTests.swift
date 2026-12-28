import Combine
import Foundation
import Testing
@testable import MT3KMacTools

struct AgentLimitsTests {
    let now = Date(timeIntervalSince1970: 1798675200) // 2026-12-31 UTC

    func read(_ kind: AgentKind, _ text: String) -> [AgentWindow]? {
        AgentReader.read(kind, Data(text.utf8), now: now)
    }

    func claude(_ text: String) throws -> [AgentWindow]? {
        AgentReader.read(.claude, try JSONEncoder().encode(["result": text]), now: now)
    }

    @Test func claudeDates() throws {
        let week = """
        Current week (all models): 8% used · day 1 of 7 · resets Jan 3, 2027 at 12pm (UTC)
        Current week (Fable): 91% used · resets Jan 3 at 12pm (UTC)
        """
        let rows = try #require(try claude(week))
        #expect(rows.map(\.name) == ["Weekly", "Fable"])
        #expect(rows[0].reset == rows[1].reset)
        #expect(rows[1].reset == (try Date("2027-01-03T12:00:00Z", strategy: .iso8601)))
        #expect(rows[1].badge == .normal)
        let session = try #require(try claude("Current session: 41% used · 1h 23m of 5h · resets Jan 1 at 3:50am (Asia/Tokyo)")?.first)
        #expect(session.minutes == 300)
        #expect(session.reset == (try Date("2026-12-31T18:50:00Z", strategy: .iso8601)))
        #expect(try claude("Estimated cost: 0") == nil)
    }

    @Test func codex() throws {
        let response = """
        junk
        {"method":"note"}
        {"id":1,"result":{}}
        {"id":2,"result":{"rateLimits":{"primary":{"usedPercent":41,"windowDurationMins":10080,"resetsAt":1799025837},"secondary":null},"rateLimitsByLimitId":{"codex":{},"model":{"limitName":"Small","secondary":{"usedPercent":120,"windowDurationMins":300}}}}}
        """
        let rows = try #require(read(.codex, response))
        #expect(rows.map(\.name) == ["Weekly", "Small"])
        #expect(rows.map(\.percent) == [41, 100])
        #expect(rows.first?.reset?.timeIntervalSince1970 == 1799025837)
        #expect(rows.last?.badge == .normal)
        #expect(read(.codex, "{\"id\":2,\"error\":{}}\n" + response) == nil)
    }

    @Test func gravity() throws {
        let text = """
        {"status":"SUCCESS","command":{"data":{"groups":[
        {"name":"First","buckets":[{"window":"weekly","remaining_fraction":0.78,"reset_time":"2027-01-03T21:21:02Z"},{"window":"5h","remaining_fraction":0.64},{"window":"5h","disabled":true,"remaining_fraction":0}]},
        {"name":"Second","buckets":[{"window":"weekly","reset_time":"2027-01-03T21:21:02Z"}]},
        {"name":"Unused","buckets":[{"window":"weekly","remaining_fraction":1}]}]}}}
        """
        let rows = try #require(read(.antigravity, text))
        #expect(rows.map(\.percent) == [36, 22, 100])
        #expect(rows.last?.group == "Second")
        #expect(rows.last?.badge == .normal)
    }

    @Test func compatibleReaders() {
        for kind in [AgentKind.grok, .cursor] {
            #expect(read(kind, #"{"status":"ok","period":"weekly","usedPercent":41.7,"resetsAt":"2027-01-03T23:29:52Z"}"#)?.first?.percent == 42)
            #expect(read(kind, #"{"status":"ok","period":"monthly","usedPercent":-1}"#)?.first?.minutes == 43200)
            #expect(read(kind, #"{"status":"ok","period":"weekly","usedPercent":"NaN"}"#) == nil)
            #expect(read(kind, #"{"status":"ok","period":"weekly","usedPercent":90,"resetsAt":"2020-01-01T00:00:00Z"}"#) == nil)
        }
        for kind in AgentKind.allCases {
            #expect(read(kind, "garbage") == nil)
            #expect(read(kind, "{}") == nil)
        }
    }

    @Test func display() {
        func row(_ percent: Int, _ seconds: Double? = nil) -> AgentWindow {
            AgentWindow(name: "5h", percent: percent, minutes: 300, reset: seconds.map(now.addingTimeInterval))
        }
        #expect([79, 80, 89, 90].map { row($0).badge } == [.normal, .amber, .amber, .red])
        #expect(row(0, 9000).pace(now) == 0.5)
        #expect(row(0).pace(now) == nil)
        #expect([nil, 1, 720, 14820, 561600].map { row(0, $0).remaining(now) } == ["", "1m", "12m", "4h 7m", "6d 12h"])
    }

    @Test func nvm() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        for version in ["v9", "v22"] {
            try FileManager.default.createDirectory(at: dir.appendingPathComponent(".nvm/versions/node/" + version), withIntermediateDirectories: true)
        }
        let dirs = AgentCommand.directories(home: dir.path)
        #expect(dirs.first(where: { $0.contains("/.nvm/") })?.hasSuffix("v22/bin") == true)
    }

    func fake(_ text: String, rpc: Bool = false) -> AgentCommand {
        AgentCommand(executable: "/bin/sh", arguments: ["-c", text], rpc: rpc)
    }

    @Test func processLimits() async {
        let start = ContinuousClock.now
        let timed = await fake("/bin/sleep 30").run(timeout: 0.2)
        #expect(timed == nil)
        let exact = await fake("/bin/dd if=/dev/zero bs=1024 count=256").run()
        #expect(exact?.count == 256 * 1024)
        let huge = await fake("/bin/dd if=/dev/zero bs=1024 count=257").run()
        #expect(huge == nil)
        let task = Task { await fake("/bin/sleep 30").run() }
        try? await Task.sleep(for: .milliseconds(100))
        task.cancel()
        #expect(await task.value == nil)
        #expect(start.duration(to: .now) < .seconds(10))
    }

    @Test func descendant() async throws {
        let data = await fake("/bin/sh -c '/bin/sleep 30 & echo $!'; exit 0").run(timeout: 2)
        let pid = try #require(data.flatMap { Int32(String(decoding: $0, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)) })
        for _ in 0..<50 where kill(pid, 0) == 0 { try await Task.sleep(for: .milliseconds(20)) }
        #expect(kill(pid, 0) == -1)
        #expect(errno == ESRCH)
    }

    @Test func handshake() async {
        let result = await fake("""
        read -r a
        echo '{"id":1,"result":{}}'
        read -r b
        read -r c
        echo noise
        echo '{"id":2,"result":{}}'
        /bin/sleep 30
        """, rpc: true).run(timeout: 2)
        #expect(result == Data(#"{"id":2,"result":{}}"#.utf8))
    }

    @Test func handshakeWithNullErrors() async {
        let result = await fake("""
        read -r a
        echo '{"id":1,"result":{},"error":null}'
        read -r b
        read -r c
        echo noise
        echo '{"id":2,"result":{},"error":null}'
        /bin/sleep 30
        """, rpc: true).run(timeout: 2)
        #expect(result == Data(#"{"id":2,"result":{},"error":null}"#.utf8))
    }

    @Test @MainActor func scheduling() async throws {
        let calls = Calls()
        var date = now
        let state = AgentLimitsState(clock: { date }) { account in
            await calls.record(account.kind)
            return nil
        }
        state.configure(enabled: false, extras: Data())
        state.refresh(.open)
        state.refresh(.manual)
        #expect(!state.busy)
        #expect(await calls.list.isEmpty)
        state.start(AgentKind.allCases.map { AgentAccount(kind: $0, name: $0.title) })
        state.refresh(.timer)
        state.refresh(.timer)
        while state.busy { await Task.yield() }
        #expect(await calls.list.count == 2)
        #expect(await calls.list.contains(.antigravity) == false)
        state.refresh(.open)
        while state.busy { await Task.yield() }
        #expect(await calls.list.count == 5)
        state.refresh(.manual)
        #expect(!state.busy)
        date.addTimeInterval(301)
        state.refresh(.timer)
        while state.busy { await Task.yield() }
        let list = await calls.list
        #expect(list.filter { $0 == .antigravity }.count == 1)
        #expect(list.count == 7)
        state.stop()
    }

    @Test @MainActor func staleReadings() async {
        let account = AgentAccount(kind: .grok, name: "Test")
        let calls = Calls()
        var date = now
        let state = AgentLimitsState(clock: { date }) { kind in
            await calls.record(kind.kind)
            guard await calls.list.count == 1 else { return nil }
            return Data(#"{"status":"ok","period":"weekly","usedPercent":90,"resetsAt":"2026-12-31T00:01:00Z"}"#.utf8)
        }
        state.start([account])
        state.refresh(.open)
        while state.busy { await Task.yield() }
        #expect(state.worst?.1.badge == .red)
        date.addTimeInterval(15)
        state.refresh(.manual)
        while state.busy { await Task.yield() }
        #expect(state.readings[account.id]?.failed == true)
        #expect(state.windows(account).count == 1)
        date.addTimeInterval(45)
        state.refresh(.timer)
        #expect(state.windows(account).isEmpty)
        #expect(state.worst == nil)
        state.stop()
    }

    @Test func isolatedCommands() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        for kind in AgentKind.allCases {
            let url = dir.appendingPathComponent(kind.binary)
            try FileManager.default.createSymbolicLink(atPath: url.path, withDestinationPath: "/usr/bin/false")
            let account = AgentAccount(kind: kind, name: "Test", path: kind.periodic ? dir.path : url.path)
            let command = try #require(AgentCommand.resolve(account, in: [dir.path]))
            #expect(command.executable == url.path)
            #expect(command.environment["PATH"]?.hasPrefix(dir.path + ":") == true)
            var keys: Set<String> = ["HOME", "USER", "LOGNAME", "TMPDIR", "LANG", "PATH"]
            switch kind {
            case .claude:
                keys.formUnion(["CLAUDE_CONFIG_DIR", "DISABLE_AUTOUPDATER"])
                #expect(command.arguments.contains("--no-session-persistence"))
            case .codex:
                keys.insert("CODEX_HOME")
                #expect(command.rpc)
            default:
                if kind == .antigravity { keys.insert("AGY_CLI_DISABLE_AUTO_UPDATE") }
                #expect(command.arguments == ["usage", "--json"])
            }
            #expect(Set(command.environment.keys) == keys)
        }
    }

    actor Calls {
        var list = [AgentKind]()
        func record(_ kind: AgentKind) { list.append(kind) }
    }
}

extension AgentLimitsTests {
    @Test func codexDurationAndNullError() {
        func windows(_ duration: String) -> [AgentWindow]? {
            read(.codex, """
            {"id":2,"error":null,"result":{"rateLimits":{"primary":{"usedPercent":90,"windowDurationMins":\(duration)}}}}
            """)
        }
        for invalid in ["true", "0", "-1", "1.5", "1e30"] {
            #expect(windows(invalid) == nil)
        }
        #expect(windows("300.0")?.first?.minutes == 300)
    }

    @Test func nullFraction() {
        let response = """
        {"status":"SUCCESS","command":{"data":{"groups":[{"buckets":[
        {"window":"5h","remaining_fraction":null,"reset_time":"2027-01-01T00:00:00Z"},
        {"window":"weekly","remaining_fraction":null}]}]}}}
        """
        #expect(read(.antigravity, response)?.map(\.percent) == [100])
    }

    @Test @MainActor func independentStatus() async {
        let finished = AgentAccount(kind: .grok, name: "A")
        let pending = AgentAccount(kind: .cursor, name: "B")
        var date = now
        let state = AgentLimitsState(clock: { date }) { account in
            if account == pending { try? await Task.sleep(for: .seconds(10)) }
            return Data(#"{"status":"ok","period":"weekly","usedPercent":45,"resetsAt":"2026-12-31T00:00:30Z"}"#.utf8)
        }
        defer { state.stop() }
        state.start([finished, pending])
        state.setOpen(true)
        while state.readings[finished.id]?.success == nil && state.readings[finished.id]?.failed != true {
            await Task.yield()
        }
        date.addTimeInterval(31)
        state.refresh(.timer)
        #expect(state.busy)
        #expect(state.readings[finished.id]?.failed == false)
        #expect(state.notUpdated(finished))
        #expect(!state.notUpdated(pending))
    }

    @Test @MainActor func silentClosedTicks() async {
        var date = now
        let state = AgentLimitsState(clock: { date }) { _ in
            Data(#"{"status":"ok","period":"weekly","usedPercent":90,"resetsAt":"2026-12-31T00:02:00Z"}"#.utf8)
        }
        defer { state.stop() }
        state.start([AgentAccount(kind: .cursor, name: "A")])
        state.setOpen(true)
        while state.busy { await Task.yield() }
        state.setOpen(false)
        var changes = 0
        let observer = state.objectWillChange.sink { changes += 1 }
        defer { observer.cancel() }
        date.addTimeInterval(30)
        state.refresh(.timer)
        #expect(changes == 0)
        state.setOpen(true)
        let opened = changes
        date.addTimeInterval(30)
        state.refresh(.timer)
        #expect(changes > opened)
        #expect(state.status == "Read 1m ago")
        state.setOpen(false)
        let closed = changes
        date.addTimeInterval(60)
        state.refresh(.timer)
        #expect(changes > closed)
        #expect(state.worst == nil)
    }

    @Test @MainActor func retainAccounts() async throws {
        var date = now
        let calls = Calls()
        let original = AgentAccount(kind: .grok, name: "A")
        let extra = AgentAccount(kind: .cursor, name: "B")
        let state = AgentLimitsState(clock: { date }) { account in
            await calls.record(account.kind)
            return Data(#"{"status":"ok","period":"weekly","usedPercent":41}"#.utf8)
        }
        defer { state.stop() }
        state.start([original])
        state.setOpen(true)
        while state.busy { await Task.yield() }
        date.addTimeInterval(301)
        state.configure(enabled: true, extras: try JSONEncoder().encode([extra]))
        while state.busy { await Task.yield() }
        #expect(state.windows(extra).first?.percent == 41)
        state.configure(enabled: true, extras: Data())
        #expect(state.accounts == [original])
        #expect(state.readings[extra.id] == nil)
        #expect(state.readings[original.id]?.attempted == now)
        #expect(state.readings[original.id]?.success == now)
        #expect(state.windows(original).first?.percent == 41)
        #expect(await calls.list == [.grok, .cursor])
    }
}
