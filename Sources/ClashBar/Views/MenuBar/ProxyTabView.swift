import SwiftUI

// swiftlint:disable:next type_name
private typealias T = MenuBarLayoutTokens

struct ProxyTabView: TranslatingView {
    enum ProxyCommandCopyTarget: Equatable {
        case local
        case currentEndpoint
    }

    private struct ConfigMenuItemContext: Identifiable {
        let name: String
        let isRemote: Bool
        let isSelected: Bool
        let remoteState: RemoteConfigMenuState
        let remoteSubtitle: String?
        let boundSSIDs: [String]
        let currentSSID: String?
        let isCurrentSSIDBound: Bool
        let showsPermissionAction: Bool
        let remoteSubscriptionURL: String?
        let ssidBadgeText: String?
        let ssidBadgeHelpText: String?

        var id: String {
            self.name
        }

        var showsSSIDActions: Bool {
            self.currentSSID != nil || self.showsPermissionAction || !self.boundSSIDs.isEmpty
        }

        var showsRemoteCopyAction: Bool {
            self.remoteSubscriptionURL != nil
        }
    }

    @EnvironmentObject var appViewModel: AppViewModel
    @EnvironmentObject var proxyStore: ProxyStore
    @Environment(\.accessibilityReduceMotion) var reduceMotion

    @AppStorage("clashbar.proxy.group.sort_nodes_by_latency") var sortGroupNodesByLatency: Bool = false
    @AppStorage("clashbar.proxy.group.show_latency_history") var showLatencyHistory: Bool = false
    @AppStorage("clashbar.proxy.group.hide_hidden") var hideHiddenProxyGroups: Bool = true
    @AppStorage("clashbar.proxy.providers.collapsed") var isProxyProvidersCollapsed: Bool = false

    @State var copiedProxyCommandTarget: ProxyCommandCopyTarget?
    @State var proxyCommandCopyResetTask: Task<Void, Never>?
    @State var hoveredProviderName: String?
    @State private var hoveredTunStack: String?

    var body: some View {
        self.proxyTabBody
            .onDisappear {
                self.proxyCommandCopyResetTask?.cancel()
                self.proxyCommandCopyResetTask = nil
            }
    }

    func handleCopyProxyCommand(_ target: ProxyCommandCopyTarget, action: () -> Void) {
        action()

        self.proxyCommandCopyResetTask?.cancel()
        self.proxyCommandCopyResetTask = nil

        withAnimation(self.reduceMotion ? nil : .snappy(duration: T.AnimationDuration.quick)) {
            self.copiedProxyCommandTarget = target
        }

        self.proxyCommandCopyResetTask = Task { @MainActor in
            do {
                try await Task.sleep(nanoseconds: 1_600_000_000)
            } catch {
                return
            }

            guard !Task.isCancelled else { return }
            withAnimation(self.reduceMotion ? nil : .easeOut(duration: T.AnimationDuration.quick)) {
                self.copiedProxyCommandTarget = nil
            }
            self.proxyCommandCopyResetTask = nil
        }
    }

    private func configMenuRemoteSubtitle(state: RemoteConfigMenuState) -> String? {
        ValueFormatter.remoteConfigMenuStatusLine(
            autoUpdateEnabled: state.autoUpdateEnabled,
            nextUpdateAt: state.nextUpdateAt,
            lastUpdateAt: state.updatedAt,
            language: self.appViewModel.uiLanguage)
            ?? state.updatedAt.map(ValueFormatter.dateTime)
            ?? "--"
    }

    private func configMenuSSIDBadgeText(for ssids: [String]) -> String? {
        guard !ssids.isEmpty else { return nil }
        let joined = ssids.joined(separator: ", ")
        if joined.count <= 22 {
            return joined
        }
        guard let firstSSID = ssids.first else { return nil }
        let remainingCount = ssids.count - 1
        guard remainingCount > 0 else { return firstSSID }
        return "\(firstSSID) +\(remainingCount)"
    }

