import SwiftUI

// swiftlint:disable:next type_name
private typealias T = MenuBarLayoutTokens

struct SystemTabView: TranslatingView {
    @EnvironmentObject var appViewModel: AppViewModel
    @EnvironmentObject var remoteMachineStore: RemoteMachineStore
    @Binding var showRemoteMachineManager: Bool
    let layout: SettingsLayout
    @FocusState private var focusedPort: ProxyPortKey?
    @State private var hoveredPort: ProxyPortKey?
    @State private var isExceptionsExpanded = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func settingsToggleRow(
        _ title: String,
        symbol: String,
        isOn: Binding<Bool>,
        isDisabled: Bool = false) -> some View
    {
        self.controlRow(title, symbol: symbol) {
            Toggle(title, isOn: isOn)
                .labelsHidden()
                .toggleStyle(.switch)
                .controlSize(.small)
                .disabled(isDisabled)
        }
    }

    private func settingsMenuRow(_ title: String, symbol: String, @ViewBuilder control: () -> some View) -> some View {
        self.controlRow(title, symbol: symbol) {
            control()
                .buttonStyle(.borderless)
                .fixedSize()
        }
    }

    private func settingsSelectionRow<Option: CaseIterable & Hashable>(
        title: String,
        symbol: String,
        selection: Option,
        optionTitle: @escaping (Option) -> String,
        onSelect: @escaping (Option) -> Void) -> some View where Option.AllCases: RandomAccessCollection
    {
        self.settingsMenuRow(title, symbol: symbol) {
            Picker(title, selection: Binding(get: { selection }, set: { onSelect($0) })) {
                ForEach(Option.allCases, id: \.self) { option in
                    Text(optionTitle(option)).tag(option)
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
        return self.controlRow(title, symbol: symbol) {
            TextField(self.tr("ui.placeholder.port"), text: text)
                .textFieldStyle(.plain)
                .focused(self.$focusedPort, equals: key)
                .accessibilityLabel(title)
                .font(.app(size: T.FontSize.callout).monospacedDigit())
                .foregroundStyle(text.wrappedValue == "0" && self.focusedPort != key
                    ? self.nativeSecondaryLabel : self.nativePrimaryLabel)
                .multilineTextAlignment(.trailing)
                .padding(.horizontal, T.space4)
                .frame(width: self.settingsPortFieldWidth, height: T.compactRowHeight)
                .contentShape(Rectangle())
                .background(
                    self.focusedPort == key ? T.segmentFill : self.hoveredPort == key ? self.nativeBadgeFill : .clear,
                    in: .rect(cornerRadius: T.cornerRadius))
                .onHover {
                    self.hoveredPort = self.nextHovered(current: self.hoveredPort, target: key, isHovering: $0)
                }
                .overlay {
                    if self.focusedPort == key {
                        RoundedRectangle(cornerRadius: T.cornerRadius)
                            .strokeBorder(self.nativeAccent, lineWidth: 2)
                            .allowsHitTesting(false)
                    }
                }
                .padding(.trailing, -T.space4)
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

    private func maintenanceButton(
        _ title: String,
        symbol: String,
        tint: Color? = nil,
        loading: Bool = false,
        action: @escaping () -> Void) -> some View
    {
        Button(action: action) {
            HStack(spacing: T.space8) {
                Group {
                    if loading {
                        ProgressView().controlSize(.mini)
                    } else {
                        Image(systemName: symbol)
                            .foregroundStyle(tint ?? self.nativeSecondaryLabel)
                    }
                }
                .frame(width: T.rowIconWidth, height: T.rowIconWidth)
                Text(title)
                    .foregroundStyle(T.detailLabel)
                    .lineLimit(1)
                    .minimumScaleFactor(T.minimumScale)
            }
            .font(.app(size: T.FontSize.callout, weight: .medium))
            .frame(maxWidth: .infinity, alignment: .leading)
            .menuRowPadding(vertical: T.space1)
            .contentShape(Rectangle())
        }
        .buttonStyle(.borderless)
        .help(title)
    }

    private var maintenance: some View {
        let geo = self.geoUpdateFeedback
        return VStack(spacing: 0) {
            self.menuSectionHeader(self.tr("ui.section.maintenance"), symbol: "wrench.and.screwdriver")
            HStack(spacing: T.space8) {
                self.maintenanceButton(self.tr("ui.action.flush_fakeip_cache"), symbol: "externaldrive.badge.minus") {
                    Task { await self.appViewModel.flushFakeIPCache() }
                }
                self.maintenanceButton(
                    self.tr("ui.action.flush_dns_cache"),
                    symbol: "network.badge.shield.half.filled")
                {
                    Task { await self.appViewModel.flushDNSCache() }
                }
            }
            .disabled(!self.maintenanceActionEnabled)
            .frame(height: SettingsLayout.rowHeight)

            HStack(spacing: T.space8) {
                self.maintenanceButton(
                    self.tr("ui.action.update_geo_database"),
                    symbol: geo.symbol,
                    tint: geo.tint,
                    loading: self.appViewModel.isGeoUpdateInFlight)
                {
                    Task { await self.appViewModel.upgradeGeo() }
                }
                .disabled(!self.geoUpdateActionEnabled)

                if self.layout.local {
                    self.maintenanceButton(self.tr("ui.action.open_core_directory"), symbol: "folder") {
                        self.appViewModel.showCoreDirectoryInFinder()
                    }
                }
            }
            .frame(height: SettingsLayout.rowHeight)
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

    var settingsPortFieldWidth: CGFloat {
        min(108, max(92, T.contentWidth * 0.31))
    }

    var maintenanceActionEnabled: Bool {
        SystemTabViewModel.maintenanceActionEnabled(session: self.appViewModel)
    }

    var geoUpdateActionEnabled: Bool {
        self.appViewModel.isRuntimeRunning && !self.appViewModel.isGeoUpdateInFlight
    }

    private var geoUpdateFeedback: (symbol: String, tint: Color) {
        switch self.appViewModel.geoUpdateState {
        case .idle, .updating: ("arrow.down.circle", self.nativeSecondaryLabel)
        case .succeeded: ("checkmark.circle", self.nativePositive.opacity(T.Opacity.solid))
        case .failed: ("exclamationmark.triangle", self.nativeCritical.opacity(T.Opacity.solid))
        }
    }

    var isSystemProxyExceptionsSyncing: Bool {
        self.appViewModel.settingsSyncingKey == "system-proxy-exceptions"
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
            self.controlRow(self.tr("ui.machine.manage"), symbol: "server.rack") {
                Image(systemName: "chevron.right")
                    .frame(width: T.listActionSize)
                    .font(.app(size: T.FontSize.caption, weight: .semibold))
                    .foregroundStyle(self.nativeSecondaryLabel)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!self.appViewModel.canSwitchMachine)
    }

    @ViewBuilder
    private var appPreferences: some View {
        let mode = self.remoteMachineStore.startupMode ?? .local
        self.settingsSelectionRow(
            title: self.tr("ui.settings.app_mode"),
            symbol: "rectangle.connected.to.line.below",
            selection: mode,
            optionTitle: { self.tr($0.titleKey) },
            onSelect: { selection in
                Task { await self.appViewModel.setAppMode(selection) }
            })
            .disabled(!self.appViewModel.canSwitchMachine)
        self.machineManagerRow
        self.settingsSelectionRow(
            title: self.tr("ui.settings.menu_bar_style"),
            symbol: "menubar.rectangle",
            selection: self.appViewModel.statusBarDisplayMode,
            optionTitle: self.statusBarModeLabel,
            onSelect: { self.appViewModel.statusBarDisplayMode = $0 })
        self.settingsSelectionRow(
            title: self.tr("ui.settings.language"),
            symbol: "character.book.closed",
            selection: self.appViewModel.uiLanguage,
            optionTitle: { $0 == .zhHans ? self.tr("ui.language.zh_hans") : self.tr("ui.language.en") },
            onSelect: self.appViewModel.setUILanguage)
        self.settingsSelectionRow(
            title: self.tr("ui.settings.appearance"),
            symbol: "circle.lefthalf.filled",
            selection: self.appViewModel.appearanceMode,
            optionTitle: self.appearanceModeLabel,
            onSelect: self.appViewModel.setAppearanceMode)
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
            .animation(
                self.reduceMotion ? nil : .easeOut(duration: T.AnimationDuration.quick),
                value: self.isExceptionsExpanded)

            if hasConfig {
                VStack(spacing: 0) {
                    self.menuSectionHeader(
                        self.tr("ui.section.core_settings"),
                        symbol: "gearshape.2")
                    ForEach(SettingsLayout.coreToggles, id: \.setting) { item in
                        self.settingsToggleRow(
                            self.tr(item.titleKey),
                            symbol: item.symbol,
                            isOn: self.editableCoreSettingBinding(item.setting),
                            isDisabled: self.appViewModel.isCoreSettingSyncing)
                    }
                }

                VStack(spacing: 0) {
                    self.menuSectionHeader(
                        self.tr("ui.section.proxy_ports"),
                        symbol: "point.3.connected.trianglepath.dotted")

                    VStack(alignment: .leading, spacing: 0) {
                        ForEach(proxyPortFields, id: \.titleKey) { item in
                            self.settingsPortFieldRow(
                                self.tr(item.titleKey),
                                symbol: item.symbol,
                                key: item.key,
                                local: item.text)
                        }
                    }
                }

                self.maintenance
            }
        }
    }

    @ViewBuilder
    private var proxyExceptions: some View {
        Button {
            self.isExceptionsExpanded.toggle()
        } label: {
            self.controlRow(self.tr("ui.section.system_proxy_exceptions"), symbol: "arrowshape.turn.up.right.circle") {
                HStack(spacing: T.space2) {
                    let count = self.appViewModel.systemProxyExceptions.count
                    if count > 0 {
                        Text("\(count)")
                            .foregroundStyle(nativeSecondaryLabel)
                            .lineLimit(1)
                    }
                    Image(systemName: "chevron.right")
                        .frame(width: T.listActionSize)
                        .font(.app(size: T.FontSize.caption, weight: .semibold))
                        .foregroundStyle(nativeTertiaryLabel)
                        .rotationEffect(.degrees(self.isExceptionsExpanded ? 90 : 0))
                }
                .font(.app(size: T.FontSize.caption, weight: .medium))
            }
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
        .padding(.leading, T.rowTextOffset)
    }
}
