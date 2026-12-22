import SwiftUI
import CoreText

/// Design tokens ported from `frontend/src/theme/theme.js` (Chakra UI theme).
public enum Theme {
    // MARK: Colors

    public enum Colors {
        // Brand (primary blue)
        public static let brand25 = Color(hex: 0xF6F9FF)
        public static let brand50 = Color(hex: 0xD5E2FF)
        public static let brand100 = Color(hex: 0xAAC5FF)
        public static let brand200 = Color(hex: 0x80A9FF) // accent
        public static let brand300 = Color(hex: 0x558CFF) // primary
        public static let brand400 = Color(hex: 0x2B6FFF)
        public static let brand500 = Color(hex: 0x0A52FF) // logo, solid buttons, user bubbles
        public static let brand600 = Color(hex: 0x0042CC)
        public static let brand700 = Color(hex: 0x003199)
        public static let brand800 = Color(hex: 0x002166)
        public static let brand900 = Color(hex: 0x001033)

        public static let primary = brand300
        public static let accent = brand200

        // Gray
        public static let gray50 = Color(hex: 0xFAFAFA)
        public static let gray100 = Color(hex: 0xEEEEEE)
        public static let gray200 = Color(hex: 0xDDDDDD)
        public static let gray300 = Color(hex: 0xCCCCCC)
        public static let gray400 = Color(hex: 0xAAAAAA)
        public static let gray500 = Color(hex: 0x999999)
        public static let gray600 = Color(hex: 0x666666) // Graphite: 5.5:1 on Paper
        public static let gray700 = Color(hex: 0x555555)
        public static let gray800 = Color(hex: 0x333333)
        public static let gray900 = Color(hex: 0x111111)

        // Status
        public static let red100 = Color(hex: 0xFAEAEC)
        public static let red500 = Color(hex: 0xE7A0AC)
        public static let red800 = Color(hex: 0xCA2E48) // destructive buttons
        public static let green100 = Color(hex: 0xDBF5D6)
        public static let green500 = Color(hex: 0x4DCC34)
        public static let blue100 = Color(hex: 0xE1F0F7)
        public static let blue500 = Color(hex: 0x78BBDD)
        public static let yellow100 = Color(hex: 0xF4EED2)
        public static let green600 = Color(hex: 0x3EA32A)

        /// Highlighter yellow: the one non-blue, non-gray color in the chrome,
        /// reserved for text the user highlighted. `100` is the resting fill;
        /// `200` one step deeper for active/flash states and quote edges.
        public static let highlight100 = Color(hex: 0xFFF3B0)
        public static let highlight200 = Color(hex: 0xFFE98A)

        public static let white = Color.white
        public static let black = Color.black

        /// Default body text color (Chakra `gray.800`).
        public static let text = gray800
        public static let textMuted = gray600
        public static let border = gray200
        public static let borderLight = gray100
        public static let focusRing = brand200
    }

    // MARK: Radii (Chakra)

    public enum Radius {
        public static let sm: CGFloat = 2
        public static let md: CGFloat = 6
        public static let lg: CGFloat = 8
        public static let xl: CGFloat = 12
        public static let xxl: CGFloat = 16
        public static let xxxl: CGFloat = 24
    }

    // MARK: Spacing (Chakra unit = 4pt)

    public enum Spacing {
        public static func unit(_ n: CGFloat) -> CGFloat { n * 4 }
        public static let s1: CGFloat = 4
        public static let s2: CGFloat = 8
        public static let s3: CGFloat = 12
        public static let s4: CGFloat = 16
        public static let s5: CGFloat = 20
        public static let s6: CGFloat = 24
        public static let s8: CGFloat = 32
        public static let s10: CGFloat = 40
        public static let s12: CGFloat = 48
        public static let s16: CGFloat = 64
    }

    // MARK: Layout constants