    private func makeConfigMenuItemContext(for name: String) -> ConfigMenuItemContext {
        let remoteSubscription = self.appViewModel.remoteConfigSubscriptions[name]
        let isRemote = remoteSubscription != nil
        let remoteState = self.appViewModel.remoteConfigMenuState(for: name)
        let remoteSubtitle = isRemote ? self.configMenuRemoteSubtitle(state: remoteState) : nil
        let normalizedConfigFileName = name.trimmed
        let boundSSIDs = self.appViewModel.ssidStrategyRules
            .filter { $0.configFileName == normalizedConfigFileName }
            .map(\.ssid)
            .sorted { $0.localizedStandardCompare($1) == .orderedAscending }
        let currentSSID = self.appViewModel.ssidStrategyCurrentSSID?.trimmedNonEmpty
        let isCurrentSSIDBound = currentSSID.map { boundSSIDs.contains($0) } ?? false
        let showsPermissionAction = self.appViewModel.ssidStrategyEnabled
            && currentSSID == nil
            && self.appViewModel.ssidStrategyAuthorizationStatus == .notDetermined
        let ssidBadgeHelpText = boundSSIDs.isEmpty
            ? nil
            : self.tr("ui.quick.ssid.bound_label", boundSSIDs.joined(separator: ", "))

        return ConfigMenuItemContext(
            name: name,
            isRemote: isRemote,
            isSelected: name == self.appViewModel.selectedConfigName,
            remoteState: remoteState,
            remoteSubtitle: remoteSubtitle,
            boundSSIDs: boundSSIDs,
            currentSSID: currentSSID,
            isCurrentSSIDBound: isCurrentSSIDBound,
            showsPermissionAction: showsPermissionAction,
            remoteSubscriptionURL: remoteSubscription?.urlString.trimmedNonEmpty,
            ssidBadgeText: self.configMenuSSIDBadgeText(for: boundSSIDs),
            ssidBadgeHelpText: ssidBadgeHelpText)
    }

    private func ssidStrategyMenuStatusText() -> String {
        self.appViewModel.isSSIDStrategyAuthorized
            ? self.appViewModel.ssidStrategyCurrentSSIDText()
            : self.appViewModel.ssidStrategyAuthorizationStatusText()
    }

    private func configMenuItemContexts() -> [ConfigMenuItemContext] {
        self.appViewModel.availableConfigFileNames
            .sorted { $0.localizedStandardCompare($1) == .orderedAscending }
            .map { self.makeConfigMenuItemContext(for: $0) }
    }

    private func configMenuRefresh(_ context: ConfigMenuItemContext) -> some View {
        let phase = context.remoteState.phase
        let label: String = switch phase {
        case .idle:
            [self.tr("ui.action.refresh"), context.remoteSubtitle]
                .compactMap { $0?.trimmedNonEmpty }
                .joined(separator: "\n")
        case .refreshing: self.tr("ui.quick.remote.refreshing")
        case .failed: self.tr("ui.quick.remote.refresh_failed")
        case .reloadFailed: self.tr("ui.quick.remote.reload_failed")
        }
        let failed = phase == .failed || phase == .reloadFailed

        return self.compactAsyncIconButton(
            symbol: failed ? "exclamationmark.triangle.fill" : "arrow.clockwise",
            label: label,
            tint: failed ? self.nativeCritical : self.nativeAccent,
            baseTint: failed ? self.nativeCritical : self.nativeSecondaryLabel,
            isLoading: phase == .refreshing,
            size: T.listActionSize,
            fontSize: T.FontSize.caption)
        {
            await self.appViewModel.refreshRemoteConfigFile(named: context.name)
        }
    }

