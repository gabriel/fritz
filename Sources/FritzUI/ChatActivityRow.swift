import SwiftUI

public enum ChatActivityStatus: String, Sendable {
    case running, completed, interrupted, failed

    fileprivate var label: String {
        switch self {
        case .running: "In progress"
        case .completed: "Completed"
        case .interrupted: "Interrupted"
        case .failed: "Failed"
        }
    }
}

public struct ChatActivity: Identifiable, Sendable {
    public let id: String
    public let title: String
    public let detail: String?
    public let status: ChatActivityStatus
    public let hasDetails: Bool
    public let systemImage: String

    public init(id: String, title: String, detail: String? = nil,
                status: ChatActivityStatus, hasDetails: Bool = false, systemImage: String = "wrench") {
        self.id = id
        self.title = title
        self.detail = detail
        self.status = status
        self.hasDetails = hasDetails
        self.systemImage = systemImage
    }
}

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

public struct ChatActivityRow<Details: View>: View {
    let activities: [ChatActivity]
    let details: (ChatActivity) -> Details
    let maximumActivityCount: Int?
    let showsHeading: Bool
    let headingDetail: String?

    public init(
        activities: [ChatActivity],
        maximumActivityCount: Int? = 6,
        showsHeading: Bool = true,
        headingDetail: String? = nil,
        @ViewBuilder details: @escaping (ChatActivity) -> Details
    ) {
        self.activities = activities
        self.details = details
        self.maximumActivityCount = maximumActivityCount
        self.headingDetail = headingDetail
        self.showsHeading = showsHeading
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if showsHeading {
                ChatActivityIndicator(label: headingDetail ?? (visibleActivities.isEmpty ? "Thinking" : "Working"))
            }

            if !visibleActivities.isEmpty {
                if showsHeading {
                    Divider()
                }

                VStack(alignment: .leading, spacing: 9) {
                    ForEach(visibleActivities) { activity in
                        ChatActivityItem(activity: activity) { details(activity) }
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var visibleActivities: [ChatActivity] {
        guard let maximumActivityCount else { return activities }
        return Array(activities.suffix(maximumActivityCount))
    }
}

private struct ChatActivityItem<Details: View>: View {
    let activity: ChatActivity
    @ViewBuilder let details: () -> Details
    @State private var showsDetails = false

    var body: some View {
        Group {
            if activity.hasDetails {
                Button { showsDetails = true } label: { label }
                    .buttonStyle(FritzButtonStyle(.inline))
                    .help("Show tool arguments and result")
                    .popover(isPresented: $showsDetails) {
                        details()
                    }
            } else {
                label
                    .chatTextSelection()
            }
        }
        .accessibilityValue(activity.status.label)
    }

    private var label: some View {
        HStack(spacing: 7) {
            Image(systemName: activity.systemImage)
                .foregroundStyle(iconColor)
                .frame(width: 16)
                .accessibilityHidden(true)

            Text(activity.detail.map { "\(activity.title) · \($0)" } ?? activity.title)
                .foregroundStyle(activity.status == .running ? Color.primary : .secondary)
                .truncationMode(.middle)

            if activity.status == .interrupted || activity.status == .failed {
                Text(activity.status.label)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize()
                    .accessibilityHidden(true)
            }
        }
        .font(.callout)
        .lineLimit(1)
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(.rect)
        .accessibilityElement(children: .combine)
    }

    private var iconColor: Color {
        switch activity.status {
        case .running: .primary
        case .completed, .interrupted: .secondary
        case .failed: .orange
        }
    }
}
