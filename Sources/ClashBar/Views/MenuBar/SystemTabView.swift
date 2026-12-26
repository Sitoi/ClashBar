import SwiftUI

// swiftlint:disable:next type_name
private typealias T = MenuBarLayoutTokens

private struct SettingsSelectionRowConfiguration<Option: Hashable> {
    let title: String
    let symbol: String
    let selection: Option
    let options: [Option]
    let optionTitle: (Option) -> String
    let onSelect: (Option) -> Void
}

struct SystemTabView: TranslatingView {
    @EnvironmentObject var appViewModel: AppViewModel
    @EnvironmentObject var remoteMachineStore: RemoteMachineStore
    @Binding var showRemoteMachineManager: Bool
    let layout: SettingsLayout
    @FocusState private var focusedPort: ProxyPortKey?
    @State private var isExceptionsExpanded = false

    func settingsToggleRow(
        _ title: String,
        symbol: String,
        isOn: Binding<Bool>,
        isDisabled: Bool = false) -> some View
    {
        HStack(spacing: T.space8) {
            self.controlRowLabel(symbol: symbol, title: title)
                .layoutPriority(1)
            Spacer(minLength: 0)
            Toggle(title, isOn: isOn)
                .labelsHidden()
                .toggleStyle(.switch)
                .controlSize(.small)
                .disabled(isDisabled)
        }
        .padding(.horizontal, T.space4)
        .frame(height: SettingsLayout.rowHeight)
    }

    private func settingsMenuRow(_ title: String, symbol: String, @ViewBuilder control: () -> some View) -> some View {
        HStack(spacing: T.space8) {
            self.controlRowLabel(symbol: symbol, title: title)
                .layoutPriority(1)
            Spacer(minLength: 0)
            control()
                .fillControlWidth()
                .frame(width: self.settingsMenuControlWidth, alignment: .trailing)
        }
        .padding(.horizontal, T.space4)
        .frame(height: SettingsLayout.rowHeight)
    }

    private func settingsSelectionRow(
        _ configuration: SettingsSelectionRowConfiguration<some Hashable>) -> some View
    {
        let selection = Binding(get: { configuration.selection }, set: { configuration.onSelect($0) })
        return self.settingsMenuRow(configuration.title, symbol: configuration.symbol) {
            Picker(configuration.title, selection: selection) {
                ForEach(configuration.options, id: \.self) { option in
                    Text(configuration.optionTitle(option)).tag(option)
                }
            }
            .labelsHidden()
            .pickerStyle(.menu)
            .controlSize(.small)
        }
    }

    private func settingsPortFieldRow(
        _ title: String,
        symbol: String,
        key: ProxyPortKey,
        local: Binding<String>) -> some View
    {
        let target = self.remoteMachineStore.activeTarget
        let text = Binding<String>(
            get: { target.isLocal ? local.wrappedValue : self.appViewModel.remotePortText(key) },
            set: { value in
                guard target == self.remoteMachineStore.activeTarget else { return }
                if target.isLocal {
                    local.wrappedValue = value
                    self.appViewModel.scheduleProxyPortsAutoSaveIfNeeded()
                } else {
                    self.appViewModel.editRemotePort(key, text: value)
                }
            })
        return HStack(spacing: T.space8) {
            self.controlRowLabel(symbol: symbol, title: title)
                .layoutPriority(1)

            Spacer(minLength: 0)

            TextField(self.tr("ui.placeholder.port"), text: text)
                .textFieldStyle(.plain)
                .focused(self.$focusedPort, equals: key)
                .accessibilityLabel(title)
                .font(.app(size: T.FontSize.callout).monospacedDigit())
                .foregroundStyle(text.wrappedValue == "0" && self.focusedPort != key
                    ? self.nativeSecondaryLabel : self.nativePrimaryLabel)
                .multilineTextAlignment(.trailing)
                .padding(.horizontal, T.space8)
                .frame(width: self.settingsPortFieldWidth, height: T.compactRowHeight)
                .background(self.nativeBadgeFill, in: .rect(cornerRadius: T.cornerRadius))
                .overlay {
                    if self.focusedPort == key {
                        RoundedRectangle(cornerRadius: T.cornerRadius)
                            .strokeBorder(self.nativeAccent, lineWidth: 2)
                            .allowsHitTesting(false)
                    }
                }
                .onSubmit {
                    Task {
                        guard target == self.remoteMachineStore.activeTarget else { return }
                        await self.appViewModel.applyProxyPorts(autoSaved: true)
                    }
                }
        }
    }

