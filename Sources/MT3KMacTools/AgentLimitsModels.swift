import Foundation

enum AgentKind: String, Codable, CaseIterable, Sendable {
    case claude, codex, antigravity, grok, cursor

    var title: String {
        switch self {
        case .claude: "Claude Code"
        case .codex: "Codex"
        case .antigravity: "Google Antigravity"
        case .grok: "Grok Build"
        case .cursor: "Cursor"
        }
    }

    var binary: String {
        switch self {
        case .antigravity: "agy"
        case .cursor: "cursor-agent"
        default: rawValue
        }
    }

    var periodic: Bool { self == .claude || self == .codex }
}

struct AgentAccount: Codable, Identifiable, Hashable, Sendable {
    let kind: AgentKind
    let name: String
    var path = ""
    var id = UUID().uuidString

    static func extras(_ data: Data) -> [Self] {
        (try? JSONDecoder().decode([Self].self, from: data)) ?? []
    }
}

enum AgentWarning: Int, Comparable {
    case normal, amber, red
    static func < (lhs: Self, rhs: Self) -> Bool { lhs.rawValue < rhs.rawValue }
}

struct AgentWindow: Equatable, Sendable {
    let name: String
    let percent: Int
    let minutes: Int
    let reset: Date?
    var model = false
    var group: String?

    var warning: AgentWarning { percent >= 90 ? .red : percent >= 80 ? .amber : .normal }
    var badge: AgentWarning { model || group != nil ? .normal : warning }

    func current(_ now: Date) -> Bool { reset.map { $0 > now } ?? true }

    func pace(_ now: Date) -> Double? {
        reset.map { min(1, max(0, 1 - $0.timeIntervalSince(now) / (Double(minutes) * 60))) }
    }

    func remaining(_ now: Date) -> String {
        guard let reset, reset > now else { return "" }
        let m = max(1, Int(reset.timeIntervalSince(now) / 60))
        if m >= 1440 { return "\(m / 1440)d \(m / 60 % 24)h" }
        if m >= 60 { return "\(m / 60)h \(m % 60)m" }
        return "\(m)m"
    }
}

enum AgentReader {
    typealias Object = [String: Any]

    static func object(_ data: Data) -> Object? {
        (try? JSONSerialization.jsonObject(with: data)) as? Object
    }

    static func absent(_ value: Any?) -> Bool { value == nil || value is NSNull }

    static func number(_ value: Any?) -> Double? {
        guard let n = value as? NSNumber, CFGetTypeID(n) != CFBooleanGetTypeID(),
              n.doubleValue.isFinite else { return nil }
        return n.doubleValue
    }

    static func percent(_ value: Double) -> Int {
        Int(min(100, max(0, value)).rounded())
    }

    static func read(_ kind: AgentKind, _ data: Data, now: Date) -> [AgentWindow]? {
        let rows: [AgentWindow]
        if kind == .codex {
            rows = codex(data)
        } else {
            guard let json = object(data) else { return nil }
            switch kind {
            case .claude: rows = claude(json["result"] as? String ?? "", now)
            case .antigravity: rows = gravity(json)
            case .grok, .cursor:
                guard json["status"] as? String == "ok", let used = number(json["usedPercent"]),
                      let period = json["period"] as? String, ["weekly", "monthly"].contains(period) else { return nil }
                rows = [AgentWindow(name: period.capitalized, percent: percent(used),
                                    minutes: period == "weekly" ? 10080 : 43200, reset: iso(json["resetsAt"]))]
            case .codex: return nil
            }
        }
        let valid = rows.filter { $0.current(now) }
        return valid.isEmpty ? nil : valid
    }

    private static func iso(_ value: Any?) -> Date? {
        guard let text = value as? String else { return nil }
        return (try? Date(text, strategy: .iso8601)) ??
            (try? Date(text, strategy: .iso8601.time(includingFractionalSeconds: true)))
    }

