import AppKit
import Foundation

@MainActor
extension AppViewModel {
    private struct CoreBootstrapOptions {
        let overlaySyncingKey: String
        let providerTrigger: ProviderRefreshTrigger
        let refreshProxyGroupsAfterBootstrap: Bool
        let refreshSystemProxyBeforeOverlay: Bool
        let refreshSystemProxyAfterBootstrap: Bool
        let autoTestGroupLatencies: Bool
    }

    private enum CoreTransitionKind {
        case stop
        case restart
    }

    func startCore(trigger: StartTrigger = .manual) async {
        guard !self.showsDashboard, !self.isCoreActionProcessing, !self.processManager.isRunning else { return }
        if trigger == .manual {
            self.networkAutoStartTask?.cancel()
            self.shouldResumeCoreAfterNetworkRecovery = false
        }
        await self.launchSelectedCore(trigger: .start)
    }

    func stopCore(trigger: StopTrigger = .manual) async {
        guard !self.showsDashboard, !isCoreActionProcessing else { return }
        if trigger == .manual {
            self.networkAutoStartTask?.cancel()
            self.shouldResumeCoreAfterNetworkRecovery = false
        }
        let recoverySnapshotBeforeStop = self.currentCoreFeatureRecoverySnapshot()
        coreActionState = .stopping
        defer { coreActionState = .idle }
        await self.prepareCoreFeatureRecoveryBeforeCoreTransition(
            fallbackRecovery: recoverySnapshotBeforeStop,
            transitionKind: .stop,
            disableRuntimeTunBeforeStop: trigger == .networkLoss)
        self.cancelDeferredEditableSettingsOverlaySync()
        cancelProviderRefresh(reason: "stop requested")
        await self.processManager.stop()
        guard !self.processManager.isRunning else {
            self.appendLog(level: "error", message: self.tr("app.remote.local_stop_failed"))
            return
        }
        self.clearStoppedCoreState()
        statusText = "Stopped"
        apiStatus = .unknown
    }

    func restartCore(trigger: ProviderRefreshTrigger = .restart) async {
        guard !self.showsDashboard, !self.isCoreActionProcessing else { return }
        await self.launchSelectedCore(trigger: trigger)
    }

    func launchSelectedCore(trigger: ProviderRefreshTrigger) async {
        self.coreActionState = trigger == .start ? .starting : .restarting
        defer { self.coreActionState = .idle }
        guard let path = await self.resolveSelectedConfigPath() else {
            self.reportLaunchFailure(self.tr("log.start.no_config"), trigger: trigger)
            return
        }

        let file = URL(fileURLWithPath: path)
        let overlay = self.currentEditableSettingsSnapshot()
        var attempted: LocalConfigRevision?
        do {
            var revision = try LocalConfigRevision(file: file)
            if revision.isBlank {
                // Editors can briefly truncate the file before writing its contents.
                try await Task.sleep(for: .milliseconds(500))
                revision = try LocalConfigRevision(file: file)
            }
            attempted = revision
            try await self.launch(file, revision: revision, overlay: overlay, trigger: trigger)
        } catch {
            guard !error.isRequestCancellation, !Task.isCancelled else { return }
            let reason = self.coreErrorMessage(error)
            self.appendLog(
                level: "error",
                message: self.tr("log.config.apply_failed", file.lastPathComponent, reason))
            if let attempted, !(error is MihomoBinaryResolutionError) {
                do {
                    if let previous = try await self.recoverableConfig(after: attempted) {
                        if !self.processManager.isRunning {
                            let saved = try LocalConfigRevision(file: previous)
                            try await self.launch(previous, revision: saved, overlay: overlay, trigger: trigger)
                        }
                        self.announceConfigRecovery(previous)
                        return
                    }
                } catch {
                    guard !error.isRequestCancellation, !Task.isCancelled else { return }
                    let failure = self.tr("log.config.recovery_failed", self.coreErrorMessage(error))
                    self.reportLaunchFailure("\(reason)\n\(failure)", trigger: trigger)
                    return
                }
            }
            if case MihomoConfigValidationError.failed = error {
                self.markLaunchFailure(reason)
                self.presentConfigValidationFailedAlert(fileName: file.lastPathComponent, details: reason)
            } else {
                self.reportLaunchFailure(reason, trigger: trigger)
            }
        }
    }

