import FritzUI
import SwiftUI

/// Hover, click, keyboard and VoiceOver access to one step's details.
struct OrchestrationStepInteraction<ActivityDetails: View>: ViewModifier {
    let step: ChatOrchestration.Step
    let dependencies: [String]
    let waiting: String?
    let now: Date
    let isEnabled: Bool
    let allowsPreview: Bool
    @Binding var isPinned: Bool
    let move: (Int) -> Void
    @ViewBuilder let activityDetails: (String) -> ActivityDetails
    @State private var isPresented = false

    func body(content: Content) -> some View {
        content
            .onTapGesture { isPinned.toggle() }
            .fritzPreviewPopover(isPresented: $isPresented, isPinned: $isPinned, allowsPreview: allowsPreview,
                                 delay: .milliseconds(250)) {
                OrchestrationDetails(step: step, dependencies: dependencies, waiting: waiting, now: now, isPinned: isPinned,
                                     activityDetails: activityDetails)
            }
            .focusable(isEnabled)
            .focusEffectDisabled()
            .onKeyPress(keys: [.leftArrow, .upArrow]) { _ in move(-1); return .handled }
            .onKeyPress(keys: [.rightArrow, .downArrow]) { _ in move(1); return .handled }
            .onKeyPress(.space) { isPinned.toggle(); return .handled }
            .allowsHitTesting(isEnabled)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(spoken)
            .accessibilityAddTraits(.isButton)
            .accessibilityAction { isPinned = true }
            .accessibilityAction(named: "Show Details") { isPinned = true }
            .accessibilityHidden(!isEnabled)
    }

    private var spoken: String {
        let time = step.duration(at: now).map {
            Duration.seconds($0.rounded()).formatted(.units(allowed: [.minutes, .seconds], width: .wide))
        }
        return [step.title, step.status.label, step.sourceName, step.shortModel, time, waiting]
            .compactMap { $0 }.joined(separator: ", ")
    }
}

struct OrchestrationDetails<ActivityDetails: View>: View {
    let step: ChatOrchestration.Step
    let dependencies: [String]
    let waiting: String?
    let now: Date
    let isPinned: Bool
    @ViewBuilder let activityDetails: (String) -> ActivityDetails
    @State private var showsActivity = false

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text(verbatim: step.title).font(.headline)
                Spacer(minLength: 16)
                Text([step.status.label, waiting].compactMap { $0 }.joined(separator: " · ")).foregroundStyle(.secondary)
            }
            Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 5) {
                row("Model", step.model)
                row("Role", [step.role, step.reason].compactMap { $0 }.joined(separator: " · "))
                row("Source", step.sourceName)
                row("After", dependencies.formatted(.list(type: .and)))
                row("Time", step.duration(at: now).map(OrchestrationStepView.short))
                row("Usage", usage)
                if step.corrected { row("Retry", "Repeated a missing read") }
            }
            if !step.reads.isEmpty {
                Divider()
                ForEach(step.reads) { read in
                    HStack {
                        Text(verbatim: read.title)
                        Spacer(minLength: 16)
                        Text(read.status == .completed ? duration(of: read) : read.status.label).foregroundStyle(.secondary)
                    }
                }
            }
            if isPinned, let id = step.activityID {
                DisclosureGroup("Activity", isExpanded: $showsActivity) { activityDetails(id) }
            }
        }
        .font(.callout)
        .monospacedDigit()
        .padding(14)
        // 480 matches ChatToolDetails, plus 14 points of padding on each side.
        .frame(minWidth: 250, maxWidth: showsActivity ? 508 : 320)
    }

    @ViewBuilder private func row(_ title: LocalizedStringKey, _ value: String?) -> some View {
        if let value, !value.isEmpty {
            GridRow {
                Text(title).foregroundStyle(.secondary)
                Text(verbatim: value).gridColumnAlignment(.trailing).frame(maxWidth: .infinity, alignment: .trailing)
                    .textSelection(.enabled)
            }
        }
    }

    private var usage: String? {
        let cost = step.costUSD.flatMap { $0 > 0 ? $0.formatted(.currency(code: "USD").precision(.fractionLength(4))) : nil }
        let parts = [step.tokens.map { "\($0.formatted()) tokens" }, cost].compactMap { $0 }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    private func duration(of read: ChatOrchestration.Read) -> String {
        guard let start = read.start, let end = read.end else { return read.status.label }
        return OrchestrationStepView.short(max(0, end.timeIntervalSince(start)))
    }
}
