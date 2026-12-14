import SettingsUI
import SwiftUI

struct WorkspaceChoices: View {
    @Environment(\.openSettings) private var openSettings
    private let workspaces = Workspaces.shared

    var body: some View {
        Picker("Workspace", selection: Binding(
            get: { workspaces.current.id },
            set: { id in workspaces.perform { try workspaces.select(id) } }
        )) {
            ForEach(workspaces.all) { profile in
                Text(profile.name).tag(profile.id)
            }
        }
        .pickerStyle(.inline)
        .disabled(workspaces.switching)
        Divider()
        Button("Manage Workspaces…") {
            FritzState.shared.selectSettings(.workspaces)
            openSettings()
        }
    }
}

struct WorkspaceSettingsView: View {
    private let workspaces = Workspaces.shared
    @State private var name = ""
    @State private var error: String?

    var body: some View {
        SettingsForm {
            Section {
                Toggle("Enable Workspaces", isOn: Binding(
                    get: { workspaces.enabled },
                    set: { enabled in
                        error = nil
                        name = ""
                        workspaces.perform { try workspaces.setEnabled(enabled) }
                    }
                ))
            } footer: {
                Text("Each workspace has its own chat, memories, settings, models, browser data and integrations. Turning this off keeps other workspaces saved and opens Default.")
            }
            if workspaces.enabled {
                Section {
                    ForEach(workspaces.all) { profile in
                        LabeledContent(profile.name) {
                            if profile == workspaces.current {
                                Label("Current", systemImage: "checkmark.circle.fill")
                                    .foregroundStyle(.secondary)
                            } else {
                                Button("Switch") {
                                    workspaces.perform { try workspaces.select(profile.id) }
                                }
                                .accessibilityLabel("Switch to \(profile.name)")
                            }
                        }
                    }
                } header: {
                    Text("Workspaces")
                } footer: {
                    Text("Switching saves your draft, stops running tasks and reopens Fritz.")
                }
                Section {
                    HStack {
                        TextField("Workspace Name", text: $name)
                            .textFieldStyle(.roundedBorder)
                            .onSubmit(create)
                            .onChange(of: name) { error = nil }
                        Button("Create & Switch", action: create)
                            .disabled(name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    }
                } header: {
                    Text("New Workspace")
                } footer: {
                    if let error { Text(error).foregroundStyle(.orange) }
                }
            }
        }
        .disabled(workspaces.switching)
    }

    private func create() {
        do {
            try workspaces.create(name)
            NSApp.terminate(nil)
        } catch { self.error = error.localizedDescription }
    }
}
