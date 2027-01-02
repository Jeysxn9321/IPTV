import SwiftUI
import UIKit

extension Color {
    init(hex: UInt32, _ alpha: Double = 1) {
        self.init(.sRGB, red: Double(hex >> 16 & 255) / 255, green: Double(hex >> 8 & 255) / 255,
                  blue: Double(hex & 255) / 255, opacity: alpha)
    }
    static let page = Color(hex: 0x000000)      // true black
    static let brand = Color(hex: 0xc6b8ff)     // ice violet
    static let onBrand = Color(hex: 0x17131f)   // text on a violet fill
    static let live = Color(hex: 0xff535f)      // LIVE and errors only
}

/// The same colours for the UIKit player.
enum Ink {
    static let brand = UIColor(Color.brand)
    static let onBrand = UIColor(Color.onBrand)
    static let header = UIColor(Color(hex: 0x0d0c11))
    static let tile = UIColor(Color(hex: 0x1a1920))
    static let playTile = UIColor(Color(hex: 0x332d4a))
    static let pressed = UIColor(Color(hex: 0x4c4470))
    static let glass = UIColor(Color(hex: 0x16151b, 0.78))
}

/// Graphite glass: blurred picture behind, a dark tint, a thin border that catches the light at the top.
private struct Glass<S: InsettableShape>: ViewModifier {
    let shape: S
    func body(content: Content) -> some View {
        content
            .background {
                shape.fill(.ultraThinMaterial)
                    .overlay(shape.fill(LinearGradient(colors: [Color(hex: 0x292832, 0.7), Color(hex: 0x101015, 0.8)],
                                                       startPoint: .topLeading, endPoint: .bottomTrailing)))
            }
            .overlay {
                shape.strokeBorder(LinearGradient(colors: [Color.white.opacity(0.28), Color.white.opacity(0.08)],
                                                  startPoint: .top, endPoint: .bottom), lineWidth: 0.7)
                    .allowsHitTesting(false)
            }
    }
}

extension View {
    func glass<S: InsettableShape>(_ shape: S) -> some View { modifier(Glass(shape: shape)) }
}

/// A button that gives way under the finger.
struct Press: ButtonStyle {
    var scale: CGFloat = 0.95
    @Environment(\.accessibilityReduceMotion) private var still
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed && !still ? scale : 1)
            .brightness(configuration.isPressed ? 0.12 : 0)
            .animation(still ? nil : .spring(response: 0.22, dampingFraction: 0.6), value: configuration.isPressed)
    }
}
