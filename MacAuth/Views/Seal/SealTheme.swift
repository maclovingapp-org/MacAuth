import AppKit
import CoreText
import MacAuthCore
import SwiftUI

/// The Sealed Stack look: cream envelope paper, red sealing wax and soft pressed
/// shadows, with a "night paper" version for dark mode. Every surface, control
/// and colour in MacAuth's own windows comes from here, so nothing falls back
/// to a standard macOS control.
enum Seal {
    // MARK: Colours

    static let desk = dynamic(light: 0xF3EBDD, dark: 0x17110F)
    static let paper = dynamic(light: 0xFBF6EC, dark: 0x241B19)
    static let paper2 = dynamic(light: 0xF3EADA, dark: 0x2B211E)
    static let paper3 = dynamic(light: 0xE9DCC4, dark: 0x332824)
    static let window = dynamic(light: 0xFBF7EF, dark: 0x211917)
    static let ink = dynamic(light: 0x3A1F1C, dark: 0xF4E8D8)
    static let ink2 = dynamic(light: 0x7A6355, dark: 0xBCA693)
    static let ink3 = dynamic(light: 0xA8917E, dark: 0x86715F)
    static let line = dynamic(light: 0xDDCDB0, dark: 0x3F312C)
    static let line2 = dynamic(light: 0xE8DBC3, dark: 0x352925)
    static let wax = dynamic(light: 0xD42F45, dark: 0xE5485D)
    static let waxDeep = dynamic(light: 0x8E1426, dark: 0xB0203A)
    static let waxSoft = dynamic(light: 0xF6D5D3, dark: 0x4A2228)
    /// The dimming behind sheets and dialogs.
    static let scrim = Color(nsColor: NSColor(name: nil) { appearance in
        isDark(appearance) ? NSColor.black.withAlphaComponent(0.55) : NSColor(hex: 0x3A1F1C, alpha: 0.3)
    })
    /// The pressed track of a switch that is off.
    static let track = dynamic(light: 0xE4D6BC, dark: 0x4A3A34)
    static let good = dynamic(light: 0x3E8A5A, dark: 0x6DBB86)
    static let caution = dynamic(light: 0xB7791F, dark: 0xE0A64A)
    static let shadow = Color(nsColor: NSColor(name: nil) { appearance in
        isDark(appearance) ? NSColor.black.withAlphaComponent(0.35) : NSColor(hex: 0x5A281E, alpha: 0.16)
    })
    static let shadowStrong = Color(nsColor: NSColor(name: nil) { appearance in
        isDark(appearance) ? NSColor.black.withAlphaComponent(0.6) : NSColor(hex: 0x5A281E, alpha: 0.32)
    })
    /// The highlight along the top edge of a raised paper surface.
    static let sheen = Color(nsColor: NSColor(name: nil) { appearance in
        NSColor.white.withAlphaComponent(isDark(appearance) ? 0.05 : 0.45)
    })

    /// Envelope paper tints, picked per account from its name.
    enum Tint: Int, CaseIterable {
        case cream, rose, sage, ochre, blue

        var fill: Color {
            switch self {
            case .cream: Seal.dynamic(light: 0xFBF4E4, dark: 0x2C2320)
            case .rose: Seal.dynamic(light: 0xF6DAD5, dark: 0x3A2427)
            case .sage: Seal.dynamic(light: 0xDDE7D3, dark: 0x25302A)
            case .ochre: Seal.dynamic(light: 0xF5E4B6, dark: 0x372D1C)
            case .blue: Seal.dynamic(light: 0xDCE3EC, dark: 0x232B36)
            }
        }

        /// The darker shade used for the envelope flap and lines on this paper.
        var flap: Color {
            switch self {
            case .cream: Seal.dynamic(light: 0xEADFC8, dark: 0x231B19)
            case .rose: Seal.dynamic(light: 0xE9C2BB, dark: 0x2E1C1F)
            case .sage: Seal.dynamic(light: 0xC6D5BA, dark: 0x1D2621)
            case .ochre: Seal.dynamic(light: 0xE6D093, dark: 0x2B2316)
            case .blue: Seal.dynamic(light: 0xC3CEDC, dark: 0x1B212A)
            }
        }
    }

    /// Sealing-wax colours. Red is MacAuth's own; the others only tell accounts apart.
    enum WaxColor: Int, CaseIterable {
        case red, oxblood, forest, navy, gold, plum

        var base: NSColor {
            switch self {
            case .red: NSColor(hex: 0xD42F45)
            case .oxblood: NSColor(hex: 0x9C1C2E)
            case .forest: NSColor(hex: 0x2F6B4F)
            case .navy: NSColor(hex: 0x2B4A7A)
            case .gold: NSColor(hex: 0xC9962E)
            case .plum: NSColor(hex: 0x6F3A6B)
            }
        }
    }

