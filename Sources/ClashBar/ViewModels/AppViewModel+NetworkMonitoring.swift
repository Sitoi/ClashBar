import AppKit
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
        self.startSystemWakeObserverIfNeeded()
    }

    func reactivateNetworkReachabilityMonitoringIfStale() {
        guard self.isNetworkReachabilityMonitoring else {
            self.updateNetworkReachabilityMonitoringState()
            return
        }
        self.networkReachabilityMonitor.restartIfNeeded()
    }

    private func startSystemWakeObserverIfNeeded() {
        guard self.systemWakeObserver == nil else { return }
        self.systemWakeObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didWakeNotification,
            object: nil,
            queue: .main)
        { [weak self] _ in
            MainActor.assumeIsolated {
                self?.handleSystemDidWake()
            }
        }
    }

    private func handleSystemDidWake() {
        self.networkReachabilityMonitor.restartIfNeeded()
        self.enforceNetworkManagedCorePolicyIfNeeded()
        self.updateDataAcquisitionPolicy()
        self.flushPendingTrafficSnapshotIfNeeded(immediately: true)
    }

    func stopNetworkReachabilityMonitoring() {
        self.networkAutoStopTask?.cancel()
        self.networkAutoStopTask = nil
        self.networkAutoStartTask?.cancel()
        self.networkAutoStartTask = nil

        if let observer = self.systemWakeObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(observer)
            self.systemWakeObserver = nil
        }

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

    private func scheduleAutoStartForNetworkRecoveryIfNeeded() {
        guard !self.isRemoteTarget else { return }
        self.networkAutoStopTask?.cancel()
        self.networkAutoStopTask = nil

        self.networkAutoStartTask?.cancel()
        self.networkAutoStartTask = Task { [weak self] in
            guard let self else { return }
            var retrySeconds = 1
            var startAttempts = 0
            while self.canResumeAfterNetworkLoss {
                if self.isCoreActionProcessing {
                    try? await Task.sleep(for: .milliseconds(250))
                    continue
                }

                // Check before bootstrap so provider updates, TUN and latency tests wait for Internet access.
                let reachable = await NetworkRecoveryProbe.canReachInternet()
                guard self.canResumeAfterNetworkLoss else { return }
                if !reachable {
                    if retrySeconds == 1 {
                        self.appendLog(level: "warning", message: self.tr("log.network.waiting_for_internet"))
                    }
                    try? await Task.sleep(for: .seconds(retrySeconds))
                    retrySeconds = min(30, retrySeconds * 2)
                    continue
                }
                guard !self.isCoreActionProcessing else { continue }

                if self.isRuntimeRunning {
                    self.startPolling()
                    await self.restoreCoreFeaturesAfterStartupIfNeeded()
                    guard self.canResumeAfterNetworkLoss else { return }
                    self.enqueueProviderRefresh(trigger: .start)
                } else {
                    self.appendLog(level: "info", message: self.tr("log.network.online_auto_start"))
                    await self.startCore(trigger: .networkRecovery)
                    guard self.canResumeAfterNetworkLoss else { return }
                }

                if self.isRuntimeRunning {
                    self.shouldResumeCoreAfterNetworkRecovery = false
                    return
                }

                // Bound actual launch failures independently of time spent waiting for a route.
                startAttempts += 1
                guard startAttempts < 5 else { return }
                try? await Task.sleep(for: .seconds(1 << startAttempts))
            }
        }
    }

    private var canResumeAfterNetworkLoss: Bool {
        !Task.isCancelled && !self.isRemoteTarget && self.networkReachabilityStatus == .online
            && self.shouldResumeCoreAfterNetworkRecovery
    }
}
