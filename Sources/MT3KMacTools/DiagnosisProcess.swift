import Foundation
import Darwin

struct DiagnosisProcess: Sendable, Identifiable {
    struct ID: Hashable, Sendable {
        let pid: Int32
        let start: String
    }

    let id: ID
    let parent: Int32
    let seconds: Double
    let rss: Int
    let name: String
    let recentCPU: Double

    // LC_ALL=C fija las cinco columnas de lstart. No dividir el nombre de la app.
    static func parse(_ text: String) -> [Self] {
        text.split(whereSeparator: \.isNewline).compactMap { line in
            let p = line.split(maxSplits: 10, whereSeparator: \.isWhitespace)
            guard p.count == 11, let pid = Int32(p[0]), pid > 0, let parent = Int32(p[1]),
                  let seconds = cpuTime(p[7]), let rss = Int(p[8]), rss >= 0,
                  let recent = Double(p[9]), recent.isFinite else { return nil }
            let id = ID(pid: pid, start: p[2...6].joined(separator: " "))
            return Self(id: id, parent: parent, seconds: seconds, rss: rss,
                        name: (String(p[10]) as NSString).lastPathComponent, recentCPU: recent)
        }
    }

    static func cpuTime(_ value: Substring) -> Double? {
        let parts = value.split(separator: ":", omittingEmptySubsequences: false)
        guard (2...3).contains(parts.count) else { return nil }
        var time = 0.0
        for (index, field) in parts.enumerated() {
            guard let n = Double(field), n.isFinite, n >= 0,
                  index == 0 || n < 60 else { return nil }
            time = time * 60 + n
        }
        return time.isFinite ? time : nil
    }

    struct Usage: Sendable, Identifiable {
        let id: ID
        let name: String
        let cpu: Double
        let rss: Int
        var threads: Int?
    }

    static func usage(from previous: [Self], to current: [Self], elapsed: Double) -> [Usage] {
        guard elapsed > 0, elapsed.isFinite else { return [] }
        let times = Dictionary(previous.map { ($0.id, $0.seconds) }, uniquingKeysWith: max)
        return current.compactMap { row in
            guard let old = times[row.id], old <= row.seconds else { return nil }
            let percent = 100 * (row.seconds - old) / elapsed
            guard percent.isFinite else { return nil }
            return Usage(id: row.id, name: row.name, cpu: percent, rss: row.rss)
        }
    }

    static func family(_ rows: [Self], root: ID) -> Set<ID> {
        guard rows.contains(where: { $0.id == root }) else { return [] }
        let children = Dictionary(grouping: rows, by: \.parent)
        var found: Set<ID> = [root]
        var pending = [root]
        while let node = pending.popLast() {
            for child in children[node.pid] ?? [] where found.insert(child.id).inserted {
                pending.append(child.id)
            }
        }
        return found
    }

    static func threads(_ pid: Int32) -> Int? {
        var info = proc_taskinfo()
        let size = Int32(MemoryLayout.size(ofValue: info))
        guard proc_pidinfo(pid, PROC_PIDTASKINFO, 0, &info, size) == size else { return nil }
        return Int(info.pti_threadnum)
    }
}

struct DiagnosisSwap: Equatable, Sendable {
    let ins: UInt64
    let outs: UInt64

    static func parse(_ text: String) -> Self? {
        let lines = text.split(whereSeparator: \.isNewline)
        func count(_ prefix: String) -> UInt64? {
            guard let line = lines.first(where: { $0.hasPrefix(prefix) }) else { return nil }
            return UInt64(line.dropFirst(prefix.count).trimmingCharacters(in: CharacterSet(charactersIn: " \t.")))
        }
        guard let ins = count("Swapins:"), let outs = count("Swapouts:") else { return nil }
        return Self(ins: ins, outs: outs)
    }

    func delta(from first: Self) -> Self? {
        guard ins >= first.ins, outs >= first.outs else { return nil }
        return Self(ins: ins - first.ins, outs: outs - first.outs)
    }
}
