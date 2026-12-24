import Foundation

@MainActor
extension AppViewModel {
    var canSwitchMachine: Bool {
        !self.isCoreActionProcessing && !self.isCoreSettingSyncing && !self.isProxySyncing
            && !self.isTunSyncing && !self.isCoreUpgradeInFlight && !self.isGeoUpdateInFlight
    }

    func setAppMode(_ mode: StartupMode) async {
        guard self.canSwitchMachine, self.remoteMachineStore.startupMode != mode else { return }
        if mode == .dashboard {
            guard await self.stopLocalRuntimeForRemoteMode() else { return }
        }
        self.flushPendingMihomoLogsIfNeeded()
        self.remoteMachineStore.startupMode = mode
        self.isRemoteOnly = mode == .dashboard
        if self.isRemoteOnly {
            self.suspendLocalMonitoring()
            self.activateRemoteDashboard(self.remoteMachineStore.dashboardMachine)
        } else if self.hasStartedLocalSession {
            self.startConfigDirectoryMonitoringIfNeeded()
            self.restartRemoteConfigBackgroundTasksIfNeeded()
            self.updateNetworkReachabilityMonitoringState()
            await self.switchToMachineTarget(.local)
        } else {
            self.resetMachineSession()
            self.prepareLocalTarget()
            self.startLocalSession()
            self.presentInitialNoCoreSetupGuideIfNeeded()
        }
    }

    /// The current API client may already point to a remote machine. Stop only our child process.
    private func stopLocalRuntimeForRemoteMode() async -> Bool {
        self.coreActionState = .stopping
        defer { self.coreActionState = .idle }
        self.cancelProxyPortsAutoSave()
        self.cancelDeferredEditableSettingsOverlaySync()
        if self.isSystemProxyEnabled {
            do {
                try await self.applySystemProxy(enabled: false, host: "127.0.0.1", ports: .disabled)
                self.isSystemProxyEnabled = false
                self.resetSystemProxyObservedState()
            } catch {
                self.settingsErrorMessage = self.tr(
                    "log.system_proxy.toggle_failed",
                    self.systemProxyErrorMessage(error))
                return false
            }
        }
        if self.processManager.isRunning {
            await self.processManager.stop()
            guard !self.processManager.isRunning else {
                self.settingsErrorMessage = self.tr("app.remote.local_stop_failed")
                return false
            }
        }
        return true
    }

    private func prepareLocalTarget() {
        self.remoteMachineStore.selectTarget(.local)
        self.controller = self.localExternalControllerDisplay
        self.controllerSecret = nil
        self.externalControllerDisplay = self.localExternalControllerDisplay
        self.applyExternalUIConfiguration(hasURL: false, name: nil)
        self.currentMode = .rule
        self.statusText = self.processManager.isRunning ? "Running" : "Stopped"
        self.activeMenuTab = .proxy
    }

    private func resetMachineSession() {
        self.startupRefreshTask?.cancel()
        self.startupRefreshTask = nil
        self.cancelDeferredEditableSettingsOverlaySync()
        self.cancelProxyPortsAutoSave()
        self.cancelProviderRefresh(reason: "superseded")
        self.activatedTabRefreshGeneration += 1
        self.cancelPolling()
        // Retire the transport as well as the streams. A retry must never use another machine's credentials.
        self.apiClient = nil
        self.apiStatus = .unknown
        self.dashboardError = nil
        self.remoteConfig = nil
        self.remotePortEdits.removeAll()
        self.isTunEnabled = false
        self.tunStack = nil
        self.settingsErrorMessage = nil
        self.settingsSavedMessage = nil
        self.rulesCount = 0
        self.providerRuleCount = 0
        self.version = "-"
        self.resetTrafficPresentation()
        self.memory = MemorySnapshot(inuse: 0)
        self.flushPendingMihomoLogsIfNeeded()
        self.errorLogs = []
        self.clearProxyPresentation()
        self.ruleItems = []
        self.ruleProviders = [:]
        self.connectionsStore.connections = []
        self.connectionsStore.connectionsCount = 0
        self.pendingAppLaunchOverlaySettings = nil
        self.lastSyncedEditableSettings = nil
        self.preserveLocalSettingsOnNextSync = false
    }

    func activateRemoteDashboard(_ machine: RemoteMachine?) {
        guard machine != nil || self.isRemoteOnly else { return }
        self.resetMachineSession()
        self.currentMode = .rule
        self.activeMenuTab = .proxy
        guard let machine else {
            self.remoteMachineStore.resetActiveTarget()
            self.controller = ""
            self.controllerSecret = nil
            self.externalControllerDisplay = ""
            self.controllerUIURL = ""
            self.statusText = "Stopped"
            return
        }

        self.remoteMachineStore.selectTarget(.remote(machine))
        self.controller = machine.controllerAddress
        self.controllerSecret = machine.secret
        self.externalControllerDisplay = machine.displayAddress
        self.applyExternalUIConfiguration(hasURL: false, name: nil)
        self.ensureAPIClient()
        self.statusText = "Starting"
        self.appendLog(
            level: "info",
            message: self.tr("log.remote.switched_to_remote", machine.name, machine.displayAddress))
        self.startPolling()
        if !self.isPanelPresented {
            self.startupRefreshTask = Task { [weak self] in
                await self?.refreshFromAPI(includeSlowCalls: false)
            }
        }
    }

    func switchToMachineTarget(_ target: MachineTarget) async {
        guard self.canSwitchMachine else { return }
        if case let .remote(machine) = target {
            guard self.remoteMachineStore.machines.contains(machine) else { return }
            self.activateRemoteDashboard(machine)
            return
        }
        guard !self.isRemoteOnly else { return }
        self.resetMachineSession()
        self.prepareLocalTarget()
        self.appendLog(level: "info", message: self.tr("log.remote.switched_to_local"))
        let configPath = await self.resolveSelectedConfigPath()
        guard !self.showsDashboard else { return }
        if let configPath {
            self.applyExternalControllerFromSelectedConfigFile(configPath: configPath)
        } else {
            let fallback = "127.0.0.1:9090"
            self.controller = fallback
            self.controllerSecret = nil
            self.externalControllerDisplay = fallback
            self.localExternalControllerDisplay = fallback
            self.applyExternalUIConfiguration(hasURL: false, name: nil)
            self.ensureAPIClient()
        }
        if let snapshot = self.loadPersistedEditableSettingsSnapshot() {
            self.applyEditableSettingsSnapshotToUI(snapshot)
            self.preserveLocalSettingsOnNextSync = true
            self.pendingAppLaunchOverlaySettings = snapshot
        }
        await self.refreshFromAPI(includeSlowCalls: true)
        guard !self.showsDashboard else { return }
        await self.applyPendingAppLaunchSettingsOverlayIfNeeded(syncSystemProxyPort: false)
        guard !self.showsDashboard else { return }
        self.refreshSSIDStrategyState(requestAuthorizationIfNeeded: self.ssidStrategyEnabled)
        await self.applySSIDStrategyForCurrentSSIDIfNeeded()
        if !self.showsDashboard { self.startPolling() }
    }
}