    private func clearStoppedCoreState() {
        self.startupLatencyTask?.cancel()
        self.cancelProxyPortsAutoSave()
        self.cancelDeferredEditableSettingsOverlaySync()
        self.cancelProviderRefresh(reason: "core stopped")
        self.cancelPolling()
        self.apiClient = nil
        self.clearProxyPresentation()
        self.resetTrafficPresentation()
        self.memory = MemorySnapshot(inuse: 0)
        self.connectionsStore.connections = []
        self.connectionsStore.connectionsCount = 0
        self.ruleItems = []
        self.rulesCount = 0
        self.ruleProviders = [:]
        self.providerRuleCount = 0
    }

    func markLaunchFailure(_ message: String) {
        self.preserveLocalSettingsOnNextSync = false
        guard !self.processManager.isRunning else { return }
        self.clearStoppedCoreState()
        self.statusText = "Failed"
        self.apiStatus = .failed
        self.startupErrorMessage = message
    }

    private func reportLaunchFailure(_ reason: String, trigger: ProviderRefreshTrigger) {
        let starting = trigger == .start
        let message = self.tr(starting ? "log.start.failed" : "log.restart.failed", reason)
        self.markLaunchFailure(message)
        self.appendLog(level: "error", message: message)
        self.presentCoreFailureAlert(
            title: self.tr(starting ? "app.core.alert.start_failed.title" : "app.core.alert.restart_failed.title"),
            message: message,
            dedupeKey: starting ? "core-start-failed" : "core-restart-failed")
    }

    private func launch(
        _ file: URL,
        revision: LocalConfigRevision,
        overlay: EditableSettingsSnapshot,
        trigger: ProviderRefreshTrigger) async throws
    {
        if revision.isBlank {
            throw MihomoConfigValidationError.failed(exitCode: 1, details: self.tr("log.config.empty"))
        }
        let controller = try self.localController(from: revision.data)
        let signature = ConfigFileSignature(url: file)
        do {
            if trigger == .configSwitch {
                // Validate immutable bytes so a truncate during mihomo -t cannot invalidate this read.
                try await self.validateCandidate(revision.data, beside: file)
            } else {
                try await self.processManager.validateConfig(configPath: file.path)
            }
        } catch {
            if trigger == .configSwitch {
                try await Task.sleep(for: .milliseconds(750))
                guard self.configService.isSelected(file), signature == ConfigFileSignature(url: file),
                      (try? LocalConfigRevision(file: file)) == revision else { throw CancellationError() }
            }
            throw error
        }
        let starting = trigger == .start
        var settings = self.overlayApplyingPendingCoreFeatureRecovery(overlay)
        if starting { settings = try await self.prepareTunOverlayForCoreStartup(settings) }
        try Task.checkCancellation()
        guard self.configService.isSelected(file), signature.isStable(at: file),
              try Data(contentsOf: file) == revision.data else { throw CancellationError() }

        self.preserveLocalSettingsOnNextSync = true
        self.cancelProviderRefresh(reason: "restart requested")
        if self.processManager.isRunning {
            await self.prepareCoreFeatureRecoveryBeforeCoreTransition(
                fallbackRecovery: self.currentCoreFeatureRecoverySnapshot(),
                transitionKind: .restart,
                disableRuntimeTunBeforeStop: false)
            await self.processManager.stop()
            guard !self.processManager.isRunning else { throw LocalControllerError.stopFailed }
        }
        self.cancelDeferredEditableSettingsOverlaySync()
        self.cancelPolling()
        self.apiClient = nil
        if trigger == .configSwitch { self.clearProxyPresentation() }
        self.statusText = "Starting"
        self.applyLocalController(controller, config: revision.data)
        _ = try await self.processManager.start(configPath: file.path, controller: controller)

        do {
            // Process.run() only confirms that the executable was spawned.
            try await self.waitForLocalController()
        } catch {
            await self.processManager.stop()
            if error.isRequestCancellation, !Task.isCancelled { throw APIError.invalidResponse }
            throw error
        }
        await self.completeCoreBootstrap(
            settingsOverlay: settings,
            options: CoreBootstrapOptions(
                overlaySyncingKey: starting ? "start-overlay" : "restart-overlay",
                providerTrigger: trigger,
                refreshProxyGroupsAfterBootstrap: !starting,
                refreshSystemProxyBeforeOverlay: starting,
                refreshSystemProxyAfterBootstrap: !starting,
                autoTestGroupLatencies: starting))
        guard self.processManager.isRunning else { throw APIError.invalidResponse }
        self.rememberRunningConfig(revision, at: file)
    }

