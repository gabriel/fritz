import AppKit

/// Shared window surfaces without the tab and split-pane controllers.
public enum BonsplitColors {
    // Keep the selected tab and its content brighter than the surrounding strip
    // in light appearance. Overflow masks use the same strip color.
    public static let stripBackground = adaptiveColor(light: 0xebebeb, dark: 0x181818)
    public static let selectedBackground = adaptiveColor(light: 0xf7f7f7, dark: 0x262626)
    public static let hoverBackground = adaptiveColor(light: 0xf1f1f1, dark: 0x222222)
    public static let iconForeground = adaptiveColor(light: 0x4f729e, dark: 0x8cacd8)
    public static let foreground = adaptiveColor(light: 0x242424, dark: 0xececec)
    public static let separator = adaptiveColor(light: 0xc4c4c4, dark: 0x3a3a3a)

    private static func adaptiveColor(light: UInt32, dark: UInt32) -> NSColor {
        NSColor(name: nil) { appearance in
            let rgb = appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? dark : light
            return NSColor(
                srgbRed: CGFloat((rgb >> 16) & 255) / 255,
                green: CGFloat((rgb >> 8) & 255) / 255,
                blue: CGFloat(rgb & 255) / 255,
                alpha: 1
            )
        }
    }
}
