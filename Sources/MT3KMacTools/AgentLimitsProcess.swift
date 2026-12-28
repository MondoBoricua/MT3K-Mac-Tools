import Darwin
import Foundation

struct AgentCommand: Sendable {
    let executable: String
    var arguments: [String] = []
    var environment: [String: String] = [:]
    var rpc = false

    static func directories(home: String = NSHomeDirectory()) -> [String] {
        let node = home + "/.nvm/versions/node"
        let versions = (try? FileManager.default.contentsOfDirectory(atPath: node)) ?? []
        let bins = versions.filter { $0.first == "v" }.sorted {
            $0.compare($1, options: .numeric) == .orderedDescending
        }.map { node + "/" + $0 + "/bin" }
        return [home + "/.local/bin", "/opt/homebrew/bin", "/usr/local/bin"] + bins +
            [home + "/.bun/bin", home + "/.volta/bin", "/usr/bin", "/bin", "/usr/sbin", "/sbin"]
    }

    static func resolve(_ account: AgentAccount, in dirs: [String]) -> Self? {
        let kind = account.kind
        let path = (account.path as NSString).expandingTildeInPath
        let override = !kind.periodic && !path.isEmpty
        let candidates = override ? [path] : dirs.map { $0 + "/" + kind.binary }
        guard let program = candidates.first(where: {
            var directory: ObjCBool = false
            return $0.hasPrefix("/") && FileManager.default.fileExists(atPath: $0, isDirectory: &directory)
                && !directory.boolValue && FileManager.default.isExecutableFile(atPath: $0)
        }) else { return nil }

        var env = ["HOME": NSHomeDirectory(), "USER": NSUserName(), "LOGNAME": NSUserName(),
                   "TMPDIR": NSTemporaryDirectory(), "LANG": "en_US.UTF-8",
                   "PATH": ([(program as NSString).deletingLastPathComponent] + dirs).joined(separator: ":")]
        var args = ["usage", "--json"]
        switch kind {
        case .claude:
            args = ["-p", "/usage", "--no-session-persistence", "--setting-sources", "",
                    "--strict-mcp-config", "--output-format", "json"]
            env["DISABLE_AUTOUPDATER"] = "1"
            if !path.isEmpty { env["CLAUDE_CONFIG_DIR"] = path }
        case .codex:
            args = ["app-server"]
            if !path.isEmpty { env["CODEX_HOME"] = path }
        case .antigravity: env["AGY_CLI_DISABLE_AUTO_UPDATE"] = "true"
        default: break
        }
        return Self(executable: program, arguments: args, environment: env, rpc: kind == .codex)
    }

