import SwiftUI

/// A display identity may differ from its adapter group (for example Bedrock
/// and generic OpenAI-compatible endpoints). IDs are supplied by the host.
public struct PickerProvider: Identifiable, Hashable, Sendable {
  public let id: String
  public let displayName: String
  public let groupID: String
  public init(id: String, displayName: String, groupID: String) {
    self.id = id
    self.displayName = displayName
    self.groupID = groupID
  }

  package var isFritzChatProvider: Bool { groupID == "fritz" }
  var modelSectionName: String { isFritzChatProvider ? "Local" : displayName }
}

public struct PickerBadge: Equatable, Sendable {
  public static let installed = Self(systemImage: "internaldrive", help: "Installed", accessibilityLabel: "Installed")
  public static let setup = Self(systemImage: "plus.circle", help: "Set up model", accessibilityLabel: "Setup required")

  public let systemImage: String
  public let help: String
  public let accessibilityLabel: String
  public init(systemImage: String, help: String, accessibilityLabel: String) {
    self.systemImage = systemImage
    self.help = help
    self.accessibilityLabel = accessibilityLabel
  }
}

/// Presentation data with the original host value returned on selection.
/// No persistence, provider protocols, or credential handling lives in the picker.
public struct ModelPickerItem<Value>: Identifiable {
  public let id: String
  public let value: Value
  public let displayName: String
  public let modelID: String
  public let displayProvider: PickerProvider
  public let sourceName: String?
  public let isRecommended: Bool
  public let badge: PickerBadge?
  public let isInstalled: Bool
  public let details: String?
  public init(
    id: String, value: Value, displayName: String, modelID: String,
    provider: PickerProvider, sourceName: String? = nil,
    isRecommended: Bool = true, badge: PickerBadge? = nil, isInstalled: Bool = false, details: String? = nil
  ) {
    self.id = id
    self.value = value
    self.displayName = displayName
    self.modelID = modelID
    self.displayProvider = provider
    self.sourceName = sourceName
    self.isRecommended = isRecommended
    self.badge = badge
    self.isInstalled = isInstalled
    self.details = details
  }
}

public struct PickerStyle: Sendable {
  public var background: Color
  public var selectionFill: Color
  public var hoverFill: Color
  public var quietFill: Color
  public var border: Color
  public init(
    background: Color = Color(nsColor: .textBackgroundColor),
    selectionFill: Color = Color.primary.opacity(0.11),
    hoverFill: Color = Color.primary.opacity(0.055),
    quietFill: Color = Color.primary.opacity(0.035),
    border: Color = Color(nsColor: .separatorColor).opacity(0.72)
  ) {
    self.background = background
    self.selectionFill = selectionFill
    self.hoverFill = hoverFill
    self.quietFill = quietFill
    self.border = border
  }
}

private struct PickerStyleKey: EnvironmentKey { static let defaultValue = PickerStyle() }
extension EnvironmentValues {
  package var fritzPickerStyle: PickerStyle {
    get { self[PickerStyleKey.self] }
    set { self[PickerStyleKey.self] = newValue }
  }
}
extension View {
  public func fritzPickerStyle(_ style: PickerStyle) -> some View {
    environment(\.fritzPickerStyle, style)
  }
}

/// Compact composer display shared by hosts, with optional thinking/speed details.
public struct ModelPickerLabel: View {
  let title: String
  let details: [String]
  public init(title: String, details: [String] = []) {
    self.title = title; self.details = details
  }
  public var body: some View {
    HStack(spacing: 6) {
      Text(title).lineLimit(1).truncationMode(.tail)
      ForEach(Array(details.enumerated()), id: \.offset) { _, detail in
        Text(detail).foregroundStyle(.secondary).fixedSize()
      }
      Image(systemName: "chevron.down")
        .font(.caption).foregroundStyle(.secondary).fixedSize()
    }
    .font(.body).foregroundStyle(.primary)
    .padding(.horizontal, 5).padding(.vertical, 4)
    .contentShape(Rectangle())
  }
}

public struct ChatModelPickerButton<Content: View>: View {
  private let title: String?
  private let details: [String]
  @Binding private var isPresented: Bool
  private let content: () -> Content

  public init(title: String?, details: [String] = [], isPresented: Binding<Bool>,
              @ViewBuilder content: @escaping () -> Content) {
    self.title = title
    self.details = details
    self._isPresented = isPresented
    self.content = content
  }

  public var body: some View {
    Button { isPresented = true } label: {
      ModelPickerLabel(title: title ?? "Choose Model…", details: details)
    }
    .buttonStyle(.plain)
    .accessibilityLabel("Choose Model…")
    .accessibilityValue(([title ?? "Choose Model"] + details).joined(separator: ", "))
    .help("Choose Model…")
    .popover(isPresented: $isPresented, arrowEdge: .bottom, content: content)
  }
}

public struct ChatModelPickerField<Content: View>: View {
  private let label: LocalizedStringKey
  private let title: String
  private let selectedTitle: String?
  @Binding private var isPresented: Bool
  private let content: () -> Content

  public init(_ label: LocalizedStringKey, title: String, selectedTitle: String? = nil,
              isPresented: Binding<Bool>, @ViewBuilder content: @escaping () -> Content) {
    self.label = label
    self.title = title
    self.selectedTitle = selectedTitle
    self._isPresented = isPresented
    self.content = content
  }

  public var body: some View {
    LabeledContent(label) {
      Button {
        isPresented = true
      } label: {
        ModelPickerLabel(title: selectedTitle ?? title)
          .help(title)
      }
      .buttonStyle(.plain)
      .accessibilityLabel(Text(label))
      .accessibilityValue(title)
      .popover(isPresented: $isPresented) {
        content().multilineTextAlignment(.leading)
      }
    }
  }
}
