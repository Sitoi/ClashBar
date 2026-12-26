import Foundation

@MainActor
extension AppViewModel {
    static let defaultSystemProxyExceptions: [String] = [
        "::1",
        "*.local",
        "<local>",
        "localhost",
        "127.0.0.1",
        "192.168.0.0/16",
        "10.0.0.0/8",
        "172.16.0.0/12",
    ]

    var hasPendingSystemProxyExceptionsChanges: Bool {
        self.currentSystemProxyExceptionValues() != self.lastSavedSystemProxyExceptions
    }

    var canAddSystemProxyException: Bool {
        self.systemProxyNewException.trimmedNonEmpty != nil
    }

    func addSystemProxyExceptionDraft() {
        guard let value = self.systemProxyNewException.trimmedNonEmpty else { return }
        let existing = Set(self.currentSystemProxyExceptionValues().map { $0.lowercased() })
        guard !existing.contains(value.lowercased()) else {
            self.systemProxyNewException = ""
            return
        }

        self.systemProxyExceptions.append(EditableSystemProxyException(value: value))
        self.systemProxyNewException = ""
    }

    func removeSystemProxyExceptionDraft(id: EditableSystemProxyException.ID) {
        self.systemProxyExceptions.removeAll { $0.id == id }
    }

    func replaceSystemProxyExceptionsDraft(with values: [String]) {
        self.systemProxyExceptions = self.systemProxyExceptionRows(from: values)
        self.systemProxyNewException = ""
    }

    func restoreDefaultSystemProxyExceptionsDraft() {
        self.replaceSystemProxyExceptionsDraft(with: Self.defaultSystemProxyExceptions)
    }

    func saveSystemProxyExceptions() async {
        let normalized = self.currentSystemProxyExceptionValues()
        self.replaceSystemProxyExceptionsDraft(with: normalized)

        let success = await self.runSystemProxySettingsOperation(
            syncingKey: "system-proxy-exceptions",
            successMessage: tr("app.settings.saved.system_proxy_exceptions"))
        {
            try await self.systemProxyService.setExceptionsList(normalized, installIfNeeded: true)
        }

        guard success else { return }
        self.lastSavedSystemProxyExceptions = normalized
        self.persistSystemProxyExceptions()
    }

    func refreshSystemProxyExceptionsFromSystemIfPossible(overwriteEmpty: Bool = false) async {
        guard !self.hasPendingSystemProxyExceptionsChanges else { return }

        do {
            let values = try await self.systemProxyService.readExceptionsList()
            let normalized = self.normalizedSystemProxyExceptionValues(values)
            guard overwriteEmpty || !normalized.isEmpty else { return }
            self.replaceSystemProxyExceptionsDraft(with: normalized)
            self.lastSavedSystemProxyExceptions = normalized
            self.persistSystemProxyExceptions()
        } catch {
            return
        }
    }

    func applyCurrentSystemProxyExceptionsIfNeeded() async throws {
        try await self.systemProxyService.setExceptionsList(
            self.currentSystemProxyExceptionValues(), installIfNeeded: false)
    }

    var isSystemProxyUsingRemoteCore: Bool {
        guard self.isSystemProxyEnabled,
              let activeDisplay = self.systemProxyActiveDisplay?.trimmedNonEmpty,
              let activeHost = self.controllerHost(from: activeDisplay)?.trimmedNonEmpty
        else {
            return false
        }

        let localHost = self.controllerHost(from: self.localExternalControllerDisplay)?.trimmedNonEmpty ?? "127.0.0.1"
        return self.normalizedSystemProxyComparisonHost(activeHost) != self
            .normalizedSystemProxyComparisonHost(localHost)
    }

    func clearSystemProxyOpenFailureHint() {
        self.systemProxyOpenFailureHint = nil
    }

    func updateSystemProxyOpenFailureHint(for error: Error) {
        self.systemProxyOpenFailureHint = self.systemProxyFailureHintMessage(for: error)
    }

    func updateSystemProxyOpenFailureHint(for reason: SystemProxyHelperFailureReason) {
        self.systemProxyOpenFailureHint = self.systemProxyFailureReasonMessage(for: reason)
    }

    var hasSystemProxyOpenIntent: Bool {
        self.isSystemProxyEnabled
            || self.systemProxyEnableIntentInFlight
            || (self.pendingCoreFeatureRecoveryState?.systemProxyEnabled ?? false)
            || self.defaults.bool(forKey: self.systemProxyEnabledOnQuitKey)
    }

    func resetSystemProxyObservedState() {
        self.systemProxyHelperInstalled = nil
        self.systemProxyHelperProcessRunning = nil
        self.systemProxyHelperFailureReason = nil
        self.systemProxyHelperFailureMessage = nil
        if !self.isSystemProxyEnabled {
            self.systemProxyActiveDisplay = nil
        }
    }