    private func waitForLocalController() async throws {
        let client = MihomoAPIService(
            controller: self.controller,
            secret: self.controllerSecret,
            session: self.apiSession)
        let deadline = ContinuousClock.now + .seconds(8)
        while self.processManager.isRunning {
            do {
                let _: VersionInfo = try await client.request(.version)
                let _: ConfigSnapshot = try await client.request(.getConfigs)
                guard self.processManager.isRunning, !self.showsDashboard else { throw APIError.invalidResponse }
                self.apiClient = client
                return
            } catch let error as URLError {
                guard [.cannotConnectToHost, .networkConnectionLost].contains(error.code),
                      ContinuousClock.now < deadline else { throw error }
                try await Task.sleep(for: .milliseconds(250))
            }
        }
        throw APIError.invalidResponse
    }

    func performPrimaryCoreAction() async {
        guard !isCoreActionProcessing else { return }
        if isRuntimeRunning {
            await self.restartCore()
        } else {
            await self.startCore(trigger: .manual)
        }
    }

    func setUILanguage(_ language: AppLanguage) {
        guard uiLanguage != language else { return }
        uiLanguage = language
        defaults.set(language.rawValue, forKey: uiLanguageKey)
    }

    func setAppearanceMode(_ mode: AppAppearanceMode) {
        guard appearanceMode != mode else { return }
        appearanceMode = mode
        defaults.set(mode.rawValue, forKey: appearanceModeKey)
        self.applyAppAppearance()
    }

    func quitApp() async {
        self.prepareForTermination()
        self.isPanelPresented = false
        for window in NSApplication.shared.windows {
            window.orderOut(nil)
        }
        NSApplication.shared.terminate(nil)
    }

    func shutdownForTermination() {
        self.prepareForTermination()
        guard self.hasStartedLocalSession, !self.isRemoteOnly else { return }
        let cleared = self.managedSystemProxy.map {
            self.systemProxyService.clearBlocking(host: $0.host, ports: $0.ports, timeout: 2.0)
        } ?? false
        self.defaults.set(cleared, forKey: self.systemProxyEnabledOnQuitKey)
        self.managedSystemProxy = nil
        if processManager.isRunning {
            self.processManager.stopImmediately()
        }
    }

    func suspendLocalMonitoring() {
        self.stopNetworkReachabilityMonitoring()
        self.stopConfigDirectoryMonitoring()
        self.stopRemoteConfigAutoUpdateTask()
        self.stopRemoteConfigMenuRefreshTimer()
        self.ssidStrategyApplyTask?.cancel()
        self.ssidStrategyApplyTask = nil
        self.ssidMonitorService.stop()
        self.isSSIDStrategyMonitoring = false
        self.autoStartTask?.cancel()
        self.autoStartTask = nil
    }

