import SwiftUI

// swiftlint:disable:next type_name
private typealias T = MenuBarLayoutTokens

struct MenuBarHeaderView: TranslatingView {
    @EnvironmentObject var appViewModel: AppViewModel
    @EnvironmentObject var remoteMachineStore: RemoteMachineStore
    @Binding var showRemoteMachineManager: Bool
    @Binding var isSwitchingMachine: Bool
    @Environment(\.openURL) private var openURL

    var headerLogoSize: CGFloat {
        40
    }

    var body: some View {
        self.topHeader
    }

    var topHeader: some View {
        HStack(alignment: .center, spacing: T.space8) {
            HStack(alignment: .top, spacing: T.space8) {
                Button {
                    guard let url = URL(string: "https://github.com/Sitoi/ClashBar") else { return }
                    self.openURL(url)
                } label: {
                    if let brandImage = BrandIcon.image {
                        Image(nsImage: brandImage)
                            .resizable()
                            .interpolation(.high)
                            .scaledToFit()
                            .frame(width: self.headerLogoSize, height: self.headerLogoSize)
                    } else {
                        Image(systemName: "paperplane.fill")
                            .renderingMode(.template)
                            .symbolRenderingMode(.monochrome)
                            .resizable()
                            .scaledToFit()
                            .frame(width: self.headerLogoSize, height: self.headerLogoSize)
                            .foregroundStyle(nativeAccent)
                    }
                }
                .buttonStyle(.plain)
                .help(self.tr("ui.action.open_project_homepage"))
                .accessibilityLabel(self.tr("ui.action.open_project_homepage"))

                VStack(alignment: .leading, spacing: T.space2) {
                    Text("ClashBar")
                        .font(.app(size: T.FontSize.title3, weight: .semibold))
                        .foregroundStyle(nativePrimaryLabel)

                    HStack(spacing: T.space6) {
                        self.headerConnectionControl
                        if !self.appViewModel.needsRemoteMachine { self.headerControllerWebUIButton }
                        if self.appViewModel.isExternalControllerWildcardIPv4 {
                            self.headerControllerWarningIcon
                        }
                    }
                }
            }

            Spacer(minLength: T.space6)

            HStack(spacing: T.space6) {
                self.compactTopIcon(
                    self.appViewModel.isPinned ? "pin.fill" : "pin",
                    label: self.appViewModel.isPinned ? self.tr("ui.action.unpin") : self.tr("ui.action.pin"),
                    toneOverride: self.appViewModel.isPinned ? nativeInfo : nativeTertiaryLabel)
                {
                    self.appViewModel.togglePinned()
                }

                if self.appViewModel.showsDashboard {
                    self.compactTopIcon("server.rack", label: self.tr("ui.machine.manage"), toneOverride: nativeInfo) {
                        self.showRemoteMachineManager = true
                    }
                    .disabled(!self.appViewModel.canSwitchMachine)
                    if self.appViewModel.isRemoteTarget {
                        self.remoteCoreMenu
                    }
                } else {
                    self.compactTopIcon(
                        "arrow.clockwise",
                        label: self.appViewModel.primaryCoreActionLabel,
                        toneOverride: nativeInfo)
                    {
                        await self.appViewModel.performPrimaryCoreAction()
                    }
                    .disabled(!self.appViewModel.isPrimaryCoreActionEnabled)
                    .opacity(!self.appViewModel.isPrimaryCoreActionEnabled ? 0.6 : 1)

                    self.compactTopIcon(
                        self.appViewModel.isRuntimeRunning ? "stop.circle" : "play.circle",
                        label: self.appViewModel.isRuntimeRunning ? self.tr("ui.action.stop") : self
                            .tr("app.primary.start"),
                        toneOverride: self.appViewModel.isRuntimeRunning ? nativeWarning : nativePositive)
                    {
                        if self.appViewModel.isRuntimeRunning {
                            await self.appViewModel.stopCore()
                        } else {
                            await self.appViewModel.startCore(trigger: .manual)
                        }
                    }
                    .disabled(self.appViewModel.isCoreActionProcessing)
                    .opacity(self.appViewModel.isCoreActionProcessing ? 0.6 : 1)
                }

                self.compactTopIcon("power", label: self.tr("ui.action.quit"), warning: true) {
                    await self.appViewModel.quitApp()
                }
            }
        }
        .padding(.vertical, T.space8)
        .sheet(isPresented: self.$showRemoteMachineManager) {
            RemoteMachineManagerView(
                store: self.remoteMachineStore,
                localControllerDisplay: self.appViewModel.localExternalControllerDisplay)
            { target in
                self.isSwitchingMachine = true
                Task { @MainActor in
                    await self.appViewModel.switchToMachineTarget(target)
                    self.isSwitchingMachine = false
                }
            }
        }
    }

    @ViewBuilder
    private var remoteCoreMenu: some View {
        if self.appViewModel.isPerformingRemoteCoreAction {
            ProgressView()
                .controlSize(.small)
                .frame(width: 20, height: 20)
                .help(self.tr("app.primary.processing"))
        } else {
            AttachedPopoverMenu(width: 210, expandAnchor: false) { _ in
                Image(systemName: "arrow.clockwise")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(self.nativeInfo)
                    .frame(width: 20, height: 20)
            } content: { dismiss in
                AttachedPopoverMenuItem(
                    title: self.tr("ui.dashboard.reconnect"),
                    leadingSymbol: "network",
                    leadingTint: self.nativeInfo)
                {
                    dismiss()
                    self.appViewModel.startPolling()
                }
                AttachedPopoverMenuDivider()
                ForEach(RemoteCoreAction.allCases, id: \.self) { action in
                    AttachedPopoverMenuItem(
                        title: self.tr(action.titleKey),
                        leadingSymbol: action.symbol,
                        leadingTint: action == .restart ? self.nativeWarning : self.nativeInfo)
                    {
                        dismiss()
                        self.appViewModel.requestRemoteCoreAction(action)
                    }
                    .disabled(!self.appViewModel.canPerformRemoteCoreAction)
                }
            }
            .help(self.tr("ui.remote.core_menu"))
            .accessibilityLabel(self.tr("ui.remote.core_menu"))
        }
    }

