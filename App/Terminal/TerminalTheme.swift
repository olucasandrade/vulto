import SwiftUI

enum TerminalTheme: String, CaseIterable, Identifiable {
    case vulto, graphite, fjord, ember, moss

    var id: String { rawValue }

    var name: String {
        switch self {
        case .vulto: "Vulto"
        case .graphite: "Graphite"
        case .fjord: "Fjord"
        case .ember: "Ember"
        case .moss: "Moss"
        }
    }

    var subtitle: String {
        switch self {
        case .vulto: "Lavender ink"
        case .graphite: "Grayscale"
        case .fjord: "Glacier blue"
        case .ember: "Copper warmth"
        case .moss: "Forest green"
        }
    }

    struct Colors {
        let canvas, panel, control, line, text, muted, accent, selection, success: UInt32
    }

    var colors: Colors {
        switch self {
        case .vulto: Colors(canvas: 0x0C0B12, panel: 0x14121B, control: 0x1C1924, line: 0x292635, text: 0xEDEBF4,
                            muted: 0xA59FB2, accent: 0xC3ADF8, selection: 0x43345F, success: 0x8DDBB0)
        case .graphite: Colors(canvas: 0x121212, panel: 0x1A1A1A, control: 0x222222, line: 0x333333, text: 0xEAEAEA,
                               muted: 0xABABAB, accent: 0xD0D0D0, selection: 0x424242, success: 0xC4C4C4)
        case .fjord: Colors(canvas: 0x0D151C, panel: 0x14202A, control: 0x1B2936, line: 0x2B4052, text: 0xE5F0F8,
                            muted: 0x9EB4C8, accent: 0x91C8FF, selection: 0x294D70, success: 0x91DCC7)
        case .ember: Colors(canvas: 0x1A1310, panel: 0x231915, control: 0x2D211B, line: 0x48362C, text: 0xF3E9E0,
                            muted: 0xC1A99A, accent: 0xF0B384, selection: 0x57382C, success: 0xB7CB91)
        case .moss: Colors(canvas: 0x101711, panel: 0x172118, control: 0x1F2C20, line: 0x304332, text: 0xE5EFE2,
                           muted: 0xA8BCA5, accent: 0xB6DDA1, selection: 0x344E34, success: 0x9DD7A2)
        }
    }

    var ghosttyConfiguration: String {
        let c = colors
        let ansi: [UInt32] = self == .graphite
            ? [0x292929, 0xABABAB, 0xC4C4C4, 0xCACACA, 0xB7B7B7, 0xD0D0D0, 0xC0C0C0, 0xDEDEDE,
               0x858585, 0xBBBBBB, 0xD4D4D4, 0xDBDBDB, 0xCBCBCB, 0xE0E0E0, 0xCECECE, 0xF0F0F0]
            : [c.control, 0xEF9AA9, c.success, 0xE5C789, 0x94B7EF, c.accent, 0x89C8D4, c.text,
               c.muted, 0xFFB0BD, 0xB6E7B9, 0xF9DFA6, 0xB2D0FF, 0xD7C5FF, 0xA7E2EB, 0xF5F2F8]
        let roles = [
            ("background", c.canvas), ("foreground", c.text), ("cursor-color", c.accent), ("cursor-text", c.canvas),
            ("selection-background", c.selection), ("selection-foreground", c.text),
        ]
        return (roles.map { "\($0.0) = \(Self.hex($0.1))" }
                + ansi.enumerated().map { "palette = \($0.offset)=\(Self.hex($0.element))" }).joined(separator: "\n") + "\n"
    }

    static func color(_ hex: UInt32) -> Color {
        Color(.sRGB, red: Double((hex >> 16) & 255) / 255,
              green: Double((hex >> 8) & 255) / 255, blue: Double(hex & 255) / 255)
    }

    private static func hex(_ value: UInt32) -> String { String(format: "#%06x", value) }
}
