import Foundation

struct DiagnosisHeadline: Sendable {
    let text: String
    let level: DiagnosisFinding.Level
    let check: String
    var excluded: String?
}

extension DiagnosisRules {
    private var exclusions: String? {
        guard !sampleOnly, findings.allSatisfy({ $0.level == .info }),
              !findings.contains(where: { $0.kind == .insufficient || $0.kind == .appIdle }) else { return nil }
        let cpu = window.target.mode == .app ? "CPU alta sostenida de la app" : "carga alta sostenida de CPU"
        return "En \(window.valid.count) intervalos válidos no detecté \(cpu), calor sostenido ni coincidencias repetidas de presión y salidas de swap."
    }

    var conclusion: String? {
        exclusions.map { "No pude aislar la causa. " + $0 }
    }

    var headline: DiagnosisHeadline {
        if sampleOnly && findings.isEmpty {
            return DiagnosisHeadline(text: "El hilo principal estuvo ocupado menos del 30 % del tiempo.",
                level: .info, check: "Repite la muestra mientras reproduces la pausa.")
        }
        if let exclusions, findings.first?.kind != .load {
            return DiagnosisHeadline(text: "No pude aislar la causa.", level: .info,
                check: findings.first?.check ?? "Repite la medición y pulsa «Lo noté ahora» durante la pausa.",
                excluded: exclusions)
        }
        guard let first = findings.first else {
            return DiagnosisHeadline(text: "Faltan lecturas.", level: .info, check: "Repite la medición.")
        }
        let name = first.processName
        let text: String
        switch first.kind {
        case .load:
            let ratio = String(format: "%.1f", window.loadRatio ?? 0)
            if window.hasHighCPU {
                let leaders = leadingPrograms.prefix(2).map(\.label).joined(separator: ", ")
                let detail = leaders.isEmpty ? "" : " Mayor CPU entre los programas observados · \(leaders)."
                text = "Tu Mac está saturada. La carga media es \(ratio) veces el número de núcleos." + detail
            } else {
                text = "Carga alta con CPU media de \(window.cpuAverage). Puede haber tareas esperando al disco "
                    + "u otros recursos, o la carga puede reflejar trabajo ya terminado."
            }
        case .busy, .tight:
            let both = findings.contains { $0.kind == .busy } && findings.contains { $0.kind == .tight }
            let state = both ? "Tu Mac está muy ocupada y con la memoria justa" :
                (first.kind == .busy ? "Tu Mac está muy ocupada" : "La memoria está justa")
            let resource = first.kind == .busy ? "CPU entre los programas observados" : "memoria residente"
            text = state + (name.map { ", con \($0) a la cabeza en uso de \(resource)." } ?? ".")
        case .process:
            text = "\(name ?? "Un proceso") mantiene ocupado un núcleo."
        case .sample:
            text = first.title + (deep?.leading.map { ", sobre todo en \($0.rawValue)." } ?? ".")
        default:
            text = first.title + "."
        }
        return DiagnosisHeadline(text: text, level: first.level, check: first.check, excluded: exclusions)
    }
}

extension DiagnosisSample {
    var busyPercent: Double { total > 0 ? 100 * Double(busy) / Double(total) : 0 }

    var ordered: [(key: Category, value: Int)] {
        weights.sorted {
            $0.value == $1.value ? $0.key.rawValue < $1.key.rawValue : $0.value > $1.value
        }
    }

    var leading: Category? { ordered.first?.key }

    var recommendation: String {
        switch leading {
        case .input, .analysis:
            "Apaga «Correct spelling automatically» y «Show inline predictive text» en System Settings > Keyboard > Text Input > Edit…, reabre la app y repite. Después restaura los ajustes."
        case .drawing, .layout:
            "Activa «Reduce motion» o «Reduce transparency» en Accessibility > Display y repite. Después restaura los ajustes."
        case .network:
            "Mide en modo Internet."
        case .disk:
            "Revisa el espacio libre y repite."
        case .web:
            "Cierra pestañas o contenido pesado y repite."
        case .own, nil:
            "Actualiza la app. Si sigue, reporta al desarrollador con el resumen exportado."
        }
    }
}