    var headerConnectionControl: some View {
        AttachedPopoverMenu(
            expandAnchor: false,
            onWillPresent: {
                self.remoteMachineStore.checkAllConnectivity()
            },
            label: { _ in
                HStack(spacing: T.space6) {
                    if self.isSwitchingMachine {
                        ProgressView()
                            .controlSize(.mini)
                            .frame(width: 10, height: 10)
                    } else {
                        Circle()
                            .fill(self.headerConnectionStatusTint)
                            .frame(width: 8, height: 8)
                    }

                    Text(self.headerConnectionDisplayText)
                        .font(.app(size: T.FontSize.caption, weight: .semibold))
                        .foregroundStyle(nativePrimaryLabel)
                        .lineLimit(1)
                        .truncationMode(.tail)

                    Image(systemName: "chevron.up.chevron.down")
                        .font(.system(size: 8, weight: .semibold))
                        .foregroundStyle(nativeTertiaryLabel)
                }
                .contentShape(Rectangle())
            },
            content: { dismiss in
                if !self.appViewModel.isRemoteOnly {
                    self.headerPopoverSection(self.tr("ui.machine.local_label"))
                    AttachedPopoverMenuItem(
                        title: self.tr("ui.machine.local"),
                        leadingSymbol: "desktopcomputer",
                        leadingTint: self.nativeInfo.opacity(T.Opacity.solid),
                        selected: self.remoteMachineStore.activeTarget.isLocal,
                        selectionIndicatorPlacement: .trailing)
                    {
                        dismiss()
                        guard !self.remoteMachineStore.activeTarget.isLocal else { return }
                        self.isSwitchingMachine = true
                        Task { @MainActor in
                            await self.appViewModel.switchToMachineTarget(.local)
                            self.isSwitchingMachine = false
                        }
                    }
                }

                if !self.remoteMachineStore.machines.isEmpty {
                    if !self.appViewModel.isRemoteOnly { AttachedPopoverMenuDivider() }
                    self.headerPopoverSection(self.tr("ui.machine.remote_label"))
                }

                ForEach(self.remoteMachineStore.machines) { machine in
                    let status = self.remoteMachineStore.statusFor(machine.id)
                    let isSelected = self.remoteMachineStore.activeTargetID == machine.id
                    AttachedPopoverMenuItem(
                        title: machine.name,
                        leadingSymbol: "network",
                        leadingTint: self.machineStatusTint(status),
                        selected: isSelected,
                        selectionIndicatorPlacement: .trailing)
                    {
                        dismiss()
                        guard !isSelected else { return }
                        self.isSwitchingMachine = true
                        Task { @MainActor in
                            await self.appViewModel.switchToMachineTarget(.remote(machine))
                            self.isSwitchingMachine = false
                        }
                    }
                    .disabled(!status.isConnected && !isSelected)
                }

                if !self.appViewModel.needsRemoteMachine { AttachedPopoverMenuDivider() }
                AttachedPopoverMenuItem(
                    title: self.tr("ui.machine.manage"),
                    leadingSymbol: "slider.horizontal.3",
                    leadingTint: self.nativeSecondaryLabel)
                {
                    dismiss()
                    self.showRemoteMachineManager = true
                }
            })
            .disabled(self.isSwitchingMachine || !self.appViewModel.canSwitchMachine)
            .help(self.appViewModel.externalControllerDisplay)
    }

    var headerControllerWarningIcon: some View {
        Image(systemName: "exclamationmark.triangle.fill")
            .font(.app(size: T.FontSize.caption, weight: .semibold))
            .foregroundStyle(nativeWarning)
            .help("external-controller is 0.0.0.0 and can be accessed from your LAN.")
            .accessibilityLabel("Warning: external-controller is bound to 0.0.0.0")
    }

    var headerControllerWebUIButton: some View {
        Button {
            self.appViewModel.openControllerWebUI()
        } label: {
            Image(systemName: "safari")
                .font(.app(size: T.FontSize.caption, weight: .semibold))
                .foregroundStyle(self.nativeSecondaryLabel)
        }
        .buttonStyle(.plain)
        .help("Open WebUI")
        .accessibilityLabel("Open WebUI")
        .disabled(self.isSwitchingMachine)
        .opacity(self.isSwitchingMachine ? 0.6 : 1)
    }

    func headerPopoverSection(_ title: String) -> some View {
        Text(title)
            .font(.app(size: T.FontSize.caption, weight: .bold))
            .foregroundStyle(nativeTertiaryLabel)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, T.space6)
            .padding(.top, T.space2)
            .padding(.bottom, T.space1)
            .textCase(.uppercase)
    }

    var headerConnectionDisplayText: String {
        if case let .remote(machine) = self.remoteMachineStore.activeTarget {
            return machine.name
        }
        return self.appViewModel.isRemoteOnly
            ? self.tr("ui.startup.dashboard")
            : self.appViewModel.externalControllerDisplay
    }

    var headerConnectionStatusTint: Color { self.statusColor }
}
