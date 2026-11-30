import SwiftUI

struct CalendarSettingsView: View {
    let calendar: CalendarAccess
    @Environment(\.scenePhase) private var phase

    var body: some View {
        Form {
            Section {
                if calendar.connected {
                    LabeledContent("Calendar Access", value: calendar.authorized ? "Connected" : "Permission Required")
                    if !calendar.authorized { connectButton("Request Access") }
                    Button("Disconnect Calendar", role: .destructive) { calendar.disconnect() }
                } else {
                    connectButton("Connect Calendar…")
                }
            } header: {
                Text("Calendar")
            } footer: {
                Text("Enable Calendar on a message to share matching event titles, times, and calendar names with its selected model. Replies are saved in the chat.")
            }
            if calendar.connected, calendar.authorized, !calendar.calendars.isEmpty {
                Section("Allowed Calendars") {
                    ForEach(calendar.calendars) { option in
                        Toggle("\(option.title) (\(option.account))", isOn: Binding(
                            get: { calendar.selected.contains(option.id) },
                            set: { calendar.select(option.id, enabled: $0) }
                        ))
                        .toggleStyle(.checkbox)
                    }
                }
            }
            if let error = calendar.error {
                Text(error).foregroundStyle(.red).textSelection(.enabled)
            }
        }
        .formStyle(.grouped)
        .task(id: phase) { if phase == .active { await calendar.refresh() } }
    }

    private func connectButton(_ label: String) -> some View {
        Button(label) { Task { await calendar.connect() } }
            .disabled(calendar.isConnecting)
    }
}

struct CalendarSourceView: View {
    let calendar: CalendarAccess
    let source: UUID
    @Environment(\.dismiss) private var dismiss
    @State private var event: CalendarEventSource?
    @State private var error: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            if let event, calendar.allows(event.reference) {
                Text(event.title).font(.title2).textSelection(.enabled)
                LabeledContent("Calendar", value: event.calendar)
                if event.allDay {
                    LabeledContent("All Day", value: event.start.formatted(date: .long, time: .omitted))
                    if let lastDay = Calendar.current.date(byAdding: .day, value: -1, to: event.end),
                       Calendar.current.compare(lastDay, to: event.start, toGranularity: .day) == .orderedDescending {
                        LabeledContent("Through", value: lastDay.formatted(date: .long, time: .omitted))
                    }
                } else {
                    LabeledContent("Starts", value: event.start.formatted(date: .long, time: .shortened))
                    LabeledContent("Ends", value: event.end.formatted(date: .long, time: .shortened))
                }
            } else if let error {
                Label(error, systemImage: "calendar.badge.exclamationmark").textSelection(.enabled)
            } else if event != nil {
                Text("Calendar access was revoked.")
            } else {
                ProgressView("Loading Calendar event…")
            }
            HStack {
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.defaultAction)
            }
        }
        .padding(22)
        .frame(minWidth: 365, idealWidth: 410)
        .task {
            do { event = try await calendar.openSource(source) }
            catch { self.error = error.localizedDescription }
        }
    }
}
