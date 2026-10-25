import SwiftUI

enum Theme {
    static let background = Color(red: 0.043, green: 0.043, blue: 0.055)
    static let surface = Color(white: 1, opacity: 0.06)
    static let surfaceStrong = Color(white: 1, opacity: 0.12)
    static let line = Color(white: 1, opacity: 0.1)
    static let muted = Color(white: 0.62)
    static let accent = Color(red: 0.36, green: 0.47, blue: 1.0)

    /// A steady colour per name, for artwork that hasn't loaded or doesn't exist.
    static func tile(_ name: String) -> Color {
        let hash = name.unicodeScalars.reduce(UInt32(7)) { ($0 &* 31) &+ $1.value }
        return Color(hue: Double(hash % 360) / 360, saturation: 0.35, brightness: 0.32)
    }
}

extension View {
    func screenBackground() -> some View { background(Theme.background.ignoresSafeArea()) }
}

enum Format {
    static func runtime(_ seconds: Double) -> String {
        let total = Int(seconds.rounded())
        guard total > 0 else { return "" }
        let hours = total / 3600, minutes = (total / 60) % 60
        return hours > 0 ? "\(hours)h \(minutes)m" : "\(minutes)m"
    }

    static func clock(_ seconds: Double) -> String {
        let total = max(0, Int(seconds.rounded()))
        let h = total / 3600, m = (total / 60) % 60, s = total % 60
        return h > 0 ? String(format: "%d:%02d:%02d", h, m, s) : String(format: "%d:%02d", m, s)
    }

    private static let time: DateFormatter = {
        let f = DateFormatter()
        f.timeStyle = .short
        f.dateStyle = .none
        return f
    }()

    static func time(_ date: Date) -> String { time.string(from: date) }

    static func shortDay(_ date: Date) -> String {
        let f = DateFormatter()
        f.setLocalizedDateFormatFromTemplate("MMMd")
        return f.string(from: date)
    }

    static func weekday(_ date: Date) -> String {
        let f = DateFormatter()
        f.setLocalizedDateFormatFromTemplate("EEE")
        return f.string(from: date)
    }

    static func day(_ date: Date) -> String {
        let f = DateFormatter()
        f.setLocalizedDateFormatFromTemplate("EEEMMMd")
        return f.string(from: date)
    }
}
