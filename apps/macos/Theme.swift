import SwiftUI

enum Palette {
    static let primary = rgb(0x806447)
    static let primaryHover = rgb(0x594532)
    static let secondary = rgb(0xD0B68C)
    static let background = rgb(0xF3EEE3)
    static let surface = rgb(0xFAF8F3)
    static let border = rgb(0xE3D9C8)
    static let text = rgb(0x30271F)
    static let textMuted = rgb(0x82776A)

    struct Status {
        let icon: String
        let color: Color
        let background: Color

        static let success = Status(icon: "checkmark.circle.fill", color: rgb(0x527A55), background: rgb(0xE6EDE3))
        static let warning = Status(icon: "exclamationmark.triangle.fill", color: rgb(0xB58A3C), background: rgb(0xF5ECD9))
        static let error = Status(icon: "exclamationmark.circle.fill", color: rgb(0xB84F45), background: rgb(0xF5E3DE))
        static let recording = Status(icon: "record.circle.fill", color: error.color, background: error.background)
        static let paused = Status(icon: "pause.circle.fill", color: warning.color, background: warning.background)
        static let info = Status(icon: "info.circle.fill", color: rgb(0x607D8B), background: rgb(0xE5ECEF))
    }

    private static func rgb(_ hex: UInt32) -> Color {
        Color(.sRGB, red: Double(hex >> 16) / 255, green: Double((hex >> 8) & 255) / 255,
              blue: Double(hex & 255) / 255)
    }
}

extension View {
    func muesliTheme() -> some View {
        foregroundStyle(Palette.text)
            .tint(Palette.primary)
            .background(Palette.background)
            .preferredColorScheme(.light)
    }

    func oatSurface() -> some View {
        let shape = RoundedRectangle(cornerRadius: 10)
        return background(Palette.surface, in: shape)
            .overlay(shape.strokeBorder(Palette.border).allowsHitTesting(false))
    }

    func notice(_ status: Palette.Status) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 7) {
            Image(systemName: status.icon).foregroundStyle(status.color).accessibilityHidden(true)
            self.foregroundStyle(Palette.text)
        }
        .padding(.horizontal, 9).padding(.vertical, 6)
        .background(status.background, in: RoundedRectangle(cornerRadius: 8))
    }
}

struct PrimaryButtonStyle: ButtonStyle {
    var fill = Palette.primary
    @Environment(\.isEnabled) private var enabled
    @State private var hovering = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .fontWeight(.semibold)
            .foregroundStyle(Palette.surface)
            .padding(.horizontal, 12).padding(.vertical, 6)
            .background(hovering || configuration.isPressed ? Palette.primaryHover : fill,
                        in: RoundedRectangle(cornerRadius: 8))
            .opacity(enabled ? 1 : 0.5)
            .onHover { hovering = $0 }
    }
}

struct Wordmark: View {
    static let icon = NSImage(named: "AppIcon") ?? NSApp.applicationIconImage!

    var body: some View {
        HStack(spacing: 6) {
            Image(nsImage: Self.icon).renderingMode(.original)
                .resizable().frame(width: 32, height: 32)
                .overlay(RoundedRectangle(cornerRadius: 7).strokeBorder(Palette.border))
                .accessibilityHidden(true)
            Text("muesli")
                .font(.system(size: 24, weight: .bold, design: .rounded))
                .tracking(-0.7)
                .foregroundStyle(Palette.primary)
        }
    }
}