    public enum Layout {
        /// `HEADER_HEIGHT` = 4rem
        public static let headerHeight: CGFloat = 64
        /// `HEADER_HEIGHT_MOBILE` = 3.5rem (below the sidebar breakpoint)
        public static let headerHeightCompact: CGFloat = 56
        /// Link view sticky toolbar = 3rem
        public static let toolbarHeight: CGFloat = 48
        /// 18rem
        public static let sidebarWidth: CGFloat = 288
        /// 25rem
        public static let chatWidth: CGFloat = 400
        /// Notebook column = 20rem
        public static let notebookWidth: CGFloat = 320
        /// Detail page content column = 50rem
        public static let detailMaxWidth: CGFloat = 800
        /// `.prose` reading column ≈ 65ch
        public static let proseMaxWidth: CGFloat = 640
        /// 5xl container = 64rem
        public static let contentMaxWidth: CGFloat = 1024
        /// Link tile height 18rem
        public static let tileHeight: CGFloat = 288
        /// Tile cover image height 10rem
        public static let tileCoverHeight: CGFloat = 160
        /// Condensed row height
        public static let condensedRowHeight: CGFloat = 40
        /// Button heights
        public static let buttonHeight: CGFloat = 40
        public static let buttonHeightSm: CGFloat = 32
        public static let buttonHeightXs: CGFloat = 24
        /// 36ch at 16px ≈ 36 * 8.9
        public static let authFormMaxWidth: CGFloat = 340
        /// Detail cover image height 22rem (14rem on phones)
        public static let detailCoverHeight: CGFloat = 352
        public static let detailCoverHeightCompact: CGFloat = 224
    }

    // MARK: Shadows

    public enum Shadow {
        /// Chakra `shadow.sm` = `0 1 2 rgba(0,0,0,0.05)`
        public static let smColor = Color.black.opacity(0.05)
        public static let smRadius: CGFloat = 1
        public static let smY: CGFloat = 1
        /// FloatingPill: `rgba(0,0,0,0.1) 0 0 24 -2`
        public static let pillColor = Color.black.opacity(0.10)
        public static let pillRadius: CGFloat = 12
        /// Panel glow for things that float (menus, popovers): `rgba(0,0,0,0.1) 0 8 24 -4`
        public static let floatColor = Color.black.opacity(0.10)
        public static let floatRadius: CGFloat = 12
        public static let floatY: CGFloat = 8
    }

    // MARK: Cover gradient palette (CoverImage.jsx)

    public static let coverGradientColors: [Color] = CoverGradient.palette.map { Color(hex: $0) }

    // MARK: Fonts

    public enum FontName {
        public static let regular = "Inter-Regular"
        public static let medium = "Inter-Medium"
        public static let semibold = "Inter-SemiBold"
        public static let bold = "Inter-Bold"
        public static let light = "Inter-Light"
        public static let italic = "Inter-Italic"
    }

    public enum Fonts {
        /// Body 16pt
        public static let base: CGFloat = 16
        public static let sm: CGFloat = 14
        public static let xs: CGFloat = 12
        public static let lg: CGFloat = 18
        public static let xl: CGFloat = 20
        public static let xxl: CGFloat = 24
        public static let xxxl: CGFloat = 30
        public static let xxxxl: CGFloat = 36
        /// Sidebar buttons: `sm`
        public static let sidebar: CGFloat = 14
        /// Sidebar section headers 0.6875rem
        public static let sidebarHeader: CGFloat = 11
    }

    private static let fontsRegistered = Locked(false)

    /// Registers the bundled Inter font files with CoreText so `Font.custom` works
    /// in the app and in extensions. Safe to call repeatedly.
    public static func registerFonts() {
        guard !fontsRegistered.get() else { return }
        fontsRegistered.set(true)
        guard let dir = kitResourceBundle.url(forResource: "Fonts", withExtension: nil) else { return }
        guard let files = try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil) else { return }
        for file in files where file.pathExtension.lowercased() == "ttf" {
            CTFontManagerRegisterFontsForURL(file as CFURL, .process, nil)
        }
    }

    /// Whether the Inter family is available (after `registerFonts()`).
    public static var hasInter: Bool {
        #if canImport(UIKit)
        return UIFont(name: FontName.regular, size: 12) != nil
        #elseif canImport(AppKit)
        return NSFont(name: FontName.regular, size: 12) != nil
        #else
        return false
        #endif
    }
}

#if canImport(UIKit)
import UIKit
#elseif canImport(AppKit)
import AppKit
#endif

// MARK: - Color helpers

public extension Color {
    /// Creates a color from a 24-bit RGB hex value.
    init(hex: UInt32, opacity: Double = 1) {
        let r = Double((hex >> 16) & 0xFF) / 255
        let g = Double((hex >> 8) & 0xFF) / 255
        let b = Double(hex & 0xFF) / 255
        self.init(.sRGB, red: r, green: g, blue: b, opacity: opacity)
    }

    /// Creates a color from a CSS hex string like `#E53E3E`.
    init?(hexString: String) {
        var s = hexString.trimmingCharacters(in: .whitespacesAndNewlines)
        if s.hasPrefix("#") { s.removeFirst() }
        guard s.count == 6, let v = UInt32(s, radix: 16) else { return nil }
        self.init(hex: v)
    }
}

