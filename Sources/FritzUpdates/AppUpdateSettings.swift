import SettingsUI
import SwiftUI

/// The host owns channel persistence and chooses which channels to offer.
public struct AppUpdateChannelPicker: View {
    @Binding private var selection: String
    private let updater: AppUpdater
    private let channels: [AppUpdateChannel]

    public init(
        selection: Binding<String>, updater: AppUpdater,
        channels: [AppUpdateChannel] = AppUpdateChannel.allCases
    ) {
        _selection = selection
        self.updater = updater
        self.channels = channels
    }

    public var body: some View {
        SettingsPicker("Update Channel", selection: $selection) {
            ForEach(channels) { channel in
                Text(channel.title).font(.system(size: 14)).tag(channel.rawValue)
            }
        }
        .onChange(of: selection) { _, value in
            if let channel = channels.first(where: { $0.rawValue == value }) {
                updater.setUpdateChannel(channel)
            }
        }
    }
}

public struct AppUpdateChecksToggle: View {
    @ObservedObject private var updater: AppUpdater

    public init(updater: AppUpdater) {
        self.updater = updater
    }

    public var body: some View {
        SettingsToggle("Automatically Check for Updates", isOn: Binding(
            get: { updater.automaticallyChecksForUpdates },
            set: { updater.setAutomaticallyChecksForUpdates($0) }
        ))
        .disabled(!updater.canConfigureAutomaticChecks)
    }
}