    private func applyHelperHealthSnapshot(_ snapshot: SystemProxyHelperHealthSnapshot) {
        let previousReason = self.systemProxyHelperFailureReason
        let previousMessage = self.systemProxyHelperFailureMessage

        self.systemProxyHelperInstalled = snapshot.helperInstalled
        self.systemProxyHelperProcessRunning = snapshot.processRunning
        self.systemProxyHelperFailureReason = snapshot.failureReason
        self.systemProxyHelperFailureMessage = snapshot.rawMessage

        guard let failureReason = snapshot.failureReason else { return }

        if snapshot.rawMessage != previousMessage || failureReason != previousReason {
            let message = snapshot.rawMessage ?? self.systemProxyFailureReasonMessage(for: failureReason)
            appendLog(level: "error", message: tr("log.system_proxy.helper_failed", message))
        }

        if self.hasSystemProxyOpenIntent || self.systemProxyEnableIntentInFlight {
            self.updateSystemProxyOpenFailureHint(for: failureReason)
        }
    }

    @discardableResult
    func applySystemProxy(
        enabled: Bool, host: String, ports: SystemProxyPorts, onlyIfDisabled: Bool = false) async throws -> Bool
    {
        let client = self.apiClient
        if enabled {
            guard !self.showsDashboard, self.canUseController, client != nil,
                  self.coreActionState != .stopping,
                  self.systemProxyReleaseTask == nil else { throw CancellationError() }
        }
        let target = ManagedProxyTarget(host: host, ports: ports)
        do {
            if enabled, onlyIfDisabled {
                guard try await self.systemProxyService.restoreIfDisabled(host: host, ports: ports)
                else { return false }
            } else {
                try await self.systemProxyService.apply(enabled: enabled, host: host, ports: ports)
            }
        } catch let write as UnconfirmedProxyWrite {
            // Never replay an enable. A replacement helper can verify what was committed.
            let matches = try? await self.isSystemProxyConfigured(host: host, ports: ports)
            if matches == nil {
                self.managedSystemProxy = target
                _ = try? await self.releaseManagedSystemProxy()
            }
            guard matches == true else { throw write.cause }
        }
        self.managedSystemProxy = enabled ? target : nil
        if enabled, !self.canUseController || self.showsDashboard || client !== self.apiClient
            || self.coreActionState == .stopping
        {
            // The helper can finish enabling a proxy after its child has exited.
            _ = try await self.releaseManagedSystemProxy()
            throw CancellationError()
        }
        return true
    }

    /// Observing an enabled proxy does not mean this session installed it.
    func releaseManagedSystemProxy() async throws -> Bool {
        if let task = self.systemProxyReleaseTask { return try await task.value }
        guard let target = self.managedSystemProxy else { return false }
        let task = Task { @MainActor in
            defer { self.systemProxyReleaseTask = nil }
            let matched = try await self.systemProxyService.clearMatching(host: target.host, ports: target.ports)
            self.managedSystemProxy = nil
            self.isSystemProxyEnabled = false
            self.systemProxyActiveDisplay = nil
            return matched
        }
        self.systemProxyReleaseTask = task
        return try await task.value
    }

    func readSystemProxyEnabledState() async throws -> Bool {
        try await self.systemProxyService.isEnabled()
    }

    func readSystemProxyActiveDisplay() async throws -> String? {
        try await self.systemProxyService.readActiveDisplay()
    }

    func isSystemProxyConfigured(host: String, ports: SystemProxyPorts) async throws -> Bool {
        try await self.systemProxyService.isConfigured(host: host, ports: ports)
    }

    func refreshSystemProxyHelperStatus() async {
        guard self.hasSystemProxyOpenIntent else {
            self.resetSystemProxyObservedState()
            return
        }
        let snapshot = await self.systemProxyService.readHelperHealthSnapshot()
        self.applyHelperHealthSnapshot(snapshot)
    }

    func refreshSystemProxyHelperRuntimeSnapshot() async {
        await self.refreshSystemProxyHelperStatus()
    }

    func handleApplicationDidBecomeActive() {
        self.refreshLaunchAtLoginStatus()
        guard self.didStart, !self.showsDashboard else { return }
        self.handleSSIDStrategyAppDidBecomeActive()
        guard self.hasSystemProxyOpenIntent else { return }

        Task { [weak self] in
            guard let self else { return }
            await self.refreshSystemProxyHelperStatus()
            if self.isSystemProxyEnabled {
                await self.refreshSystemProxyStatus()
            }
        }
    }

