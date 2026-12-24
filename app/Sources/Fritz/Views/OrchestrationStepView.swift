import SwiftUI

/// One step in any arrangement. The same view becomes a node, row, bar or dot,
/// so SwiftUI can animate between them.
struct OrchestrationStepView: View {
    let step: ChatOrchestration.Step
    let arrangement: OrchestrationGeometry.Arrangement
    let now: Date
    let isSelected: Bool
    let animates: Bool

    private var isMuted: Bool { step.isPending }
    private var isDot: Bool { arrangement == .collapsed }

    private var radius: CGFloat {
        switch arrangement {
        case .collapsed: 4.5
        case .lanes: 6
        case .list: 10
        case .flow, .compactFlow: 13
        }
    }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        shape.fill(fill)
            .background { if !isDot { shape.fill(ChatVisualStyle.pageBackground) } }
            .overlay { shape.strokeBorder(.primary.opacity(isMuted ? (isDot ? 0.45 : 0.18) : 0), lineWidth: isDot ? 1.5 : 1) }
            .overlay { if step.status == .running, !isDot { RunningOutline(radius: radius, animates: animates) } }
            .overlay { if isSelected { shape.strokeBorder(.tint, lineWidth: 2) } }
            .overlay { content.transition(.opacity) }
            .contentShape(shape)
            // Text moves with its card when the arrangement changes.
            .geometryGroup()
    }

    private var fill: AnyShapeStyle {
        if step.status == .running { return AnyShapeStyle(.tint.opacity(isDot || arrangement == .lanes ? 0.9 : 0.16)) }
        if isMuted { return AnyShapeStyle(.clear) }
        if isDot { return step.status.needsAttention ? AnyShapeStyle(.orange) : AnyShapeStyle(.primary.opacity(0.55)) }
        if arrangement == .lanes {
            return step.status.needsAttention ? AnyShapeStyle(.orange.opacity(0.7)) : AnyShapeStyle(.primary.opacity(0.2))
        }
        return AnyShapeStyle(.primary.opacity(0.08))
    }

    @ViewBuilder private var content: some View {
        switch arrangement {
        case .collapsed: EmptyView()
        case .flow: node
        case .compactFlow: if step.kind == .task { node } else { symbol }
        case .list: row
        case .lanes: readMarks
        }
    }

    private var symbol: some View { OrchestrationSymbol(status: step.status, animates: animates) }

    private var title: some View {
        Text(verbatim: step.title)
            .fontWeight(.medium)
            .foregroundStyle(isMuted ? .secondary : .primary)
            .truncationMode(.middle)
    }

    @ViewBuilder private var model: some View {
        if let source = step.source { Image(systemName: Self.sourceSymbol(source)).imageScale(.small) }
        if let model = step.shortModel { Text(verbatim: model) }
    }

    /// States the user must notice, so the label replaces the time.
    private var isReported: Bool {
        step.status.needsAttention || step.status == .stopped || step.status == .interrupted
    }

    @ViewBuilder private var timing: some View {
        if let duration = step.duration(at: now), !isReported {
            Text(Self.short(duration)).monospacedDigit().contentTransition(.numericText())
        } else {
            Text(step.status.label)
        }
    }

    private var node: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 5) {
                symbol
                title
                Spacer(minLength: 0)
                readDots
            }
            HStack(spacing: 4) {
                if isReported {
                    Text(step.status.label).truncationMode(.tail)
                    Spacer(minLength: 0)
                } else {
                    model
                    Spacer(minLength: 0)
                    if step.kind == .task { timing.fixedSize() }
                }
            }
            .font(.caption)
            .foregroundStyle(.secondary)
        }
        .lineLimit(1)
        .font(.callout)
        .padding(.horizontal, 10)
    }

    private var row: some View {
        HStack(spacing: 6) {
            symbol
            title.layoutPriority(1)
            Spacer(minLength: 4)
            readDots
            if !isReported { HStack(spacing: 4) { model }.font(.caption).foregroundStyle(.secondary) }
            timing.font(.caption).foregroundStyle(.secondary).fixedSize().frame(minWidth: 40, alignment: .trailing)
        }
        .lineLimit(1)
        .font(.callout)
        .padding(.horizontal, 10)
    }

    @ViewBuilder private var readDots: some View {
        if !step.reads.isEmpty {
            HStack(spacing: 3) {
                ForEach(step.reads) { read in
                    Circle()
                        .fill(read.status == .running ? AnyShapeStyle(.tint) : read.status == .failed
                            ? AnyShapeStyle(.orange) : AnyShapeStyle(.secondary))
                        .frame(width: 5, height: 5)
                        .transition(.scale.combined(with: .opacity))
                }
            }
        }
    }

    private var readMarks: some View {
        GeometryReader { proxy in
            if let start = step.start, let total = step.duration(at: now), total > 0 {
                ForEach(step.reads) { read in
                    if let began = read.start {
                        let length = max(0, (read.end ?? now).timeIntervalSince(began))
                        RoundedRectangle(cornerRadius: 2)
                            .fill(.primary.opacity(0.35))
                            .frame(width: max(2, proxy.size.width * length / total), height: 8)
                            .offset(x: proxy.size.width * began.timeIntervalSince(start) / total, y: 6)
                    }
                }
            }
        }
        .clipShape(.rect(cornerRadius: radius))
    }

    static func short(_ duration: TimeInterval) -> String {
        if duration < 10 { return String(format: "%.1fs", duration) }
        let seconds = Int(duration.rounded())
        return seconds < 60 ? "\(seconds)s" : "\(seconds / 60)m \(seconds % 60)s"
    }

    static func sourceSymbol(_ source: String) -> String {
        switch source {
        case "calendar": "calendar"
        case "reminders": "checklist"
        case "mail": "envelope"
        case "history": "clock.arrow.circlepath"
        case "web": "globe"
        case "folder": "folder"
        default: "sparkle"
        }
    }
}

struct OrchestrationSymbol: View {
    let status: ChatOrchestration.Status
    let animates: Bool

    var body: some View {
        Image(systemName: status.symbol)
            .contentTransition(animates ? .symbolEffect(.replace) : .opacity)
            .symbolEffect(.rotate, options: .repeat(.continuous), isActive: status == .running && animates)
            .foregroundStyle(color)
            .font(.system(size: 11, weight: .semibold))
            .frame(width: 15)
    }

    private var color: AnyShapeStyle {
        if status == .running { return AnyShapeStyle(.tint) }
        return status.needsAttention ? AnyShapeStyle(.orange) : AnyShapeStyle(.secondary)
    }
}

private struct RunningOutline: View {
    let radius: CGFloat
    let animates: Bool

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        if !animates {
            shape.strokeBorder(.tint, lineWidth: 1.5)
        } else {
            TimelineView(.animation(minimumInterval: 1 / 30)) { timeline in
                let turn = timeline.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 2.4) / 2.4
                shape.strokeBorder(.tint.opacity(0.35), lineWidth: 1.5)
                shape.strokeBorder(.tint, lineWidth: 1.5)
                    .mask {
                        AngularGradient(colors: [.clear, .clear, .black, .clear], center: .center, angle: .degrees(turn * 360))
                    }
            }
        }
    }
}
