import Foundation

public struct ThemeColor: Codable, Hashable, Sendable {
    public var r: Double
    public var g: Double
    public var b: Double

    public init(r: Double, g: Double, b: Double) {
        self.r = r
        self.g = g
        self.b = b
    }

    public init(_ brazzai: BrazzaiColor) {
        self.r = brazzai.r
        self.g = brazzai.g
        self.b = brazzai.b
    }

    public init(hex: String) {
        let clean = hex.trimmingCharacters(in: CharacterSet(charactersIn: "#"))
        var value: UInt64 = 0
        Scanner(string: clean).scanHexInt64(&value)
        self.r = Double((value >> 16) & 0xFF) / 255.0
        self.g = Double((value >> 8) & 0xFF) / 255.0
        self.b = Double(value & 0xFF) / 255.0
    }

    /// WCAG 2.1 relative luminance for automatic light/dark foreground contrast on custom surfaces.
    public var relativeLuminance: Double {
        func linearize(_ c: Double) -> Double {
            c <= 0.03928 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4)
        }
        return 0.2126 * linearize(r) + 0.7152 * linearize(g) + 0.0722 * linearize(b)
    }

    public var isDarkSurface: Bool {
        relativeLuminance < 0.35
    }
}

public struct MediaManagerTheme: Codable, Hashable, Sendable {
    public var isDarkMode: Bool
    public var isMonochromeMode: Bool
    public var isMonochromeSidebar: Bool
    public var showSubtleRowTints: Bool

    public var iconSize: Int
    public var textSize: Int

    public var modifiedColor: ThemeColor
    public var leftOnlyColor: ThemeColor
    public var rightOnlyColor: ThemeColor
    public var dangerColor: ThemeColor
    public var sameColor: ThemeColor

    public var accentColor: ThemeColor
    public var sidebarColor: ThemeColor
    public var toolbarColor: ThemeColor

    public static let `default` = MediaManagerTheme(
        isDarkMode: false,
        isMonochromeMode: false,
        isMonochromeSidebar: false,
        showSubtleRowTints: false,
        iconSize: BrazzaiTheme.default.iconSize,
        textSize: BrazzaiTheme.default.textSize,
        modifiedColor: ThemeColor(BrazzaiTheme.default.modifiedColor),
        leftOnlyColor: ThemeColor(BrazzaiTheme.default.leftOnlyColor),
        rightOnlyColor: ThemeColor(BrazzaiTheme.default.positiveColor),
        dangerColor: ThemeColor(BrazzaiTheme.default.dangerColor),
        sameColor: ThemeColor(BrazzaiTheme.default.neutralColor),
        accentColor: ThemeColor(BrazzaiTheme.default.accentColor),
        sidebarColor: ThemeColor(BrazzaiTheme.default.sidebarColor),
        toolbarColor: ThemeColor(BrazzaiTheme.default.toolbarColor)
    )
}
