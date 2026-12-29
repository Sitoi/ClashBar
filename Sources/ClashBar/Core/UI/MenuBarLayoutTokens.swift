import SwiftUI

enum MenuBarLayoutTokens {
    static let panelWidth: CGFloat = 388
    static let panelInset: CGFloat = 8
    static let sectionSpacing: CGFloat = 12

    static let space1: CGFloat = 1
    static let space2: CGFloat = 2
    static let space4: CGFloat = 4
    static let space6: CGFloat = 6
    static let space8: CGFloat = 8

    static let panelTop = adaptive(light: 0xEDF4FF, dark: 0x233147, contrast: .clear)
    static let panelBase = adaptive(light: 0xFFFFFF, dark: 0x161C25, contrast: .clear)
    static let segmentFill = adaptive(
        light: 0xFFFFFF,
        dark: 0x444F60,
        contrast: .unemphasizedSelectedContentBackgroundColor)
    static let primaryLabel = adaptive(light: 0x1C2736, dark: 0xE6EBF3, contrast: .labelColor)
    static let detailLabel = adaptive(light: 0x394A60, dark: 0xC2CCDA, contrast: .labelColor)
    static let secondaryLabel = adaptive(light: 0x526073, dark: 0xAAB6C7, contrast: .labelColor)
    static let categoryColor = adaptive(light: 0x4B6585, dark: 0x9BB5D5, contrast: .labelColor)

    static let accent = Color(nsColor: NSColor(name: nil) { appearance in
        let dark = appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
        let color = NSColor.controlAccentColor
        return color.blended(withFraction: dark ? 0.42 : 0.32, of: dark ? .white : .black) ?? color
    })

    static let downloadColor = adaptive(light: 0x2C62AF, dark: 0x80B6F8)
    static let uploadColor = adaptive(light: 0x0B746E, dark: 0x63C5BB)
    static let positiveColor = adaptive(light: 0x1C7151, dark: 0x71C6A0)
    static let warningColor = adaptive(light: 0x90530A, dark: 0xEAB46E)
    static let criticalColor = adaptive(light: 0xAF3746, dark: 0xF68E94)

    private static func adaptive(light: UInt32, dark: UInt32, contrast: NSColor? = nil) -> Color {
        Color(nsColor: NSColor(name: nil) { appearance in
            let match = appearance.bestMatch(from: [
                .aqua, .darkAqua, .accessibilityHighContrastAqua, .accessibilityHighContrastDarkAqua,
            ])
            let isDark = match == .darkAqua || match == .accessibilityHighContrastDarkAqua
            let rgb = isDark ? dark : light
            let color = NSColor(
                srgbRed: CGFloat(rgb >> 16) / 255,
                green: CGFloat((rgb >> 8) & 0xFF) / 255,
                blue: CGFloat(rgb & 0xFF) / 255,
                alpha: 1)
            guard match == .accessibilityHighContrastAqua || match == .accessibilityHighContrastDarkAqua else {
                return color
            }
            return contrast ?? color.blended(withFraction: 0.3, of: isDark ? .white : .black) ?? color
        })
    }

    static let stroke: CGFloat = 0.65

    static let panelCornerRadius: CGFloat = 16
    static let cornerRadius: CGFloat = 6

    static let compactRowHeight: CGFloat = 20
    static let listActionSize: CGFloat = 22
    static let listAccessoryWidth: CGFloat = 78
    static let listActionWidth = 2 * listActionSize + space4
    static let listCountWidth: CGFloat = 60
    static let listFilterWidth = (contentWidth - 4 * space4 - listAccessoryWidth - listCountWidth) / 2
    static let proxyGroupRowHeight: CGFloat = 23
    static let menuDetailRowHeight: CGFloat = 40
    static let controlRowHeight: CGFloat = 26
    static let rowHeight: CGFloat = 34
    static let sectionHeaderHeight: CGFloat = 26
    static let footerHeight: CGFloat = 30

    static let rowIconWidth: CGFloat = 20
    static let rowTextOffset = rowIconWidth + space6
    static let contentWidth = panelWidth - 2 * (panelInset + space4)

    static let minimumScale: CGFloat = 0.85

    enum Opacity {
        static let solid: CGFloat = 0.92
        static let tint: CGFloat = 0.18
        static let selection: CGFloat = 0.10
    }

    enum AnimationDuration {
        static let quick: CGFloat = 0.15
        static let standard: CGFloat = 0.35
    }

    enum Shadow {
        static let standard = (opacity: 0.20, radius: 12.0, x: 0.0, y: 6.0)
    }

    enum FontSize {
        static let statusBar: CGFloat = 10
        static let caption: CGFloat = 11
        static let subheadline: CGFloat = 11
        static let callout: CGFloat = 12
        static let body: CGFloat = 13
        static let title3: CGFloat = 15
        static let title2: CGFloat = 17
    }
}

extension View {
    func menuRowPadding(vertical: CGFloat = MenuBarLayoutTokens.space6) -> some View {
        padding(.horizontal, MenuBarLayoutTokens.space4)
            .padding(.vertical, vertical)
    }
}
