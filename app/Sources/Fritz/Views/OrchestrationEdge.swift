import SwiftUI

/// A connection between two steps. Its endpoints animate with the step frames.
struct OrchestrationEdge: Shape {
    enum Route: Equatable {
        /// Left to right between columns.
        case flow
        /// Through the left margin of the vertical list.
        case margin
        /// Down from the end of one bar to the start of another.
        case elbow
    }

    var from: CGPoint
    var to: CGPoint
    let route: Route

    init(from source: CGRect, to target: CGRect, route: Route) {
        self.route = route
        switch route {
        case .flow:
            from = CGPoint(x: source.maxX, y: source.midY)
            to = CGPoint(x: target.minX, y: target.midY)
        case .margin:
            from = CGPoint(x: source.minX, y: source.midY)
            to = CGPoint(x: target.minX, y: target.midY)
        case .elbow:
            from = CGPoint(x: source.maxX, y: source.midY)
            to = CGPoint(x: target.minX + 4, y: target.midY < source.midY ? target.maxY : target.minY)
        }
    }

    var animatableData: AnimatablePair<CGPoint.AnimatableData, CGPoint.AnimatableData> {
        get { .init(from.animatableData, to.animatableData) }
        set {
            from.animatableData = newValue.first
            to.animatableData = newValue.second
        }
    }

    func path(in _: CGRect) -> Path {
        Path { path in
            path.move(to: from)
            switch route {
            case .flow:
                // Pass below or above skipped columns, then turn in the last gap.
                let turn = max(from.x, to.x - OrchestrationGeometry.columnGap)
                let middle = (turn + to.x) / 2
                path.addLine(to: CGPoint(x: turn, y: from.y))
                path.addCurve(to: to, control1: CGPoint(x: middle, y: from.y), control2: CGPoint(x: middle, y: to.y))
            case .margin:
                let bend = 9 + min(20, abs(to.y - from.y) / 10)
                path.addCurve(to: to, control1: CGPoint(x: from.x - bend, y: from.y),
                              control2: CGPoint(x: to.x - bend, y: to.y))
            case .elbow:
                path.addLine(to: CGPoint(x: to.x, y: from.y))
                path.addLine(to: to)
            }
        }
    }
}

struct OrchestrationEdgeView: View {
    let edge: OrchestrationEdge
    let source: ChatOrchestration.Status
    let target: ChatOrchestration.Status
    let animates: Bool

    private var isLive: Bool { target == .running && edge.route != .elbow }

    var body: some View {
        let isSolid = isLive || edge.route == .elbow || (source == .completed && target != .queued && target != .notStarted)
        edge.stroke(isLive ? AnyShapeStyle(.tint.opacity(0.7)) : AnyShapeStyle(.primary.opacity(0.25)),
                    style: StrokeStyle(lineWidth: isLive ? 1.75 : 1.25, dash: isSolid ? [] : [3, 4]))
        if isLive, animates {
            OrchestrationEdgePulse(edge: edge)
        }
    }
}

/// Follows the edge while its endpoints animate.
private struct OrchestrationEdgePulse: View, Animatable {
    var edge: OrchestrationEdge

    nonisolated var animatableData: OrchestrationEdge.AnimatableData {
        get { edge.animatableData }
        set { edge.animatableData = newValue }
    }

    var body: some View {
        OrchestrationMotion(style: .pulse, lineWidth: 3) { edge.path(in: $0) }
    }
}