    func systemProxyExceptionBinding(id: EditableSystemProxyException.ID) -> Binding<String> {
        Binding(
            get: {
                self.appViewModel.systemProxyExceptions.first(where: { $0.id == id })?.value ?? ""
            },
            set: { value in
                guard let index = self.appViewModel.systemProxyExceptions.firstIndex(where: { $0.id == id }) else {
                    return
                }
                self.appViewModel.systemProxyExceptions[index].value = value
            })
    }

    func systemProxyExceptionRow(_ exception: EditableSystemProxyException) -> some View {
        HStack(spacing: T.space4) {
            TextField(
                self.tr("ui.placeholder.system_proxy_exception"),
                text: self.systemProxyExceptionBinding(id: exception.id))
                .textFieldStyle(.roundedBorder)
                .controlSize(.small)
                .font(.app(size: T.FontSize.body, weight: .regular))
                .foregroundStyle(nativePrimaryLabel)

            Button {
                self.appViewModel.removeSystemProxyExceptionDraft(id: exception.id)
            } label: {
                Image(systemName: "xmark.circle.fill")
                    .foregroundStyle(nativeCritical.opacity(T.Opacity.solid))
            }
            .buttonStyle(.borderless)
            .accessibilityLabel(self.tr("ui.action.remove_exception"))
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    func maintenanceActionButton(_ title: String, symbol: String, action: @escaping () async -> Void) -> some View {
        Button {
            Task { await action() }
        } label: {
            Label {
                Text(title)
                    .lineLimit(1)
                    .multilineTextAlignment(.center)
            } icon: {
                Image(systemName: symbol)
            }
            .frame(maxWidth: .infinity, alignment: .center)
        }
        .appBorderedButtonStyle()
        .controlSize(.small)
        .disabled(!self.maintenanceActionEnabled)
    }

    func settingsFeedbackBanner(text: String, color: Color, symbol: String) -> some View {
        HStack(spacing: T.space6) {
            Image(systemName: symbol)
                .font(.app(size: T.FontSize.caption, weight: .semibold))
                .foregroundStyle(color)

            Text(text)
                .font(.app(size: T.FontSize.caption, weight: .medium))
                .foregroundStyle(nativePrimaryLabel)
                .lineLimit(2)

            Spacer(minLength: 0)
        }
        .menuRowPadding(vertical: T.space4)
        .background {
            RoundedRectangle(cornerRadius: T.cornerRadius, style: .continuous)
                .fill(nativeControlFill)
                .overlay {
                    RoundedRectangle(cornerRadius: T.cornerRadius, style: .continuous)
                        .stroke(color.opacity(0.26), lineWidth: T.stroke)
                }
                .shadow(
                    color: self.nativeShadow.opacity(T.Shadow.standard.opacity),
                    radius: T.Shadow.standard.radius,
                    x: T.Shadow.standard.x,
                    y: T.Shadow.standard.y)
        }
    }

    func statusBarModeLabel(_ mode: StatusBarDisplayMode) -> String {
        switch mode {
        case .iconAndSpeed:
            self.tr("ui.settings.display_mode.icon_and_speed")
        case .iconOnly:
            self.tr("ui.settings.display_mode.icon_only")
        case .speedOnly:
            self.tr("ui.settings.display_mode.speed_only")
        }
    }

    func appearanceModeLabel(_ mode: AppAppearanceMode) -> String {
        switch mode {
        case .system:
            self.tr("ui.settings.appearance.system")
        case .light:
            self.tr("ui.settings.appearance.light")
        case .dark:
            self.tr("ui.settings.appearance.dark")
        }
    }

    var settingsMenuControlWidth: CGFloat {
        min(152, max(118, T.contentWidth * 0.44))
    }

    var settingsPortFieldWidth: CGFloat {
        min(108, max(92, T.contentWidth * 0.31))
    }

    var maintenanceActionEnabled: Bool {
        SystemTabViewModel.maintenanceActionEnabled(session: self.appViewModel)
    }

    var geoUpdateActionEnabled: Bool {
        self.appViewModel.isRuntimeRunning && !self.appViewModel.isGeoUpdateInFlight
    }

    var geoUpdateFeedbackSymbol: String? {
        switch self.appViewModel.geoUpdateState {
        case .idle, .updating:
            nil
        case .succeeded:
            "checkmark.circle"
        case .failed:
            "exclamationmark.triangle"
        }
    }

    var geoUpdateFeedbackColor: Color {
        switch self.appViewModel.geoUpdateState {
        case .succeeded:
            nativePositive.opacity(T.Opacity.solid)
        case .failed:
            nativeCritical.opacity(T.Opacity.solid)
        default:
            nativeSecondaryLabel
        }
    }

    var isSystemProxyExceptionsSyncing: Bool {
        self.appViewModel.settingsSyncingKey == "system-proxy-exceptions"
    }

    var settingsFeedbackState: (message: String, color: Color, symbol: String)? {
        guard let feedback = SystemTabViewModel.feedbackState(session: appViewModel) else { return nil }
        let color: Color = switch feedback.kind {
        case .error:
            nativeCritical.opacity(T.Opacity.solid)
        case .warning:
            nativeWarning.opacity(T.Opacity.solid)
        case .success:
            nativePositive.opacity(T.Opacity.solid)
        }
        return (feedback.message, color, feedback.symbol)
    }

    func editableCoreSettingBinding(_ setting: AppViewModel.EditableCoreSetting) -> Binding<Bool> {
        Binding(
            get: { self.appViewModel.boolValue(for: setting) },
            set: { value in
                Task { await self.appViewModel.applyEditableCoreSetting(setting, to: value) }
            })
    }

    private var machineManagerRow: some View {
        Button {
            self.showRemoteMachineManager = true
        } label: {
            HStack {
                self.controlRowLabel(symbol: "server.rack", title: self.tr("ui.machine.manage"))
                Spacer()
                Image(systemName: "chevron.right")
                    .frame(width: T.rowIconWidth)
                    .font(.app(size: T.FontSize.caption, weight: .semibold))
                    .foregroundStyle(self.nativeSecondaryLabel)
            }
            .padding(.horizontal, T.space4)
            .frame(height: SettingsLayout.rowHeight)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!self.appViewModel.canSwitchMachine)
    }

    @ViewBuilder
    private var appPreferences: some View {
        let mode = self.remoteMachineStore.startupMode ?? .local
        self.settingsSelectionRow(.init(
            title: self.tr("ui.settings.app_mode"),
            symbol: "rectangle.connected.to.line.below",
            selection: mode,
            options: StartupMode.allCases,
            optionTitle: { self.tr($0.titleKey) },
            onSelect: { selection in
                Task { await self.appViewModel.setAppMode(selection) }
            }))
            .disabled(!self.appViewModel.canSwitchMachine)
        self.machineManagerRow
        self.settingsSelectionRow(.init(
            title: self.tr("ui.settings.menu_bar_style"),
            symbol: "menubar.rectangle",
            selection: self.appViewModel.statusBarDisplayMode,
            options: StatusBarDisplayMode.allCases,
            optionTitle: self.statusBarModeLabel,
            onSelect: { self.appViewModel.statusBarDisplayMode = $0 }))
        self.settingsSelectionRow(.init(
            title: self.tr("ui.settings.language"),
            symbol: "character.book.closed",
            selection: self.appViewModel.uiLanguage,
            options: AppLanguage.allCases,
            optionTitle: { $0 == .zhHans ? self.tr("ui.language.zh_hans") : self.tr("ui.language.en") },
            onSelect: self.appViewModel.setUILanguage))
        self.settingsSelectionRow(.init(
            title: self.tr("ui.settings.appearance"),
            symbol: "circle.lefthalf.filled",
            selection: self.appViewModel.appearanceMode,
            options: AppAppearanceMode.allCases,
            optionTitle: self.appearanceModeLabel,
            onSelect: self.appViewModel.setAppearanceMode))
    }

    var body: some View {
        typealias PortField = (titleKey: String, symbol: String, text: Binding<String>, key: ProxyPortKey)
        let proxyPortFields: [PortField] = [
            ("ui.settings.port.port", "network", self.$appViewModel.settingsPort, .http),
            ("ui.settings.port.socks", "wave.3.right", self.$appViewModel.settingsSocksPort, .socks),
            ("ui.settings.port.mixed", "arrow.triangle.merge", self.$appViewModel.settingsMixedPort, .mixed),
            ("ui.settings.port.redir", "arrowshape.turn.up.right", self.$appViewModel.settingsRedirPort, .redir),
            ("ui.settings.port.tproxy", "shield.lefthalf.filled", self.$appViewModel.settingsTProxyPort, .tproxy),
        ]
        let local = self.layout.local
        let hasConfig = self.layout.hasConfig
        let coreToggleItems: [(id: String, title: String, symbol: String, isOn: Binding<Bool>)] = [
            (
                AppViewModel.EditableCoreSetting.allowLan.id,
                self.tr("ui.settings.allow_lan"),
                "network",
                self.editableCoreSettingBinding(.allowLan)),
            (
                AppViewModel.EditableCoreSetting.ipv6.id,
                self.tr("ui.settings.ipv6"),
                "globe",
                self.editableCoreSettingBinding(.ipv6)),
            (
                AppViewModel.EditableCoreSetting.tcpConcurrent.id,
                self.tr("ui.settings.tcp_concurrent"),
                "point.3.connected.trianglepath.dotted",
                self.editableCoreSettingBinding(.tcpConcurrent)),
        ]
        let maintenanceActions: [(titleKey: String, symbol: String, action: @MainActor () async -> Void)] = [
            (
                "ui.action.flush_fakeip_cache",
                "externaldrive.badge.minus",
                { await self.appViewModel.flushFakeIPCache() }),
            (
                "ui.action.flush_dns_cache",
                "network.badge.shield.half.filled",
                { await self.appViewModel.flushDNSCache() }),
        ]
        return VStack(alignment: .leading, spacing: SettingsLayout.sectionSpacing) {
            VStack(spacing: 0) {
                self.menuSectionHeader(
                    self.tr("ui.section.basic_settings"),
                    symbol: "slider.horizontal.3")
                self.appPreferences
                self.settingsToggleRow(
                    self.tr("ui.settings.launch_at_login"),
                    symbol: "person.crop.circle.badge.checkmark",
                    isOn: Binding(
                        get: { self.appViewModel.launchAtLoginEnabled },
                        set: { self.appViewModel.applyLaunchAtLogin($0) }))
                if local {
                    self.settingsToggleRow(
                        self.tr("ui.settings.auto_start_core"),
                        symbol: "power.circle",
                        isOn: self.$appViewModel.autoStartCoreEnabled)
                }
                if hasConfig {
                    self.settingsMenuRow(self.tr("ui.settings.log_level"), symbol: "text.alignleft") {
                        self.coreLogLevelMenu
                    }
                }
                if local { self.proxyExceptions }
            }
            .animation(.spring(response: 0.30, dampingFraction: 0.80), value: self.isExceptionsExpanded)

            if hasConfig {
                VStack(spacing: 0) {
                    self.menuSectionHeader(
                        self.tr("ui.section.core_settings"),
                        symbol: "gearshape.2",
                        tint: .indigo)
                    ForEach(coreToggleItems, id: \.id) { item in
                        self.settingsToggleRow(
                            item.title,
                            symbol: item.symbol,
                            isOn: item.isOn,
                            isDisabled: self.appViewModel.isCoreSettingSyncing)
                    }
                }

                VStack(spacing: 0) {
                    self.menuSectionHeader(
                        self.tr("ui.section.proxy_ports"),
                        symbol: "point.3.connected.trianglepath.dotted",
                        tint: .teal)

                    VStack(alignment: .leading, spacing: SettingsLayout.portSpacing) {
                        ForEach(proxyPortFields, id: \.titleKey) { item in
                            self.settingsPortFieldRow(
                                self.tr(item.titleKey),
                                symbol: item.symbol,
                                key: item.key,
                                local: item.text)
                                .frame(height: SettingsLayout.rowHeight)
                        }
                    }
                    .padding(.horizontal, T.space4)
                }

                VStack(spacing: 0) {
                    self.menuSectionHeader(
                        self.tr("ui.section.maintenance"),
                        symbol: "wrench.and.screwdriver",
                        tint: .orange)

                    VStack(alignment: .leading, spacing: 0) {
                        HStack(spacing: T.space6) {
                            ForEach(maintenanceActions, id: \.titleKey) { item in
                                self.maintenanceActionButton(self.tr(item.titleKey), symbol: item.symbol) {
                                    await item.action()
                                }
                            }
                        }
                        .frame(height: SettingsLayout.rowHeight)

                        HStack(spacing: T.space6) {
                            Button {
                                Task { await self.appViewModel.upgradeGeo() }
                            } label: {
                                HStack(spacing: T.space4) {
                                    Group {
                                        if self.appViewModel.isGeoUpdateInFlight {
                                            ProgressView()
                                                .controlSize(.mini)
                                        } else if let symbol = self.geoUpdateFeedbackSymbol {
                                            Image(systemName: symbol)
                                                .foregroundStyle(self.geoUpdateFeedbackColor)
                                        } else {
                                            Image(systemName: "arrow.down.circle")
                                        }
                                    }
                                    .frame(width: 16, height: 16)
                                    Text(self.tr("ui.action.update_geo_database"))
                                }
                                .frame(maxWidth: .infinity, alignment: .center)
                            }
                            .appBorderedButtonStyle()
                            .controlSize(.small)
                            .disabled(!self.geoUpdateActionEnabled)

                            if local {
                                Button {
                                    self.appViewModel.showCoreDirectoryInFinder()
                                } label: {
                                    Label(self.tr("ui.action.open_core_directory"), systemImage: "folder")
                                        .frame(maxWidth: .infinity, alignment: .center)
                                }
                                .appBorderedButtonStyle()
                                .controlSize(.small)
                            }
                        }
                        .frame(height: SettingsLayout.rowHeight)
                    }
                    .padding(.horizontal, T.space4)
                }
            }
        }
        .overlay(alignment: .top) {
            if let feedback = settingsFeedbackState {
                self.settingsFeedbackBanner(
                    text: feedback.message,
                    color: feedback.color,
                    symbol: feedback.symbol)
            }
        }
    }

    @ViewBuilder
    private var proxyExceptions: some View {
        Button {
            self.isExceptionsExpanded.toggle()
        } label: {
            HStack(spacing: T.space8) {
                self.controlRowLabel(
                    symbol: "arrowshape.turn.up.right.circle",
                    title: self.tr("ui.section.system_proxy_exceptions"))
                    .layoutPriority(1)
                Spacer(minLength: 0)
                HStack(spacing: T.space2) {
                    let count = self.appViewModel.systemProxyExceptions.count
                    if count > 0 {
                        Text("\(count)")
                            .foregroundStyle(nativeSecondaryLabel)
                            .lineLimit(1)
                    }
                    Image(systemName: "chevron.right")
                        .frame(width: T.rowIconWidth)
                        .font(.app(size: T.FontSize.caption, weight: .semibold))
                        .foregroundStyle(nativeTertiaryLabel)
                        .rotationEffect(.degrees(self.isExceptionsExpanded ? 90 : 0))
                }
                .font(.app(size: T.FontSize.caption, weight: .medium))
            }
            .padding(.horizontal, T.space4)
            .frame(height: SettingsLayout.rowHeight)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)

        if self.isExceptionsExpanded {
            self.proxyExceptionEditor
        }
    }

    private var proxyExceptionEditor: some View {
        VStack(alignment: .leading, spacing: T.space4) {
            Text(self.tr("ui.settings.system_proxy_exceptions_hint"))
                .font(.app(size: T.FontSize.caption, weight: .regular))
                .foregroundStyle(nativeSecondaryLabel)
                .fixedSize(horizontal: false, vertical: true)

            if self.appViewModel.systemProxyExceptions.isEmpty {
                Text(self.tr("ui.settings.system_proxy_exceptions_empty"))
                    .font(.app(size: T.FontSize.body, weight: .regular))
                    .foregroundStyle(nativeSecondaryLabel)
            } else {
                VStack(alignment: .leading, spacing: T.space4) {
                    ForEach(self.appViewModel.systemProxyExceptions) { item in
                        self.systemProxyExceptionRow(item)
                    }
                }
            }

            HStack(spacing: T.space4) {
                TextField(
                    self.tr("ui.placeholder.system_proxy_exception"),
                    text: self.$appViewModel.systemProxyNewException)
                    .textFieldStyle(.roundedBorder)
                    .controlSize(.small)
                    .font(.app(size: T.FontSize.body, weight: .regular))
                    .foregroundStyle(nativePrimaryLabel)
                    .onSubmit {
                        self.appViewModel.addSystemProxyExceptionDraft()
                    }

                Button(self.tr("ui.action.add_exception")) {
                    self.appViewModel.addSystemProxyExceptionDraft()
                }
                .appBorderedButtonStyle()
                .controlSize(.small)
                .disabled(!self.appViewModel.canAddSystemProxyException || self
                    .isSystemProxyExceptionsSyncing)
            }

            HStack(spacing: T.space4) {
                Button {
                    self.appViewModel.restoreDefaultSystemProxyExceptionsDraft()
                } label: {
                    Label(self.tr("ui.action.restore_defaults"), systemImage: "arrow.counterclockwise")
                        .frame(maxWidth: .infinity, alignment: .center)
                }
                .appBorderedButtonStyle()
                .controlSize(.small)
                .disabled(self.isSystemProxyExceptionsSyncing)

                Button {
                    Task { await self.appViewModel.saveSystemProxyExceptions() }
                } label: {
                    Label(self.tr("ui.action.save_exceptions"), systemImage: "checkmark.circle")
                        .frame(maxWidth: .infinity, alignment: .center)
                }
                .appBorderedButtonStyle()
                .controlSize(.small)
                .disabled(self.isSystemProxyExceptionsSyncing)
            }
        }
        .menuRowPadding(vertical: T.space4)
    }
}