    private func configMenuItem(
        for context: ConfigMenuItemContext,
        reserveRefresh: Bool = false,
        dismiss: @escaping () -> Void) -> some View
    {
        AttachedPopoverMenuItem(
            title: context.name,
            subtitle: context.remoteSubtitle,
            leadingSymbol: context.isRemote ? "link" : "doc.text",
            selected: context.isSelected,
            status: {
                if let ssids = context.ssidBadgeText {
                    HStack(spacing: T.space4) {
                        Image(systemName: "wifi")
                            .foregroundStyle(context.isCurrentSSIDBound ? self.nativePositive : T.categoryColor)
                        Text(ssids).lineLimit(1).truncationMode(.middle)
                    }
                    .font(.app(size: T.FontSize.caption))
                    .foregroundStyle(T.detailLabel)
                    .frame(maxWidth: 110, alignment: .trailing)
                    .fixedSize(horizontal: true, vertical: false)
                    .padding(.trailing, reserveRefresh ? T.listActionSize + T.space4 : 0)
                    .help(context.ssidBadgeHelpText ?? ssids)
                }
            },
            control: {
                if context.isRemote { self.configMenuRefresh(context) }
            },
            action: {
                dismiss()
                Task { await self.appViewModel.selectConfigFile(named: context.name) }
            })
            .contextMenu {
                if let currentSSID = context.currentSSID {
                    Button(
                        context.isCurrentSSIDBound
                            ? self.tr("ui.quick.ssid.unbind_current_named", currentSSID)
                            : self.tr("ui.quick.ssid.bind_current_named", currentSSID))
                    {
                        self.appViewModel.toggleCurrentSSIDBinding(for: context.name)
                    }
                } else if context.showsPermissionAction {
                    Button(self.tr("ui.quick.ssid.request_permission")) {
                        self.appViewModel.refreshSSIDStrategyState(requestAuthorizationIfNeeded: true)
                    }
                }

                ForEach(context.boundSSIDs, id: \.self) { ssid in
                    Button(self.tr("ui.quick.ssid.unbind_named", ssid)) {
                        self.appViewModel.removeSSIDStrategyBinding(ssid: ssid)
                    }
                }

                if context.showsSSIDActions, context.showsRemoteCopyAction {
                    Divider()
                }

                if let urlString = context.remoteSubscriptionURL {
                    Button(self.tr("ui.action.copy_subscription_url")) {
                        self.appViewModel.copyTextToPasteboard(urlString)
                    }
                }

                if context.showsSSIDActions || context.showsRemoteCopyAction {
                    Divider()
                }
                Button(role: .destructive) {
                    Task { await self.appViewModel.deleteConfigFile(named: context.name) }
                } label: {
                    Text(self.tr("ui.action.delete"))
                }
            }
    }

    @ViewBuilder
    private func configMenuContent(dismiss: @escaping () -> Void) -> some View {
        let contexts = self.configMenuItemContexts()
        let localContexts = contexts.filter { !$0.isRemote }
        let remoteContexts = contexts.filter(\.isRemote)

        if !contexts.isEmpty {
            MenuSelectionList(selection: self.appViewModel.selectedConfigName) {
                VStack(spacing: 0) {
                    if !localContexts.isEmpty {
                        self.menuSectionHeader(
                            self.tr("ui.quick.configs.local_section"),
                            symbol: "folder",
                            count: String(localContexts.count))
                        ForEach(localContexts) { context in
                            self.configMenuItem(for: context, reserveRefresh: !remoteContexts.isEmpty, dismiss: dismiss)
                        }
                    }
                    if !remoteContexts.isEmpty {
                        self.menuSectionHeader(
                            self.tr("ui.quick.configs.remote_section"),
                            symbol: "icloud",
                            count: String(remoteContexts.count))
                            .padding(.top, localContexts.isEmpty ? 0 : T.space4)
                        ForEach(remoteContexts) { context in
                            self.configMenuItem(for: context, dismiss: dismiss)
                        }
                    }
                }
            }
            AttachedPopoverMenuDivider()
        }

        HStack(spacing: T.space8) {
            self.menuTextAction(self.tr("ui.quick.import_file"), symbol: "square.and.arrow.down") {
                dismiss()
                Task { await self.appViewModel.importLocalConfigFile() }
            }
            .help(self.tr("ui.quick.import_local_config"))
            self.menuTextAction(self.tr("ui.quick.import_url"), symbol: "link.badge.plus") {
                dismiss()
                Task { await self.appViewModel.importRemoteConfigFile() }
            }
            .help(self.tr("ui.quick.import_remote_config"))
            Spacer(minLength: T.space4)
            HStack(spacing: T.space4) {
                self.compactTopIcon("folder", label: self.tr("ui.quick.show_in_finder")) {
                    dismiss()
                    self.appViewModel.showSelectedConfigInFinder()
                }
                self.compactTopIcon("arrow.clockwise", label: self.tr("ui.quick.reload_config_list")) {
                    dismiss()
                    self.appViewModel.reloadConfigFileList()
                }
                self.compactTopIcon("arrow.triangle.2.circlepath", label: self.tr("ui.quick.update_remote_configs")) {
                    dismiss()
                    await self.appViewModel.updateAllRemoteConfigFiles()
                }
            }
        }
        .padding(.horizontal, T.space4)

        self.controlRow(self.tr("ui.quick.ssid.auto_switch"), symbol: "wifi") {
            if self.appViewModel.ssidStrategyEnabled {
                let status = self.ssidStrategyMenuStatusText()
                Text(status)
                    .font(.app(size: T.FontSize.caption))
                    .foregroundStyle(self.nativeSecondaryLabel)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .help(status)
            }
            Toggle(self.tr("ui.quick.ssid.auto_switch"), isOn: self.$appViewModel.ssidStrategyEnabled)
                .labelsHidden()
                .toggleStyle(.switch)
                .controlSize(.small)
                .help(self.tr(self.appViewModel.ssidStrategyEnabled
                        ? "ui.quick.ssid.disable_auto_switch"
                        : "ui.quick.ssid.enable_auto_switch"))
        }
        .help(self.tr("ui.quick.ssid.usage_hint"))
    }

