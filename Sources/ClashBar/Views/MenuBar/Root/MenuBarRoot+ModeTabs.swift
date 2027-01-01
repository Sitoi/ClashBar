import SwiftUI

// swiftlint:disable:next type_name
private typealias T = MenuBarLayoutTokens

extension MenuBarRootView {
    var tabSection: some View {
        VStack(spacing: T.space6) {
            self.topTabs
            if self.appViewModel.isRemoteTarget, let error = self.appViewModel.dashboardError {
                Label {
                    Text(error).foregroundStyle(self.nativePrimaryLabel)
                } icon: {
                    Image(systemName: "wifi.exclamationmark").foregroundStyle(self.nativeWarning)
                }
                .font(.app(size: T.FontSize.caption, weight: .medium))
                .fixedSize(horizontal: false, vertical: true)
                .menuRowPadding(vertical: T.space4)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var topTabs: some View {
        let tabs = self.appViewModel.availableTabs
        return HStack(spacing: T.space2) {
            ForEach(tabs, id: \.self) { tab in
                let selected = self.appViewModel.activeMenuTab == tab
                let alignment: Alignment = if tabs.count <= 2 {
                    .center
                } else if tab == tabs.first {
                    .leading
                } else if tab == tabs.last {
                    .trailing
                } else {
                    .center
                }
                Button {
                    guard !selected else { return }
                    self.appViewModel.setActiveMenuTab(tab)
                } label: {
                    HStack(spacing: self.language == .en ? T.space4 : T.space8) {
                        Image(systemName: tab.symbolName)
                            .frame(width: self.language == .en ? T.space16 : T.rowIconWidth)
                            .accessibilityHidden(true)
                        Text(self.tr(tab.titleKey))
                            .lineLimit(1)
                            .minimumScaleFactor(T.minimumScale)
                    }
                    .font(.app(size: T.FontSize.callout, weight: selected ? .semibold : .medium))
                    .foregroundStyle(selected ? self.nativeAccent : self.nativeSecondaryLabel)
                    .frame(height: 32)
                    .overlay(alignment: .bottom) {
                        if selected {
                            Capsule().fill(self.nativeAccent)
                                .frame(width: T.space16, height: T.space2)
                        }
                    }
                    .frame(
                        minWidth: self.language == .en ? self.englishTabWidth(tab) : nil,
                        maxWidth: .infinity,
                        alignment: alignment)
                    .background(self.nativeHoverRowBackground(!selected && self.hoveredTab == tab))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(selected ? .isSelected : [])
                .onHover {
                    self.hoveredTab = self.nextHovered(current: self.hoveredTab, target: tab, isHovering: $0)
                }
            }
        }
        .padding(.horizontal, T.space4)
        .padding(.bottom, T.space4)
        .animation(
            self.reduceMotion ? nil : .easeOut(duration: T.AnimationDuration.quick),
            value: self.appViewModel.activeMenuTab)
    }

    private func englishTabWidth(_ tab: RootTab) -> CGFloat? {
        switch tab {
        case .connections: 96
        case .system: 72
        default: nil
        }
    }
}

extension MenuBarHeaderView {
    var modeSwitcher: some View {
        HStack(spacing: 0) {
            self.modeButton(.rule, title: self.tr("ui.mode.rule"), symbol: "arrow.triangle.branch")
            self.modeButton(.global, title: self.tr("ui.mode.global"), symbol: "globe")
            self.modeButton(.direct, title: self.tr("ui.mode.direct"), symbol: "arrow.up.right")
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(self.tr("ui.banner.mode.title"))
        .disabled(!self.appViewModel.isModeSwitchEnabled || self.appViewModel.modeSwitchInFlight)
        .animation(
            self.reduceMotion ? nil : .easeInOut(duration: T.AnimationDuration.quick),
            value: self.appViewModel.currentMode)
    }

    private func modeButton(_ mode: CoreMode, title: String, symbol: String) -> some View {
        let selected = self.appViewModel.currentMode == mode
        return Button {
            guard !selected else { return }
            Task { await self.appViewModel.switchMode(to: mode) }
        } label: {
            HStack(spacing: T.space2) {
                Image(systemName: symbol)
                    .font(.app(size: T.FontSize.statusBar, weight: .semibold))
                    .frame(width: 10)
                    .accessibilityHidden(true)
                Text(title)
                    .font(.app(size: self.language == .en ? T.FontSize.caption : T.FontSize.callout, weight: .medium))
            }
            .foregroundStyle(selected ? self.nativeAccent : self.nativeSecondaryLabel)
            .lineLimit(1)
            .padding(.horizontal, T.space4)
            .frame(minWidth: 44, minHeight: T.controlRowHeight)
            .background {
                if selected {
                    Capsule().fill(self.nativeAccent.opacity(T.Opacity.selection))
                        .matchedGeometryEffect(id: "mode", in: self.modeSelection)
                } else if self.hoveredMode == mode {
                    Capsule().fill(self.nativeBadgeFill)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover {
            self.hoveredMode = self.nextHovered(current: self.hoveredMode, target: mode, isHovering: $0)
        }
        .help(self.tr("ui.banner.mode.title") + " · " + title)
        .accessibilityLabel(title)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}
