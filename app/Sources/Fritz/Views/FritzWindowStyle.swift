import FritzUI
import SwiftUI

typealias FritzWindowStyle = ModelsConfigurationStyle

extension FritzWindowStyle {
    static func settingsBackground(_ scheme: ColorScheme) -> Color {
        scheme == .dark ? contentBackground.mix(with: .indigo, by: 0.08, in: .device) : contentBackground
    }
}
