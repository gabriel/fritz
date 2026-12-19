import SwiftUI

/// An expandable row in a grouped form. The contents can include selectable text or controls.
public struct FormDisclosure<Content: View>: View {
    private let title: LocalizedStringKey
    private let content: () -> Content
    @State private var isExpanded = false

    public init(_ title: LocalizedStringKey, @ViewBuilder content: @escaping () -> Content) {
        self.title = title
        self.content = content
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            FormDisclosureButton(title: title, isExpanded: $isExpanded)
            if isExpanded { content() }
        }
    }
}

/// Use directly when expanded fields need to be separate rows in the parent section.
struct FormDisclosureButton: View {
    let title: LocalizedStringKey
    @Binding var isExpanded: Bool

    // Both GroupedForm and SettingsForm inset rows by 10 horizontally and 9 vertically.
    // Move those insets inside the label so the whole row participates in hit testing.
    private let insets = EdgeInsets(top: 9, leading: 10, bottom: 9, trailing: 10)

    var body: some View {
        Button {
            isExpanded.toggle()
        } label: {
            HStack {
                Text(title)
                Spacer()
                Image(systemName: isExpanded ? "chevron.down" : "chevron.forward")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .accessibilityHidden(true)
            }
            .padding(insets)
            .frame(minHeight: 42)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityValue(isExpanded ? "Expanded" : "Collapsed")
        .padding(.horizontal, -insets.leading)
        .padding(.vertical, -insets.top)
    }
}
