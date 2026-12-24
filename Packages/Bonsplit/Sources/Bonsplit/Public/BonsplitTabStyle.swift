import AppKit
import BonsplitPalette
import SwiftUI

/// REL design-system tokens for the production Bonsplit tab strip.
/// The Tabs gallery renders these same views and tokens in both appearances.
public enum BonsplitTabStyle {
    // MARK: - Tab Bar

    public static let barHeight: CGFloat = 42
    public static let barLeadingPadding: CGFloat = 8

    // MARK: - Individual Tabs

    public static let tabHeight: CGFloat = 35
    public static let tabMinWidth: CGFloat = 64
    public static let tabMaxWidth: CGFloat = 220
    public static let tabCornerRadius: CGFloat = 10
    public static let tabHorizontalPadding: CGFloat = 12
    public static let tabTrailingPadding: CGFloat = 8
    public static let tabSpacing: CGFloat = 8
    public static let shoulderRadius: CGFloat = 8
    public static let topPadding: CGFloat = 7

    // MARK: - Tab Content

    public static let iconSize: CGFloat = 16
    public static let titleFontSize: CGFloat = 12
    public static let closeButtonSize: CGFloat = 20
    public static let closeIconSize: CGFloat = 12
    public static let dirtyIndicatorSize: CGFloat = 8
    public static let contentSpacing: CGFloat = 8

    public static let addButtonWidth: CGFloat = 44
    public static let dropZoneWidth = addButtonWidth - tabSpacing
    public static let hoverBottomInset: CGFloat = 4
    public static let separatorHeight: CGFloat = 16

    public static let stripBackground = BonsplitColors.stripBackground
    public static let selectedBackground = BonsplitColors.selectedBackground
    public static let hoverBackground = BonsplitColors.hoverBackground
    public static let iconForeground = BonsplitColors.iconForeground
    public static let foreground = BonsplitColors.foreground
    public static let separator = BonsplitColors.separator

    public static func tabWidth(title: String, hasIcon: Bool) -> CGFloat {
        let titleWidth = ceil((title as NSString).size(withAttributes: [
            .font: NSFont.systemFont(ofSize: titleFontSize)
        ]).width)
        let itemCount: CGFloat = hasIcon ? 4 : 3
        let width = titleWidth + 4 + closeButtonSize + (itemCount - 1) * contentSpacing
            + tabHorizontalPadding + tabTrailingPadding + (hasIcon ? iconSize : 0)
        return min(max(width, 140), tabMaxWidth)
    }

    public static func barWidth(tabWidths: [CGFloat]) -> CGFloat {
        barLeadingPadding + tabWidths.reduce(0, +)
            + CGFloat(max(0, tabWidths.count - 1)) * tabSpacing + addButtonWidth
    }
}
