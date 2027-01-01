// Generated from StyleGuide v1.0.0 (SwiftUI) — DO NOT HAND-EDIT; run npm run build in StyleGuide
import Foundation
#if canImport(SwiftUI)
import SwiftUI
#endif

public struct BrazzaiColor: Codable, Hashable, Sendable {
    public var r: Double
    public var g: Double
    public var b: Double

    public init(r: Double, g: Double, b: Double) {
        self.r = r
        self.g = g
        self.b = b
    }

    public init(hex: String) {
        let clean = hex.trimmingCharacters(in: CharacterSet(charactersIn: "#"))
        var value: UInt64 = 0
        Scanner(string: clean).scanHexInt64(&value)
        self.r = Double((value >> 16) & 0xFF) / 255.0
        self.g = Double((value >> 8) & 0xFF) / 255.0
        self.b = Double(value & 0xFF) / 255.0
    }

    /// WCAG 2.1 relative luminance for automatic foreground contrast on custom surfaces.
    public var relativeLuminance: Double {
        func linearize(_ c: Double) -> Double {
            c <= 0.03928 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4)
        }
        return 0.2126 * linearize(r) + 0.7152 * linearize(g) + 0.0722 * linearize(b)
    }

    public var isDarkSurface: Bool {
        relativeLuminance < 0.35
    }

    // Tier 1 Base Palette static colors
    public static let ink = BrazzaiColor(hex: "#121418")
    public static let black = BrazzaiColor(hex: "#0E1014")
    public static let surfaceDeckDark = BrazzaiColor(hex: "#181B22")
    public static let surfaceCardDark = BrazzaiColor(hex: "#2B303B")
    public static let textPrimaryDark = BrazzaiColor(hex: "#F8FAFC")
    public static let textMutedDark = BrazzaiColor(hex: "#A8B5C8")
    public static let blue = BrazzaiColor(hex: "#4A88F5")
    public static let teal = BrazzaiColor(hex: "#14B8A6")
    public static let green = BrazzaiColor(hex: "#44B25A")
    public static let orange = BrazzaiColor(hex: "#FB8C2E")
    public static let red = BrazzaiColor(hex: "#F05658")
    public static let purple = BrazzaiColor(hex: "#9A72F2")

    #if canImport(SwiftUI)
    public var swiftUIColor: Color {
        Color(red: r, green: g, blue: b)
    }
    #endif
}

public enum BrazzaiPalette {
    public static let light: [BrazzaiColor] = [
        BrazzaiColor(hex: "#2C7D3B"),
        BrazzaiColor(hex: "#FBE918"),
        BrazzaiColor(hex: "#EA6A12"),
        BrazzaiColor(hex: "#D63638"),
        BrazzaiColor(hex: "#6B3ECC"),
        BrazzaiColor(hex: "#1A4BA8")
    ]

    public static let dark: [BrazzaiColor] = [
        BrazzaiColor(hex: "#44B25A"),
        BrazzaiColor(hex: "#FBE918"),
        BrazzaiColor(hex: "#FB8C2E"),
        BrazzaiColor(hex: "#F05658"),
        BrazzaiColor(hex: "#9A72F2"),
        BrazzaiColor(hex: "#4A88F5")
    ]

    public static func all(isDark: Bool) -> [BrazzaiColor] {
        isDark ? dark : light
    }
}

public enum BrazzaiMetrics {
    public static let radiusSm: CGFloat = 6
    public static let radiusMd: CGFloat = 10
    public static let radiusLg: CGFloat = 14
    public static let edgeToggleSize: CGFloat = 26
    public static let headerButtonSize: CGFloat = 32
    public static let popoverWidth: CGFloat = 296
    public static let standardAnimationDuration: Double = 0.14
}

public struct BrazzaiTheme: Codable, Hashable, Sendable {
    public var isDarkMode: Bool
    public var isMonochromeMode: Bool
    public var isMonochromeSidebar: Bool
    public var iconSize: Int
    public var textSize: Int

    public var accentColor: BrazzaiColor
    public var sidebarColor: BrazzaiColor
    public var toolbarColor: BrazzaiColor
    public var modifiedColor: BrazzaiColor
    public var leftOnlyColor: BrazzaiColor
    public var positiveColor: BrazzaiColor
    public var dangerColor: BrazzaiColor
    public var neutralColor: BrazzaiColor

    public static let lightToolbarColor = BrazzaiColor(hex: "#FFFFFF")
    public static let darkToolbarColor = BrazzaiColor(hex: "#121418")

    public static let `default` = BrazzaiTheme(
        isDarkMode: false,
        isMonochromeMode: false,
        isMonochromeSidebar: false,
        iconSize: 26,
        textSize: 14,
        accentColor: BrazzaiColor(hex: "#000000"),
        sidebarColor: BrazzaiColor(hex: "#000000"),
        toolbarColor: BrazzaiColor(hex: "#FFFFFF"),
        modifiedColor: BrazzaiColor(hex: "#FBE918"),
        leftOnlyColor: BrazzaiColor(hex: "#1A4BA8"),
        positiveColor: BrazzaiColor(hex: "#2C7D3B"),
        dangerColor: BrazzaiColor(hex: "#D63638"),
        neutralColor: BrazzaiColor(hex: "#9CA3AF")
    )

    #if canImport(SwiftUI)
    public var bodyFontSize: CGFloat { CGFloat(textSize) }
    public var titleFontSize: CGFloat { CGFloat(textSize + 2) }
    public var smallFontSize: CGFloat { CGFloat(max(11, textSize - 1)) }
    public var rowHeight: CGFloat { CGFloat(max(iconSize + 4, textSize + 14)) }

    public var windowBG: Color {
        isDarkMode ? Color(red: 0.082, green: 0.086, blue: 0.102) : .white
    }

    public var subtleBG: Color {
        isDarkMode ? Color(red: 0.122, green: 0.129, blue: 0.157) : Color(red: 0.96, green: 0.96, blue: 0.97)
    }

    public var sidebarPrimaryFG: Color {
        sidebarColor.isDarkSurface ? Color(white: 0.96) : Color(red: 0.07, green: 0.08, blue: 0.1)
    }

    public var sidebarMutedFG: Color {
        sidebarColor.isDarkSurface ? Color.white.opacity(0.62) : Color.secondary
    }

    public var accentForeground: Color {
        accentColor.isDarkSurface ? .white : Color(red: 0.07, green: 0.08, blue: 0.1)
    }
    #endif
}

#if canImport(SwiftUI)
/// Full-hit-target plain button style: ensures the entire frame is clickable on macOS SwiftUI.
public struct BrazzaiPlainButtonStyle: ButtonStyle {
    public init() {}
    public func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .contentShape(Rectangle())
            .opacity(configuration.isPressed ? 0.72 : 1.0)
    }
}
#endif
