import FormsUI
import SwiftUI

public struct ChatNewProjectButton: View {
    private let create: () -> Void

    public init(create: @escaping () -> Void) { self.create = create }

    public var body: some View {
        FritzButton(action: create) {
            Label("New Project", systemImage: "folder.badge.plus")
        }
    }
}

public struct ChatProjectDetails<AdditionalRows: View>: View {
    @Binding private var name: String
    private let additionalRows: AdditionalRows

    public init(name: Binding<String>, @ViewBuilder additionalRows: () -> AdditionalRows = { EmptyView() }) {
        self._name = name
        self.additionalRows = additionalRows()
    }

    public var body: some View {
        Section {
            FormRow("Name") {
                TextField("Name", text: $name, prompt: Text("Project name"))
                    .labelsHidden()
                    .textFieldStyle(.roundedBorder)
            }
            additionalRows
        }
    }
}

public struct ChatProjectSettings<Content: View, Actions: View>: View {
    private let title: String
    private let height: CGFloat
    private let error: String?
    private let content: Content
    private let actions: Actions

    public init(_ title: String = "Project Settings", height: CGFloat = 460, error: String?,
                @ViewBuilder content: () -> Content, @ViewBuilder actions: () -> Actions) {
        self.title = title
        self.height = height
        self.error = error
        self.content = content()
        self.actions = actions()
    }

    public var body: some View {
        FritzDialog(title, separatesActions: true) {
            GroupedForm { content }
            if let error { Text(error).foregroundStyle(.red).padding(.horizontal, 24) }
        } actions: {
            actions
        }
        .padding(.top, 12)
        .frame(width: 540, height: height)
    }
}

/// Project creation takes over the workspace until the model step is finished or cancelled.
public struct ChatProjectSetup<Content: View, Advanced: View, Actions: View, Secondary: View>: View {
    private let name: String
    private let firstProject: Bool
    private let choosingModel: Bool
    private let modelTitle: String
    private let modelSymbol: String
    private let canContinue: Bool
    private let error: String?
    private let next: () -> Void
    private let back: () -> Void
    private let content: Content
    private let advanced: Advanced
    private let actions: Actions
    private let secondary: Secondary

    public init(name: String, firstProject: Bool, choosingModel: Bool,
                modelTitle: String = "Choose a Chat Model", modelSymbol: String = "bubble.left.and.bubble.right.fill",
                canContinue: Bool, error: String?, next: @escaping () -> Void, back: @escaping () -> Void,
                @ViewBuilder content: () -> Content, @ViewBuilder advanced: () -> Advanced = { EmptyView() },
                @ViewBuilder actions: () -> Actions, @ViewBuilder secondary: () -> Secondary) {
        self.name = name
        self.firstProject = firstProject
        self.choosingModel = choosingModel
        self.modelTitle = modelTitle
        self.modelSymbol = modelSymbol
        self.canContinue = canContinue
        self.error = error
        self.next = next
        self.back = back
        self.content = content()
        self.advanced = advanced()
        self.actions = actions()
        self.secondary = secondary()
    }

    public var body: some View {
        ScrollView {
            VStack(spacing: 16) {
                if choosingModel {
                    Image(systemName: modelSymbol)
                        .font(.system(size: 52, weight: .medium))
                        .symbolRenderingMode(.hierarchical)
                        .foregroundStyle(.tint)
                        .accessibilityHidden(true)
                    VStack(spacing: 8) {
                        Text(modelTitle)
                            .font(.system(size: 26, weight: .bold))
                            .accessibilityAddTraits(.isHeader)
                        Text(name).font(.title3).foregroundStyle(.secondary)
                    }
                    .multilineTextAlignment(.center)
                } else {
                    Image(nsImage: NSApplication.shared.applicationIconImage)
                        .resizable().scaledToFit().frame(width: 128, height: 128)
                        .accessibilityHidden(true)
                    Text(firstProject ? "Get Started" : "New Project")
                        .font(.system(size: 32, weight: .bold))
                        .accessibilityAddTraits(.isHeader)
                }

                GroupedForm { content }
                    .fixedSize(horizontal: false, vertical: true)
                    .scrollBounceBehavior(.basedOnSize)
                if choosingModel { advanced }
                if let error { Text(error).foregroundStyle(.red).padding(.horizontal, 24) }
                HStack(spacing: 12) {
                    if choosingModel {
                        FritzIconButton("Back", systemImage: "arrow.left", action: back)
                        actions
                    } else {
                        FritzButton(isPrimary: true, action: next) {
                            HStack {
                                Text("Continue")
                                Image(systemName: "arrow.right").accessibilityHidden(true)
                            }
                            .fontWeight(.semibold)
                        }
                        .accessibilityLabel("Continue")
                        .disabled(!canContinue)
                        .keyboardShortcut(.defaultAction)
                    }
                }
                .controlSize(.extraLarge)
                HStack(spacing: 8) { secondary }
            }
            .frame(maxWidth: 500)
            .padding(24)
            .frame(maxWidth: .infinity)
        }
        .defaultScrollAnchor(.center, for: .alignment)
        .id(choosingModel)
        .background(FritzWindowStyle.contentBackground, in: .rect(cornerRadius: FritzWindowStyle.cornerRadius))
        .padding(8)
        .frame(minWidth: ChatLayout.minimumWindowWidth, minHeight: 440)
    }
}
