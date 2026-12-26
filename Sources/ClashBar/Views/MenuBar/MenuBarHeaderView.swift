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
        42
    }

    var body: some View {
        self.topHeader
    }

    var topHeader: some View {
        HStack(alignment: .center, spacing: T.space8) {
            HStack(alignment: .center, spacing: T.space8) {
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
                    HStack(spacing: T.space6) {
                        Text("ClashBar")
                            .font(.app(size: T.FontSize.title2, weight: .semibold))
                            .foregroundStyle(nativePrimaryLabel)
                        if self.appViewModel.modeSwitchInFlight {
                            ProgressView().controlSize(.mini)
                        }
                    }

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

            HStack(spacing: T.space8) {
                self.compactTopIcon(
                    self.appViewModel.isPinned ? "pin.fill" : "pin",
                    label: self.appViewModel.isPinned ? self.tr("ui.action.unpin") : self.tr("ui.action.pin"),
                    toneOverride: self.nativeAccent,
                    selected: self.appViewModel.isPinned)
                {
                    self.appViewModel.togglePinned()
                }

                if self.appViewModel.showsDashboard {
                    self.compactTopIcon("server.rack", label: self.tr("ui.machine.manage"), toneOverride: nativeInfo) {
                        self.showRemoteMachineManager = true
                    }
                    .disabled(!self.appViewModel.canSwitchMachine)
                    if self.appViewModel.isRemoteTarget {
                        ForEach(RemoteCoreAction.allCases, id: \.self) { action in
                            self.compactTopIcon(
                                action.symbol,
                                label: self.tr(action.titleKey),
                                toneOverride: action == .restart ? self.nativeWarning : self.nativeInfo,
                                isLoading: self.appViewModel.coreActionState == action.processingState)
                            {
                                self.appViewModel.requestRemoteCoreAction(action)
                            }
                            .help(self.tr(action.titleKey))
                            .disabled(!self.appViewModel.canPerformRemoteCoreAction)
                        }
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

                self.nativeSeparator.frame(width: T.stroke, height: 12)
                self.compactTopIcon("power", label: self.tr("ui.action.quit"), warning: true) {
                    await self.appViewModel.quitApp()
                }
            }
        }
        .padding(.trailing, T.space4)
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
                            .frame(width: 7, height: 7)
                    }

                    Text(self.headerConnectionDisplayText)
                        .font(.app(size: T.FontSize.caption))
                        .foregroundStyle(nativeSecondaryLabel)
                        .lineLimit(1)
                        .truncationMode(.middle)

                    Image(systemName: "chevron.up.chevron.down")
                        .font(.system(size: 8, weight: .semibold))
                        .foregroundStyle(nativeTertiaryLabel)
                }
                .contentShape(Rectangle())
            },
            content: self.machineMenuContent)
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
                .font(.app(size: T.FontSize.callout, weight: .medium))
                .foregroundStyle(self.nativeSecondaryLabel)
                .frame(width: T.rowIconWidth, height: 16)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(self.tr("ui.action.open_web_ui"))
        .accessibilityLabel(self.tr("ui.action.open_web_ui"))
        .disabled(self.isSwitchingMachine)
        .opacity(self.isSwitchingMachine ? 0.6 : 1)
    }

    @ViewBuilder
    private func machineMenuContent(dismiss: @escaping () -> Void) -> some View {
        if !self.appViewModel.isRemoteOnly {
            AttachedPopoverMenuItem(
                title: self.tr("ui.machine.local"),
                subtitle: self.appViewModel.localExternalControllerDisplay,
                leadingSymbol: "desktopcomputer",
                selected: self.remoteMachineStore.activeTarget.isLocal)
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
            self.attachedMenuHeading(
                self.tr("ui.machine.remote_label"),
                symbol: "network",
                count: self.remoteMachineStore.machines.count)
                .padding(.top, self.appViewModel.isRemoteOnly ? 0 : T.space4)
        }

        ForEach(self.remoteMachineStore.machines) { machine in
            let status = self.remoteMachineStore.statusFor(machine.id)
            let isSelected = self.remoteMachineStore.activeTargetID == machine.id
            AttachedPopoverMenuItem(
                title: machine.name,
                subtitle: machine.displayAddress,
                leadingSymbol: "server.rack",
                selected: isSelected,
                status: { self.machineStatusLabel(status) },
                action: {
                    dismiss()
                    guard !isSelected else { return }
                    self.isSwitchingMachine = true
                    Task { @MainActor in
                        await self.appViewModel.switchToMachineTarget(.remote(machine))
                        self.isSwitchingMachine = false
                    }
                })
                .disabled(!status.isConnected && !isSelected)
        }

        if !self.appViewModel.isRemoteOnly || !self.remoteMachineStore.machines.isEmpty {
            AttachedPopoverMenuDivider()
        }
        AttachedPopoverMenuItem(
            title: self.tr("ui.machine.manage"),
            leadingSymbol: "slider.horizontal.3")
        {
            dismiss()
            self.showRemoteMachineManager = true
        }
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
