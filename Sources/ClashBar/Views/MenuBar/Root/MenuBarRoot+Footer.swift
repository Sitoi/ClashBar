import SwiftUI

// swiftlint:disable:next type_name
private typealias T = MenuBarLayoutTokens

extension MenuBarRootView {
    var footerBar: some View {
        let mihomoRepositoryURL = URL(string: "https://github.com/MetaCubeX/mihomo")
        let mihomoSymbol = "cpu"

        return Group {
            if self.appViewModel.activeMenuTab == .system,
               let feedback = SystemTabViewModel.feedbackState(session: self.appViewModel)
            {
                self.settingsFeedback(feedback)
            } else {
                HStack(spacing: T.space6) {
                    self.footerInfo(
                        tr("ui.footer.core_mihomo", self.footerMihomoVersionText),
                        url: mihomoRepositoryURL,
                        iconSystemName: mihomoSymbol)

                    if !self.appViewModel.showsDashboard { self.footerCoreUpgradeControl }
                    Spacer(minLength: 0)
                    self.footerVersionInfo.fixedSize(horizontal: true, vertical: false)
                }
            }
        }
        .padding(.horizontal, T.space4)
        .frame(height: T.footerHeight)
        .overlay(alignment: .top) { self.hairline.padding(.horizontal, T.space4) }
    }

    var footerMihomoVersionText: String {
        let version = self.appViewModel.version.trimmingCharacters(in: .whitespacesAndNewlines)
        guard version.first?.isNumber == true else { return version }
        return "v\(version)"
    }

    @ViewBuilder
    func footerInfo(_ text: String, url: URL?, iconSystemName: String? = nil) -> some View {
        if let url {
            Link(destination: url) {
                self.footerInfoLabel(text, iconSystemName: iconSystemName)
            }
            .buttonStyle(.plain)
        } else {
            self.footerInfoLabel(text, iconSystemName: iconSystemName)
        }
    }

    func footerInfoLabel(_ text: String, iconSystemName: String?) -> some View {
        HStack(spacing: T.space6) {
            if let iconSystemName {
                Image(systemName: iconSystemName)
                    .frame(width: T.rowIconWidth)
                    .font(.app(size: T.FontSize.caption, weight: .semibold))
                    .foregroundStyle(self.nativeSecondaryLabel)
            }

            Text(text)
                .font(.app(size: T.FontSize.caption, weight: .medium))
                .foregroundStyle(self.nativeSecondaryLabel)
                .lineLimit(1)
                .truncationMode(.middle)
                .minimumScaleFactor(T.minimumScale)
                .allowsTightening(true)
        }
        .help(text)
    }

    var footerCoreUpgradeControl: some View {
        let status = self.coreUpgradeStatus
        return self.compactAsyncIconButton(
            symbol: status.symbol,
            label: self.tr(status.titleKey),
            tint: status.tint.opacity(T.Opacity.solid),
            baseTint: self.nativeSecondaryLabel,
            isLoading: self.appViewModel.isCoreUpgradeInFlight,
            size: 18,
            fontSize: T.FontSize.caption,
            hierarchicalSymbol: true)
        {
            await self.appViewModel.upgradeCore()
        }
        .disabled(!self.isFooterCoreUpgradeEnabled)
        .help(self.footerCoreUpgradeButtonHelp)
    }

    var isFooterCoreUpgradeEnabled: Bool {
        self.appViewModel.isRuntimeRunning && !self.appViewModel.isCoreUpgradeInFlight
    }

    private var coreUpgradeStatus: (titleKey: String, symbol: String, tint: Color) {
        switch self.appViewModel.coreUpgradeState {
        case .idle: ("ui.action.upgrade_core", "arrow.down.circle", self.nativeAccent)
        case .running: ("ui.footer.core_upgrade.running", "arrow.down.circle", self.nativeAccent)
        case .succeeded: ("ui.footer.core_upgrade.success", "checkmark.circle.fill", self.nativePositive)
        case .alreadyLatest: ("ui.footer.core_upgrade.latest", "checkmark.circle", self.nativePositive)
        case .failed: ("ui.footer.core_upgrade.failed", "exclamationmark.triangle.fill", self.nativeCritical)
        }
    }

