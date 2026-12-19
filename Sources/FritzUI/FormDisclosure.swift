import SwiftUI

/// An expandable row in a grouped form. The contents can include selectable text or controls.
public struct FormDisclosure<Content: View>: View {
    private let title: LocalizedStringKey
    private let content: () -> Content

    public init(_ title: LocalizedStringKey, @ViewBuilder content: @escaping () -> Content) {
        self.title = title
        self.content = content
    }

    public var body: some View {
        DisclosureGroup(title, content: content)
    }
}
