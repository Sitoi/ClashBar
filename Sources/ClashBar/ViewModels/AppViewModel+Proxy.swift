import AppKit

@MainActor
extension AppViewModel {
    func switchMode(to target: CoreMode) async {
        if !isModeSwitchEnabled || modeSwitchInFlight || target == currentMode {
            return
        }
        modeSwitchInFlight = true
        defer { modeSwitchInFlight = false }

        let machine = self.remoteMachineStore.activeTarget
        let previous = currentMode
        currentMode = target
        persistEditableSettingsSnapshot()

        do {
            try await self.clientOrThrow()
                .requestNoResponse(.patchConfigs(body: ["mode": .string(target.rawValue)]))
        } catch {
            guard machine == self.remoteMachineStore.activeTarget else { return }
            currentMode = previous
            persistEditableSettingsSnapshot()
            appendLog(
                level: "error",
                message: tr(
                    "log.action.failed",
                    tr("log.action_name.switch_mode", target.rawValue),
                    error.localizedDescription))
        }
    }

    func toggleSystemProxy(_ enabled: Bool) async {
        guard !self.showsDashboard, !self.isCoreActionProcessing else { return }
        isProxySyncing = true
        self.systemProxyEnableIntentInFlight = enabled
        self.clearSystemProxyOpenFailureHint()
        defer { isProxySyncing = false }
        defer { self.systemProxyEnableIntentInFlight = false }

        do {
            if enabled {
                let target = try await resolveSystemProxyTargetFromRuntimeConfig()
                try await applySystemProxy(enabled: true, host: target.host, ports: target.ports)
                try await self.applyCurrentSystemProxyExceptionsIfNeeded()
                systemProxyActiveDisplay = self.buildSystemProxyDisplayString(host: target.host, ports: target.ports)
            } else {
                if self.managedSystemProxy != nil {
                    _ = try await self.releaseManagedSystemProxy()
                } else {
                    try await applySystemProxy(enabled: false, host: self.controllerHost(), ports: .disabled)
                }
                systemProxyActiveDisplay = nil
            }

            try await self.clientOrThrow()
                .requestNoResponse(.patchConfigs(body: ["mode": .string(currentMode.rawValue)]))

            isSystemProxyEnabled = enabled
            self.clearSystemProxyOpenFailureHint()
            self.systemProxyHelperFailureReason = nil
            self.systemProxyHelperFailureMessage = nil
            if enabled {
                await self.refreshSystemProxyHelperRuntimeSnapshot()
            } else {
                self.resetSystemProxyObservedState()
            }
            let state = enabled ? tr("log.system_proxy.enabled") : tr("log.system_proxy.disabled")
            appendLog(level: "info", message: tr("log.system_proxy.toggled", state))
        } catch {
            appendLog(level: "error", message: tr("log.system_proxy.toggle_failed", systemProxyErrorMessage(error)))
            await self.refreshSystemProxyHelperStatus()
            if enabled || self.isSystemProxyEnabled {
                await refreshSystemProxyStatus()
            } else {
                self.resetSystemProxyObservedState()
            }
            if enabled { self.updateSystemProxyOpenFailureHint(for: error) }
        }
    }

    func copyProxyCommand() {
        self.copyLocalProxyCommand()
    }

    func copyLocalProxyCommand() {
        self.copyProxyCommand(host: "127.0.0.1")
    }

    func copyManagedEndpointProxyCommand() {
        self.copyProxyCommand(host: self.managedEndpointProxyCommandHost())
    }

    func localProxyCommandTargetDisplay() -> String {
        let ports = currentSystemProxyPortsFromState()
        return self.buildSystemProxyDisplayString(host: "127.0.0.1", ports: ports) ?? "127.0.0.1"
    }

    func localProxyCommandHostDisplay() -> String {
        "127.0.0.1"
    }

