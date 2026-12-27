import SwiftUI
import UIKit

enum Theme {
    static let background = Color(hex: 0x101012)
    static let surface = Color(hex: 0x1C1C20)
    static let raised = Color(hex: 0x2A2A30)
    static let accent = Color(hex: 0x00E5CC)
    static let record = Color(hex: 0xFF4D5E)
    static let warning = Color(hex: 0xFFB020)
    static let text = Color.white
    static let secondaryText = Color(white: 0.64)

    static let spring = Animation.spring(response: 0.34, dampingFraction: 0.86)

    static let trackColors: [UInt32] = [0x00E5CC, 0x7C8CFF, 0xFF8A5C, 0xF062B8, 0xFFD23F, 0x5CD67F]
    static func trackColor(_ index: Int) -> UIColor { UIColor(hex: trackColors[index % trackColors.count]) }
}

extension Color {
    init(hex: UInt32) { self.init(uiColor: UIColor(hex: hex)) }
}

extension UIColor {
    convenience init(hex: UInt32) {
        self.init(red: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255, blue: CGFloat(hex & 0xFF) / 255, alpha: 1)
    }
}

@MainActor
enum Haptics {
    private static let selection = UISelectionFeedbackGenerator()
    private static let light = UIImpactFeedbackGenerator(style: .light)
    private static let medium = UIImpactFeedbackGenerator(style: .medium)
    private static let notice = UINotificationFeedbackGenerator()

    static func tick() { selection.selectionChanged() }
    static func tap() { light.impactOccurred() }
    static func thump() { medium.impactOccurred() }
    static func success() { notice.notificationOccurred(.success) }
    static func failure() { notice.notificationOccurred(.error) }
}

/// Gentle press feedback used by every custom button.
struct PressStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.94 : 1)
            .opacity(configuration.isPressed ? 0.75 : 1)
            .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
    }
}
