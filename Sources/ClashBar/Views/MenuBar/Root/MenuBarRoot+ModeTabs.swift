import SwiftUI

// swiftlint:disable:next type_name
private typealias T = MenuBarLayoutTokens

extension MenuBarRootView {
    var tabSection: some View {
        VStack(spacing: T.space6) {
            if !self.appViewModel.needsRemoteMachine {
                self.modeSwitcher
                    .padding(.horizontal, T.space4)
            }
            self.topTabs
            if self.appViewModel.isRemoteTarget, let error = self.appViewModel.dashboardError {
                Label(error, systemImage: "wifi.exclamationmark")
                    .font(.app(size: T.FontSize.caption, weight: .medium))
                    .foregroundStyle(self.nativeWarning)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.vertical, T.space8)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var modeSwitcher: some View {
        HStack(spacing: T.space2) {
            self.modeButton(.rule, title: self.tr("ui.mode.rule"), symbol: "arrow.triangle.branch")
            self.modeButton(.global, title: self.tr("ui.mode.global"), symbol: "globe")
            self.modeButton(.direct, title: self.tr("ui.mode.direct"), symbol: "arrow.up.right")
        }
        .padding(T.space2)
        .background(self.nativeBadgeFill, in: Capsule())
        .accessibilityElement(children: .contain)
        .accessibilityLabel(self.tr("ui.banner.mode.title"))
        .disabled(!self.appViewModel.isModeSwitchEnabled || self.appViewModel.modeSwitchInFlight)
        .animation(
            self.reduceMotion ? nil : .easeOut(duration: T.AnimationDuration.quick),
            value: self.appViewModel.currentMode)
    }

    private func modeButton(_ mode: CoreMode, title: String, symbol: String) -> some View {
        let selected = self.appViewModel.currentMode == mode
        return Button {
            guard !selected else { return }
            Task { await self.appViewModel.switchMode(to: mode) }
        } label: {
            HStack(spacing: T.space6) {
                Image(systemName: symbol)
                Text(title)
            }
            .font(.app(size: T.FontSize.callout, weight: selected ? .semibold : .medium))
            .foregroundStyle(selected ? self.nativeSelectedMenuText : self.nativeSecondaryLabel)
            .frame(maxWidth: .infinity)
            .frame(height: T.controlRowHeight)
            .background {
                if selected {
                    Capsule()
                        .fill(self.nativeAccent.gradient)
                        .matchedGeometryEffect(id: "mode", in: self.segmentedSelectionNamespace)
                } else if self.hoveredMode == mode {
                    Capsule().fill(self.nativeBadgeFill)
                }
            }
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .onHover {
            self.hoveredMode = self.nextHovered(current: self.hoveredMode, target: mode, isHovering: $0)
        }
        .accessibilityLabel(title)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private var topTabs: some View {
        HStack(spacing: T.space2) {
            ForEach(RootTab.allCases, id: \.self) { tab in
                let selected = self.appViewModel.activeMenuTab == tab
                Button {
                    guard !selected else { return }
                    self.appViewModel.setActiveMenuTab(tab)
                } label: {
                    VStack(spacing: T.space4) {
                        Image(systemName: tab.symbolName)
                            .font(.system(size: T.FontSize.title3, weight: .medium))
                            .foregroundStyle(selected ? self.nativeAccent : self.nativeSecondaryLabel)
                            .frame(height: 17)
                        Text(self.tr(tab.titleKey))
                            .font(.system(size: T.FontSize.caption, weight: selected ? .semibold : .medium))
                            .lineLimit(1)
                            .minimumScaleFactor(T.minimumScale)
                    }
                    .frame(minWidth: tab == .connections && self.language == .en ? 84 : nil, maxWidth: .infinity)
                    .frame(height: 46)
                    .foregroundStyle(selected ? self.nativePrimaryLabel : self.nativeSecondaryLabel)
                    .background(self.nativeHoverRowBackground(self.hoveredTab == tab))
                    .overlay(alignment: .bottom) {
                        if selected {
                            Capsule()
                                .fill(self.nativeAccent)
                                .frame(width: 22, height: 2)
                                .matchedGeometryEffect(id: "tab", in: self.segmentedSelectionNamespace)
                        }
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(selected ? .isSelected : [])
                .disabled(!self.appViewModel.availableTabs.contains(tab))
                .onHover {
                    self.hoveredTab = self.nextHovered(current: self.hoveredTab, target: tab, isHovering: $0)
                }
            }
        }
        .padding(.bottom, T.space6)
        .animation(
            self.reduceMotion ? nil : .easeOut(duration: T.AnimationDuration.quick),
            value: self.appViewModel.activeMenuTab)
    }
}