    private static func gravity(_ json: Object) -> [AgentWindow] {
        guard json["status"] as? String == "SUCCESS", let command = json["command"] as? Object,
              let data = command["data"] as? Object, let groups = data["groups"] as? [Object] else { return [] }
        var result = [AgentWindow]()
        for (index, group) in groups.enumerated() {
            let label = index == 0 ? nil : (group["name"] as? String ?? "Other models")
            let rows = (group["buckets"] as? [Object] ?? []).compactMap { item -> AgentWindow? in
                guard item["disabled"] as? Bool != true, let key = item["window"] as? String,
                      key == "5h" || key == "weekly" else { return nil }
                let reset = iso(item["reset_time"])
                let fraction = number(item["remaining_fraction"])
                guard fraction != nil || (absent(item["remaining_fraction"]) && reset != nil) else { return nil }
                return AgentWindow(name: key == "5h" ? key : "Weekly", percent: percent((1 - (fraction ?? 0)) * 100),
                                   minutes: key == "5h" ? 300 : 10080, reset: reset, group: label)
            }
            if index == 0 || rows.contains(where: { $0.percent > 0 }) {
                result += rows.sorted { $0.minutes < $1.minutes }
            }
        }
        return result
    }

    static func response(_ line: Data, id: Int) -> Object? {
        guard let json = object(line), number(json["id"]) == Double(id),
              json["result"] != nil || json["error"] != nil else { return nil }
        return json
    }

    private static func codex(_ data: Data) -> [AgentWindow] {
        for line in data.split(separator: 10) {
            guard let json = response(line, id: 2) else { continue }
            guard absent(json["error"]), let result = json["result"] as? Object else { return [] }
            let groups = result["rateLimitsByLimitId"] as? [String: Object] ?? [:]
            func windows(_ limits: Object?, model: String? = nil) -> [AgentWindow] {
                ["primary", "secondary"].compactMap { key in
                    guard let item = limits?[key] as? Object, let used = number(item["usedPercent"]),
                          let duration = number(item["windowDurationMins"]),
                          let minutes = Int(exactly: duration), minutes > 0 else { return nil }
                    let name = minutes == 10080 ? "Weekly" : minutes % 60 == 0 ? "\(minutes / 60)h" : "\(minutes)m"
                    let reset = number(item["resetsAt"]).flatMap {
                        $0 <= Date.distantFuture.timeIntervalSince1970 ? Date(timeIntervalSince1970: $0) : nil
                    }
                    return AgentWindow(name: model ?? name, percent: percent(used), minutes: minutes,
                                       reset: reset, model: model != nil)
                }
            }
            var rows = windows(result["rateLimits"] as? Object ?? groups["codex"])
            for key in groups.keys.sorted() where key != "codex" {
                rows += windows(groups[key], model: groups[key]?["limitName"] as? String ?? key)
            }
            return rows
        }
        return []
    }

    private static func claude(_ text: String, _ now: Date) -> [AgentWindow] {
        text.split(whereSeparator: \.isNewline).compactMap { line in
            guard let match = line.wholeMatch(of: /Current (session|week)(?: \(([^)]+)\))?: (-?\d+(?:\.\d+)?)% used(?: · (?!resets )[^·]+)?(?: · resets (.+?) \(([^)]+)\))?/),
                  let used = Double(match.3), used.isFinite else { return nil }
            let session = match.1 == "session"
            let model = match.2.map(String.init).flatMap { $0 == "all models" ? nil : $0 }
            var reset: Date?
            if let date = match.4, let zone = match.5, let tz = TimeZone(identifier: String(zone)) {
                let formatter = DateFormatter()
                formatter.locale = Locale(identifier: "en_US_POSIX")
                formatter.timeZone = tz
                let hasYear = date.contains(",")
                formatter.dateFormat = "MMM d, yyyy 'at' " + (date.contains(":") ? "h:mma" : "ha")
                var calendar = Calendar(identifier: .gregorian)
                calendar.timeZone = tz
                let year = calendar.component(.year, from: now)
                for y in year...(year + 4) {
                    let value = hasYear ? String(date) : date.replacingOccurrences(of: " at ", with: ", \(y) at ")
                    if let candidate = formatter.date(from: value), hasYear || candidate > now {
                        reset = candidate
                        break
                    }
                }
            }
            return AgentWindow(name: model ?? (session ? "5h" : "Weekly"), percent: percent(used),
                               minutes: session ? 300 : 10080, reset: reset, model: model != nil)
        }
    }
}
