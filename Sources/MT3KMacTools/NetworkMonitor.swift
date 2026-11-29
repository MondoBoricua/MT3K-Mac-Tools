// Red — contadores de interfaz nativos (sysctl), cálculo de velocidad y monitor para el menu bar.
import AppKit
import Darwin
import Foundation

/// Bytes acumulados por una interfaz desde el arranque.
struct NetworkInterfaceCounters: Equatable, Sendable {
    let name: String
    let received: UInt64
    let sent: UInt64
}

struct NetworkRate: Equatable, Sendable {
    var downBytesPerSec: Double = 0
    var upBytesPerSec: Double = 0
}

enum NetworkCounters {
    /// Sólo interfaces físicas (Wi-Fi, Ethernet, Thunderbolt). Los túneles (utun, WireGuard) y
    /// los puentes repiten el tráfico que ya pasó por la física, y contarlos lo duplicaría.
    static func isCounted(name: String, isLoopback: Bool) -> Bool {
        guard !isLoopback, name.hasPrefix("en") else { return false }
        return name.dropFirst(2).allSatisfy(\.isNumber) && name.count > 2
    }

    /// macOS entrega estos contadores truncados a 32 bits a los procesos sin entitlement de
    /// red (medido: `netstat -ib` da 80 GB donde sysctl da el mismo valor módulo 2^32), así que
    /// dan la vuelta cada 4 GB.
    static let counterWrap: UInt64 = 1 << 32

    /// Bytes entre dos lecturas del mismo contador. Un retroceso pequeño tras pasar por el
    /// tope es una vuelta del contador; cualquier otro retroceso (interfaz reiniciada) es cero.
    static func delta(previous: UInt64, current: UInt64) -> UInt64 {
        if current >= previous { return current - previous }
        guard previous < counterWrap else { return 0 }
        let wrapped = current + counterWrap - previous
        return wrapped < counterWrap / 2 ? wrapped : 0
    }

    static func rate(
        previous: [NetworkInterfaceCounters],
        current: [NetworkInterfaceCounters],
        elapsed: TimeInterval
    ) -> NetworkRate {
        guard elapsed > 0 else { return NetworkRate() }
        let before = Dictionary(previous.map { ($0.name, $0) }, uniquingKeysWith: { first, _ in first })
        let moved = current.reduce(into: (down: UInt64(0), up: UInt64(0))) { total, item in
            guard let old = before[item.name] else { return }
            total.down += delta(previous: old.received, current: item.received)
            total.up += delta(previous: old.sent, current: item.sent)
        }
        return NetworkRate(downBytesPerSec: Double(moved.down) / elapsed, upBytesPerSec: Double(moved.up) / elapsed)
    }

    /// Lee los contadores de todas las interfaces contables.
    static func read() -> [NetworkInterfaceCounters] {
        var mib: [Int32] = [CTL_NET, PF_ROUTE, 0, 0, NET_RT_IFLIST2, 0]
        var length = 0
        guard sysctl(&mib, UInt32(mib.count), nil, &length, nil, 0) == 0, length > 0 else { return [] }
        var buffer = [UInt8](repeating: 0, count: length)
        guard sysctl(&mib, UInt32(mib.count), &buffer, &length, nil, 0) == 0 else { return [] }

        var result: [NetworkInterfaceCounters] = []
        buffer.withUnsafeBytes { raw in
            var offset = 0
            while offset + MemoryLayout<if_msghdr>.size <= length {
                let header = raw.loadUnaligned(fromByteOffset: offset, as: if_msghdr.self)
                let messageLength = Int(header.ifm_msglen)
                guard messageLength > 0 else { break }
                defer { offset += messageLength }
                guard Int32(header.ifm_type) == RTM_IFINFO2,
                      offset + MemoryLayout<if_msghdr2>.size <= length else { continue }
                let info = raw.loadUnaligned(fromByteOffset: offset, as: if_msghdr2.self)
                var nameBuffer = [CChar](repeating: 0, count: Int(IF_NAMESIZE))
                guard if_indextoname(UInt32(info.ifm_index), &nameBuffer) != nil else { continue }
                let name = string(fromCChars: nameBuffer)
                let isLoopback = info.ifm_flags & IFF_LOOPBACK != 0
                guard isCounted(name: name, isLoopback: isLoopback) else { continue }
                result.append(NetworkInterfaceCounters(
                    name: name, received: info.ifm_data.ifi_ibytes, sent: info.ifm_data.ifi_obytes))
            }
        }
        return result
    }

    private static func string(fromCChars buffer: [CChar]) -> String {
        String(decoding: buffer.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)
    }

    /// IPv4 local de la primera interfaz física con dirección.
    static func localIPv4() -> String? {
        var pointer: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&pointer) == 0, let first = pointer else { return nil }
        defer { freeifaddrs(pointer) }
        for item in sequence(first: first, next: { $0.pointee.ifa_next }) {
            let interface = item.pointee
            guard let address = interface.ifa_addr, address.pointee.sa_family == UInt8(AF_INET) else { continue }
            let name = String(cString: interface.ifa_name)
            guard isCounted(name: name, isLoopback: interface.ifa_flags & UInt32(IFF_LOOPBACK) != 0) else { continue }
            var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            guard getnameinfo(address, socklen_t(address.pointee.sa_len), &host, socklen_t(host.count),
                              nil, 0, NI_NUMERICHOST) == 0 else { continue }
            return string(fromCChars: host)
        }
        return nil
    }
}

