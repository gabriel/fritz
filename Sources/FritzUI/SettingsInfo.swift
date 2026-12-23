import SwiftUI

/// Supplementary details that don't take up a row or require a click.
public struct SettingsInfo: View {
    private let details: String

    public init(_ details: String) {
        self.details = details
    }

    public var body: some View {
        Image(systemName: "info.circle")
            .font(.body.weight(.regular))
            .foregroundStyle(.secondary)
            .frame(width: 18, height: 18)
            .contentShape(Rectangle())
            .help(details)
            .accessibilityLabel(Text(details))
    }
}

public extension View {
    func settingsInfo(_ details: String) -> some View {
        HStack(spacing: 5) {
            self
            SettingsInfo(details)
        }
    }
}