    func managedEndpointProxyCommandTargetDisplay() -> String {
        let ports = currentSystemProxyPortsFromState()
        let host = self.managedEndpointProxyCommandHost()
        return self.buildSystemProxyDisplayString(host: host, ports: ports) ?? host
    }

    func managedEndpointProxyCommandHostDisplay() -> String {
        self.managedEndpointProxyCommandHost()
    }

    private func copyProxyCommand(host: String) {
        let ports = currentSystemProxyPortsFromState()
        let httpPort = ports.httpPort ?? ports.socksPort ?? effectiveMixedPort()
        let socksPort = ports.socksPort ?? ports.httpPort ?? httpPort
        let trimmedHost = host.trimmingCharacters(in: .whitespacesAndNewlines)
        let formattedHost = (trimmedHost.contains(":") && !trimmedHost.hasPrefix("[")) ? "[\(trimmedHost)]" :
            trimmedHost
        let script = "export https_proxy=http://\(formattedHost):\(httpPort) "
            + "http_proxy=http://\(formattedHost):\(httpPort) "
            + "all_proxy=socks5://\(formattedHost):\(socksPort)"
        copyTextToPasteboard(script)
        appendLog(level: "info", message: tr("log.proxy_export.copied"))
        self.statusItemBanner = StatusItemBanner(
            symbolName: "doc.on.clipboard.fill",
            title: tr("ui.banner.copied.title"),
            primaryDetail: "\(host):\(httpPort)",
            secondaryDetail: nil)
    }

    func switchProxy(group: String, target: String) async {
        let previous = self.proxyGroups.first { $0.name == group }?.now
        let switched = await runNoResponseAction(tr("log.action_name.switch_proxy", group, target)) {
            try await self.clientOrThrow().requestNoResponse(.switchProxy(name: group, target: target))
        }
        guard switched else { return }
        let client = self.apiClient
        await self.refreshProxyGroups()
        if !self.showsDashboard, !Task.isCancelled, client === self.apiClient, previous != target {
            self.proxyStore.selectionRevision += 1
        }
    }

    func refreshGroupLatency(_ group: ProxyGroup) async {
        guard let client = try? self.clientOrThrow(),
              await self.measureGroupLatency(group, client: client) != .unavailable,
              client === self.apiClient else { return }
        await self.refreshProxyGroups()
    }

    enum LatencyResult {
        case unavailable, allTimedOut, reachable
    }

    private func measureGroupLatency(_ group: ProxyGroup, client: MihomoAPIService) async -> LatencyResult {
        guard client === self.apiClient, !groupLatencyLoading.contains(group.name) else { return .unavailable }
        var measured = LatencyResult.unavailable
        let testURL = group.testUrl?.trimmedNonEmpty ?? defaultHealthcheckURL
        let timeout = group.timeout.flatMap { $0 > 0 ? $0 : nil } ?? defaultHealthcheckTimeoutMilliseconds
        await runRefresh {
            self.groupLatencyLoading.insert(group.name)
            defer {
                if client === self.apiClient { self.groupLatencyLoading.remove(group.name) }
            }
            let start = Date()
            var delays: [String: Int] = [:]
            do {
                let response: GroupDelayMeasurement = try await client.request(
                    .groupDelay(name: group.name, url: testURL, timeout: timeout))
                delays = response.values
            } catch {
                guard ProxyDelayHistory.isTestFailure(error) else { throw error }
            }
            guard client === self.apiClient, !Task.isCancelled else { return }
            let results = group.measuredDelays(delays)
            self.applyMeasuredNodeDelays(results, startedAt: start)
            if !results.isEmpty {
                measured = results.values.contains { $0 > 0 } ? .reachable : .allTimedOut
            }
        }
        return measured
    }

