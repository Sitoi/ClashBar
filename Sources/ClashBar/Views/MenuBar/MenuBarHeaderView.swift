import SwiftUI

// swiftlint:disable:next type_name
private typealias T = MenuBarLayoutTokens

struct MenuBarHeaderView: TranslatingView {
    @EnvironmentObject var appViewModel: AppViewModel
    @EnvironmentObject var remoteMachineStore: RemoteMachineStore
    @Binding var showRemoteMachineManager: Bool
    @Binding var isSwitchingMachine: Bool
    @State var hoveredMode: CoreMode?
    @Environment(\.openURL) private var openURL
    @Namespace var modeSelection
    @Environment(\.accessibilityReduceMotion) var reduceMotion

    var body: some View {
        HStack(spacing: T.space6) {
            self.brandButton.padding(.leading, T.space2)
            HStack(alignment: .top, spacing: T.space4) {
                VStack(alignment: .leading, spacing: T.space4) {
                    HStack(spacing: T.space6) {
                        Text("ClashBar")
                            .font(.system(size: 19, weight: .bold, design: .rounded))
                            .foregroundStyle(self.nativePrimaryLabel)
                            .fixedSize()
                        if !self.appViewModel.needsRemoteMachine {
                            self.runtimeStatus
                        }
                    }
                    .frame(height: T.listActionSize)

                    HStack(spacing: T.space4) {
                        self.headerConnectionControl
                        if self.appViewModel.isExternalControllerWildcardIPv4 {
                            self.headerControllerWarningIcon
                        }
                        if !self.appViewModel.needsRemoteMachine { self.headerControllerWebUIButton }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                VStack(spacing: T.space4) {
                    self.headerActions
                    if !self.appViewModel.needsRemoteMachine {
                        self.modeSwitcher
                    }
                }
                .fixedSize()
            }
        }
        .padding(.trailing, T.space4)
        .padding(.top, T.space8)
        .padding(.bottom, T.space4)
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

    private var brandButton: some View {
        Button {
            guard let url = URL(string: "https://github.com/Sitoi/ClashBar") else { return }
            self.openURL(url)
        } label: {
            if let brandImage = BrandIcon.image {
                Image(nsImage: brandImage)
                    .resizable()
                    .interpolation(.high)
                    .scaledToFit()
                    .frame(width: 64, height: 64)
                    // Align the artwork, excluding the icon’s transparent margins.
                    .padding(-T.space8)
            } else {
                Image(systemName: "paperplane.fill")
                    .renderingMode(.template)
                    .symbolRenderingMode(.monochrome)
                    .resizable()
                    .scaledToFit()
                    .frame(width: 48, height: 48)
                    .foregroundStyle(nativeAccent)
            }
        }
        .buttonStyle(.plain)
        .help(self.tr("ui.action.open_project_homepage"))
        .accessibilityLabel(self.tr("ui.action.open_project_homepage"))
    }

    private var headerActions: some View {
        HStack(spacing: 0) {
            self.compactTopIcon(
                self.appViewModel.isPinned ? "pin.fill" : "pin",
                label: self.appViewModel.isPinned ? self.tr("ui.action.unpin") : self.tr("ui.action.pin"),
                toneOverride: self.nativeAccent,
                selected: self.appViewModel.isPinned)
            {
                self.appViewModel.togglePinned()
            }
            Spacer(minLength: T.space4)

            if self.appViewModel.showsDashboard {
                self.compactTopIcon("server.rack", label: self.tr("ui.machine.manage"), toneOverride: nativeInfo) {
                    self.showRemoteMachineManager = true
                }
                .disabled(!self.appViewModel.canSwitchMachine)
                if self.appViewModel.isRemoteTarget {
                    ForEach(RemoteCoreAction.allCases, id: \.self) { action in
                        Spacer(minLength: T.space4)
                        self.compactTopIcon(
                            action.symbol,
                            label: self.tr(action.titleKey),
                            toneOverride: action == .restart ? self.nativeWarning : self.nativeInfo,
                            isLoading: self.appViewModel.coreActionState == action.processingState)
                        {
                            self.appViewModel.requestRemoteCoreAction(action)
                        }
                        .disabled(!self.appViewModel.canPerformRemoteCoreAction)
                    }
                }
            } else {
                if self.appViewModel.isRuntimeRunning || self.appViewModel.coreActionState == .restarting {
                    self.compactTopIcon(
                        "arrow.clockwise",
                        label: self.tr("app.primary.restart"),
                        toneOverride: self.nativeInfo,
                        isLoading: self.appViewModel.coreActionState == .restarting)
                    {
                        await self.appViewModel.performPrimaryCoreAction()
                    }
                    .disabled(!self.appViewModel.isPrimaryCoreActionEnabled)
                    Spacer(minLength: T.space4)
                }

                let running = self.appViewModel.isRuntimeRunning
                let action = self.appViewModel.coreActionState
                self.compactTopIcon(
                    running ? "stop.circle" : "play.circle",
                    label: self.tr(running ? "ui.action.stop" : "app.primary.start"),
                    toneOverride: running ? self.nativeWarning : self.nativePositive,
                    isLoading: action == .starting || action == .stopping)
                {
                    if running {
                        await self.appViewModel.stopCore()
                    } else {
                        await self.appViewModel.startCore(trigger: .manual)
                    }
                }
                .disabled(self.appViewModel.isCoreActionProcessing)
            }

            Spacer(minLength: T.space4)
            self.compactTopIcon("power", label: self.tr("ui.action.quit"), warning: true) {
                await self.appViewModel.quitApp()
            }
        }
    }

    var headerConnectionControl: some View {
        AttachedPopoverMenu(
            expandAnchor: false,
            onWillPresent: {
                self.remoteMachineStore.checkAllConnectivity()
            },
            label: { hovered in
                HStack(spacing: T.space4) {
                    Text(self.headerConnectionDisplayText)
                        .font(.app(size: T.FontSize.caption))
                        .lineLimit(1)
                        .minimumScaleFactor(T.minimumScale)
                        .truncationMode(.middle)
                    Image(systemName: "chevron.down")
                        .font(.system(size: 8, weight: .semibold))
                        .accessibilityHidden(true)
                }
                .foregroundStyle(hovered ? self.nativePrimaryLabel : self.nativeSecondaryLabel)
                .frame(height: T.controlRowHeight)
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
                .frame(width: 18, height: T.controlRowHeight)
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

        self.menuSectionHeader(
            self.tr("ui.machine.remote_label"),
            symbol: "server.rack",
            count: String(self.remoteMachineStore.machines.count))
        {
            self.menuTextAction(self.tr("ui.machine.manage_short"), symbol: "slider.horizontal.3") {
                dismiss()
                self.showRemoteMachineManager = true
            }
            .accessibilityLabel(self.tr("ui.machine.manage"))
            .help(self.tr("ui.machine.manage"))
        }
        .padding(.top, self.appViewModel.isRemoteOnly ? 0 : T.space8)

        if !self.remoteMachineStore.machines.isEmpty {
            MenuSelectionList(selection: self.remoteMachineStore.activeTargetID) {
                VStack(spacing: 0) {
                    ForEach(self.remoteMachineStore.machines) { machine in
                        self.machineMenuItem(machine, dismiss: dismiss)
                    }
                }
            }
        }
    }

    private func machineMenuItem(_ machine: RemoteMachine, dismiss: @escaping () -> Void) -> some View {
        let status = self.remoteMachineStore.statusFor(machine.id)
        let isSelected = self.remoteMachineStore.activeTargetID == machine.id
        return AttachedPopoverMenuItem(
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

    var headerConnectionDisplayText: String {
        if case let .remote(machine) = self.remoteMachineStore.activeTarget {
            return machine.name
        }
        return self.appViewModel.isRemoteOnly
            ? self.tr("ui.startup.dashboard")
            : self.appViewModel.externalControllerDisplay
    }

    private var runtimeStatus: some View {
        let status = self.appViewModel.runtimeVisualStatus
        let key = switch status {
        case .runningHealthy: "ui.header.status.running"
        case .runningDegraded: self.appViewModel.apiStatus == .unknown
            ? "ui.machine.status.checking" : "ui.header.status.degraded"
        case .starting: "ui.header.status.starting"
        case .failed: "ui.header.status.failed"
        case .stopped: "ui.header.status.stopped"
        }
        return HStack(spacing: T.space6) {
            if self.isSwitchingMachine || self.appViewModel.modeSwitchInFlight {
                ProgressView().controlSize(.mini)
            } else {
                Circle().fill(self.statusColor)
                    .frame(width: T.space6, height: T.space6)
                    .background(self.statusColor.opacity(0.13), in: Circle().inset(by: -2))
            }
            Text(self.tr(key))
                .font(.app(size: T.FontSize.caption, weight: .medium))
                .foregroundStyle(self.nativeSecondaryLabel)
                .lineLimit(1)
                .minimumScaleFactor(T.minimumScale)
        }
        .padding(.leading, self.language == .en ? 0 : T.space4)
        .accessibilityElement(children: .combine)
    }
}
