import Foundation

@MainActor
extension AppViewModel {
    func configureManagedProcessCallbacks() {
        self.mihomoBinaryPath = self.processManager.detectedBinaryPath ?? "-"
        if let managedProcess = self.processManager as? MihomoProcessManager {
            managedProcess.onLog = { [weak self] line in
                Task { @MainActor in
                    guard self?.showsDashboard != true else { return }
                    self?.appendMihomoLog(level: "info", message: line)
                }
            }
            managedProcess.onTermination = { [weak self] code in
                Task { @MainActor in
                    await self?.handleUnexpectedCoreExit(code)
                }
            }
        }
    }

    func handleUnexpectedCoreExit(_ code: Int32) async {
        guard !self.processManager.isRunning else { return }
        if self.showsDashboard {
            if self.managedSystemProxy != nil { await self.recoverFeaturesAfterCoreExit() }
            return
        }
        guard self.statusText == "Running" || self.statusText == "Starting" else { return }
        let message = self.tr("log.process.terminated", code)
        self.markLaunchFailure(message)
        self.appendLog(level: "error", message: message)
        await self.recoverFeaturesAfterCoreExit()
        if self.coreActionState == .idle, !self.processManager.isRunning, self.statusText == "Failed" {
            let detail = self.withProxyCleanupWarning(message)
            self.startupErrorMessage = detail
            self.presentCoreFailureAlert(
                title: self.tr("app.core.alert.process_terminated.title"),
                message: detail,
                dedupeKey: "core-process-terminated",
                style: .critical)
        }
    }

    func bootstrapDirectoriesAndLogs() {
        do {
            try self.workingDirectoryManager.bootstrapDirectories()
            ensureLogFileExists()
            seedBundledConfigIfNeeded()
        } catch {
            appendLog(level: "error", message: tr("log.working_dir_init_failed", error.localizedDescription))
        }
    }

    func start() {
        guard !self.didStart else { return }
        if self.remoteMachineStore.startupMode == nil {
            // Existing installations retain local startup, including unattended login launches.
            let hasLocalSetup = self.defaults.string(forKey: self.selectedConfigKey) != nil
                || self.defaults.string(forKey: self.lastSuccessfulConfigPathKey) != nil || self.autoStartCore
            self.remoteMachineStore.startupMode = hasLocalSetup ? .local : self.chooseStartupMode()
        }
        self.isRemoteOnly = self.remoteMachineStore.startupMode == .dashboard
        self.didStart = true
        if self.isRemoteOnly {
            self.activateRemoteDashboard(self.remoteMachineStore.dashboardMachine)
            return
        }
        self.startLocalSession()
    }

    func startLocalSession() {
        self.hasStartedLocalSession = true
        self.managedSystemProxy = self.decodeFromDefaults(ManagedProxyTarget.self, key: self.managedSystemProxyKey)
        self.remoteMachineStore.resetActiveTarget()
        self.configureManagedProcessCallbacks()
        self.bootstrapDirectoriesAndLogs()
        self.performDeferredInitialization()
    }

