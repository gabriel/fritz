import SwiftUI

struct SectionWatchForm: View {
    let inbox: InboxStore
    let projectID: UUID?
    @Environment(\.dismiss) private var dismiss
    @State private var address = ""
    @State private var heading = ""
    @State private var minutes = 30
    @State private var reading: SectionReading?
    @State private var issue: String?
    @State private var operation: Task<Void, Never>?

    private var section: String { heading.trimmingCharacters(in: .whitespacesAndNewlines) }

    var body: some View {
        TextField("Page URL", text: $address)
        TextField("Section heading", text: $heading)
        Picker("Check every", selection: $minutes) {
            ForEach([1, 5, 15, 30, 60], id: \.self) { Text("\($0) min").tag($0) }
        }
        Text("Checks run while Fritz is open.").foregroundStyle(.secondary)
        if let reading {
            ScrollView { Text(.init(reading.markdown)).textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading) }.frame(maxHeight: 160)
        }
        if let issue { Text(issue).foregroundStyle(.red) }
        HStack {
            if operation != nil { ProgressView().controlSize(.small) }
            Spacer()
            Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
            Button(reading == nil ? "Preview Section" : "Start Watching") {
                guard let url = SectionReader.address(address) else { return }
                if let reading {
                    if inbox.startWatch(.init(url: url, heading: section, minutes: minutes, baseline: reading.text,
                                               nextCheck: .now.addingTimeInterval(Double(minutes) * 60)), projectID: projectID) {
                        dismiss()
                    } else { issue = inbox.error ?? "Could not save this watch." }
                } else {
                    issue = nil
                    let target = section
                    operation = Task {
                        do {
                            let result = try await inbox.preview(url: url, heading: target)
                            guard !Task.isCancelled else { return }
                            reading = result
                        } catch {
                            guard !Task.isCancelled else { return }
                            issue = error.localizedDescription
                        }
                        operation = nil
                    }
                }
            }
            .keyboardShortcut(.defaultAction)
            .disabled(operation != nil || SectionReader.address(address) == nil || section.isEmpty)
        }
        .onChange(of: address) { reset() }
        .onChange(of: heading) { reset() }
        .onDisappear { reset() }
    }

    private func reset() {
        operation?.cancel()
        operation = nil
        reading = nil
        issue = nil
    }
}
