import MediaManagerCore
import SwiftUI

/// Full-hit-target plain button style: guarantees the entire button frame (including padding & thin icons)
/// is clickable on macOS SwiftUI and gives crisp tactile press feedback.
struct PurePlainButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .contentShape(Rectangle())
            .opacity(configuration.isPressed ? 0.72 : 1.0)
    }
}

extension ButtonStyle where Self == PurePlainButtonStyle {
    static var purePlain: PurePlainButtonStyle { PurePlainButtonStyle() }
}

/// Official Google Drive icon loaded from bundled Retina PNG asset (with vector fallback).
struct GoogleDriveIcon: View {
    var size: CGFloat = 15

    private static let bundledImage: NSImage? = {
        guard let url = Bundle.module.url(forResource: "GoogleDriveIcon", withExtension: "png") else { return nil }
        return NSImage(contentsOf: url)
    }()

    var body: some View {
        if let img = Self.bundledImage {
            Image(nsImage: img)
                .resizable()
                .interpolation(.high)
                .aspectRatio(contentMode: .fit)
                .frame(width: size, height: size)
        } else {
            Image(systemName: "externaldrive.badge.icloud")
                .font(.system(size: size * 0.85, weight: .medium))
                .foregroundStyle(.blue)
                .frame(width: size, height: size)
        }
    }
}

extension ThemeColor {
    var swiftUIColor: Color {
        Color(red: r, green: g, blue: b)
    }

    init(nsColor: NSColor) {
        let rgb = nsColor.usingColorSpace(.sRGB) ?? nsColor
        self.init(
            r: Double(rgb.redComponent),
            g: Double(rgb.greenComponent),
            b: Double(rgb.blueComponent)
        )
    }

    var nsColor: NSColor {
        NSColor(srgbRed: r, green: g, blue: b, alpha: 1.0)
    }
}

extension MediaManagerTheme {
    var bodyFontSize: CGFloat { CGFloat(textSize) }
    var titleFontSize: CGFloat { CGFloat(textSize + 2) }
    var smallFontSize: CGFloat { CGFloat(max(11, textSize - 1)) }
    var xsFontSize: CGFloat { CGFloat(max(10, textSize - 2)) }
    var rowIconSize: CGFloat { CGFloat(iconSize) }
    var uiIconSize: CGFloat { CGFloat(Int(round(Double(iconSize) * 0.85))) }
    var rowHeight: CGFloat { CGFloat(max(iconSize + 4, textSize + 14)) }

    var sidebarPrimaryFG: Color {
        sidebarColor.isDarkSurface ? Color(white: 0.96) : Color(red: 0.07, green: 0.08, blue: 0.1)
    }

    var sidebarMutedFG: Color {
        sidebarColor.isDarkSurface ? Color.white.opacity(0.62) : Color.secondary
    }

    var sidebarHoverBG: Color {
        sidebarColor.isDarkSurface ? Color.white.opacity(0.09) : Color.black.opacity(0.05)
    }

    var sidebarSelectedBG: Color {
        if sidebarColor.isDarkSurface {
            return Color.white.opacity(0.16)
        }
        if isMonochromeSidebar {
            return Color.black.opacity(0.08)
        }
        return accentColor.swiftUIColor.opacity(0.14)
    }

    var sidebarSelectedBorder: Color {
        if sidebarColor.isDarkSurface || isMonochromeSidebar { return .clear }
        return accentColor.swiftUIColor.opacity(0.32)
    }

    var sidebarAccentIcon: Color {
        if isMonochromeSidebar { return sidebarMutedFG }
        if sidebarColor.isDarkSurface {
            return Color(
                red: min(1.0, accentColor.r * 0.72 + 0.28),
                green: min(1.0, accentColor.g * 0.72 + 0.28),
                blue: min(1.0, accentColor.b * 0.72 + 0.28)
            )
        }
        return accentColor.swiftUIColor
    }

    var sidebarOfflineColor: Color {
        if isMonochromeSidebar { return sidebarMutedFG }
        return sidebarColor.isDarkSurface ? Color(red: 1.0, green: 0.27, blue: 0.23) : Color(red: 0.86, green: 0.15, blue: 0.15)
    }

    var toolbarPrimaryFG: Color {
        toolbarColor.isDarkSurface ? Color(white: 0.96) : Color(red: 0.07, green: 0.08, blue: 0.1)
    }

    var toolbarMutedFG: Color {
        toolbarColor.isDarkSurface ? Color.white.opacity(0.7) : Color(red: 0.29, green: 0.33, blue: 0.39)
    }

    var toolbarTrackBG: Color {
        toolbarColor.isDarkSurface ? Color.white.opacity(0.09) : Color.black.opacity(0.055)
    }

    var toolbarBorder: Color {
        toolbarColor.isDarkSurface ? Color.white.opacity(0.16) : Color.black.opacity(0.1)
    }

    var accentForeground: Color {
        accentColor.isDarkSurface ? .white : Color(red: 0.07, green: 0.08, blue: 0.1)
    }

    var windowBG: Color {
        isDarkMode ? Color(red: 0.082, green: 0.086, blue: 0.102) : .white
    }

    var subtleBG: Color {
        isDarkMode ? Color(red: 0.122, green: 0.129, blue: 0.157) : Color(red: 0.96, green: 0.96, blue: 0.97)
    }

    var rowAltBG: Color {
        isDarkMode ? Color.white.opacity(0.032) : Color.black.opacity(0.028)
    }
}

/// Subtle diagonal hatch pattern for empty-side cells in dual-pane compare rows.
struct DiagonalHatchView: View {
    var body: some View {
        Canvas { ctx, size in
            let step: CGFloat = 10
            var path = Path()
            var x: CGFloat = -size.height
            while x < size.width + size.height {
                path.move(to: CGPoint(x: x, y: size.height))
                path.addLine(to: CGPoint(x: x + size.height, y: 0))
                x += step
            }
            ctx.stroke(path, with: .color(Color.secondary.opacity(0.085)), lineWidth: 1)
        }
    }
}

/// Custom staggered chevron mark matching Media Manager's brand & swap control.
struct StaggeredChevronsIcon: View {
    var size: CGFloat = 18

    var body: some View {
        Canvas { ctx, canvasSize in
            let sx = canvasSize.width / 20
            let sy = canvasSize.height / 20
            var upper = Path()
            upper.move(to: CGPoint(x: 15.5 * sx, y: 3.0 * sy))
            upper.addLine(to: CGPoint(x: 10.8 * sx, y: 7.7 * sy))
            upper.addLine(to: CGPoint(x: 15.5 * sx, y: 12.4 * sy))

            var lower = Path()
            lower.move(to: CGPoint(x: 4.5 * sx, y: 7.6 * sy))
            lower.addLine(to: CGPoint(x: 9.2 * sx, y: 12.3 * sy))
            lower.addLine(to: CGPoint(x: 4.5 * sx, y: 17.0 * sy))

            let style = StrokeStyle(lineWidth: 1.6 * sx, lineCap: .round, lineJoin: .round)
            ctx.stroke(upper, with: .foreground, style: style)
            ctx.stroke(lower, with: .foreground, style: style)
        }
        .frame(width: size, height: size)
    }
}