    func systemProxyPorts(from config: ConfigSnapshot) -> SystemProxyPorts {
        Self.resolveSystemProxyPorts(
            mixedPort: config.mixedPort,
            httpPort: config.port,
            socksPort: config.socksPort)
    }

    func currentSystemProxyPortsFromState() -> SystemProxyPorts {
        Self.resolveSystemProxyPorts(
            mixedPort: mixedPort,
            httpPort: port,
            socksPort: socksPort)
    }

    static func resolveSystemProxyPorts(mixedPort: Int?, httpPort: Int?, socksPort: Int?) -> SystemProxyPorts {
        func normalizedPort(_ value: Int?) -> Int? {
            guard let value, (1...65535).contains(value) else { return nil }
            return value
        }
        if let mixed = normalizedPort(mixedPort) {
            return SystemProxyPorts(httpPort: mixed, httpsPort: mixed, socksPort: mixed)
        }
        let resolvedHTTPPort = normalizedPort(httpPort)
        return SystemProxyPorts(
            httpPort: resolvedHTTPPort,
            httpsPort: resolvedHTTPPort,
            socksPort: normalizedPort(socksPort))
    }

    func resolveSystemProxyTargetFromRuntimeConfig() async throws -> (host: String, ports: SystemProxyPorts) {
        let config = try await fetchRuntimeConfigSnapshot()
        let ports = self.systemProxyPorts(from: config)
        guard ports.hasEnabledPort else {
            throw SystemProxyServiceError.invalidPort
        }
        return (host: controllerHost(), ports: ports)
    }

    func ensureSystemProxyConsistencyOnFirstLaunchIfNeeded() async {
        guard !self.showsDashboard, !didCheckSystemProxyConsistencyOnLaunch, isRuntimeRunning else { return }
        guard self.hasSystemProxyOpenIntent else {
            self.resetSystemProxyObservedState()
            didCheckSystemProxyConsistencyOnLaunch = true
            return
        }
        guard isSystemProxyEnabled, self.managedSystemProxy != nil else {
            didCheckSystemProxyConsistencyOnLaunch = true
            return
        }

        do {
            let target = try await resolveSystemProxyTargetFromRuntimeConfig()
            let isConfigured = try await isSystemProxyConfigured(host: target.host, ports: target.ports)
            if !isConfigured {
                guard try await self.applySystemProxy(
                    enabled: true, host: target.host, ports: target.ports, onlyIfDisabled: true) else { return }
                appendLog(
                    level: "info",
                    message: tr("log.system_proxy.startup_repaired", target.host, target.ports.primaryPort ?? 0))
            }
            try await self.applyCurrentSystemProxyExceptionsIfNeeded()
            self.clearSystemProxyOpenFailureHint()
            self.systemProxyHelperFailureReason = nil
            self.systemProxyHelperFailureMessage = nil
            systemProxyActiveDisplay = buildSystemProxyDisplayString(host: target.host, ports: target.ports)

            didCheckSystemProxyConsistencyOnLaunch = true
            await refreshSystemProxyStatus()
        } catch {
            appendLog(
                level: "error",
                message: tr("log.system_proxy.startup_repair_failed", self.systemProxyErrorMessage(error)))
            self.updateSystemProxyOpenFailureHint(for: error)
            await self.refreshSystemProxyHelperStatus()
        }
    }

    func scheduleSystemProxyStartupPostflight(
        refreshStatusBeforeOverlay: Bool,
        refreshStatusAfterBootstrap: Bool)
    {
        guard self.hasSystemProxyOpenIntent else {
            self.resetSystemProxyObservedState()
            return
        }
        let shouldRefreshStatus = refreshStatusBeforeOverlay || refreshStatusAfterBootstrap
        let shouldRepairConsistency = !didCheckSystemProxyConsistencyOnLaunch
        guard shouldRefreshStatus || shouldRepairConsistency else { return }

        Task { [weak self] in
            guard let self else { return }

            if shouldRefreshStatus {
                await self.refreshSystemProxyStatus()
            }

            if shouldRepairConsistency {
                await self.ensureSystemProxyConsistencyOnFirstLaunchIfNeeded()
                if shouldRefreshStatus {
                    await self.refreshSystemProxyStatus()
                }
            }
        }
    }

    func systemProxyErrorMessage(_ error: Error) -> String {
        guard let serviceError = error as? SystemProxyServiceError else { return error.localizedDescription }
        switch serviceError {
        case .invalidHost: return tr("app.system_proxy.error.invalid_host")
        case .invalidPort: return tr("app.system_proxy.error.invalid_port")
        case .helperNotBundled: return tr("app.system_proxy.error.helper_not_bundled")
        case .helperRequiresInstallToApplications: return tr("app.system_proxy.error.helper_install_location")
        case .helperStartTimedOut: return tr("app.system_proxy.error.helper_start_timed_out")
        case .helperAuthorizationCancelled: return tr("app.system_proxy.error.helper_authorization_cancelled")
        case .helperNotRegistered: return tr("app.system_proxy.error.helper_not_registered")
        case let .helperInstallFailed(message): return tr("app.system_proxy.error.helper_install_failed", message)
        case let .helperConnectionFailed(message): return tr("app.system_proxy.error.helper_connection_failed", message)
        case let .helperOperationFailed(message): return tr("app.system_proxy.error.helper_operation_failed", message)
        }
    }