    var footerCoreUpgradeButtonHelp: String {
        if !self.appViewModel.isRuntimeRunning {
            return tr("ui.footer.core_upgrade.help.disabled")
        }

        switch self.appViewModel.coreUpgradeState {
        case .idle:
            return tr("ui.footer.core_upgrade.help")
        case .running:
            return tr("ui.footer.core_upgrade.help.running")
        case .succeeded:
            return tr("ui.footer.core_upgrade.help.success")
        case let .alreadyLatest(version):
            if let version, !version.isEmpty {
                return tr("ui.footer.core_upgrade.help.latest_version", version)
            }
            return tr("ui.footer.core_upgrade.help.latest")
        case let .failed(message):
            return tr("ui.footer.core_upgrade.help.failed", message)
        }
    }

    @ViewBuilder
    var footerVersionInfo: some View {
        if let update = self.appViewModel.availableAppUpdate {
            Link(destination: update.releaseURL) {
                self.footerVersionBadge(
                    text: tr("ui.footer.version", update.displayVersion),
                    symbol: "arrow.down.circle.fill",
                    tint: self.nativeAccent.opacity(T.Opacity.solid),
                    emphasized: true)
            }
            .buttonStyle(.plain)
            .help(tr("ui.footer.version_update_help", update.displayVersion))
            .accessibilityLabel(tr(
                "ui.footer.version_update_accessibility",
                self.appViewModel.currentAppVersionText,
                update.displayVersion))
        } else {
            let text = self.tr("ui.footer.version", self.appViewModel.currentAppVersionText)
            let badge = self.footerVersionBadge(
                text: text,
                symbol: nil,
                tint: self.nativeSecondaryLabel,
                emphasized: false)
            if let releaseIndexURL = self.appViewModel.appReleaseIndexURL {
                Link(destination: releaseIndexURL) { badge }
                    .buttonStyle(.plain)
                    .help(text)
            } else {
                badge
            }
        }
    }

    func footerVersionBadge(text: String, symbol: String?, tint: Color, emphasized: Bool) -> some View {
        HStack(spacing: T.space4) {
            if let symbol {
                Image(systemName: symbol)
                    .font(.app(size: T.FontSize.caption, weight: .semibold))
            }

            Text(text)
                .font(.app(
                    size: T.FontSize.caption,
                    weight: emphasized ? .bold : .medium))
                .lineLimit(1)
                .minimumScaleFactor(T.minimumScale)
        }
        .foregroundStyle(tint)
        .padding(.vertical, T.space2)
    }

    func settingsFeedback(_ feedback: SystemFeedbackState) -> some View {
        let tint = switch feedback.kind {
        case .error: T.criticalColor
        case .warning: T.warningColor
        case .success: T.positiveColor
        }
        return HStack(spacing: T.space6) {
            Image(systemName: feedback.symbol)
                .foregroundStyle(tint)
                .frame(width: T.rowIconWidth)
            Text(feedback.message)
                .lineLimit(2)
                .frame(maxWidth: .infinity, alignment: .leading)
                .help(feedback.message)
            Button {
                switch feedback.kind {
                case .error: self.appViewModel.settingsErrorMessage = nil
                case .warning: self.appViewModel.launchAtLoginErrorMessage = nil
                case .success: self.appViewModel.settingsSavedMessage = nil
                }
            } label: {
                Image(systemName: "xmark")
                    .frame(width: T.rowIconWidth, height: T.rowIconWidth)
                    .contentShape(Rectangle())
            }
            .foregroundStyle(self.nativeSecondaryLabel)
            .buttonStyle(.plain)
            .accessibilityLabel(self.tr("ui.action.close"))
        }
        .font(.app(size: T.FontSize.caption, weight: .medium))
    }
}