    var proxyTabBody: some View {
        VStack(alignment: .leading, spacing: T.space8) {
            TrafficOverviewView()
            if self.appViewModel.isRemoteTarget {
                self.tunModeQuickToggleRow
            } else {
                self.proxyQuickRows
                ExitIPSection(store: self.appViewModel.exitIPStore, showLatencyHistory: self.showLatencyHistory)
            }
            if !self.proxyStore.proxyProvidersDetail.isEmpty {
                proxyProvidersSection
            }
            proxyGroupsSection
        }
        .padding(.bottom, T.space4)
    }

    var proxyQuickRows: some View {
        let localTargetDisplay = self.appViewModel.localProxyCommandTargetDisplay()
        let managedTargetDisplay = self.appViewModel.managedEndpointProxyCommandTargetDisplay()
        let showManagedTargetAction = localTargetDisplay != managedTargetDisplay

        return VStack(spacing: 0) {
            AttachedPopoverMenu(
                onWillPresent: {
                    self.appViewModel.refreshRemoteConfigMenuStates()
                },
                label: { hovered in
                    self.controlRow(self.tr("ui.quick.switch_config"), symbol: "doc.text") {
                        HStack(spacing: T.space2) {
                            Text(self.appViewModel.selectedConfigName)
                                .font(.app(size: T.FontSize.callout))
                                .lineLimit(1)
                                .truncationMode(.middle)
                                .foregroundStyle(nativeSecondaryLabel)
                            Image(systemName: "chevron.right")
                                .frame(width: T.listActionSize)
                                .font(.app(size: T.FontSize.caption, weight: .medium))
                                .foregroundStyle(nativeTertiaryLabel)
                        }
                    }
                    .background(self.nativeHoverRowBackground(hovered))
                    .help(self.appViewModel.selectedConfigName)
                },
                content: { dismiss in
                    self.configMenuContent(dismiss: dismiss)
                })
                .buttonStyle(.plain)

            self.systemProxyQuickToggleRow
            self.tunModeQuickToggleRow
            self.controlRow(self.tr("ui.quick.copy_terminal"), symbol: "terminal") {
                HStack(spacing: T.space2) {
                    self.proxyCommandActionButton(
                        title: self.appViewModel.localProxyCommandHostDisplay(),
                        target: .local,
                        helpTitle: self.tr("ui.quick.copy_terminal"),
                        helpDetail: localTargetDisplay)
                    {
                        self.appViewModel.copyLocalProxyCommand()
                    }

                    if showManagedTargetAction {
                        self.proxyCommandActionButton(
                            title: self.appViewModel.managedEndpointProxyCommandHostDisplay(),
                            target: .currentEndpoint,
                            helpTitle: self.tr("ui.quick.copy_terminal_current_endpoint"),
                            helpDetail: managedTargetDisplay)
                        {
                            self.appViewModel.copyManagedEndpointProxyCommand()
                        }
                    }
                }
            }
        }
    }

