import SwiftUI

/// Settings groups with native controls and a shared, outlined section treatment.
public struct FritzSettingsForm<Content: View>: View {
    private let content: Content

    public init(@ViewBuilder content: () -> Content) {
        self.content = content()
    }

    public var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                ForEach(sections: content) { section in
                    if !section.content.isEmpty {
                        VStack(alignment: .leading, spacing: 8) {
                            sectionHeader(section)
                            sectionRows(section)
                            sectionFooter(section)
                        }
                    }
                }
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 16)
        }
        .contentMargins(.trailing, -3, for: .scrollIndicators)
        .labeledContentStyle(SettingsLabeledContentStyle())
        .toggleStyle(.switch)
        .controlSize(.small)
        .buttonStyle(.bordered)
    }

    private func sectionHeader(_ section: SectionConfiguration) -> some View {
        ForEach(section.header) { header in
            header.font(.headline)
                .accessibilityAddTraits(.isHeader)
                .padding(.horizontal, 10)
        }
    }

    private func sectionRows(_ section: SectionConfiguration) -> some View {
        VStack(spacing: 0) {
            ForEach(section.content) { row in
                if row.id != section.content.first?.id {
                    Divider()
                }
                row
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.vertical, 7)
            }
        }
        .padding(.horizontal, 10)
        .background(.primary.opacity(0.025), in: .rect(cornerRadius: 8))
        .overlay {
            RoundedRectangle(cornerRadius: 8)
                .strokeBorder(.separator)
                .allowsHitTesting(false)
        }
    }

    private func sectionFooter(_ section: SectionConfiguration) -> some View {
        ForEach(section.footer) { footer in
            footer.font(.callout)
                .foregroundStyle(.secondary)
                .padding(.horizontal, 10)
        }
    }
}

public struct FritzSettingsPicker<Selection: Hashable, Content: View>: View {
    private let title: LocalizedStringKey
    private let selection: Binding<Selection>
    private let content: Content

    public init(_ title: LocalizedStringKey, selection: Binding<Selection>, @ViewBuilder content: () -> Content) {
        self.title = title
        self.selection = selection
        self.content = content()
    }

    public var body: some View {
        LabeledContent(title) {
            Picker(title, selection: selection) { content }
                .labelsHidden()
                .pickerStyle(.menu)
                .buttonStyle(.borderless)
        }
    }
}

private struct SettingsLabeledContentStyle: LabeledContentStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            configuration.label
                .frame(maxWidth: .infinity, alignment: .leading)
            configuration.content
                .multilineTextAlignment(.trailing)
        }
    }
}
