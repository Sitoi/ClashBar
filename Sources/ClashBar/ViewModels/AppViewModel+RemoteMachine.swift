import Foundation

struct LocalSessionState: Codable {
    let wasRunning: Bool
    let configName: String?
    let settings: EditableSettingsSnapshot?
    var systemProxyEnabled: Bool
    let tunStack: String?
    let selections: [String: String]
}

@MainActor
extension AppViewModel {
    var canSwitchMachine: Bool {
        !self.isCoreActionProcessing && !self.isCoreSettingSyncing && !self.isProxySyncing && !self.modeSwitchInFlight
            && !self.isTunSyncing && !self.isCoreUpgradeInFlight && !self.isGeoUpdateInFlight
    }

    func setAppMode(_ mode: StartupMode, confirmStop: (() -> Bool)? = nil) async {
        guard self.canSwitchMachine, self.remoteMachineStore.startupMode != mode else { return }
        if mode == .dashboard {
            guard confirmStop?() ?? self.confirmSwitchToRemoteMode(), self.canSwitchMachine else { return }
            var state = self.captureLocalSession()
            guard await self.stopLocalRuntimeForRemoteMode(state: &state) else { return }
            self.encodeToDefaults(state, key: self.suspendedLocalSessionKey)
            self.localSessionBeforePreview = nil
            self.localControllerBeforePreview = nil
        }
        self.flushPendingMihomoLogsIfNeeded()
        self.remoteMachineStore.startupMode = mode
        self.isRemoteOnly = mode == .dashboard
        if self.isRemoteOnly {
            self.suspendLocalMonitoring()
            self.activateRemoteDashboard(self.remoteMachineStore.dashboardMachine)
        } else {
            await self.resumeLocalSession()
        }
    }

    private func captureLocalSession() -> LocalSessionState {
        // The local core may still be running while the user inspects another machine.
        let preview = self.isRemoteTarget ? self.localSessionBeforePreview : nil
        let settings = self.isRemoteTarget
            ? preview?.settings ?? self.loadPersistedEditableSettingsSnapshot()
            : self.currentEditableSettingsSnapshot()
        var selections = preview?.selections ?? [:]
        if !self.isRemoteTarget {
            for group in self.proxyGroups where group.type?.lowercased() == "selector" {
                selections[group.name] = group.now
            }
        }
        return LocalSessionState(
            wasRunning: self.processManager.isRunning,
            configName: self.configService.selectedConfig?.lastPathComponent,
            settings: settings,
            systemProxyEnabled: self.managedSystemProxy != nil,
            tunStack: self.isRemoteTarget ? preview?.tunStack : self.tunStack,
            selections: selections)
    }

    private func resumeLocalSession() async {
        self.resetMachineSession()
        self.prepareLocalTarget()
        self.restoringLocalSession = self.decodeFromDefaults(LocalSessionState.self, key: self.suspendedLocalSessionKey)
        defer {
            self.restoringLocalSession = nil
            self.defaults.removeObject(forKey: self.suspendedLocalSessionKey)
        }
        self.startLocalSession()
        guard let state = self.restoringLocalSession else {
            self.presentInitialNoCoreSetupGuideIfNeeded()
            return
        }
        defer { self.refreshSSIDStrategyState(requestAuthorizationIfNeeded: self.ssidStrategyEnabled) }
        guard state.wasRunning else { return }
        if let name = state.configName, self.configService.selectedConfig?.lastPathComponent != name {
            self.presentCoreFailureAlert(
                title: self.tr("app.core.alert.start_failed.title"),
                message: self.tr("ui.remote.missing_config", name),
                dedupeKey: "resume-missing-config")
            return
        }

        self.pendingCoreFeatureRecoveryState = CoreFeatureRecoveryState(
            systemProxyEnabled: state.systemProxyEnabled,
            tunEnabled: state.settings?.tunEnabled ?? false)
        await self.startCore(trigger: .auto)
    }

    func restoreLocalSelectionsIfNeeded() async {
        guard let state = self.restoringLocalSession, !state.selections.isEmpty,
              !self.showsDashboard, let client = self.apiClient else { return }
        if self.proxyGroups.isEmpty { await self.refreshProxyGroupsAfterRestart() }
        var changed = false
        for group in self.proxyGroups where group.type?.lowercased() == "selector" {
            guard let node = state.selections[group.name], group.all.contains(node), group.now != node else { continue }
            guard client === self.apiClient, !Task.isCancelled else { return }
            do {
                try await client.requestNoResponse(.switchProxy(name: group.name, target: node))
                changed = true
            } catch {
                self.appendLog(level: "error", message: error.localizedDescription)
            }
        }
        if changed { await self.refreshProxyGroups() }
    }

    /// The current API client may already point to a remote machine. Stop only our child process.
    private func stopLocalRuntimeForRemoteMode(state: inout LocalSessionState) async -> Bool {
        self.coreActionState = .stopping
        defer { self.coreActionState = .idle }
        self.cancelProxyPortsAutoSave()
        self.cancelDeferredEditableSettingsOverlaySync()
        if self.managedSystemProxy != nil {
            do {
                state.systemProxyEnabled = try await self.releaseManagedSystemProxy()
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
        self.applyExternalUIConfiguration(enabled: false, name: nil)
        self.currentMode = .rule
        self.statusText = self.processManager.isRunning ? "Running" : "Stopped"
        self.activeMenuTab = .proxy
    }

    private func resetMachineSession() {
        self.webUITask?.cancel()
        self.webUITask = nil
        self.startupLatencyTask?.cancel()
        self.startupLatencyTask = nil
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
        self.lastAPIRefreshErrorFingerprint = nil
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
        if !self.showsDashboard {
            self.localSessionBeforePreview = self.captureLocalSession()
            if self.canUseController {
                self.localControllerBeforePreview = (
                    self.controller,
                    self.controllerSecret,
                    (self.hasConfiguredExternalUI, self.configuredExternalUIName))
            }
        }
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
        self.applyExternalUIConfiguration(enabled: false, name: machine.externalUIName)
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
        self.localSessionBeforePreview = nil
        self.appendLog(level: "info", message: self.tr("log.remote.switched_to_local"))
        let configPath = await self.resolveSelectedConfigPath()
        guard !self.showsDashboard else { return }
        let previous = self.localControllerBeforePreview
        self.localControllerBeforePreview = nil
        if self.processManager.isRunning, let previous {
            // The on-disk file may have changed while previewing another machine.
            self.controller = previous.address
            self.controllerSecret = previous.secret
            self.applyExternalUIConfiguration(enabled: previous.ui.enabled, name: previous.ui.name)
            self.ensureAPIClient()
        } else if let configPath {
            self.applyExternalControllerFromSelectedConfigFile(configPath: configPath)
        } else {
            let fallback = "127.0.0.1:9090"
            self.controller = fallback
            self.controllerSecret = nil
            self.externalControllerDisplay = fallback
            self.localExternalControllerDisplay = fallback
            self.applyExternalUIConfiguration(enabled: false, name: nil)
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
