import Foundation

@MainActor
extension AppViewModel {
    private func resetMachineSession() {
        self.startupRefreshTask?.cancel()
        self.cancelDeferredEditableSettingsOverlaySync()
        self.cancelProxyPortsAutoSave()
        self.cancelProviderRefresh(reason: "superseded")
        self.activatedTabRefreshGeneration += 1
        self.cancelPolling()
        // Retire the transport as well as the streams. A retry must never use another machine's credentials.
        self.apiClient = nil
        self.apiStatus = .unknown
        self.dashboardError = nil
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
        self.isTunEnabled = false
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
        guard !self.isCoreActionProcessing else { return }
        if case let .remote(machine) = target {
            guard self.remoteMachineStore.machines.contains(machine) else { return }
            self.activateRemoteDashboard(machine)
            return
        }
        guard !self.isRemoteOnly else { return }
        self.resetMachineSession()
        self.remoteMachineStore.selectTarget(.local)
        self.statusText = self.processManager.isRunning ? "Running" : "Stopped"
        self.appendLog(level: "info", message: self.tr("log.remote.switched_to_local"))
        if let configPath = await self.resolveSelectedConfigPath() {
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
        self.refreshSSIDStrategyState(requestAuthorizationIfNeeded: self.ssidStrategyEnabled)
        await self.applySSIDStrategyForCurrentSSIDIfNeeded()
        self.startPolling()
    }
}