    func run(timeout: TimeInterval = 20) async -> Data? {
        let cancelled = DispatchSemaphore(value: 0)
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                DispatchQueue.global(qos: .utility).async {
                    continuation.resume(returning: execute(timeout, cancelled))
                }
            }
        } onCancel: { cancelled.signal() }
    }

    private func execute(_ timeout: TimeInterval, _ cancelled: DispatchSemaphore) -> Data? {
        guard cancelled.wait(timeout: .now()) == .timedOut else { return nil }
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false,
                                                    attributes: [.posixPermissions: 0o700])
        } catch { return nil }
        defer { try? FileManager.default.removeItem(at: directory) }

        var sockets: [Int32] = [-1, -1]
        guard socketpair(AF_UNIX, SOCK_STREAM, 0, &sockets) == 0 else { return nil }
        let fd = sockets[0], child = sockets[1]
        defer { close(fd) }
        var one: Int32 = 1
        guard setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &one, 4) == 0,
              fcntl(fd, F_SETFL, O_NONBLOCK) == 0,
              let pid = spawn(child, directory.path) else {
            close(child)
            return nil
        }
        close(child)
        // Keep the leader waitable through both signals, even if a descendant holds stdout.
        var owned = true
        defer {
            if owned {
                kill(-pid, SIGTERM)
                usleep(50_000)
                kill(-pid, SIGKILL)
                while waitpid(pid, nil, 0) == -1 && errno == EINTR {}
            }
        }

        let deadline = DispatchTime.now() + timeout
        func active() -> Bool {
            DispatchTime.now() < deadline && cancelled.wait(timeout: .now()) == .timedOut
        }
        func sendLine(_ value: String) -> Bool {
            let message = value + "\n"
            let length = message.utf8.count
            return message.withCString { bytes in
                var offset = 0
                while offset < length {
                    guard active() else { return false }
                    let sent = write(fd, bytes.advanced(by: offset), length - offset)
                    if sent > 0 {
                        offset += sent
                    } else if sent < 0 && errno == EINTR {
                        continue
                    } else if sent < 0 && errno == EAGAIN {
                        var output = pollfd(fd: fd, events: Int16(POLLOUT), revents: 0)
                        if poll(&output, 1, 25) < 0 && errno != EINTR { return false }
                    } else {
                        return false
                    }
                }
                return true
            }
        }
        if rpc && !sendLine(#"{"id":1,"method":"initialize","params":{"clientInfo":{"name":"mt3k_mac_tools","title":"MT3K Mac Tools","version":"1.4"}}}"#) {
            return nil
        }

        var output = Data()
        var start = 0, request = 1
        var buffer = [UInt8](repeating: 0, count: 8192)
        var exited = false
        while active() {
            let count = read(fd, &buffer, buffer.count)
            if count > 0 {
                guard output.count + count <= 256 * 1024 else { return nil }
                output.append(buffer, count: count)
                if rpc {
                    for end in (output.count - count)..<output.count where output[end] == 10 {
                        let line = output[start..<end]
                        start = end + 1
                        guard let reply = AgentReader.response(line, id: request) else { continue }
                        guard AgentReader.absent(reply["error"]) else { return nil }
                        if request == 2 { return Data(line) }
                        guard sendLine(#"{"method":"initialized"}"#),
                              sendLine(#"{"id":2,"method":"account/rateLimits/read"}"#) else { return nil }
                        request = 2
                    }
                }
                continue
            }
            if count < 0 && errno != EAGAIN && errno != EINTR { return nil }
            if exited { return output }
            var info = siginfo_t()
            if waitid(P_PID, id_t(pid), &info, WEXITED | WNOHANG | WNOWAIT) == -1 {
                if errno == EINTR { continue }
                owned = errno != ECHILD
                return nil
            }
            if info.si_pid == pid {
                guard !rpc, info.si_code == CLD_EXITED, info.si_status == 0 else { return nil }
                exited = true // Drain buffered bytes once more without waiting for EOF.
            } else if count == 0 {
                // EOF can precede exit. Avoid spinning on a permanently readable socket.
                usleep(10_000)
            } else {
                var input = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
                _ = poll(&input, 1, 25)
            }
        }
        return nil
    }

    private func spawn(_ child: Int32, _ directory: String) -> pid_t? {
        var attr: posix_spawnattr_t?
        var actions: posix_spawn_file_actions_t?
        guard posix_spawnattr_init(&attr) == 0 else { return nil }
        defer { posix_spawnattr_destroy(&attr) }
        guard posix_spawn_file_actions_init(&actions) == 0 else { return nil }
        defer { posix_spawn_file_actions_destroy(&actions) }
        let flags = Int16(POSIX_SPAWN_SETPGROUP | POSIX_SPAWN_CLOEXEC_DEFAULT)
        let changeDirectory: Int32
        if #available(macOS 26, *) {
            changeDirectory = posix_spawn_file_actions_addchdir(&actions, directory)
        } else {
            changeDirectory = posix_spawn_file_actions_addchdir_np(&actions, directory)
        }
        guard posix_spawnattr_setflags(&attr, flags) == 0,
              posix_spawnattr_setpgroup(&attr, 0) == 0,
              changeDirectory == 0,
              posix_spawn_file_actions_adddup2(&actions, child, STDOUT_FILENO) == 0,
              posix_spawn_file_actions_addopen(&actions, STDERR_FILENO, "/dev/null", O_WRONLY, 0) == 0 else { return nil }
        let input = rpc ? posix_spawn_file_actions_adddup2(&actions, child, STDIN_FILENO)
            : posix_spawn_file_actions_addopen(&actions, STDIN_FILENO, "/dev/null", O_RDONLY, 0)
        guard input == 0 else { return nil }

        var argv = ([executable] + arguments).map { strdup($0) } + [nil]
        var env = environment.map { strdup($0.key + "=" + $0.value) } + [nil]
        defer { (argv + env).forEach { free($0) } }
        var pid: pid_t = 0
        guard posix_spawn(&pid, executable, &actions, &attr, &argv, &env) == 0, pid > 1 else { return nil }
        return pid
    }
}
