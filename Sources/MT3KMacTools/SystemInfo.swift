import Foundation
import Darwin

/// El menú antiguo consume Double. El valor negativo se reserva para ese adaptador.
@dynamicMemberLookup
struct MetricReading<Value: Sendable>: Sendable {
    let value: Value?
    let reason: String?

    init(_ value: Value?, _ failure: String) {
        self.value = value
        self.reason = value == nil ? failure : nil
    }

    subscript(dynamicMember key: KeyPath<Value, Double>) -> Double {
        value?[keyPath: key] ?? -1
    }
}

enum SystemInfo {
    static var physicalMemoryGB: Double {
        Double(ProcessInfo.processInfo.physicalMemory) / 1_073_741_824
    }

    // Computed on every read: the kernel adjusts kern.boottime when the wall clock steps
    // (NTP, deep sleep), so a cached value would drift from the uptime macOS reports.
    static var bootTime: Date? {
        var value = timeval()
        var size = MemoryLayout<timeval>.size
        guard sysctlbyname("kern.boottime", &value, &size, nil, 0) == 0 else { return nil }
        return Date(timeIntervalSince1970: Double(value.tv_sec) + Double(value.tv_usec) / 1_000_000)
    }

    static var swapUsage: (usedGB: Double, totalGB: Double)? {
        var value = xsw_usage()
        var size = MemoryLayout<xsw_usage>.size
        guard sysctlbyname("vm.swapusage", &value, &size, nil, 0) == 0 else { return nil }
        return (Double(value.xsu_used) / 1_073_741_824, Double(value.xsu_total) / 1_073_741_824)
    }

    static var loadAverages: (l1: Double, l5: Double, l15: Double)? {
        var values = [Double](repeating: 0, count: 3)
        guard getloadavg(&values, 3) == 3 else { return nil }
        return (values[0], values[1], values[2])
    }

    static var thermalLevel: (state: Int, label: String) {
        thermalReading.value ?? (-1, "Sin lectura")
    }

    static var thermalReading: MetricReading<(state: Int, label: String)> {
        MetricReading(thermalValue, "Estado térmico desconocido")
    }

    private static var thermalValue: (state: Int, label: String)? {
        switch ProcessInfo.processInfo.thermalState {
        case .nominal: return (0, "Nominal")
        case .fair: return (1, "Fair")
        case .serious: return (2, "Serious")
        case .critical: return (3, "Critical")
        @unknown default: return nil
        }
    }

    static var memoryPressure: (label: String, color: String) {
        switch pressureReading.value {
        case 1: return ("Normal", "green")
        case 2: return ("Warning", "orange")
        case 4: return ("Critical", "red")
        default: return ("Sin lectura", "gray")
        }
    }

    static var pressureReading: MetricReading<Int> {
        var value: Int32 = 0
        var size = MemoryLayout<Int32>.size
        guard sysctlbyname("kern.memorystatus_vm_pressure_level", &value, &size, nil, 0) == 0 else {
            return MetricReading(nil, "No se pudo leer la presión de memoria")
        }
        return MetricReading([1, 2, 4].contains(value) ? Int(value) : nil, "Nivel de presión desconocido")
    }
}