    @discardableResult
    func refreshAllGroupLatencies(includeHiddenGroups: Bool = false) async -> LatencyResult {
        let modeScopedGroups = self.currentMode == .global
            ? self.proxyGroups
            : self.proxyGroups.filter { $0.name.caseInsensitiveCompare("GLOBAL") != .orderedSame }
        let groups = includeHiddenGroups
            ? modeScopedGroups
            : modeScopedGroups.filter { $0.hidden != true }
        guard !groups.isEmpty, let client = try? self.clientOrThrow() else { return .unavailable }
        let result = await withTaskGroup(of: LatencyResult.self) { taskGroup in
            for group in groups {
                taskGroup.addTask { [weak self] in
                    await self?.measureGroupLatency(group, client: client) ?? .unavailable
                }
            }
            var measured = LatencyResult.unavailable
            for await value in taskGroup where value != .unavailable && measured != .reachable {
                measured = value
            }
            return measured
        }
        guard result != .unavailable, client === self.apiClient, !Task.isCancelled else { return .unavailable }
        await self.refreshProxyGroups()
        if result == .allTimedOut, !self.showsDashboard, self.networkReachabilityStatus == .online,
           !self.shouldResumeCoreAfterNetworkRecovery, client === self.apiClient, !Task.isCancelled
        {
            self.shouldResumeCoreAfterNetworkRecovery = true
            self.scheduleAutoStartForNetworkRecoveryIfNeeded()
        }
        return result
    }

    func isProxyLatencyTesting(group: String, node: String) -> Bool {
        self.proxyLatencyTesting.contains(ProxyLatencyTestKey(group: group, node: node))
    }

    func refreshProxyLatency(group: String, node: String) async {
        let key = ProxyLatencyTestKey(group: group, node: node)
        guard !self.proxyLatencyTesting.contains(key) else { return }

        let proxyGroup = self.proxyGroups.first { $0.name == group }
        let testURL = proxyGroup?.testUrl?.trimmedNonEmpty ?? defaultHealthcheckURL
        let timeout = proxyGroup?.timeout.flatMap { $0 > 0 ? $0 : nil } ?? defaultHealthcheckTimeoutMilliseconds

        await runRefresh {
            let client = try self.clientOrThrow()
            self.proxyLatencyTesting.insert(key)
            defer {
                if client === self.apiClient { self.proxyLatencyTesting.remove(key) }
            }
            let start = Date()
            let value: Int
            do {
                let response: DelayMeasurement = try await client.request(
                    .proxyDelay(name: node, url: testURL, timeout: timeout))
                guard let delay = response.value, delay >= 0 else { throw APIError.invalidResponse }
                value = delay
            } catch {
                guard ProxyDelayHistory.isTestFailure(error) else { throw error }
                value = 0
            }
            guard client === self.apiClient, !Task.isCancelled else { return }
            self.applyMeasuredNodeDelays([node: value], startedAt: start)
        }
    }

    private func applyMeasuredNodeDelays(_ delays: [String: Int], startedAt: Date) {
        guard !delays.isEmpty else { return }

        let now = Date()
        var samples = self.proxyDelaySamples
        for (name, delay) in delays {
            var series = samples[name] ?? []
            if let newer = series.last?.startedAt, newer > startedAt { continue }
            series.append(ProxyDelaySample(delay: delay, time: now, startedAt: startedAt))
            if series.count > ProxyDelayHistory.limit {
                series = Array(series.suffix(ProxyDelayHistory.limit))
            }
            samples[name] = series
        }
        self.proxyDelaySamples = samples
    }

    func delayText(_ value: Int?) -> String {
        guard let value else { return tr("ui.common.unknown") }
        if value == 0 {
            return tr("ui.common.timeout")
        }
        return tr("ui.common.latency_ms", value)
    }

    func delayValue(group: String, node: String, fallbackToGroupHistory: Bool = false) -> Int? {
        self.delaySamples(group: group, node: node, fallbackToGroupHistory: fallbackToGroupHistory).last
    }

