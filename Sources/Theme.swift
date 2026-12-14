import SwiftUI
import UIKit

enum Theme {
    static let accent = dynamic(light: 0xC2492A, dark: 0xF0794F)
    static let onAccent = dynamic(light: 0xFFFFFF, dark: 0x1F0D07)
    static let background = dynamic(light: 0xF8F4EF, dark: 0x151316)
    static let card = dynamic(light: 0xFFFFFF, dark: 0x221F24)
    static let soft = dynamic(light: 0xF3E6DF, dark: 0x33272A)
    static let code = dynamic(light: 0xF4F1ED, dark: 0x171518)

    private static func dynamic(light: UInt32, dark: UInt32) -> Color {
        Color(UIColor { traits in
            let hex = traits.userInterfaceStyle == .dark ? dark : light
            return UIColor(red: CGFloat((hex >> 16) & 0xFF) / 255,
                           green: CGFloat((hex >> 8) & 0xFF) / 255,
                           blue: CGFloat(hex & 0xFF) / 255,
                           alpha: 1)
        })
    }
}

extension View {
    func card(padding: CGFloat = 16) -> some View {
        self.padding(padding)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Theme.card, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
            .shadow(color: .black.opacity(0.05), radius: 10, y: 3)
    }
}

/// The one obvious next step on a screen.
struct BigButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var enabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.headline)
            .frame(maxWidth: .infinity, minHeight: 52)
            .foregroundStyle(Theme.onAccent)
            .background(Theme.accent, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            .opacity(enabled ? (configuration.isPressed ? 0.8 : 1) : 0.4)
    }
}

/// A smaller, quieter button.
struct PillStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.subheadline.weight(.semibold))
            .padding(.horizontal, 14)
            .frame(minHeight: 36)
            .foregroundStyle(Theme.accent)
            .background(Theme.soft, in: Capsule())
            .opacity(configuration.isPressed ? 0.7 : 1)
    }
}

enum Money {
    static func text(_ dollars: Double) -> String {
        if dollars > 0 && dollars < 0.01 { return "under $0.01" }
        return String(format: "$%.2f", dollars)
    }
}