    func proxyCommandActionButton(
        title: String,
        target: ProxyCommandCopyTarget,
        helpTitle: String,
        helpDetail: String,
        action: @escaping () -> Void) -> some View
    {
        let copied = self.copiedProxyCommandTarget == target
        let foreground = copied ? self.nativePrimaryLabel : self.nativeSecondaryLabel
        let iconForeground = copied
            ? self.nativePositive.opacity(T.Opacity.solid)
            : self.nativeTertiaryLabel

        return Button {
            self.handleCopyProxyCommand(target) {
                action()
            }
        } label: {
            HStack(spacing: T.space4) {
                Text(title)
                    .font(.app(size: T.FontSize.caption, weight: .medium))
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .minimumScaleFactor(T.minimumScale)
                    .monospacedDigit()
                    .foregroundStyle(foreground)
                Image(systemName: copied ? "checkmark.circle.fill" : "doc.on.doc")
                    .font(.app(size: T.FontSize.caption, weight: .semibold))
                    .foregroundStyle(iconForeground)
                    .frame(width: T.listActionSize)
            }
            .padding(.vertical, T.space2)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help("\(helpTitle)\n\(helpDetail)")
    }

    var systemProxyRowTitle: String {
        if let scopeLabel = self.systemProxyScopeLabel {
            return "\(self.tr("ui.quick.system_proxy")) (\(scopeLabel))"
        }
        return self.tr("ui.quick.system_proxy")
    }

    var systemProxyQuickToggleRow: some View {
        HStack(spacing: T.space6) {
            self.systemProxyCompositeIcon
            HStack(spacing: T.space2) {
                Text(self.systemProxyRowTitle)
                    .font(.app(size: T.FontSize.body))
                    .foregroundStyle(nativePrimaryLabel)
                    .lineLimit(1)
                    .minimumScaleFactor(T.minimumScale)

                if self.shouldShowSystemProxyRemoteWarning {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.app(size: T.FontSize.caption, weight: .semibold))
                        .foregroundStyle(nativeWarning.opacity(T.Opacity.solid))
                        .help(self.tr("ui.system_proxy.remote_target_warning"))
                        .accessibilityLabel(self.tr("ui.system_proxy.remote_target_warning"))
                }
            }
            .layoutPriority(1)

            Spacer(minLength: 0)
            if self.proxyStore.isProxySyncing {
                ProgressView().controlSize(.mini)
            } else if let detailText = self.systemProxyInlineFailureText {
                HStack(spacing: T.space4) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(self.nativeWarning)
                    Text(detailText)
                        .foregroundStyle(self.nativeSecondaryLabel)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .font(.app(size: T.FontSize.caption, weight: .medium))
                .padding(.vertical, T.space4)
            }

            Toggle(self.systemProxyRowTitle, isOn: Binding(
                get: { self.appViewModel.isSystemProxyEnabled },
                set: { value in
                    Task { await self.appViewModel.toggleSystemProxy(value) }
                }))
                .labelsHidden()
                .toggleStyle(.switch)
                .controlSize(.small)
                .disabled(self.proxyStore.isProxySyncing || self.appViewModel.isCoreActionProcessing)
                .fixedSize()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, T.space4)
        .frame(minHeight: T.controlRowHeight)
    }

    var systemProxyInlineFailureText: String? {
        guard !self.appViewModel.isSystemProxyEnabled else { return nil }
        return self.appViewModel.systemProxyOpenFailureHint?.trimmedNonEmpty
    }

    var systemProxyScopeLabel: String? {
        if self.appViewModel.isSystemProxyUsingRemoteCore {
            return self.tr("ui.machine.remote_label")
        }
        return nil
    }

    var shouldShowSystemProxyRemoteWarning: Bool {
        self.appViewModel.isSystemProxyUsingRemoteCore
    }

    static let tunStackOptions = ["system", "gvisor", "mixed", "mips"]

    var tunModeQuickToggleRow: some View {
        self.controlRow(self.tr("ui.quick.tun_mode"), symbol: "shield.lefthalf.filled") {
            HStack(spacing: T.space8) {
                HStack(spacing: T.space1) {
                    ForEach(Self.tunStackOptions, id: \.self) { option in
                        self.tunStackChip(option)
                    }
                }
                .padding(T.space2)
                .background(self.nativeBadgeFill, in: .rect(cornerRadius: T.cornerRadius + T.space2))
                if self.appViewModel.isTunSyncing {
                    ProgressView().controlSize(.mini)
                }
                Toggle(self.tr("ui.quick.tun_mode"), isOn: Binding(
                    get: { self.appViewModel.isTunEnabled },
                    set: { value in
                        Task { await self.appViewModel.toggleTunMode(value) }
                    }))
                    .labelsHidden()
                    .toggleStyle(.switch)
                    .controlSize(.small)
                    .disabled(!self.appViewModel.isTunToggleEnabled)
                    .fixedSize()
            }
        }
    }

