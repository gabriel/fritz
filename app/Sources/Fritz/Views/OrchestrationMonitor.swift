import Fritz
import FritzUI
import SwiftUI

/// A live or finished run. It has no store: callers supply steps and actions.
struct OrchestrationMonitor<ActivityDetails: View>: View {
    let steps: [ChatOrchestration.Step]
    let turn: ChatOrchestration.Turn
    var usage: ChatResponseUsageSummary?
    var timeline: [ChatOrchestration.Line] = []
    @Binding var isExpanded: Bool
    @ViewBuilder let activityDetails: (String) -> ActivityDetails

    /// Names take 14 + laneLabelWidth points. A state label needs about 72 more beside them.
    private static var leftLabelMinX: CGFloat { 190 }

    @AppStorage("orchestrationLayout") private var choice = OrchestrationGeometry.Choice.flow
    @State private var measuredWidth: CGFloat?
    @State private var isVisible = true
    @State private var pinned: String?
    @FocusState private var focused: String?
    @State private var arrowTarget: String?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var width: CGFloat { measuredWidth ?? ChatLayout.contentMaxWidth - 2 * ChatLayout.horizontalPadding }
    private var animates: Bool { isVisible && !reduceMotion }

    var body: some View {
        TimelineView(.animation(minimumInterval: 1, paused: !turn.isActive || !isVisible)) { clock in
            let now = turn.isActive ? clock.date : steps.compactMap(\.end).max() ?? clock.date
            card(OrchestrationGeometry(steps: steps, choice: choice, isExpanded: isExpanded, width: width, now: now), now: now)
        }
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { newWidth in
            // The first measurement is not a change the user made.
            var transaction = Transaction()
            transaction.disablesAnimations = measuredWidth == nil
            withTransaction(transaction) { measuredWidth = newWidth }
        }
        .onScrollVisibilityChange(threshold: 0.01) { isVisible = $0 }
        .onChange(of: turn.isActive) { _, isActive in
            if !isActive { AccessibilityNotification.Announcement(steps.headline).post() }
        }
        .onChange(of: steps.filter { $0.status == .failed }.map(\.title)) { old, new in
            let failed = new.filter { !old.contains($0) }
            guard turn.isActive, !failed.isEmpty else { return }
            AccessibilityNotification.Announcement("\(failed.formatted(.list(type: .and))) failed").post()
        }
    }