    func delaySamples(group: String, node: String, fallbackToGroupHistory: Bool = false) -> [Int] {
        for name in self.proxySelectionChain(startingAt: node).reversed() {
            if let samples = self.proxyDelaySamples[name], !samples.isEmpty {
                return samples.map(\.delay)
            }
        }
        if fallbackToGroupHistory {
            for name in self.proxySelectionChain(startingAt: group).reversed() {
                if let samples = self.proxyDelaySamples[name], !samples.isEmpty {
                    return samples.map(\.delay)
                }
            }
        }
        return []
    }

    private func proxySelectionChain(startingAt start: String) -> [String] {
        var chain: [String] = []
        var current = start
        var seen = Set<String>()
        while seen.insert(current).inserted {
            chain.append(current)
            guard let nested = self.proxyGroups.first(where: { $0.name == current }),
                  !nested.all.isEmpty,
                  let next = nested.now?.trimmedNonEmpty
            else {
                break
            }
            current = next
        }
        return chain
    }

    func controllerHost() -> String {
        guard let host = controllerHost(from: controller), !host.isEmpty else {
            return "127.0.0.1"
        }
        return host
    }

    private func managedEndpointProxyCommandHost() -> String {
        guard !self.isRemoteTarget else {
            return self.controllerHost()
        }

        let configuredHost = self.controllerHost(from: self.localExternalControllerDisplay) ?? self.controllerHost()
        guard self.settingsAllowLan, self.shouldUseCurrentDeviceIPv4ForProxyCommand(host: configuredHost) else {
            return configuredHost
        }

        return DeviceIPv4AddressResolver.currentAddress() ?? self.controllerHost()
    }

    private func shouldUseCurrentDeviceIPv4ForProxyCommand(host: String) -> Bool {
        switch host.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "", "localhost", "127.0.0.1", "::1", "0.0.0.0", "::", "0:0:0:0:0:0:0:0":
            true
        default:
            false
        }
    }

    func buildSystemProxyDisplayString(host: String, ports: SystemProxyPorts) -> String? {
        guard let port = ports.primaryPort, port > 0 else { return nil }
        let trimmedHost = host.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmedHost.contains(":"), !trimmedHost.hasPrefix("[") {
            return "[\(trimmedHost)]:\(port)"
        }
        return "\(trimmedHost):\(port)"
    }

    func makeControllerUIURL(
        _ controller: String,
        secret: String? = nil,
        hasConfiguredExternalUI: Bool? = nil,
        externalUIName: String? = nil) -> String
    {
        let resolvedSecret = secret ?? self.controllerSecret
        let resolvedHasConfiguredExternalUI = hasConfiguredExternalUI ?? self.hasConfiguredExternalUI
        let resolvedExternalUIName = externalUIName ?? self.configuredExternalUIName

        if resolvedHasConfiguredExternalUI {
            return self.configuredControllerUIURL(controller, externalUIName: resolvedExternalUIName)
        }
        return self.metaCubeXDSetupURL(controller, secret: resolvedSecret)
    }

    func openControllerWebUI() {
        guard self.webUITask == nil else { return }
        self.webUITask = Task {
            defer { if !Task.isCancelled { self.webUITask = nil } }
            guard let url = await self.resolvedControllerWebUI(), !Task.isCancelled else { return }
            NSWorkspace.shared.open(url)
        }
    }

    func resolvedControllerWebUI() async -> URL? {
        guard !self.needsRemoteMachine, !self.controllerUIURL.isEmpty else { return nil }
        let target = self.remoteMachineStore.activeTarget
        guard !target.isLocal, self.configuredExternalUIName == nil,
              let root = URL(string: self.configuredControllerUIURL(self.controller, externalUIName: nil))
        else { return URL(string: self.controllerUIURL) }

        // Some controllers omit external-ui-name from /configs, even when serving a dashboard.
        let discovered = await RemoteWebUIProbe.find(root: root, session: self.apiSession)
        guard !Task.isCancelled, target == self.remoteMachineStore.activeTarget else { return nil }
        if self.configuredExternalUIName == nil, let discovered { return discovered }
        return URL(string: self.controllerUIURL)
    }

    private func configuredControllerUIURL(_ controller: String, externalUIName: String?) -> String {
        guard var components = URLComponents(string: self.normalizedControllerAddress(controller)) else {
            return "\(self.normalizedControllerAddress(controller))/ui"
        }

        let path = externalUIName.map { "/ui/\($0)/" } ?? "/ui/"
        components.path = path
        components.query = nil
        components.fragment = nil
        return components.string ?? "\(self.normalizedControllerAddress(controller))\(path)"
    }

    private func metaCubeXDSetupURL(_ controller: String, secret: String?) -> String {
        let controllerComponents = URLComponents(string: self.normalizedControllerAddress(controller))
        let usesHTTPS = controllerComponents?.scheme?.lowercased() == "https"
        let host = controllerComponents?.host?.trimmedNonEmpty ?? "127.0.0.1"
        let port = controllerComponents?.port ?? (usesHTTPS ? 443 : 80)

        var fragmentComponents = URLComponents()
        fragmentComponents.path = "/setup"
        fragmentComponents.queryItems = [
            URLQueryItem(name: "http", value: usesHTTPS ? "false" : "true"),
            URLQueryItem(name: "hostname", value: host),
            URLQueryItem(name: "port", value: String(port)),
            URLQueryItem(name: "secret", value: secret?.trimmed ?? ""),
        ]

        var components = URLComponents(string: "https://metacubex.github.io/metacubexd/")!
        components.fragment = fragmentComponents.string
        return components.string ?? "https://metacubex.github.io/metacubexd/#/setup"
    }
}