    func tunStackChip(_ option: String) -> some View {
        let active = self.appViewModel.isTunEnabled
            && self.appViewModel.tunStack?.caseInsensitiveCompare(option) == .orderedSame
        let mipsUnsupported = option.caseInsensitiveCompare("mips") == .orderedSame
            && !self.appViewModel.isMipsStackSupported
        let enabled = self.appViewModel.isTunToggleEnabled && !mipsUnsupported
        let hint = mipsUnsupported
            ? self.tr("app.tun.mips_requires_upgrade", AppViewModel.mipsStackMinimumCoreVersion)
            : self.tr("ui.quick.tun_stack_switch_hint")
        let hovered = enabled && self.hoveredTunStack == option

        let activate = {
            guard enabled else { return }
            Task { await self.appViewModel.selectTunStack(option) }
        }

        return Text(option)
            .font(.app(size: T.FontSize.caption, weight: active ? .semibold : .medium))
            .foregroundStyle(active || hovered ? self.nativePrimaryLabel : self.nativeSecondaryLabel)
            .lineLimit(1)
            .padding(.horizontal, T.space6)
            .frame(height: 18)
            .background {
                if active {
                    RoundedRectangle(cornerRadius: T.cornerRadius, style: .continuous)
                        .fill(T.segmentFill)
                        .shadow(color: self.nativeShadow.opacity(0.12), radius: 1, y: 1)
                } else if hovered {
                    RoundedRectangle(cornerRadius: T.cornerRadius).fill(self.nativeBadgeFill)
                }
            }
            .accessibilityAddTraits(active ? [.isSelected, .isButton] : .isButton)
            .accessibilityAction { activate() }
            .contentShape(Rectangle())
            .opacity(enabled ? 1 : 0.5)
            .onHover {
                self.hoveredTunStack = self.nextHovered(current: self.hoveredTunStack, target: option, isHovering: $0)
            }
            .onTapGesture(count: 2, perform: activate)
            .help(hint)
            .accessibilityLabel(option)
            .accessibilityHint(hint)
    }

    var systemProxyCompositeIcon: some View {
        ZStack {
            self.systemProxyCompositeIconLayer(
                tint: self.systemProxyHelperInstalledTint,
                alignment: .leading)
            self.systemProxyCompositeIconLayer(
                tint: self.systemProxyHelperProcessTint,
                alignment: .trailing)
        }
        .frame(width: T.rowIconWidth, height: T.rowIconWidth)
        .help(self.systemProxyCompositeIconHelp)
    }

    func systemProxyCompositeIconLayer(tint: Color, alignment: Alignment) -> some View {
        Image(systemName: "network")
            .font(.app(size: T.FontSize.body, weight: .semibold))
            .foregroundStyle(tint)
            .frame(width: T.rowIconWidth, height: T.rowIconWidth)
            .mask(alignment: alignment) {
                Rectangle()
                    .frame(width: T.rowIconWidth / 2)
            }
    }

    var systemProxyHelperInstalledTint: Color {
        switch self.appViewModel.systemProxyHelperInstalled {
        case .some(true):
            nativePositive.opacity(T.Opacity.solid)
        case .some(false):
            nativeCritical.opacity(T.Opacity.solid)
        case .none:
            nativeSecondaryLabel
        }
    }

    var systemProxyHelperProcessTint: Color {
        switch self.appViewModel.systemProxyHelperProcessRunning {
        case .some(true):
            nativePositive.opacity(T.Opacity.solid)
        case .some(false):
            nativeWarning.opacity(T.Opacity.solid)
        case .none:
            nativeSecondaryLabel
        }
    }

    var systemProxyHelperInstalledHelp: String {
        let value = switch self.appViewModel.systemProxyHelperInstalled {
        case .some(true):
            self.tr("ui.system_proxy.helper_install.ready")
        case .some(false):
            self.tr("ui.system_proxy.helper_install.missing")
        case .none:
            self.tr("ui.common.unknown")
        }
        return "\(self.tr("ui.system_proxy.helper_install")): \(value)"
    }

    var systemProxyHelperProcessHelp: String {
        let value = switch self.appViewModel.systemProxyHelperProcessRunning {
        case .some(true):
            self.tr("ui.system_proxy.helper_process.running")
        case .some(false):
            self.tr("ui.system_proxy.helper_process.stopped")
        case .none:
            self.tr("ui.common.unknown")
        }
        return "\(self.tr("ui.system_proxy.helper_process")): \(value)"
    }

    var systemProxyCompositeIconHelp: String {
        "\(self.systemProxyHelperInstalledHelp)\n\(self.systemProxyHelperProcessHelp)"
    }
}
