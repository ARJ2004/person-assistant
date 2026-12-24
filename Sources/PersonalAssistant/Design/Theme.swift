import AppKit
import SwiftUI

/// "Marked ledger": plain ruled surfaces and one marker colour. Yellow means it waits on you, and is used for nothing else.
enum Theme {
    static let window = color(0xF3F5F4, 0x161B19)
    static let sidebar = color(0xE8ECEA, 0x101413)
    static let panel = color(0xFDFEFD, 0x1D2422)
    static let selected = color(0xE3EDEC, 0x26302D)
    static let ink = color(0x17211E, 0xE8EEEB)
    static let second = color(0x46534E, 0xB3BFBA)
    static let third = color(0x56635E, 0x9CA9A4)
    static let line = color(0xD3DBD7, 0x323C38)
    static let control = color(0x7A8782, 0x74827C)
    static let link = color(0x0A5866, 0x84CCDA)
    static let good = color(0x1F5C45, 0x8FD0B4)
    static let risk = color(0x9C2F1C, 0xF39A87)
    static let code = color(0xEDF1EF, 0x252D2A)
    /// The marker. Text on it is always dark.
    static let marker = color(0xFFD84A, 0xFFD84A)
    static let onMarker = color(0x17211E, 0x17211E)
    static let markerSoft = color(0xFFF6D2, 0x373014)

    static func color(_ light: UInt32, _ dark: UInt32) -> Color {
        Color(nsColor: NSColor(name: nil) { appearance in
            let isDark = appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
            let value = isDark ? dark : light
            return NSColor(srgbRed: CGFloat(value >> 16 & 0xFF) / 255, green: CGFloat(value >> 8 & 0xFF) / 255,
                           blue: CGFloat(value & 0xFF) / 255, alpha: 1)
        })
    }
}

extension Font {
    static let screenTitle = Font.system(size: 24, weight: .semibold)
    static let startTitle = Font.system(size: 28, weight: .semibold)
    static let section = Font.system(size: 16, weight: .semibold)
    static let reading = Font.system(size: 14)
    static let readingStrong = Font.system(size: 14, weight: .semibold)
    static let control = Font.system(size: 13)
    static let controlStrong = Font.system(size: 13, weight: .semibold)
    static let small = Font.system(size: 12)
    static let smallStrong = Font.system(size: 12, weight: .semibold)
    /// The client's words, always in this face.
    static let client = Font.system(size: 16, design: .serif)
    static let code = Font.system(size: 12, design: .monospaced)
}
