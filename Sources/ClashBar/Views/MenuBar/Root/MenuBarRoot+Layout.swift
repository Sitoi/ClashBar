import SwiftUI

struct SettingsLayout {
    static let rowHeight = MenuBarLayoutTokens.controlRowHeight
    static let portSpacing = MenuBarLayoutTokens.space2
    static let sectionSpacing = MenuBarLayoutTokens.sectionSpacing

    static let coreToggles: [(setting: AppViewModel.EditableCoreSetting, titleKey: String, symbol: String)] = [
        (.allowLan, "ui.settings.allow_lan", "network"),
        (.ipv6, "ui.settings.ipv6", "globe"),
        (.tcpConcurrent, "ui.settings.tcp_concurrent", "point.3.connected.trianglepath.dotted"),
    ]

    let local: Bool
    let hasConfig: Bool

    /// The bypass editor scrolls within the default settings viewport.
    var contentHeight: CGFloat {
        let sections = self.hasConfig ? 4 : 1
        let preferences = 6 + (self.local ? 2 : 0)
        let coreSettings = self.hasConfig ? Self.coreToggles.count + 1 : 0 // Includes the log level picker.
        let ports = self.hasConfig ? ProxyPortKey.allCases.count : 0
        let maintenance = self.hasConfig ? 2 : 0
        return CGFloat(sections) * MenuBarLayoutTokens.sectionHeaderHeight
            + CGFloat(sections - 1) * Self.sectionSpacing
            + CGFloat(preferences + coreSettings + ports + maintenance) * Self.rowHeight
            + CGFloat(max(0, ports - 1)) * Self.portSpacing
    }
}

extension MenuBarRootView {
    var settingsLayout: SettingsLayout {
        let local = !self.appViewModel.showsDashboard
        return SettingsLayout(local: local, hasConfig: local || self.appViewModel.remoteConfig != nil)
    }

    var preferredPanelHeight: CGFloat? {
        let contentHeight = self.appViewModel.activeMenuTab == .proxy
            ? self.proxyHeight
            : self.settingsLayout.contentHeight
        guard self.headerHeight > 0, contentHeight > 0 else { return nil }
        return self.headerHeight + contentHeight + MenuBarLayoutTokens.space2 + MenuBarLayoutTokens.footerHeight
    }
}
