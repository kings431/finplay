import SwiftUI

/// The look the app wears: Apple TV (frosted glass, the default), Dark, Light, or System.
enum Look: String, CaseIterable, Identifiable {
    case tv, dark, light, system
    var id: String { rawValue }
    var label: String { switch self { case .tv: "Apple TV"; case .dark: "Dark"; case .light: "Light"; case .system: "System" } }
    var hint: String {
        switch self {
        case .tv: "Frosted glass, big artwork"
        case .dark: "Black with blue accents"
        case .light: "Bright and clean"
        case .system: "Follows your device's light or dark mode"
        }
    }
    var colorScheme: ColorScheme? { switch self { case .light: .light; case .system: nil; default: .dark } }
}

@Observable
final class Appearance {
    static let shared = Appearance()
    var look: Look { didSet { UserDefaults.standard.set(look.rawValue, forKey: "look") } }
    private init() { look = Look(rawValue: UserDefaults.standard.string(forKey: "look") ?? "") ?? .tv }
    var glass: Bool { look == .tv }
}

enum Theme {
    private static func pick(dark: Color, light: Color) -> Color {
        Color(uiColor: UIColor { trait in
            let look = Appearance.shared.look
            let isLight = look == .light || (look == .system && trait.userInterfaceStyle == .light)
            return UIColor(isLight ? light : dark)
        })
    }

    private static func rgb(_ r: Double, _ g: Double, _ b: Double, _ a: Double = 1) -> Color { Color(red: r / 255, green: g / 255, blue: b / 255, opacity: a) }

    private static var tv: Bool { Appearance.shared.look == .tv }

    static var background: Color { pick(dark: tv ? rgb(15, 15, 18) : .black, light: rgb(245, 245, 247)) }
    /// Fills for chips, cards and inputs: frosted glass in the Apple TV look, a soft tint otherwise.
    static var surface: AnyShapeStyle { glass ? AnyShapeStyle(.ultraThinMaterial) : AnyShapeStyle(flatSurface) }
    static var flatSurface: Color { pick(dark: Color(white: 1, opacity: tv ? 0.09 : 0.06), light: Color(white: 0, opacity: 0.05)) }
    static var surfaceStrong: AnyShapeStyle { glass ? AnyShapeStyle(.thinMaterial) : AnyShapeStyle(flatStrong) }
    static var flatStrong: Color { pick(dark: Color(white: 1, opacity: tv ? 0.16 : 0.12), light: Color(white: 0, opacity: 0.09)) }
    private static var glass: Bool { Appearance.shared.glass }
    static var line: Color { pick(dark: Color(white: 1, opacity: tv ? 0.12 : 0.1), light: Color(white: 0, opacity: 0.1)) }
    static var muted: Color { pick(dark: tv ? rgb(152, 152, 159) : Color(white: 0.62), light: rgb(110, 110, 115)) }
    static var accent: Color { pick(dark: tv ? rgb(245, 245, 247) : rgb(79, 91, 255), light: rgb(59, 71, 230)) }
    /// Text and icons that sit on a solid accent fill.
    static var accentFg: Color { pick(dark: tv ? .black : .white, light: .white) }
    /// Main text outside of artwork.
    static var text: Color { pick(dark: rgb(244, 244, 245), light: rgb(29, 29, 31)) }
    static var textSoft: Color { pick(dark: Color(white: 1, opacity: 0.78), light: Color(white: 0, opacity: 0.7)) }
    /// A selected chip or button: inverted against the page.
    static var invert: Color { pick(dark: rgb(245, 245, 247), light: rgb(29, 29, 31)) }
    static var invertFg: Color { pick(dark: .black, light: .white) }

    /// A steady colour per name, for artwork that hasn't loaded or doesn't exist.
    static func tile(_ name: String) -> Color {
        let hash = name.unicodeScalars.reduce(UInt32(7)) { ($0 &* 31) &+ $1.value }
        let hue = Double(hash % 360) / 360
        return pick(dark: Color(hue: hue, saturation: 0.35, brightness: 0.32), light: Color(hue: hue, saturation: 0.22, brightness: 0.84))
    }
}

/// Background for grouped list rows: glass in the Apple TV look, a solid card otherwise.
struct RowBackground: View {
    var body: some View {
        if Appearance.shared.glass { Rectangle().fill(.ultraThinMaterial) }
        else { Rectangle().fill(Color(uiColor: UIColor { $0.userInterfaceStyle == .light ? UIColor.white : UIColor(white: 0.11, alpha: 1) })) }
    }
}

struct ScreenBackground: View {
    var body: some View {
        ZStack {
            Theme.background
            if Appearance.shared.glass {
                RadialGradient(colors: [Color(red: 0.47, green: 0.55, blue: 1).opacity(0.30), .clear], center: UnitPoint(x: 0.25, y: 0), startRadius: 0, endRadius: 520)
                RadialGradient(colors: [Color(red: 0.55, green: 0.3, blue: 0.9).opacity(0.16), .clear], center: UnitPoint(x: 1, y: 0.15), startRadius: 0, endRadius: 420)
            }
        }
    }
}

extension View {
    func screenBackground() -> some View { background(ScreenBackground().ignoresSafeArea()) }

    /// Frosted glass in the Apple TV look, a plain surface otherwise.
    @ViewBuilder
    func glassCard(cornerRadius: CGFloat = 16) -> some View {
        if Appearance.shared.glass {
            background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous).stroke(LinearGradient(colors: [.white.opacity(0.28), .white.opacity(0.05)], startPoint: .top, endPoint: .bottom), lineWidth: 1))
        } else {
            background(Theme.surface, in: RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
        }
    }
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