enum NetworkFormat {
    /// Forma corta para el menu bar: "0K", "840K", "1.2M", "2.4G" (por segundo).
    static func compact(_ bytesPerSec: Double) -> String {
        let kilobytes = max(0, bytesPerSec) / 1024
        if kilobytes < 999.5 { return "\(Int(kilobytes.rounded()))K" }
        let megabytes = kilobytes / 1024
        if megabytes < 99.95 { return String(format: "%.1fM", megabytes) }
        if megabytes < 999.5 { return "\(Int(megabytes.rounded()))M" }
        return String(format: "%.1fG", megabytes / 1024)
    }

    /// Ancho fijo: el ícono no debe empujar a sus vecinos cada vez que cambia la cifra.
    static let menuBarImageSize = NSSize(width: 46, height: 22)

    /// Dos líneas alineadas a la derecha: subida arriba, bajada abajo.
    static func menuBarImage(up: Double, down: Double) -> NSImage {
        let font = NSFont.monospacedDigitSystemFont(ofSize: 9, weight: .regular)
        let lines = ["↑ \(compact(up))", "↓ \(compact(down))"]
        let image = NSImage(size: menuBarImageSize, flipped: false) { rect in
            let style = NSMutableParagraphStyle()
            style.alignment = .right
            let attributes: [NSAttributedString.Key: Any] = [
                .font: font, .foregroundColor: NSColor.labelColor, .paragraphStyle: style
            ]
            NSAttributedString(string: lines[0], attributes: attributes)
                .draw(with: NSRect(x: 0, y: 12, width: rect.width - 2, height: 10))
            NSAttributedString(string: lines[1], attributes: attributes)
                .draw(with: NSRect(x: 0, y: 2, width: rect.width - 2, height: 10))
            return true
        }
        image.isTemplate = false
        return image
    }

    static func rate(_ bytesPerSec: Double) -> String {
        "\(bytes(bytesPerSec))/s"
    }

    static func bytes(_ value: Double) -> String {
        let units = ["B", "KB", "MB", "GB", "TB"]
        var amount = max(0, value)
        var unit = 0
        while amount >= 1024, unit < units.count - 1 {
            amount /= 1024
            unit += 1
        }
        return unit == 0 ? "\(Int(amount)) B" : String(format: amount < 10 ? "%.2f %@" : "%.1f %@", amount, units[unit])
    }
}

/// Muestrea la red mientras el medidor está visible. Vive aparte de `MenuBarBridge` para que
/// sus publicaciones frecuentes no re-evalúen la ventana principal.
@MainActor
final class NetworkMonitor: ObservableObject {
    static let shared = NetworkMonitor()
    static let sampleInterval: TimeInterval = 2
    static let maxHistorySamples = 60

    @Published private(set) var rate = NetworkRate()
    @Published private(set) var peakDownBytesPerSec = 0.0
    @Published private(set) var peakUpBytesPerSec = 0.0
    @Published private(set) var sessionReceived: UInt64 = 0
    @Published private(set) var sessionSent: UInt64 = 0
    @Published private(set) var interfaceNames: [String] = []
    @Published private(set) var downHistory: [Double] = []
    @Published private(set) var localIP = "—"

    private var timer: Timer?
    private var previous: (counters: [NetworkInterfaceCounters], at: ContinuousClock.Instant)?

    func start() {
        guard timer == nil else { return }
        sample()
        timer = Timer.scheduledTimer(withTimeInterval: Self.sampleInterval, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.sample() }
        }
    }

    func stop() {
        timer?.invalidate()
        timer = nil
        previous = nil
        rate = NetworkRate()
    }

    func refreshLocalIP() {
        localIP = NetworkCounters.localIPv4() ?? "Sin red"
    }

    private func sample() {
        let current = NetworkCounters.read()
        let now = ContinuousClock.now
        interfaceNames = current.filter { $0.received > 0 || $0.sent > 0 }.map(\.name)
        defer { previous = (current, now) }
        guard let previous else { return }
        let elapsed = previous.at.duration(to: now)
        let seconds = Double(elapsed.components.seconds) + Double(elapsed.components.attoseconds) / 1e18
        let newRate = NetworkCounters.rate(previous: previous.counters, current: current, elapsed: seconds)
        rate = newRate
        peakDownBytesPerSec = max(peakDownBytesPerSec, newRate.downBytesPerSec)
        peakUpBytesPerSec = max(peakUpBytesPerSec, newRate.upBytesPerSec)
        sessionReceived &+= UInt64(newRate.downBytesPerSec * seconds)
        sessionSent &+= UInt64(newRate.upBytesPerSec * seconds)
        downHistory = Array((downHistory + [newRate.downBytesPerSec]).suffix(Self.maxHistorySamples))
    }
}
