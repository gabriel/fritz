import Fritz
import FritzUI
import SwiftUI

struct ChatOrchestrationView<Details: View>: View {
    let work: ChatOrchestration
    @ViewBuilder let details: (ChatToolActivity) -> Details
    @State private var expanded = true
    @State private var selection: String?

    private var progress: String {
        if let route = work.routing, route.success == false { return "Routing failed" }
        let completed = work.workers.filter { $0.status == .completed }.count
        let issues = work.workers.filter { [.failed, .blocked, .partial, .insufficientEvidence].contains($0.status) }.count
        let count = "\(completed) of \(work.workers.count) completed"
        return issues == 0 ? count : "\(count) · \(issues) incomplete"
    }

    var body: some View {
        DisclosureGroup(isExpanded: $expanded) {
            VStack(alignment: .leading, spacing: 10) {
                if let route = work.routing {
                    activityLine("Decision Model routing", status: work.status(of: route), tool: route)
                }
                ForEach(work.workers) { worker in
                    workerRow(worker)
                }
                if let first = work.timeline.first {
                    DisclosureGroup("Timeline") {
                        ForEach(work.timeline) { line in
                            HStack(alignment: .firstTextBaseline) {
                                Text(String(format: "+%.2fs", line.event.date.timeIntervalSince(first.event.date)))
                                    .monospacedDigit().foregroundStyle(.secondary)
                                Text(verbatim: "\(line.subject) · \(line.event.label)")
                                    .textSelection(.enabled)
                            }
                            .accessibilityElement(children: .combine)
                        }
                    }
                    .font(.caption)
                }
            }
            .padding(.top, 6)
        } label: {
            let heading = Label("Orchestration", systemImage: OrchestrationButton.systemImage).fontWeight(.medium)
            let counts = Text(progress).foregroundStyle(.secondary).monospacedDigit()
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 8) { heading; counts }
                VStack(alignment: .leading, spacing: 3) { heading; counts }
            }
            .accessibilityElement(children: .combine)
        }
        .font(.callout)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func workerRow(_ worker: ChatOrchestration.Worker) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            let source = worker.task.source == "none" ? "Analysis" : worker.task.source.capitalized
            activityLine("\(worker.id) · \(source)", status: worker.status, tool: worker.activity)
            if let model = worker.assignment, !model.blocked {
                let provider = AIProviderKind(rawValue: model.provider)?.name ?? model.provider
                Text(verbatim: "\(model.roleName) · \(provider) · \(model.modelId)")
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
                if let reason = model.reason {
                    Text(verbatim: reason).foregroundStyle(.secondary)
                }
            }
            if !worker.task.dependsOn.isEmpty {
                Text("Depends on \(worker.task.dependsOn.joined(separator: ", "))")
                    .foregroundStyle(.secondary)
            }
            if worker.reads.count > 1 {
                DisclosureGroup {
                    ForEach(worker.reads) { read in readLine(read) }
                } label: {
                    let failed = worker.reads.filter { $0.success == false }.count
                    let count = "\(worker.reads.count) reads"
                    Text(failed > 0 ? "\(count) · \(failed) failed" : count)
                }
            } else if let read = worker.reads.first {
                readLine(read)
            }
        }
        .font(.caption)
    }

    @ViewBuilder private func readLine(_ activity: ChatToolActivity) -> some View {
        if case .read(let read) = activity.workerEvent {
            let name = read.tool.replacingOccurrences(of: "_", with: " ").capitalized
            activityLine(name, status: work.status(of: activity), tool: activity)
                .padding(.leading, 14)
        }
    }

    private func activityLine(_ title: String, status: ChatOrchestration.Status,
                              tool: ChatToolActivity?) -> some View {
        HStack(spacing: 6) {
            Text(verbatim: title).fontWeight(.medium)
            Spacer(minLength: 4)
            HStack(spacing: 4) {
                if status == .running {
                    ProgressView().controlSize(.mini).accessibilityHidden(true)
                } else {
                    Image(systemName: status.symbol).accessibilityHidden(true)
                }
                Text(status.rawValue)
            }
            .foregroundStyle(status == .failed || status == .blocked ? Color.orange : Color.secondary)
            .fixedSize()
            if let tool {
                Button { selection = tool.id } label: {
                    Image(systemName: "info.circle")
                }
                .buttonStyle(FritzButtonStyle(.inline))
                .popover(isPresented: Binding(
                    get: { selection == tool.id },
                    set: { if !$0 { selection = nil } }
                )) { details(tool) }
                .help("Show activity details")
                .accessibilityLabel("Details for \(title)")
            }
        }
        .font(.callout)
        .accessibilityElement(children: .contain)
    }
}

private extension ChatOrchestration.Status {
    var symbol: String {
        switch self {
        case .queued: "clock"
        case .running: "arrow.triangle.2.circlepath"
        case .completed: "checkmark.circle"
        case .partial: "circle.lefthalf.filled"
        case .insufficientEvidence: "questionmark.circle"
        case .failed: "exclamationmark.triangle"
        case .blocked: "nosign"
        case .skipped: "minus.circle"
        case .stopped, .interrupted: "stop.circle"
        }
    }
}
