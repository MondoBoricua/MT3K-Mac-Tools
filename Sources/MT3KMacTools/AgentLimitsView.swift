import SwiftUI

private extension Color {
    init(agent hex: Int) {
        self.init(.sRGB, red: Double(hex >> 16) / 255, green: Double(hex >> 8 & 255) / 255,
                  blue: Double(hex & 255) / 255)
    }
    static let ink = Color(agent: 0xededef)
    static let muted = Color(agent: 0x8e8e97)
    static let linkBlue = Color(agent: 0x7aa2f7)
}

private extension AgentWarning {
    var color: Color {
        switch self {
        case .normal: .linkBlue
        case .amber: Color(agent: 0xe6b450)
        case .red: Color(agent: 0xf07167)
        }
    }
}

@MainActor
private enum AgentArtwork {
    static let robot = load("MenuBarAgents", size: 18, template: true)
    static let logos = Dictionary(uniqueKeysWithValues: AgentKind.allCases.map {
        ($0, load("AgentLogo-" + $0.rawValue, size: 16, template: $0 == .cursor || $0 == .grok))
    })

    static func load(_ name: String, size: CGFloat, template: Bool) -> NSImage {
        let image = NSImage(size: NSSize(width: size, height: size))
        for scale in ["", "@2x", "@3x"] {
            if let url = Bundle.main.url(forResource: name + scale, withExtension: "png"),
               let data = try? Data(contentsOf: url), let rep = NSBitmapImageRep(data: data) {
                rep.size = image.size
                image.addRepresentation(rep)
            }
        }
        image.isTemplate = template
        return image
    }

    static func icon(_ warning: AgentWarning, dark: Bool) -> NSImage {
        guard warning != .normal else { return robot }
        let dot = NSColor(warning.color)
        return NSImage(size: robot.size, flipped: false) { rect in
            robot.draw(in: rect)
            (dark ? NSColor.white : NSColor.black).setFill()
            rect.fill(using: .sourceIn)
            let circle = NSBezierPath(ovalIn: NSRect(x: 11, y: 11, width: 6, height: 6))
            if let context = NSGraphicsContext.current?.cgContext {
                context.saveGState()
                context.setBlendMode(.clear)
                context.fillEllipse(in: circle.bounds.insetBy(dx: -1, dy: -1))
                context.restoreGState()
            }
            dot.setFill()
            circle.fill()
            return true
        }
    }
}

struct AgentLimitsLabel: View {
    @ObservedObject var state: AgentLimitsState
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let worst = state.worst
        let label = worst.map { "Usage limits. \($0.0.name): \($0.1.name) \($0.1.percent)%" } ?? "Usage limits"
        Image(nsImage: AgentArtwork.icon(worst?.1.badge ?? .normal, dark: scheme == .dark))
            .renderingMode(worst == nil ? .template : .original)
            .accessibilityLabel(label)
    }
}

struct AgentLimitsPanel: View {
    @ObservedObject var state: AgentLimitsState
    @State private var height: CGFloat = 360
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openSettings) private var settings

    private var content: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 10) {
                Text("Usage limits").font(.system(size: 13, weight: .semibold))
                Spacer()
                Text(state.status).foregroundStyle(Color.muted)
                Button { state.refresh(.manual) } label: {
                    Group {
                        if state.busy && !reduceMotion {
                            TimelineView(.animation) { context in
                                let phase = context.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 1)
                                Image(systemName: "arrow.clockwise").rotationEffect(.degrees(360 * phase))
                            }
                        } else {
                            Image(systemName: "arrow.clockwise")
                        }
                    }
                    .frame(width: 22, height: 22)
                }
                .keyboardShortcut("r", modifiers: [])
                .accessibilityLabel("Refresh")
                .foregroundStyle(Color.muted)
            }
            .padding(.bottom, 10)
            ForEach(state.accounts) { account in
                let rows = state.windows(account)
                divider
                HStack(spacing: 8) {
                    if let logo = AgentArtwork.logos[account.kind] {
                        Image(nsImage: logo).accessibilityHidden(true)
                    }
                    Text(account.name).font(.system(size: 13, weight: .medium)).lineLimit(1)
                    Spacer()
                    if state.notUpdated(account) {
                        Text("Not updated").foregroundStyle(Color.muted)
                    }
                }
                .frame(height: 16)
                .padding(.top, 10).padding(.bottom, 7)
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(rows.indices, id: \.self) { i in
                        if let group = rows[i].group, i == 0 || rows[i - 1].group != group {
                            Text(group).foregroundStyle(Color.muted).padding(.vertical, 4)
                        }
                        AgentLimitsRow(row: rows[i], now: state.now)
                    }
                }
                .padding(.bottom, 11)
            }
            divider
            if !state.missing.isEmpty || state.accounts.isEmpty {
                Text(state.missing.isEmpty ? "No limits reported" : "No limits reported: " + state.missing.joined(separator: ", "))
                    .foregroundStyle(Color.muted).padding(.top, 10)
            }
            Button("Add accounts in Settings") {
                NSApp.activate(ignoringOtherApps: true)
                settings()
            }
            .foregroundStyle(Color.linkBlue).padding(.top, 12)
        }
        .padding(.vertical, 13).padding(.horizontal, 15)
        .frame(width: 360)
        .fixedSize(horizontal: false, vertical: true)
    }

    private var divider: some View { Color(agent: 0x232327).frame(height: 1) }

    var body: some View {
        let maximum = max(100, min(700, (NSScreen.main?.visibleFrame.height ?? 760) - 60))
        ScrollView {
            content.onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height = $0 }
        }
        .scrollBounceBehavior(.basedOnSize)
        .frame(width: 360, height: min(height, maximum))
        .background(Color(agent: 0x1d1d1f), in: RoundedRectangle(cornerRadius: 12))
        .overlay { RoundedRectangle(cornerRadius: 12).strokeBorder(Color(agent: 0x232327), lineWidth: 1) }
        .foregroundStyle(Color.ink)
        .font(.system(size: 12))
        .buttonStyle(.plain)
        .onAppear { state.setOpen(true) }
        .onDisappear { state.setOpen(false) }
        .onExitCommand { dismiss() }
    }
}

private struct AgentLimitsRow: View {
    let row: AgentWindow
    let now: Date

    var body: some View {
        HStack(spacing: 10) {
            Text(row.name).frame(width: 52, alignment: .leading)
            GeometryReader { geometry in
                let width = geometry.size.width
                Color(agent: 0x323234)
                    .frame(height: 6)
                    .overlay(alignment: .leading) {
                        let fill = width * CGFloat(row.percent) / 100
                        RoundedRectangle(cornerRadius: fill < 6 ? 0 : 3)
                            .fill(row.warning.color)
                            .frame(width: fill, height: 6)
                    }
                    .clipShape(Capsule())
                    .overlay(alignment: .leading) {
                        if let fraction = row.pace(now) {
                            Capsule().fill(Color.muted).frame(width: 2, height: 12)
                                .offset(x: (width - 2) * fraction)
                        }
                    }
            }
            .frame(height: 6)
            Text("\(row.percent)%").foregroundStyle(row.warning == .normal ? Color.ink : row.warning.color)
                .frame(width: 34, alignment: .trailing)
            Text(row.remaining(now)).frame(width: 52, alignment: .trailing)
        }
        .monospacedDigit().lineLimit(1).minimumScaleFactor(0.8)
        .foregroundStyle(Color.muted)
        .frame(minHeight: 21)
        .accessibilityElement(children: .combine)
    }
}
