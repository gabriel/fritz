import SwiftUI

/// Provider setup action for the chat composer's accessory controls.
public struct ChatProviderSetupButton: View {
    private let action: () -> Void

    public init(action: @escaping () -> Void) {
        self.action = action
    }

    public var body: some View {
        FritzButton("Choose Model…", action: action)
            .font(.body)
            .controlSize(.regular)
            .help("Choose Model…")
    }
}