    func systemProxyFailureHintMessage(for error: Error) -> String {
        guard let serviceError = error as? SystemProxyServiceError else { return tr("app.system_proxy.alert.unknown") }
        switch serviceError {
        case .invalidHost: return tr("app.system_proxy.alert.invalid_host")
        case .invalidPort: return tr("app.system_proxy.alert.invalid_port")
        case .helperNotBundled: return tr("app.system_proxy.alert.helper_not_bundled")
        case .helperRequiresInstallToApplications: return tr("app.system_proxy.alert.helper_install_location")
        case .helperNotRegistered: return tr("app.system_proxy.alert.helper_not_registered")
        case .helperStartTimedOut: return tr("app.system_proxy.alert.helper_start_timed_out")
        case .helperAuthorizationCancelled: return tr("app.system_proxy.alert.helper_authorization_cancelled")
        case .helperInstallFailed: return tr("app.system_proxy.alert.helper_install_failed")
        case .helperConnectionFailed: return tr("app.system_proxy.alert.helper_connection_failed")
        case .helperOperationFailed: return tr("app.system_proxy.alert.helper_operation_failed")
        }
    }

    private func systemProxyFailureReasonMessage(for reason: SystemProxyHelperFailureReason) -> String {
        switch reason {
        case .helperNotRegistered: tr("app.system_proxy.alert.helper_not_registered")
        case .helperStartTimedOut: tr("app.system_proxy.alert.helper_start_timed_out")
        case .helperConnectionFailed: tr("app.system_proxy.alert.helper_connection_failed")
        case .helperOperationFailed: tr("app.system_proxy.alert.helper_operation_failed")
        case .appNotInApplications: tr("app.system_proxy.alert.helper_install_location")
        case .helperNotBundled: tr("app.system_proxy.alert.helper_not_bundled")
        case .helperAuthorizationCancelled: tr("app.system_proxy.alert.helper_authorization_cancelled")
        case .helperInstallFailed: tr("app.system_proxy.alert.helper_install_failed")
        case .unknown: tr("app.system_proxy.alert.unknown")
        }
    }

    private func normalizedSystemProxyComparisonHost(_ host: String) -> String {
        switch host.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "localhost", "127.0.0.1", "0.0.0.0", "::1", "::", "0:0:0:0:0:0:0:0":
            "loopback"
        default:
            host.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        }
    }

    func normalizedSystemProxyExceptionValues(_ values: [String]) -> [String] {
        var result: [String] = []
        var seen: Set<String> = []

        for value in values {
            let trimmed = value.trimmed
            guard !trimmed.isEmpty else { continue }
            let key = trimmed.lowercased()
            guard seen.insert(key).inserted else { continue }
            result.append(trimmed)
        }

        return result
    }

    func currentSystemProxyExceptionValues() -> [String] {
        self.normalizedSystemProxyExceptionValues(self.systemProxyExceptions.map(\.value))
    }

    private func systemProxyExceptionRows(from values: [String]) -> [EditableSystemProxyException] {
        self.normalizedSystemProxyExceptionValues(values).map { EditableSystemProxyException(value: $0) }
    }

    @discardableResult
    private func runSystemProxySettingsOperation(
        syncingKey: String,
        successMessage: String,
        operation: () async throws -> Void) async -> Bool
    {
        self.settingsFeedbackClearTask?.cancel()
        self.settingsFeedbackClearTask = nil
        self.settingsSyncingKey = syncingKey
        self.settingsErrorMessage = nil
        self.settingsSavedMessage = nil
        defer { self.settingsSyncingKey = nil }

        do {
            try await operation()
            self.settingsSavedMessage = successMessage
            self.scheduleSettingsFeedbackAutoClearIfNeeded(message: successMessage)
            await self.refreshSystemProxyHelperStatus()
            if self.hasSystemProxyOpenIntent {
                await self.refreshSystemProxyStatus()
            }
            return true
        } catch {
            self.settingsErrorMessage = tr(
                "app.settings.error.save_failed",
                tr("ui.section.system_proxy_exceptions"),
                self.systemProxyErrorMessage(error))
            self.settingsSavedMessage = nil
            await self.refreshSystemProxyHelperStatus()
            return false
        }
    }
}
