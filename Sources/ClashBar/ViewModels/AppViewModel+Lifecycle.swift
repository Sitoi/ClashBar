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
        coreActionState = .stopping
        defer { coreActionState = .idle }
        do {
            try await self.prepareCoreFeatureRecoveryBeforeCoreTransition()
        } catch {
            return
        }
        self.cancelDeferredEditableSettingsOverlaySync()
        cancelProviderRefresh(reason: "stop requested")
        await self.processManager.stop()
        guard !self.processManager.isRunning else {
            self.appendLog(level: "error", message: self.tr("app.core.error.stop_failed"))
            self.coreActionState = .restarting
            await self.restoreCoreFeaturesAfterStartupIfNeeded()
            return
        }
        self.finishCoreStop()
    }

    private func finishCoreStop() {
        self.clearStoppedCoreState()
        self.preserveLocalSettingsOnNextSync = false
        self.startupErrorMessage = nil
        self.isTunEnabled = false
        self.statusText = "Stopped"
        self.apiStatus = .unknown
    }

    func restartCore(trigger: ProviderRefreshTrigger = .restart) async {
        guard !self.showsDashboard, !self.isCoreActionProcessing else { return }
        await self.launchSelectedCore(trigger: trigger)
    }

    func launchSelectedCore(trigger: ProviderRefreshTrigger) async {
        self.coreActionState = trigger == .start ? .starting : .restarting
        defer { self.coreActionState = .idle }
        if !self.processManager.isRunning, self.managedSystemProxy != nil || self.statusText == "Running" {
            await self.recoverFeaturesAfterCoreExit()
        }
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
            if trigger == .configSwitch, !Task.isCancelled {
                self.proxyStore.selectionRevision += 1
            }
        } catch {
            guard !error.isRequestCancellation, !Task.isCancelled else { return }
            let reason = self.coreErrorMessage(error)
            self.appendLog(
                level: "error",
                message: self.tr("log.config.apply_failed", file.lastPathComponent, reason))
            if !self.processManager.isRunning { await self.recoverFeaturesAfterCoreExit() }
            // Only an already verified original child may stand in for a rollback.
            if let attempted, !(error is MihomoBinaryResolutionError),
               !self.processManager.isRunning || self.canUseController
            {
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
                    if !self.processManager.isRunning { await self.recoverFeaturesAfterCoreExit() }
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
        guard !self.canUseController else { return }
        self.clearStoppedCoreState()
        self.statusText = "Failed"
        self.apiStatus = .failed
        self.startupErrorMessage = message
    }

    func withProxyCleanupWarning(_ message: String) -> String {
        guard !self.processManager.isRunning, let target = self.managedSystemProxy else { return message }
        let ports = Set([target.ports.httpPort, target.ports.httpsPort, target.ports.socksPort].compactMap(\.self))
        let host = target.host.contains(":") && !target.host.hasPrefix("[") ? "[\(target.host)]" : target.host
        let display = ports.sorted().map { "\(host):\($0)" }.joined(separator: ", ")
        return message + "\n\n" + self.tr("app.system_proxy.cleanup_failed") + "\n" + display
    }

    private func reportLaunchFailure(_ reason: String, trigger: ProviderRefreshTrigger) {
        let starting = trigger == .start
        let message = self.withProxyCleanupWarning(self.tr(
            starting ? "log.start.failed" : "log.restart.failed",
            reason))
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

        self.cancelProviderRefresh(reason: "restart requested")
        if self.processManager.isRunning {
            try await self.prepareCoreFeatureRecoveryBeforeCoreTransition()
            await self.processManager.stop()
            guard !self.processManager.isRunning else {
                await self.restoreCoreFeaturesAfterStartupIfNeeded()
                throw LocalControllerError.stopFailed
            }
            self.isTunEnabled = false
        }
        self.cancelDeferredEditableSettingsOverlaySync()
        self.cancelPolling()
        self.apiClient = nil
        if trigger == .configSwitch { self.clearProxyPresentation() }
        self.preserveLocalSettingsOnNextSync = true
        self.statusText = "Starting"
        defer {
            if Task.isCancelled, self.statusText == "Starting" {
                if self.processManager.isRunning {
                    self.markLaunchFailure(self.coreErrorMessage(LocalControllerError.stopFailed))
                } else {
                    self.finishCoreStop()
                }
            }
        }
        self.applyLocalController(controller, config: revision.data)
        let result = try await self.processManager.start(configPath: file.path, controller: controller)
        guard case .running = result else { throw APIError.invalidResponse }

        do {
            // Process.run() only confirms that the executable was spawned.
            try await self.waitForLocalController()
        } catch {
            await self.processManager.stop()
            guard !self.processManager.isRunning else { throw LocalControllerError.stopFailed }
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
        guard self.canUseController else { throw APIError.invalidResponse }
        self.rememberRunningConfig(revision, at: file)
    }

    private func waitForLocalController() async throws {
        let client = MihomoAPIService(
            controller: self.controller,
            secret: self.controllerSecret,
            session: self.apiSession)
        let deadline = ContinuousClock.now + .seconds(8)
        while self.processManager.isRunning {
            try Task.checkCancellation()
            do {
                let version: VersionInfo = try await client.requestOnce(.version)
                guard version.version.trimmedNonEmpty != nil, self.processManager.isRunning else {
                    throw APIError.invalidResponse
                }
                try Task.checkCancellation()
                let config: ConfigSnapshot = try await client.requestOnce(.getConfigs)
                try Task.checkCancellation()
                guard config.mode.trimmedNonEmpty != nil, self.processManager.isRunning, !self.showsDashboard else {
                    throw APIError.invalidResponse
                }
                self.apiClient = client
                return
            } catch {
                guard self.processManager.isRunning, ContinuousClock.now < deadline else { throw error }
                switch error {
                case let urlError as URLError where [.cannotConnectToHost, .networkConnectionLost, .timedOut]
                    .contains(urlError.code):
                    break
                case APIError.statusCode(502...504, _):
                    break
                default:
                    throw error
                }
                try await Task.sleep(for: .milliseconds(250))
                guard ContinuousClock.now < deadline else { throw error }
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
        let cleared = self.managedSystemProxy.flatMap {
            self.systemProxyService.clearBlocking(host: $0.host, ports: $0.ports, timeout: 2.0)
        }
        self.defaults.set(cleared == true, forKey: self.systemProxyEnabledOnQuitKey)
        if cleared != nil { self.managedSystemProxy = nil }
        self.processManager.stopImmediately()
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
            guard self.canUseController, !Task.isCancelled else { return }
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
        guard self.canUseController else { return }

        await self.syncEditableSettingsOverlayForCoreBootstrap(
            settingsOverlay,
            syncingKey: options.overlaySyncingKey)
        guard self.canUseController else { return }
        await validateTunPermissionsOnStartup()
        await ensureTunStackOnStartupIfNeeded()
        await self.verifyTunAfterOverlayIfNeeded(overlay: settingsOverlay)
        if !self.shouldResumeCoreAfterNetworkRecovery {
            self.enqueueProviderRefresh(trigger: options.providerTrigger)
        }

        if options.refreshProxyGroupsAfterBootstrap {
            await self.refreshProxyGroupsAfterRestart()
        }

        guard self.canUseController else { return }
        await self.restoreLocalSelectionsIfNeeded()
        guard self.canUseController else { return }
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
        return overlay.withTunEnabled(self.networkReachabilityStatus != .offline)
    }

    /// A stopped child cannot serve the proxy, even when the UI still shows it as enabled.
    func recoverFeaturesAfterCoreExit() async {
        guard !self.processManager.isRunning else { return }
        if !self.showsDashboard, self.isTunEnabled {
            self.pendingCoreFeatureRecoveryState = CoreFeatureRecoveryState(
                systemProxyEnabled: self.pendingCoreFeatureRecoveryState?.systemProxyEnabled == true,
                tunEnabled: true)
            self.isTunEnabled = false
        }
        do {
            try await self.prepareCoreFeatureRecoveryBeforeCoreTransition()
        } catch {
            // The helper may have failed transiently. Keep ownership until cleanup succeeds.
            guard !self.processManager.isRunning, self.managedSystemProxy != nil else { return }
            try? await self.prepareCoreFeatureRecoveryBeforeCoreTransition()
        }
    }

    private func prepareCoreFeatureRecoveryBeforeCoreTransition() async throws {
        let tun = self.pendingCoreFeatureRecoveryState?
            .tunEnabled == true || (!self.showsDashboard && self.isTunEnabled)
        var proxy = self.pendingCoreFeatureRecoveryState?.systemProxyEnabled == true
        if self.managedSystemProxy != nil {
            self.isProxySyncing = true
            defer { self.isProxySyncing = false }
            do {
                proxy = try await self.releaseManagedSystemProxy()
                self.clearSystemProxyOpenFailureHint()
            } catch {
                self.updateSystemProxyOpenFailureHint(for: error)
                self.appendLog(
                    level: "error",
                    message: self.tr("log.system_proxy.toggle_failed", self.systemProxyErrorMessage(error)))
                throw error
            }
        }
        let recovery = CoreFeatureRecoveryState(systemProxyEnabled: proxy, tunEnabled: tun)
        self.pendingCoreFeatureRecoveryState = recovery.shouldRecoverAnyFeature ? recovery : nil
        if !self.showsDashboard, self.isTunEnabled, self.canUseController {
            do {
                try await self.disableTunBeforeStop()
            } catch {
                self.appendLog(level: "error", message: self.tr("log.tun.toggle_failed", self.tunErrorMessage(error)))
            }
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
        guard !self.showsDashboard, self.canUseController, self.networkReachabilityStatus != .offline,
              let client = try? self.clientOrThrow() else { return }
        func stillCurrent() -> Bool {
            self.canUseController && !self.showsDashboard && self.apiClient === client && !Task.isCancelled
        }

        var remainingSystemProxyRecovery = recovery.systemProxyEnabled
        var remainingTunRecovery = recovery.tunEnabled

        if recovery.tunEnabled {
            var tunRestored = false
            do {
                let runtimeConfig = try await self.fetchRuntimeConfigSnapshot()
                guard stillCurrent() else { return }
                if runtimeConfig.tunEnabled != true {
                    try await self.ensureTunPermissions(requestIfMissing: false)
                    guard stillCurrent() else { return }
                    try await self.patchTunConfig(enable: true)
                    try await self.verifyTunRuntimeState(expectedEnabled: true)
                }
                tunRestored = true
            } catch {
                self.appendLog(
                    level: "error",
                    message: self.tr("log.tun.toggle_failed", self.tunErrorMessage(error)))
            }

            guard stillCurrent() else { return }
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
                guard stillCurrent() else { return }
                let restored = try await self.applySystemProxy(
                    enabled: true, host: target.host, ports: target.ports, onlyIfDisabled: true)
                guard stillCurrent() else { return }
                guard restored else {
                    // A different service took over while the core was down.
                    self.pendingCoreFeatureRecoveryState = remainingTunRecovery
                        ? CoreFeatureRecoveryState(systemProxyEnabled: false, tunEnabled: true) : nil
                    return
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

        guard stillCurrent() else { return }
        let remaining = CoreFeatureRecoveryState(
            systemProxyEnabled: remainingSystemProxyRecovery,
            tunEnabled: remainingTunRecovery)
        self.pendingCoreFeatureRecoveryState = remaining.shouldRecoverAnyFeature ? remaining : nil
    }
}