    private func performDeferredInitialization() {
        restoreSavedConfigDirectory()
        if let name = self.restoringLocalSession?.configName,
           let file = self.configService.availableConfigs.first(where: { $0.lastPathComponent == name })
        {
            self.configService.selectConfig(file)
            self.syncSelectedConfigSelection(file)
        }
        self.remoteConfigSubscriptions = loadPersistedRemoteConfigSubscriptions()
        pruneRemoteConfigSubscriptionsIfNeeded()
        restartRemoteConfigBackgroundTasksIfNeeded()
        self.ssidStrategyRules = loadPersistedSSIDStrategyRules()
        self.pruneSSIDStrategyRulesIfNeeded()
        if let configPath = self.configService.selectedConfig?.path {
            self.applyExternalControllerFromSelectedConfigFile(configPath: configPath)
        } else {
            self.refreshControllerUIURL()
        }
        if let persisted = self.restoringLocalSession?.settings ?? self.loadPersistedEditableSettingsSnapshot() {
            applyEditableSettingsSnapshotToUI(persisted)
            self.preserveLocalSettingsOnNextSync = true
            if self.restoringLocalSession == nil { self.pendingAppLaunchOverlaySettings = persisted }
        }
        let persistedSystemProxyExceptions = loadPersistedSystemProxyExceptions() ?? Self.defaultSystemProxyExceptions
        self.replaceSystemProxyExceptionsDraft(with: persistedSystemProxyExceptions)
        self.lastSavedSystemProxyExceptions = self.normalizedSystemProxyExceptionValues(persistedSystemProxyExceptions)

        self.startConfigDirectoryMonitoringIfNeeded()
        self.updateNetworkReachabilityMonitoringState()
        self.refreshMenuBarDisplaySnapshotIfNeeded()
        guard self.restoringLocalSession == nil else { return }

        self.startupRefreshTask = Task { [weak self] in
            guard let self else { return }
            if self.canUseController {
                await self.refreshFromAPI(includeSlowCalls: true)
                guard !Task.isCancelled, !self.showsDashboard else { return }
                await self.applyPendingAppLaunchSettingsOverlayIfNeeded()
            }
            guard !Task.isCancelled, !self.showsDashboard else { return }
            if self.managedSystemProxy != nil, !self.processManager.isRunning {
                await self.recoverFeaturesAfterCoreExit()
            }
            self.seedCoreFeatureRecoveryFromPersistedQuitState()
            if self.hasSystemProxyOpenIntent {
                await self.refreshSystemProxyHelperStatus()
                await self.refreshSystemProxyStatus()
                await self.ensureSystemProxyConsistencyOnFirstLaunchIfNeeded()
            } else {
                self.resetSystemProxyObservedState()
                self.didCheckSystemProxyConsistencyOnLaunch = true
            }
        }

        if self.autoStartCore, !self.shouldDeferAutoStartForMissingManagedCore() {
            self.autoStartTask = Task { [weak self] in
                await self?.attemptAutoStartIfNeeded()
            }
        }

        self.refreshSSIDStrategyState(requestAuthorizationIfNeeded: self.ssidStrategyEnabled)
    }
}

extension AppViewModel {
    static func resolveBundledMihomoCoreFlag() -> Bool {
        guard let value = Bundle.main.object(forInfoDictionaryKey: "ClashBarBundlesMihomoCore") else {
            return true
        }

        if let number = value as? NSNumber {
            return number.boolValue
        }
        if let string = value as? String {
            return NSString(string: string).boolValue
        }
        return true
    }

    func hasInstalledManagedMihomoCore() -> Bool {
        FileManager.default.fileExists(atPath: workingDirectoryManager.managedMihomoBinaryURL.path)
    }

    func shouldDeferAutoStartForMissingManagedCore() -> Bool {
        !bundlesMihomoCore && !self.hasInstalledManagedMihomoCore()
    }

    func coreErrorMessage(_ error: Error) -> String {
        if let error = error as? LocalControllerError {
            switch error {
            case .invalidAddress: return self.tr("app.core.error.controller_invalid")
            case let .portInUse(address):
                return self.tr("app.core.error.controller_in_use", address)
            case let .portCheckFailed(address, code):
                let detail = NSError(domain: NSPOSIXErrorDomain, code: Int(code)).localizedDescription
                return self.tr("app.core.error.controller_unavailable", address, detail, code)
            case .stopFailed: return self.tr("app.core.error.stop_failed")
            }
        }
        if let binaryResolutionError = error as? MihomoBinaryResolutionError {
            switch binaryResolutionError {
            case let .binaryNotFound(expectedDirectory):
                return tr("app.core.error.binary_not_found", expectedDirectory)
            }
        }

        return error.localizedDescription
    }
}
