import AppKit
import FreefallClient
import Fritz
import FritzUI
import SwiftUI

struct ComputerUseButton: View {
    let chat: ChatStore
    @State private var choosing = false

    var body: some View {
        FritzIconButton("Computer Use", help: "Share a Mac Window…") {
            choosing = true
        } icon: {
            Image(systemName: "macwindow")
        }
        .disabled(chat.isResponding || chat.selectedModel?.connectionID == nil)
        .popover(isPresented: $choosing) {
            if let model = chat.selectedModel {
                ComputerWindowPicker(model: model) { window in
                    if let window { chat.shareWindow(window) }
                    choosing = false
                }
                .id(model.id)
            }
        }
    }
}

private struct ComputerWindowPicker: View {
    let model: ChatModelOption
    let finish: (ComputerWindow?) -> Void
    @Environment(\.scenePhase) private var phase
    @State private var trusted = AXPermission.trusted
    @State private var apps: [FreefallApplication] = []
    @State private var app: FreefallApplication?
    @State private var windows: [ComputerWindow] = []
    @State private var selection: UUID?
    @State private var loading = false
    @State private var error: String?

    private var selected: ComputerWindow? { windows.first { $0.id == selection } }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Computer Use").font(.headline)
                Spacer()
                FritzIconButton("Refresh", systemImage: "arrow.clockwise", action: refresh)
            }
            if trusted {
                if apps.isEmpty {
                    Text("No supported apps are open.").foregroundStyle(.secondary)
                } else {
                    Picker("App", selection: Binding(get: { app }, set: selectApp)) {
                        Text("Choose an app").tag(nil as FreefallApplication?)
                        ForEach(apps) { candidate in
                            Text(candidate.name).tag(Optional(candidate))
                        }
                    }
                    if loading {
                        ProgressView("Finding windows…").controlSize(.small)
                    } else if let error {
                        Text(error).foregroundStyle(.secondary)
                    } else if !windows.isEmpty {
                        Picker("Window", selection: $selection) {
                            Text("Choose a window").tag(nil as UUID?)
                            ForEach(windows) { window in Text(window.title).tag(Optional(window.id)) }
                        }
                    }
                }
                Text("Window text and controls will be shared with \(model.displayName) (\(model.connectionName ?? model.displayProvider.displayName)) for one message. Each change requires your approval.")
                    .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            } else {
                Text(FreefallApplication.permissionHelp)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if !trusted || error != nil {
                FritzButton("Open Privacy Settings…") {
                    if !AXPermission.trusted { _ = AXPermission.check(prompt: true) }
                    NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")!)
                }
            }
            HStack {
                Spacer()
                FritzButton("Cancel") { finish(nil) }
                    .keyboardShortcut(.cancelAction)
                if trusted {
                    FritzButton("Share Window", isPrimary: true) {
                        if let selected { finish(selected) }
                    }
                    .disabled(selected == nil || loading)
                }
            }
        }
        .padding(16)
        .frame(width: 360)
        .onAppear(perform: refresh)
        .onChange(of: phase) { _, new in if new == .active { refresh() } }
        .task(id: app) {
            guard let app else { return }
            do {
                let found = try await app.windows()
                try Task.checkCancellation()
                guard self.app == app else { return }
                windows = found
                if found.count == 1 { selection = found.first?.id }
                if found.isEmpty { error = "No accessible windows. Open a window, check app access and refresh." }
            } catch {
                guard !Task.isCancelled, self.app == app else { return }
                self.error = error.localizedDescription
            }
            loading = false
        }
    }

    private func selectApp(_ choice: FreefallApplication?) {
        guard app != choice else { return }
        windows = []
        selection = nil
        error = nil
        loading = choice != nil
        app = choice
    }

    private func refresh() {
        trusted = AXPermission.trusted
        apps = trusted ? FreefallApplication.running : []
        selectApp(nil)
    }
}
