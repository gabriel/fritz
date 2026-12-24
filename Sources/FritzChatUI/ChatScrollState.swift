import Foundation

public struct ChatScrollState {
    public private(set) var followsLatest = true

    public init(followsLatest: Bool = true) {
        self.followsLatest = followsLatest
    }

    public struct Geometry: Equatable {
        public let contentHeight: CGFloat
        public let viewportHeight: CGFloat
        public let visibleBottom: CGFloat

        public init(contentHeight: CGFloat, viewportHeight: CGFloat, visibleBottom: CGFloat) {
            self.contentHeight = contentHeight
            self.viewportHeight = viewportHeight
            self.visibleBottom = visibleBottom
        }

        var isNearBottom: Bool {
            contentHeight - visibleBottom <= 80
        }
    }

    /// Only user scrolling can leave the latest content. Lazy layout and
    /// automatic offset adjustments can report transient positions far from it.
    public mutating func update(to new: Geometry, isUserScrolling: Bool) {
        if isUserScrolling || new.isNearBottom {
            followsLatest = new.isNearBottom
        }
    }
}
