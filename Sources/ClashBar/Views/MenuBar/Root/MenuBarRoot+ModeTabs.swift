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

    private var modeSwitcher: some View {
        HStack(spacing: T.space2) {
            self.modeButton(.rule, title: self.tr("ui.mode.rule"), symbol: "arrow.triangle.branch")
            self.modeButton(.global, title: self.tr("ui.mode.global"), symbol: "globe")
            self.modeButton(.direct, title: self.tr("ui.mode.direct"), symbol: "arrow.up.right")
        }
        .padding(T.space2)
        .background(self.nativeBadgeFill, in: .rect(cornerRadius: 10))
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
                    .foregroundStyle(selected ? self.nativeAccent : self.nativeSecondaryLabel)
                Text(title)
            }
            .font(.app(size: T.FontSize.callout, weight: selected ? .semibold : .medium))
            .foregroundStyle(selected ? self.nativePrimaryLabel : self.nativeSecondaryLabel)
            .frame(maxWidth: .infinity)
            .frame(height: T.controlRowHeight)
            .background {
                if selected {
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(T.segmentFill)
                        .shadow(color: self.nativeShadow.opacity(0.12), radius: 1.5, y: 1)
                        .matchedGeometryEffect(id: "mode", in: self.segmentedSelectionNamespace)
                } else if self.hoveredMode == mode {
                    RoundedRectangle(cornerRadius: 8, style: .continuous).fill(self.nativeBadgeFill)
                }
            }
            .contentShape(Rectangle())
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
            ForEach(self.appViewModel.availableTabs, id: \.self) { tab in
                let selected = self.appViewModel.activeMenuTab == tab
                Button {
                    guard !selected else { return }
                    self.appViewModel.setActiveMenuTab(tab)
                } label: {
                    HStack(spacing: T.space4) {
                        Image(systemName: tab.symbolName)
                            .accessibilityHidden(true)
                        Text(self.tr(tab.titleKey))
                            .lineLimit(1)
                            .minimumScaleFactor(T.minimumScale)
                    }
                    .font(.app(size: T.FontSize.callout, weight: selected ? .semibold : .medium))
                    .foregroundStyle(selected ? self.nativeAccent : self.nativeSecondaryLabel)
                    .frame(minWidth: tab == .connections && self.language == .en ? 96 : nil, maxWidth: .infinity)
                    .frame(height: 30)
                    .background(self.nativeHoverRowBackground(!selected && self.hoveredTab == tab))
                    .overlay(alignment: .bottom) {
                        if selected {
                            Capsule()
                                .fill(self.nativeAccent)
                                .frame(height: 2)
                                .padding(.horizontal, T.space8)
                                .matchedGeometryEffect(id: "tab", in: self.segmentedSelectionNamespace)
                        }
                    }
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
}