    private func card(_ geometry: OrchestrationGeometry, now: Date) -> some View {
        ZStack(alignment: .topLeading) {
            header(now: now)
            if isExpanded {
                edges(geometry).transition(.opacity)
                if geometry.arrangement == .lanes { laneLabels(geometry, now: now).transition(.opacity) }
            }
            OrchestrationLayout(geometry: geometry) {
                ForEach(steps) { step in stepView(step, arrangement: geometry.arrangement, now: now) }
            }
            .id(reduceMotion ? geometry.arrangement : .flow)
            .transition(.opacity)
        }
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .frame(height: geometry.height, alignment: .top)
        .background(Color.primary.opacity(0.035), in: .rect(cornerRadius: 18, style: .continuous))
        .overlay { RoundedRectangle(cornerRadius: 18, style: .continuous).strokeBorder(Color(nsColor: .separatorColor).opacity(0.72)) }
        .clipShape(.rect(cornerRadius: 18, style: .continuous))
        .animation(reduceMotion ? .easeInOut(duration: 0.2) : .spring(duration: 0.45, bounce: 0.18), value: geometry.arrangement)
        .animation(reduceMotion ? .easeInOut(duration: 0.2) : .snappy, value: steps.map(\.status))
        // Listed last so layout and status changes still animate when they coincide with the clock tick.
        // Only lanes move with the clock. A longer animation would redraw the window for the whole run.
        .animation(geometry.arrangement == .lanes && animates ? .easeOut(duration: 0.25) : nil, value: now)
        .onChange(of: geometry.arrangement) { pinned = nil }
        // SwiftUI sends focus set in code to the nearest default, which would otherwise be the composer.
        .defaultFocus($focused, arrowTarget)
        .contextMenu {
            if !timeline.isEmpty { Button("Copy Timeline", systemImage: "doc.on.doc", action: copyTimeline) }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Orchestration")
    }

    // MARK: Header

    private func header(now: Date) -> some View {
        HStack(spacing: 8) {
            HStack(spacing: 8) {
                if isExpanded {
                    Image(systemName: OrchestrationButton.systemImage).foregroundStyle(.secondary).accessibilityHidden(true)
                }
                Text(verbatim: steps.headline).fontWeight(.medium).lineLimit(1).contentTransition(.opacity)
            }
            .padding(.leading, isExpanded ? 0 : CGFloat(steps.count) * 13 + 8)
            Spacer(minLength: 4)
            Text(metrics(now: now))
                .font(.caption).monospacedDigit().foregroundStyle(.secondary)
                .contentTransition(.numericText()).lineLimit(1).fixedSize()
            if isExpanded {
                Picker("Layout", selection: $choice) {
                    Text("Flow").tag(OrchestrationGeometry.Choice.flow)
                    Text("Lanes").tag(OrchestrationGeometry.Choice.lanes)
                }
                .labelsHidden().pickerStyle(.segmented).controlSize(.small).fixedSize()
            }
            FritzIconButton(isExpanded ? "Collapse" : "Expand") { isExpanded.toggle() } icon: {
                Image(systemName: "chevron.down").rotationEffect(.degrees(isExpanded ? 0 : -90))
                    .transaction { if reduceMotion { $0.animation = nil } }
                    .frame(width: 12, height: 12)
            }
            .controlSize(.small)
        }
        .font(.callout)
        .padding(.leading, 16).padding(.trailing, 10)
        .frame(height: OrchestrationGeometry.headerHeight)
    }

    private func metrics(now: Date) -> String {
        // A finished reply without a saved time, such as after a crash, shows none rather than a false total.
        let elapsed = turn.elapsed ?? (turn.isActive ? steps.first?.start.map { max(0, now.timeIntervalSince($0)) } : nil)
        var parts = elapsed.map { ["\(max(1, Int($0.rounded())))s"] } ?? []
        if let elapsed, elapsed >= 60 { parts = [OrchestrationStepView.short(elapsed)] }
        if width >= 600, let usage {
            if usage.usage.knownTokens > 0 {
                parts.append("\(usage.usage.knownTokens.formatted(.number.notation(.compactName))) tokens")
            }
            if let cost = usage.costUSD, cost > 0 {
                parts.append(cost.formatted(.currency(code: "USD").precision(.fractionLength(cost < 0.01 ? 4 : 2))))
            }
        }
        return parts.joined(separator: " · ")
    }

    // MARK: Steps

    private func stepView(_ step: ChatOrchestration.Step, arrangement: OrchestrationGeometry.Arrangement, now: Date) -> some View {
        let dependencies = steps.filter { step.kind == .task && $0.kind == .task && step.needs.contains($0.id) }.map(\.title)
        return OrchestrationStepView(step: step, arrangement: arrangement, now: now, isSelected: focused == step.id,
                              animates: animates)
            .modifier(OrchestrationStepInteraction(
                step: step, dependencies: dependencies, waiting: steps.waitingReason(for: step), now: now, isEnabled: isExpanded,
                // macOS closes one popover when another opens, so a preview would close the pinned details.
                allowsPreview: pinned == nil,
                isPinned: Binding {
                    pinned == step.id
                } set: { isPinned in
                    // Closing one step's details must not clear another step's pin.
                    if isPinned { pinned = step.id } else if pinned == step.id { pinned = nil }
                },
                move: move, activityDetails: activityDetails))
            .focused($focused, equals: step.id)
    }

    private func move(_ offset: Int) {
        guard let index = steps.firstIndex(where: { $0.id == focused }) else { return }
        let next = steps[min(max(index + offset, 0), steps.count - 1)].id
        arrowTarget = next
        focused = next
    }

    private func laneLabels(_ geometry: OrchestrationGeometry, now: Date) -> some View {
        ForEach(Array(zip(steps, geometry.frames)), id: \.0.id) { step, frame in
            HStack(spacing: 4) {
                OrchestrationSymbol(status: step.status, animates: animates)
                Text(verbatim: step.title).lineLimit(1).truncationMode(.middle)
                    .foregroundStyle(step.isPending ? .secondary : .primary)
            }
            .frame(width: OrchestrationGeometry.laneLabelWidth, height: frame.height, alignment: .leading)
            .offset(x: 14, y: frame.minY)
            if let duration = step.duration(at: now) {
                Text(OrchestrationStepView.short(duration)).monospacedDigit().foregroundStyle(.secondary).fixedSize()
                    .frame(height: frame.height)
                    // Leave room for connectors, which turn just after the bar ends.
                    .offset(x: frame.maxX + 12, y: frame.minY)
            } else if frame.minX >= Self.leftLabelMinX {
                Text(step.status.label).foregroundStyle(.secondary)
                    .frame(width: frame.minX - 6, height: frame.height, alignment: .trailing)
                    .offset(y: frame.minY)
            } else {
                Text(step.status.label).foregroundStyle(.secondary).fixedSize()
                    .frame(height: frame.height)
                    .offset(x: frame.maxX + 6, y: frame.minY)
            }
        }
        .font(.caption)
        .accessibilityHidden(true)
    }

    private func edges(_ geometry: OrchestrationGeometry) -> some View {
        let frames = Dictionary(uniqueKeysWithValues: zip(steps.map(\.id), geometry.frames))
        let isLanes = geometry.arrangement == .lanes
        let route: OrchestrationEdge.Route = isLanes ? .elbow : geometry.arrangement == .list ? .margin : .flow
        return ForEach(steps) { step in
            let sources = isLanes ? [steps.trigger(of: step)].compactMap { $0 } : steps.filter { step.needs.contains($0.id) }
            ForEach(sources) { source in
                if let from = frames[source.id], let to = frames[step.id] {
                    OrchestrationEdgeView(edge: OrchestrationEdge(from: from, to: to, route: route),
                                          source: source.status, target: step.status, animates: animates)
                }
            }
        }
        .id(route)
        .accessibilityHidden(true)
        .allowsHitTesting(false)
    }

    private func copyTimeline() {
        guard let first = timeline.first else { return }
        let text = timeline.map { line in
            String(format: "+%.2fs ", line.event.date.timeIntervalSince(first.event.date)) + "\(line.subject) · \(line.event.label)"
        }.joined(separator: "\n")
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }
}

/// Places each step at its computed frame.
private struct OrchestrationLayout: Layout {
    let geometry: OrchestrationGeometry

    func sizeThatFits(proposal: ProposedViewSize, subviews _: Subviews, cache _: inout ()) -> CGSize {
        CGSize(width: proposal.width ?? geometry.frames.map(\.maxX).max() ?? 0, height: geometry.height)
    }

    func placeSubviews(in bounds: CGRect, proposal _: ProposedViewSize, subviews: Subviews, cache _: inout ()) {
        for (subview, frame) in zip(subviews, geometry.frames) {
            subview.place(at: CGPoint(x: bounds.minX + frame.minX, y: bounds.minY + frame.minY),
                          proposal: ProposedViewSize(frame.size))
        }
    }
}