    /// The wax and paper for an account, always derived from its name so it is the
    /// same on every launch and every Mac.
    static func look(for name: String) -> (wax: WaxColor, tint: Tint) {
        let index = AccountStyle.deterministic(for: name).paletteIndex
        return (WaxColor.allCases[index % WaxColor.allCases.count], Tint.allCases[(index / 2) % Tint.allCases.count])
    }

    // MARK: Type

    /// Instrument Serif (bundled) for titles, account names and seal letters.
    static func serif(_ size: CGFloat, relativeTo style: Font.TextStyle = .body) -> Font {
        .custom(serifName, size: size, relativeTo: style)
    }

    /// SF Rounded with tabular digits, for codes.
    static func code(_ size: CGFloat) -> Font {
        .system(size: size, weight: .semibold, design: .rounded).monospacedDigit()
    }

    static func sans(_ size: CGFloat, weight: Font.Weight = .regular) -> Font {
        .system(size: size, weight: weight)
    }

    static let serifName = "InstrumentSerif-Regular"

    /// Registers the bundled fonts for this process. Call once at launch.
    static func registerFonts() {
        let urls = (Bundle.main.urls(forResourcesWithExtension: "ttf", subdirectory: nil) ?? [])
            + (Bundle.main.urls(forResourcesWithExtension: "ttf", subdirectory: "Fonts") ?? [])
        guard !urls.isEmpty else { return }
        CTFontManagerRegisterFontURLs(urls as CFArray, .process, true, nil)
    }

    // MARK: Metrics

    /// The main window is one narrow stack of envelopes.
    static let windowWidth: CGFloat = 440
    static let cardRadius: CGFloat = 24
    static let controlRadius: CGFloat = 12
    static let gutter: CGFloat = 20
    /// How far each envelope tucks under the one in front of it.
    static let cardOverlap: CGFloat = 40

    // MARK: Helpers

    static func dynamic(light: UInt32, dark: UInt32) -> Color {
        Color(nsColor: NSColor(name: nil) { appearance in
            NSColor(hex: isDark(appearance) ? dark : light)
        })
    }

    static func isDark(_ appearance: NSAppearance) -> Bool {
        appearance.bestMatch(from: [.aqua, .darkAqua, .accessibilityHighContrastAqua, .accessibilityHighContrastDarkAqua])
            .map { $0 == .darkAqua || $0 == .accessibilityHighContrastDarkAqua } ?? false
    }
}

extension NSColor {
    convenience init(hex: UInt32, alpha: CGFloat = 1) {
        self.init(
            srgbRed: CGFloat((hex >> 16) & 0xFF) / 255,
            green: CGFloat((hex >> 8) & 0xFF) / 255,
            blue: CGFloat(hex & 0xFF) / 255,
            alpha: alpha
        )
    }

    /// Mixes toward white (positive) or black (negative).
    func shaded(_ amount: CGFloat) -> NSColor {
        guard let rgb = usingColorSpace(.sRGB) else { return self }
        func mix(_ value: CGFloat) -> CGFloat { amount > 0 ? value + (1 - value) * amount : value * (1 + amount) }
        return NSColor(srgbRed: mix(rgb.redComponent), green: mix(rgb.greenComponent), blue: mix(rgb.blueComponent), alpha: rgb.alphaComponent)
    }
}

extension View {
    /// A raised sheet of paper: fill, a sheen along the top edge and a soft shadow.
    func paperCard(_ fill: Color = Seal.paper, radius: CGFloat = 18, elevation: CGFloat = 1) -> some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        return background {
            shape.fill(fill)
                .overlay(shape.strokeBorder(Seal.sheen, lineWidth: 1).mask(LinearGradient(colors: [.black, .clear], startPoint: .top, endPoint: .center)))
                .shadow(color: Seal.shadow, radius: 1 * elevation, y: 1 * elevation)
                .shadow(color: Seal.shadow.opacity(0.7), radius: 10 * elevation, y: 6 * elevation)
        }
    }

    /// A recessed well, for text fields and the search field.
    func pressedWell(radius: CGFloat = Seal.controlRadius, fill: Color = Seal.paper2) -> some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        return background {
            shape.fill(fill)
                .overlay(shape.stroke(Seal.shadow, lineWidth: 1).blur(radius: 1.2).offset(y: 1).mask(shape))
                .overlay(shape.strokeBorder(Seal.line.opacity(0.6), lineWidth: 0.5))
        }
    }

    /// Spring animation that becomes a plain fade under Reduce Motion.
    func softAnimation<V: Equatable>(_ value: V, reduceMotion: Bool) -> some View {
        animation(reduceMotion ? .easeInOut(duration: 0.15) : .spring(response: 0.38, dampingFraction: 0.86), value: value)
    }
}

/// The app's own icon, read from its bundle.
struct AppIconImage: View {
    var size: Double

    var body: some View {
        Image(nsImage: NSApp.applicationIconImage)
            .resizable()
            .interpolation(.high)
            .frame(width: size, height: size)
            .accessibilityHidden(true)
    }
}
