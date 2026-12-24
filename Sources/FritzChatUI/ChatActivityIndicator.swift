import SwiftUI

public struct ChatActivityIndicator: View {
    let label: String?

    public init(label: String? = nil) {
        self.label = label
    }

    public var body: some View {
        HStack(spacing: 8) {
            if let label {
                Text(label)
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }

            ProgressView()
                .progressViewStyle(.linear)
                .controlSize(.small)
                .frame(width: 64)
                .accessibilityLabel("Thinking")
                .accessibilityHidden(label != nil)
        }
    }
}