extension AppViewModel {
    func resolvedConnectionHost(for connection: ConnectionSummary) -> String? {
        let host = connection.metadata?.host?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if !host.isEmpty {
            return host
        }

        let destinationIP = connection.metadata?.destinationIP?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if !destinationIP.isEmpty {
            return destinationIP
        }
        return nil
    }

    func copyConnectionHost(_ host: String) {
        self.copyAndLog(host, message: tr("log.connection.copy_host", host))
    }

    func copyConnectionID(_ id: String) {
        self.copyAndLog(id, message: tr("log.connection.copy_id", id))
    }

    func copyLogMessage(_ log: AppErrorLogEntry) {
        self.copyAndLog(log.message, message: tr("log.logs.copied_message"))
    }

    func copyLogEntry(_ log: AppErrorLogEntry) {
        self.copyAndLog(self.formattedLogEntry(log), message: tr("log.logs.copied_entry"))
    }

    func copyTextToPasteboard(_ text: String) {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(text, forType: .string)
    }

    func formattedLogEntry(_ log: AppErrorLogEntry) -> String {
        let source = log.source.rawValue.uppercased()
        return "[\(ValueFormatter.dateTime(log.timestamp))] [\(source)] [\(log.level.uppercased())] \(log.message)"
    }

    private func copyAndLog(_ text: String, message: String) {
        self.copyTextToPasteboard(text)
        appendLog(level: "info", message: message)
    }
}

extension AppViewModel {
    func closeAllConnections() async {
        await self.runConnectionMutation(
            actionName: tr("log.action_name.close_all_connections"),
            operation: {
                try await self.clientOrThrow().requestNoResponse(.closeAllConnections)
            })
    }

    func closeConnection(id: String) async {
        await self.runConnectionMutation(
            actionName: tr("log.action_name.close_connection", id),
            operation: {
                try await self.clientOrThrow().requestNoResponse(.closeConnection(id: id))
            })
    }

    func copyAllLogs() {
        self.flushPendingMihomoLogsIfNeeded()
        let content = errorLogs
            .map(self.formattedLogEntry)
            .joined(separator: "\n")

        self.copyTextToPasteboard(content)
        appendLog(level: "info", message: tr("log.logs.copied_all", errorLogs.count))
    }

    private func runConnectionMutation(actionName: String, operation: @escaping () async throws -> Void) async {
        if await runNoResponseAction(actionName, operation: operation) {
            await self.refreshConnections()
        }
    }
}
