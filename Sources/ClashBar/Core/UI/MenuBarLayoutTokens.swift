import SwiftUI

enum MenuBarLayoutTokens {
    static let panelWidth: CGFloat = 388

    static let space1: CGFloat = 1
    static let space2: CGFloat = 2
    static let space4: CGFloat = 4
    static let space6: CGFloat = 6
    static let space8: CGFloat = 8
    static let space12: CGFloat = 12
    static let space16: CGFloat = 16

    static let panelInset = space8
    static let sectionSpacing = space12

    static let segmentFill = Color(nsColor: .controlColor)
    static let primaryLabel = Color(nsColor: .labelColor)
    static let detailLabel = Color(nsColor: .controlTextColor)
    static let secondaryLabel = Color(nsColor: .secondaryLabelColor)
    static let categoryColor = secondaryLabel
    static let accent = Color.accentColor

    static let downloadColor = Color(nsColor: .systemBlue)
    static let uploadColor = Color(nsColor: .systemTeal)
    static let positiveColor = Color(nsColor: .systemGreen)
    static let warningColor = Color(nsColor: .systemOrange)
    static let criticalColor = Color(nsColor: .systemRed)

    static let stroke: CGFloat = 0.65

    static let panelCornerRadius: CGFloat = 16
    static let cornerRadius: CGFloat = 6

    static let compactRowHeight: CGFloat = 20
    static let listActionSize: CGFloat = 22
    static let listAccessoryWidth: CGFloat = 64
    static let listActionWidth = 2 * listActionSize + space4
    static let listCountWidth: CGFloat = 60
    static let listFilterWidth = (contentWidth - 3 * space8 - listAccessoryWidth - listCountWidth) / 2
    static let proxyGroupRowHeight: CGFloat = 24
    static let menuDetailRowHeight: CGFloat = 40
    static let controlRowHeight: CGFloat = 26
    static let rowHeight: CGFloat = 34
    static let sectionHeaderHeight: CGFloat = 26
    static let footerHeight: CGFloat = 30

    static let rowIconWidth: CGFloat = 20
    static let rowTextOffset = rowIconWidth + space8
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