// MARK: - Font helpers

public extension Font {
    /// Inter at the given size and weight, falling back to the system font when
    /// Inter isn't registered. Scales with Dynamic Type relative to `textStyle`.
    static func inter(_ size: CGFloat, weight: Font.Weight = .regular, relativeTo textStyle: Font.TextStyle = .body) -> Font {
        let name: String
        switch weight {
        case .bold, .heavy, .black: name = Theme.FontName.bold
        case .semibold: name = Theme.FontName.semibold
        case .medium: name = Theme.FontName.medium
        case .light, .thin, .ultraLight: name = Theme.FontName.light
        default: name = Theme.FontName.regular
        }
        if Theme.hasInter {
            return .custom(name, size: size, relativeTo: textStyle)
        }
        return .system(size: size, weight: weight)
    }

    static var lsBody: Font { .inter(Theme.Fonts.base) }
    static var lsBodyMedium: Font { .inter(Theme.Fonts.base, weight: .medium) }
    static var lsBodySemibold: Font { .inter(Theme.Fonts.base, weight: .semibold) }
    static var lsSm: Font { .inter(Theme.Fonts.sm, relativeTo: .subheadline) }
    static var lsSmMedium: Font { .inter(Theme.Fonts.sm, weight: .medium, relativeTo: .subheadline) }
    static var lsSmSemibold: Font { .inter(Theme.Fonts.sm, weight: .semibold, relativeTo: .subheadline) }
    static var lsXs: Font { .inter(Theme.Fonts.xs, relativeTo: .caption) }
    static var lsXsMedium: Font { .inter(Theme.Fonts.xs, weight: .medium, relativeTo: .caption) }
    static var lsXsBold: Font { .inter(Theme.Fonts.xs, weight: .bold, relativeTo: .caption) }
    /// Heading `md` (1.25rem semibold)
    static var lsHeadingMd: Font { .inter(Theme.Fonts.xl, weight: .bold, relativeTo: .title3) }
    /// Heading `sm` (1rem)
    static var lsHeadingSm: Font { .inter(Theme.Fonts.base, weight: .bold, relativeTo: .headline) }
    /// Heading `lg` (1.5rem)
    static var lsHeadingLg: Font { .inter(Theme.Fonts.xxl, weight: .bold, relativeTo: .title2) }
    /// Heading `xl` / page titles (1.875rem)
    static var lsHeadingXl: Font { .inter(Theme.Fonts.xxxl, weight: .bold, relativeTo: .title) }
    /// H1 on link detail (2.25rem)
    static var lsHeadingXxl: Font { .inter(Theme.Fonts.xxxxl, weight: .bold, relativeTo: .largeTitle) }
    /// Header view title: 1.125rem semibold, -0.01em
    static var lsHeaderTitle: Font { .inter(Theme.Fonts.lg, weight: .bold, relativeTo: .headline) }
    /// Link page title: 1.5rem on phones, 1.875rem otherwise, -0.02em
    static var lsPageTitleCompact: Font { .inter(Theme.Fonts.xxl, weight: .bold, relativeTo: .title2) }
    static var lsPageTitle: Font { .inter(Theme.Fonts.xxxl, weight: .bold, relativeTo: .title) }
    /// Label style: 0.75rem semibold uppercase, 0.05em
    static var lsLabel: Font { .inter(Theme.Fonts.xs, weight: .semibold, relativeTo: .caption) }
    static var lsSidebar: Font { .inter(Theme.Fonts.sidebar, weight: .medium, relativeTo: .subheadline) }
    static var lsSidebarDetail: Font { .inter(Theme.Fonts.sidebar, relativeTo: .subheadline) }
    static var lsSidebarHeader: Font { .inter(Theme.Fonts.sidebarHeader, weight: .semibold, relativeTo: .caption2) }
    static var lsMono: Font { .system(size: Theme.Fonts.base, design: .monospaced) }
    static var lsMonoSm: Font { .system(size: Theme.Fonts.sm, design: .monospaced) }
    /// `.prose` serif at 1.25rem
    static var lsProse: Font { .system(size: 20, design: .serif) }
}

private final class KitBundleToken {}

/// The bundle containing LinksortKit's resources (fonts), whether built as a
/// Swift package or a plain framework.
let kitResourceBundle: Bundle = {
    #if SWIFT_PACKAGE
    return Bundle.module
    #else
    return Bundle(for: KitBundleToken.self)
    #endif
}()