    func cancelOwnedTasks() {
        self.webUITask?.cancel()
        self.webUITask = nil
        self.suspendLocalMonitoring()
        self.cancelDeferredEditableSettingsOverlaySync()
        self.cancelProviderRefresh(reason: "quit requested")
        self.cancelPolling()
        self.streamCoordinator.cancelAll()
        self.remoteMachineStore.stopPeriodicConnectivityChecks()
        self.trafficDecodeTask?.cancel()
        self.trafficDecodeTask = nil
        self.mihomoLogFlushTask?.cancel()
        self.mihomoLogFlushTask = nil
        self.startupLatencyTask?.cancel()
        self.startupLatencyTask = nil
        self.startupRefreshTask?.cancel()
        self.startupRefreshTask = nil
        self.proxyPortsAutoSaveTask?.cancel()
        self.proxyPortsAutoSaveTask = nil
        self.settingsFeedbackClearTask?.cancel()
        self.settingsFeedbackClearTask = nil
        self.coreUpgradeFeedbackClearTask?.cancel()
        self.coreUpgradeFeedbackClearTask = nil
        self.geoUpdateFeedbackClearTask?.cancel()
        self.geoUpdateFeedbackClearTask = nil
    }

    private func prepareForTermination() {
        self.cancelOwnedTasks()
        self.flushPendingMihomoLogsIfNeeded()
        self.clashbarLogStore?.flush()
        self.mihomoLogStore?.flush()
    }

    func applyAppAppearance() {
        let app = NSApplication.shared
        switch appearanceMode {
        case .system:
            app.appearance = nil
        case .light:
            app.appearance = NSAppearance(named: .aqua)
        case .dark:
            app.appearance = NSAppearance(named: .darkAqua)
        }
    }

    func normalizeMode(_ raw: String?) -> CoreMode? {
        guard let raw else { return nil }
        return CoreMode(rawValue: raw.lowercased())
    }

    func configValidationFailureDetails(configPath: String) async -> String? {
        do {
            try await self.processManager.validateConfig(configPath: configPath)
            return nil
        } catch {
            let detailsRaw = self.coreErrorMessage(error).trimmingCharacters(in: .whitespacesAndNewlines)
            return detailsRaw.isEmpty ? tr("ui.common.unknown") : detailsRaw
        }
    }

    func handleConfigValidationFailure(configPath: String, details: String) {
        let fileName = URL(fileURLWithPath: configPath).lastPathComponent
        appendLog(level: "error", message: tr("log.config.validate_failed", fileName, details))
        self.presentConfigValidationFailedAlert(fileName: fileName, details: details)
    }

    func restartCoreIfNeededForConfigSwitch(previousPath: String?, nextPath: String?) async {
        guard let nextPath, previousPath != nextPath, processManager.isRunning else { return }

        appendLog(level: "info", message: tr("log.config.changed_restart"))
        cancelProviderRefresh(reason: "config switch requested")
        await self.restartCore(trigger: .configSwitch)
    }

    func refreshProxyGroupsAfterRestart() async {
        for _ in 0..<8 {
            await refreshProxyGroups()
            if apiStatus == .healthy {
                return
            }
            try? await Task.sleep(nanoseconds: 400_000_000)
        }
    }

    func attemptAutoStartIfNeeded() async {
        if didAttemptAutoStart {
            return
        }
        didAttemptAutoStart = true
        await self.startCore(trigger: .auto)
    }

