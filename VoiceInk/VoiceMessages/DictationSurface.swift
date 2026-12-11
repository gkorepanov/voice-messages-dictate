import SwiftUI

enum DictationPalette {
    private static func color(_ light: Int, _ dark: Int) -> Color {
        Color(nsColor: NSColor(name: nil) { appearance in
            let rgb = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? dark : light
            return NSColor(srgbRed: CGFloat(rgb >> 16) / 255, green: CGFloat(rgb >> 8 & 255) / 255,
                           blue: CGFloat(rgb & 255) / 255, alpha: 1)
        })
    }

    static let canvas = color(0xEFF7FE, 0x121A24)
    static let surface = color(0xFFFFFF, 0x1D2836)
    static let ink = color(0x152842, 0xF0F6FF)
    static let secondary = color(0x5D718A, 0xA7BCD3)
    static let blue = color(0x076AB8, 0x83CCFF)
    static let tint = color(0xE8F4FF, 0x263F56)
}

struct DictationPage<Content: View>: View {
    @ViewBuilder let content: () -> Content

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14, content: content)
                .frame(maxWidth: 624, alignment: .leading)
                .padding(20)
                .frame(maxWidth: .infinity)
        }
        .font(.system(size: 14))
        .foregroundStyle(DictationPalette.ink)
        .background(DictationPalette.canvas.ignoresSafeArea())
    }
}

struct DictationCard<Content: View>: View {
    @ViewBuilder let content: () -> Content

    var body: some View {
        VStack(alignment: .leading, spacing: 12, content: content)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 17)
            .padding(.vertical, 16)
            .background(DictationPalette.surface, in: RoundedRectangle(cornerRadius: 17))
    }
}

struct DictationButton: ButtonStyle {
    var filled = true
    @Environment(\.isEnabled) private var enabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 14, weight: .medium))
            .foregroundStyle(DictationPalette.blue)
            .padding(.horizontal, filled ? 11 : 6)
            .frame(minHeight: 32)
            .background(filled ? DictationPalette.tint : .clear, in: RoundedRectangle(cornerRadius: 10))
            .contentShape(Rectangle())
            .opacity(enabled ? (configuration.isPressed ? 0.6 : 1) : 0.45)
            .modifier(DictationHover())
    }
}

private struct DictationHover: ViewModifier {
    @State private var hovering = false

    func body(content: Content) -> some View {
        content.overlay(RoundedRectangle(cornerRadius: 10).fill(DictationPalette.blue.opacity(hovering ? 0.07 : 0))
            .allowsHitTesting(false))
            .onHover { hovering = $0 }
    }
}
