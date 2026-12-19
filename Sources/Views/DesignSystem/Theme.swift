import SwiftUI
import AppKit

enum Theme {
    private static func dynamic(light: NSColor, dark: NSColor) -> Color {
        Color(nsColor: NSColor(name: nil) { appearance in
            appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? dark : light
        })
    }

    static let canvasNSColor = NSColor(name: nil) { appearance in
        appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            ? NSColor(calibratedRed: 0.086, green: 0.086, blue: 0.092, alpha: 1)
            : NSColor(calibratedRed: 1.0, green: 1.0, blue: 1.0, alpha: 1)
    }

    static let canvas = Color(nsColor: canvasNSColor)
    static let sidebar = dynamic(
        light: NSColor(calibratedRed: 0.968, green: 0.968, blue: 0.962, alpha: 1),
        dark: NSColor(calibratedRed: 0.068, green: 0.068, blue: 0.072, alpha: 1)
    )
    static let inspector = dynamic(
        light: NSColor(calibratedRed: 0.982, green: 0.982, blue: 0.978, alpha: 1),
        dark: NSColor(calibratedRed: 0.076, green: 0.076, blue: 0.081, alpha: 1)
    )
    static let card = dynamic(
        light: NSColor(calibratedRed: 1.0, green: 1.0, blue: 1.0, alpha: 1),
        dark: NSColor(calibratedRed: 0.118, green: 0.118, blue: 0.125, alpha: 1)
    )
    static let surface = dynamic(
        light: NSColor(calibratedRed: 0.955, green: 0.955, blue: 0.948, alpha: 1),
        dark: NSColor(calibratedRed: 0.155, green: 0.155, blue: 0.165, alpha: 1)
    )
    static let border = dynamic(
        light: NSColor.black.withAlphaComponent(0.07),
        dark: NSColor.white.withAlphaComponent(0.08)
    )
    static let borderStrong = dynamic(
        light: NSColor.black.withAlphaComponent(0.11),
        dark: NSColor.white.withAlphaComponent(0.14)
    )
    static let hover = dynamic(
        light: NSColor.black.withAlphaComponent(0.035),
        dark: NSColor.white.withAlphaComponent(0.055)
    )
    static let selected = dynamic(
        light: NSColor.black.withAlphaComponent(0.065),
        dark: NSColor.white.withAlphaComponent(0.10)
    )
    static let track = dynamic(
        light: NSColor.black.withAlphaComponent(0.06),
        dark: NSColor.white.withAlphaComponent(0.09)
    )
    static let ink = dynamic(
        light: NSColor(calibratedRed: 0.08, green: 0.08, blue: 0.075, alpha: 1),
        dark: NSColor(calibratedRed: 0.945, green: 0.945, blue: 0.935, alpha: 1)
    )
    static let muted = dynamic(
        light: NSColor(calibratedRed: 0.43, green: 0.43, blue: 0.41, alpha: 1),
        dark: NSColor(calibratedRed: 0.63, green: 0.63, blue: 0.61, alpha: 1)
    )
    static let subtle = dynamic(
        light: NSColor(calibratedRed: 0.61, green: 0.61, blue: 0.59, alpha: 1),
        dark: NSColor(calibratedRed: 0.46, green: 0.46, blue: 0.45, alpha: 1)
    )
    /// Primary pill background (deep obsidian in Light, crisp off-white in Dark).
    static let obsidian = dynamic(
        light: NSColor(calibratedRed: 0.09, green: 0.09, blue: 0.09, alpha: 1),
        dark: NSColor(calibratedRed: 0.94, green: 0.94, blue: 0.93, alpha: 1)
    )
    /// Foreground text on top of `Theme.obsidian`.
    static let obsidianFg = dynamic(
        light: NSColor.white,
        dark: NSColor(calibratedRed: 0.08, green: 0.08, blue: 0.08, alpha: 1)
    )
    static let live = Color(red: 0.16, green: 0.76, blue: 0.36)
    static let recordRed = Color(red: 0.93, green: 0.26, blue: 0.26)
    static let gpu = Color(red: 0.18, green: 0.72, blue: 0.42)
    static let cpu = Color(red: 0.08, green: 0.64, blue: 0.70)

    // Joyful color-pill accents (legible in both Light & Dark appearances)
    static let crimson = Color(red: 0.98, green: 0.14, blue: 0.23) // #FA233B (Crimson Red)
    static let rose    = Color(red: 1.0, green: 78.0 / 255.0, blue: 107.0 / 255.0) // #FF4E6B (Vibrant Rose Pink)
    static let pillIndigo = Color(red: 0.43, green: 0.42, blue: 0.91)
    static let pillBlue   = Color(red: 0.05, green: 0.52, blue: 0.95)
    static let pillGreen  = Color(red: 0.10, green: 0.73, blue: 0.36)
    static let pillAmber  = Color(red: 0.83, green: 0.49, blue: 0.02)
    static let pillPink   = Color(red: 0.81, green: 0.31, blue: 0.59)
    static let pillCoral  = Color(red: 0.86, green: 0.33, blue: 0.31)
    static let pillViolet = Color(red: 0.60, green: 0.35, blue: 0.88)

    static let confettiColors: [Color] = [
        pillIndigo, pillBlue, pillPink, pillGreen, pillAmber, pillCoral, pillViolet
    ]
}