    private func completeCoreBootstrap(
        settingsOverlay: EditableSettingsSnapshot,
        options: CoreBootstrapOptions) async
    {
        self.pendingAppLaunchOverlaySettings = nil
        statusText = "Running"
        apiStatus = .healthy
        resetTrafficPresentation()
        ensureAPIClient()
        startPolling()
        await refreshFromAPI(includeSlowCalls: true)

        await self.syncEditableSettingsOverlayForCoreBootstrap(
            settingsOverlay,
            syncingKey: options.overlaySyncingKey)
        await validateTunPermissionsOnStartup()
        await ensureTunStackOnStartupIfNeeded()
        await self.verifyTunAfterOverlayIfNeeded(overlay: settingsOverlay)
        if !self.shouldResumeCoreAfterNetworkRecovery {
            self.enqueueProviderRefresh(trigger: options.providerTrigger)
        }

        if options.refreshProxyGroupsAfterBootstrap {
            await self.refreshProxyGroupsAfterRestart()
        }

        await self.restoreLocalSelectionsIfNeeded()
        scheduleSystemProxyStartupPostflight(
            refreshStatusBeforeOverlay: options.refreshSystemProxyBeforeOverlay,
            refreshStatusAfterBootstrap: options.refreshSystemProxyAfterBootstrap)

        startupErrorMessage = nil
        await self.restoreCoreFeaturesAfterStartupIfNeeded()
        enforceNetworkManagedCorePolicyIfNeeded()

        if options.autoTestGroupLatencies, !self.shouldResumeCoreAfterNetworkRecovery {
            self.startupLatencyTask?.cancel()
            self.startupLatencyTask = Task { [weak self] in
                guard !Task.isCancelled else { return }
                await self?.refreshAllGroupLatencies()
            }
        }
    }

    private func overlayApplyingPendingCoreFeatureRecovery(_ overlay: EditableSettingsSnapshot)
        -> EditableSettingsSnapshot
    {
        guard let recovery = self.pendingCoreFeatureRecoveryState, recovery.tunEnabled else { return overlay }
        return overlay.withTunEnabled(true)
    }

    private func currentCoreFeatureRecoverySnapshot() -> CoreFeatureRecoveryState {
        self.mergeCoreFeatureRecoveryStates(
            CoreFeatureRecoveryState(
                systemProxyEnabled: self.isSystemProxyEnabled,
                tunEnabled: self.isTunEnabled),
            self.pendingCoreFeatureRecoveryState)
    }

    private func mergeCoreFeatureRecoveryStates(
        _ first: CoreFeatureRecoveryState?,
        _ second: CoreFeatureRecoveryState?) -> CoreFeatureRecoveryState
    {
        CoreFeatureRecoveryState(
            systemProxyEnabled: (first?.systemProxyEnabled ?? false) || (second?.systemProxyEnabled ?? false),
            tunEnabled: (first?.tunEnabled ?? false) || (second?.tunEnabled ?? false))
    }

    private func prepareCoreFeatureRecoveryBeforeCoreTransition(
        fallbackRecovery: CoreFeatureRecoveryState,
        transitionKind: CoreTransitionKind,
        disableRuntimeTunBeforeStop: Bool) async
    {
        let runtimeRunningBeforeTransition = self.isRuntimeRunning
        let capturedRecovery = CoreFeatureRecoveryState(
            systemProxyEnabled: runtimeRunningBeforeTransition && self.isSystemProxyEnabled,
            tunEnabled: runtimeRunningBeforeTransition && self.isTunEnabled)

        let baseRecovery: CoreFeatureRecoveryState = if capturedRecovery.shouldRecoverAnyFeature {
            capturedRecovery
        } else {
            fallbackRecovery
        }

        let recovery = self.mergeCoreFeatureRecoveryStates(baseRecovery, self.pendingCoreFeatureRecoveryState)
        self.pendingCoreFeatureRecoveryState = recovery.shouldRecoverAnyFeature ? recovery : nil

        if runtimeRunningBeforeTransition, recovery.tunEnabled {
            if transitionKind == .stop, disableRuntimeTunBeforeStop {
                do {
                    try await self.applyTunRuntimeChange(enabled: false)
                } catch {
                    self.appendLog(
                        level: "error",
                        message: self.tr("log.tun.toggle_failed", self.tunErrorMessage(error)))
                }
            }
            self.isTunEnabled = false
            self.appendLog(level: "info", message: self.tr("log.tun.toggled", self.tr("log.tun.disabled")))
        }

        guard self.isSystemProxyEnabled else { return }
        self.isProxySyncing = true
        defer { self.isProxySyncing = false }

        do {
            let cleared = try await self.releaseManagedSystemProxy()
            self.isSystemProxyEnabled = false
            self.systemProxyActiveDisplay = nil
            guard cleared else {
                self.pendingCoreFeatureRecoveryState = recovery.tunEnabled
                    ? CoreFeatureRecoveryState(systemProxyEnabled: false, tunEnabled: true) : nil
                return
            }
            self.clearSystemProxyOpenFailureHint()
            self.appendLog(
                level: "info",
                message: self.tr("log.system_proxy.toggled", self.tr("log.system_proxy.disabled")))
        } catch {
            self.appendLog(
                level: "error",
                message: self.tr("log.system_proxy.toggle_failed", self.systemProxyErrorMessage(error)))
            await self.refreshSystemProxyHelperStatus()
            await self.refreshSystemProxyStatus()
        }
    }

