import Foundation

@MainActor
extension AppViewModel {
    func enforceNetworkManagedCorePolicyIfNeeded() {
        if self.networkReachabilityStatus == .offline {
            self.scheduleAutoStopForNetworkLossIfNeeded()
        }
    }

    func updateNetworkReachabilityMonitoringState() {
        self.startNetworkReachabilityMonitoringIfNeeded()
        self.enforceNetworkManagedCorePolicyIfNeeded()
    }

    private func startNetworkReachabilityMonitoringIfNeeded() {
        guard !self.isNetworkReachabilityMonitoring else { return }
        self.isNetworkReachabilityMonitoring = true

        self.networkReachabilityMonitor.start { [weak self] status in
            Task { @MainActor in
                self?.handleNetworkReachabilityStatus(status)
            }
        }
    }

    func stopNetworkReachabilityMonitoring() {
        self.networkAutoStopTask?.cancel()
        self.networkAutoStopTask = nil
        self.networkAutoStartTask?.cancel()
        self.networkAutoStartTask = nil

        if self.isNetworkReachabilityMonitoring {
            self.networkReachabilityMonitor.stop()
            self.isNetworkReachabilityMonitoring = false
        }

        self.networkReachabilityStatus = .unknown
        self.shouldResumeCoreAfterNetworkRecovery = false
    }

    private func handleNetworkReachabilityStatus(_ status: NetworkReachabilityStatus) {
        guard self.isNetworkReachabilityMonitoring else { return }
        let previous = self.networkReachabilityStatus
        self.networkReachabilityStatus = status

        guard previous != status else { return }

        switch status {
        case .unknown:
            break
        case .offline:
            self.scheduleAutoStopForNetworkLossIfNeeded()
        case .online:
            self.scheduleAutoStartForNetworkRecoveryIfNeeded()
        }
    }

    private func scheduleAutoStopForNetworkLossIfNeeded() {
        guard !self.isRemoteTarget else { return }
        self.networkAutoStartTask?.cancel()
        self.networkAutoStartTask = nil

        self.networkAutoStopTask?.cancel()
        self.networkAutoStopTask = Task { [weak self] in
            guard let self else { return }
            var didLog = false

            self.cancelPolling()
            self.cancelProviderRefresh(reason: "stop requested")
            self.startupLatencyTask?.cancel()

            for _ in 0..<120 {
                if Task.isCancelled {
                    return
                }
                guard self.networkReachabilityStatus == .offline, self.isRuntimeRunning else { return }

                self.shouldResumeCoreAfterNetworkRecovery = true
                if self.isCoreActionProcessing {
                    do {
                        try await Task.sleep(nanoseconds: 250_000_000)
                    } catch {
                        return
                    }
                    continue
                }

                if !didLog {
                    didLog = true
                    self.appendLog(
                        level: "warning", message: self.tr("log.network.offline_auto_stop"))
                }
                await self.stopCore(trigger: .networkLoss)

                do {
                    try await Task.sleep(nanoseconds: 250_000_000)
                } catch {
                    return
                }
            }
        }
    }

