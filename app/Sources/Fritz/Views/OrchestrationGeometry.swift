import SwiftUI

/// Pure placement for one run. Views only draw what this returns.
struct OrchestrationGeometry: Equatable {
    /// The user's choice, saved across chats.
    enum Choice: String, CaseIterable { case flow, lanes }
    enum Arrangement: Equatable { case collapsed, flow, compactFlow, list, lanes }

    static let headerHeight: CGFloat = 44
    static let minimumTaskWidth: CGFloat = 132
    static let columnGap: CGFloat = 24
    static let laneLabelWidth: CGFloat = 104
    private static let inset: CGFloat = 14

    let arrangement: Arrangement
    /// One frame per step, in step order.
    let frames: [CGRect]
    let height: CGFloat

    init(steps: [ChatOrchestration.Step], choice: Choice, isExpanded: Bool, width: CGFloat, now: Date) {
        guard isExpanded else {
            arrangement = .collapsed
            frames = steps.indices.map { CGRect(x: 16 + CGFloat($0) * 13, y: 17.5, width: 9, height: 9) }
            height = Self.headerHeight
            return
        }
        if choice == .lanes {
            arrangement = .lanes
            (frames, height) = Self.lanes(steps, width: width, now: now)
        } else if let flow = Self.flow(steps, width: width, endWidth: 92, gap: Self.columnGap) {
            arrangement = .flow
            (frames, height) = flow
        } else if let flow = Self.flow(steps, width: width, endWidth: 34, gap: 22) {
            arrangement = .compactFlow
            (frames, height) = flow
        } else {
            arrangement = .list
            frames = steps.indices.map {
                CGRect(x: 34, y: Self.headerHeight + 4 + CGFloat($0) * 44, width: width - 34 - Self.inset, height: 38)
            }
            height = Self.headerHeight + CGFloat(steps.count) * 44 + 8
        }
    }

    /// Returns nil when task columns would be too narrow to read.
    private static func flow(_ steps: [ChatOrchestration.Step], width: CGFloat, endWidth: CGFloat,
                             gap: CGFloat) -> ([CGRect], CGFloat)? {
        let tasks = steps.filter { $0.kind == .task }
        let columns = (tasks.map(\.column).max() ?? 0) + 1
        let ends = steps.count - tasks.count
        let available = width - 2 * inset - CGFloat(ends) * endWidth - CGFloat(ends + columns - 1) * gap
        let taskWidth = min(190, available / CGFloat(columns))
        guard taskWidth >= minimumTaskWidth else { return nil }

        let taskHeight: CGFloat = 58, spacing: CGFloat = 12, endHeight: CGFloat = 54
        let rows = (0..<columns).map { column in tasks.count { $0.column == column } }
        let tallest = CGFloat(rows.max() ?? 1)
        let body = tallest * taskHeight + (tallest - 1) * spacing
        let middle = headerHeight + 4 + body / 2

        var frames: [CGRect] = []
        var placed = Array(repeating: 0, count: columns)
        var x = inset
        let firstTask = inset + CGFloat(ends - 1) * (endWidth + gap)
        for step in steps {
            switch step.kind {
            case .plan, .route:
                frames.append(CGRect(x: x, y: middle - endHeight / 2, width: endWidth, height: endHeight))
                x += endWidth + gap
            case .task:
                let count = CGFloat(rows[step.column])
                let top = middle - (count * taskHeight + (count - 1) * spacing) / 2
                frames.append(CGRect(x: firstTask + CGFloat(step.column) * (taskWidth + gap),
                                     y: top + CGFloat(placed[step.column]) * (taskHeight + spacing),
                                     width: taskWidth, height: taskHeight))
                placed[step.column] += 1
            case .answer:
                frames.append(CGRect(x: firstTask + CGFloat(columns) * (taskWidth + gap), y: middle - endHeight / 2,
                                     width: endWidth, height: endHeight))
            }
        }
        return (frames, headerHeight + body + 20)
    }

    private static func lanes(_ steps: [ChatOrchestration.Step], width: CGFloat, now: Date) -> ([CGRect], CGFloat) {
        let origin = steps.compactMap(\.start).min() ?? now
        let last = steps.compactMap(\.end).max() ?? now
        let end = steps.contains { !$0.isSettled } ? max(now, last) : last
        // A short floor keeps the first seconds from filling the whole axis.
        let span = max(6, end.timeIntervalSince(origin))
        let left = inset + laneLabelWidth + 6, right = width - 58
        let scale = (right - left) / span
        let frames = steps.enumerated().map { index, step in
            let start = step.start ?? (step.kind == .plan ? origin : end)
            let length = (step.duration(at: end) ?? 0) * scale
            let x = min(left + start.timeIntervalSince(origin) * scale, right - 8)
            return CGRect(x: x, y: headerHeight + 6 + CGFloat(index) * 28, width: max(8, min(length, right - x)), height: 20)
        }
        return (frames, headerHeight + CGFloat(steps.count) * 28 + 14)
    }
}