    func seedCoreFeatureRecoveryFromPersistedQuitState() {
        let wasSystemProxyEnabled = defaults.bool(forKey: systemProxyEnabledOnQuitKey)
        defaults.removeObject(forKey: systemProxyEnabledOnQuitKey)
        guard wasSystemProxyEnabled, pendingCoreFeatureRecoveryState == nil else { return }
        pendingCoreFeatureRecoveryState = CoreFeatureRecoveryState(
            systemProxyEnabled: true,
            tunEnabled: false)
    }

    func restoreCoreFeaturesAfterStartupIfNeeded() async {
        guard let recovery = self.pendingCoreFeatureRecoveryState else { return }
        guard recovery.shouldRecoverAnyFeature else {
            self.pendingCoreFeatureRecoveryState = nil
            return
        }
        guard self.isRuntimeRunning else { return }

        if self.networkReachabilityStatus == .offline {
            return
        }

        var remainingSystemProxyRecovery = recovery.systemProxyEnabled
        var remainingTunRecovery = recovery.tunEnabled

        if recovery.tunEnabled {
            var tunRestored = false
            do {
                let runtimeConfig = try await self.fetchRuntimeConfigSnapshot()
                if runtimeConfig.tunEnabled != true {
                    try await self.patchTunConfig(enable: true)
                    try await self.verifyTunRuntimeState(expectedEnabled: true)
                    tunRestored = true
                } else if self.isTunEnabled {
                    tunRestored = true
                }
            } catch {
                self.appendLog(
                    level: "error",
                    message: self.tr("log.tun.toggle_failed", self.tunErrorMessage(error)))
            }

            if tunRestored {
                self.isTunEnabled = true
                self.persistEditableSettingsSnapshot()
                remainingTunRecovery = false
                self.appendLog(level: "info", message: self.tr("log.tun.toggled", self.tr("log.tun.enabled")))
            }
        }

        if recovery.systemProxyEnabled {
            self.isProxySyncing = true
            defer { self.isProxySyncing = false }

            do {
                let target = try await self.resolveSystemProxyTargetFromRuntimeConfig()
                let isAlreadyConfigured = try await self.isSystemProxyConfigured(
                    host: target.host,
                    ports: target.ports)
                if !isAlreadyConfigured {
                    try await self.applySystemProxy(enabled: true, host: target.host, ports: target.ports)
                }
                self.isSystemProxyEnabled = true
                self.clearSystemProxyOpenFailureHint()
                self.systemProxyActiveDisplay = self.buildSystemProxyDisplayString(
                    host: target.host,
                    ports: target.ports)
                remainingSystemProxyRecovery = false
                self.appendLog(
                    level: "info",
                    message: self.tr("log.system_proxy.toggled", self.tr("log.system_proxy.enabled")))
            } catch {
                self.appendLog(
                    level: "error",
                    message: self.tr("log.system_proxy.toggle_failed", self.systemProxyErrorMessage(error)))
                self.updateSystemProxyOpenFailureHint(for: error)
                await self.refreshSystemProxyHelperStatus()
                await self.refreshSystemProxyStatus()
            }
        }

        let remaining = CoreFeatureRecoveryState(
            systemProxyEnabled: remainingSystemProxyRecovery,
            tunEnabled: remainingTunRecovery)
        self.pendingCoreFeatureRecoveryState = remaining.shouldRecoverAnyFeature ? remaining : nil
    }
}