    func scheduleAutoStartForNetworkRecoveryIfNeeded() {
        guard !self.showsDashboard else { return }
        self.networkAutoStopTask?.cancel()
        self.networkAutoStopTask = nil

        self.networkAutoStartTask?.cancel()
        self.networkAutoStartTask = Task { [weak self] in
            guard let self else { return }
            var retrySeconds = 1
            var startAttempts = 0
            var failedBatches = 0
            while self.canResumeAfterNetworkLoss {
                guard await self.waitForInternetBeforeRecovery() else { return }

                if !self.isRuntimeRunning {
                    self.appendLog(level: "info", message: self.tr("log.network.online_auto_start"))
                    await self.startCore(trigger: .networkRecovery)
                    guard self.canResumeAfterNetworkLoss else { return }
                }

                if self.isRuntimeRunning {
                    guard let client = try? self.clientOrThrow() else { return }
                    let connected = await self.verifyCoreConnectivity(client)
                    guard self.canResumeAfterNetworkLoss else { return }
                    guard client === self.apiClient, !self.isCoreActionProcessing else { continue }
                    if !connected {
                        failedBatches = 0
                        if retrySeconds == 1 {
                            self.appendLog(level: "warning", message: self.tr("log.network.waiting_for_core"))
                        }
                        try? await Task.sleep(for: .seconds(retrySeconds))
                        retrySeconds = min(30, retrySeconds * 2)
                        continue
                    }

                    let refreshProviders = failedBatches == 0 || self.providerRefreshStatus.phase == .failed
                    guard let latency = await self.refreshRecoveredCore(client, refreshProviders: refreshProviders)
                    else { continue }
                    if latency == .allTimedOut || self.providerRefreshStatus.phase == .failed {
                        failedBatches += 1
                        if failedBatches < 3 {
                            try? await Task.sleep(for: .seconds(1 << failedBatches))
                            continue
                        }
                        // A broken subscription must not cause endless restarts on a healthy link.
                        guard await self.verifyCoreConnectivity(client) else {
                            failedBatches = 0
                            continue
                        }
                        guard self.canResumeAfterNetworkLoss, client === self.apiClient else { return }
                        self.appendLog(level: "warning", message: self.tr("log.network.partial_recovery"))
                    }
                    guard self.canResumeAfterNetworkLoss, client === self.apiClient else { return }
                    self.shouldResumeCoreAfterNetworkRecovery = false
                    return
                }

                // Bound actual launch failures independently of time spent waiting for a route.
                startAttempts += 1
                guard startAttempts < 5 else {
                    self.shouldResumeCoreAfterNetworkRecovery = false
                    return
                }
                try? await Task.sleep(for: .seconds(1 << startAttempts))
            }
        }
    }

    private func waitForInternetBeforeRecovery() async -> Bool {
        var seconds = 1
        while self.canResumeAfterNetworkLoss {
            if await NetworkRecoveryProbe.canReachInternet(using: self.apiSession) {
                while self.canResumeAfterNetworkLoss, self.isCoreActionProcessing {
                    try? await Task.sleep(for: .milliseconds(250))
                }
                return self.canResumeAfterNetworkLoss
            }
            guard self.canResumeAfterNetworkLoss else { return false }
            if seconds == 1 {
                self.appendLog(level: "warning", message: self.tr("log.network.waiting_for_internet"))
            }
            try? await Task.sleep(for: .seconds(seconds))
            seconds = min(30, seconds * 2)
        }
        return false
    }

    private func refreshRecoveredCore(_ client: MihomoAPIService, refreshProviders: Bool) async -> LatencyResult? {
        if refreshProviders {
            self.startPolling()
            await self.restoreCoreFeaturesAfterStartupIfNeeded()
            guard self.canResumeAfterNetworkLoss, client === self.apiClient else { return nil }
            self.enqueueProviderRefresh(trigger: .start)
            await self.providerRefreshTask?.value
            guard self.canResumeAfterNetworkLoss, client === self.apiClient else { return nil }
            await self.refreshProxyGroups()
        }
        guard self.canResumeAfterNetworkLoss, client === self.apiClient else { return nil }
        let result = await self.refreshAllGroupLatencies()
        guard self.canResumeAfterNetworkLoss, client === self.apiClient else { return nil }
        return result
    }

    private func verifyCoreConnectivity(_ client: MihomoAPIService) async -> Bool {
        for endpoint in NetworkRecoveryProbe.endpoints {
            guard self.canResumeAfterNetworkLoss, client === self.apiClient, self.canUseController else { return false }
            do {
                let delay: DelayMeasurement = try await client.request(
                    .proxyDelay(name: "DIRECT", url: endpoint, timeout: 3000))
                if let value = delay.value, value > 0 { return true }
            } catch APIError.statusCode(404, _) {
                // Older controllers without the delay endpoint still need a fresh post-start check.
                return await NetworkRecoveryProbe.canReachInternet(using: self.apiSession)
            } catch {
                continue
            }
        }
        return false
    }

    private var canResumeAfterNetworkLoss: Bool {
        !Task.isCancelled && !self.showsDashboard && self.networkReachabilityStatus == .online
            && self.shouldResumeCoreAfterNetworkRecovery
    }
}
