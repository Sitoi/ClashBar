import AppKit

enum RemoteCoreAction: CaseIterable {
    case reload
    case restart

    var titleKey: String { self == .restart ? "ui.remote.restart" : "ui.remote.reload" }
    var symbol: String { self == .restart ? "arrow.clockwise" : "doc.badge.arrow.up" }

    var processingState: CoreActionState { self == .restart ? .restarting : .reloading }

    var endpoint: Endpoint {
        switch self {
        case .reload:
            // An empty path asks Mihomo to read its own configuration on the remote host.
            .putConfigs(force: true, path: "", payload: nil)
        case .restart:
            .restartCore
        }
    }
}

@MainActor
extension AppViewModel {
    var isPerformingRemoteCoreAction: Bool {
        self.isRemoteTarget && (self.coreActionState == .reloading || self.coreActionState == .restarting)
    }

    var canPerformRemoteCoreAction: Bool {
        self.isRemoteTarget && self.isRuntimeRunning && self.canSwitchMachine
            && self.remotePortEdits.isEmpty
    }

    func requestRemoteCoreAction(_ action: RemoteCoreAction) {
        guard self.canPerformRemoteCoreAction,
              case let .remote(machine) = self.remoteMachineStore.activeTarget else { return }
        if action == .restart {
            let choice = self.runModalAlert(
                style: .warning,
                message: self.tr("ui.remote.confirm_restart", machine.name),
                informative: self.tr("ui.remote.restart_warning"),
                buttons: [self.tr("ui.action.cancel"), self.tr(action.titleKey)])
            guard choice == .alertSecondButtonReturn else { return }
        }

        Task { [weak self] in
            guard let self, self.remoteMachineStore.activeTarget == .remote(machine) else { return }
            do {
                try await self.performRemoteCoreAction(action)
                self.statusItemBanner = StatusItemBanner(
                    symbolName: action.symbol,
                    title: self.tr(action == .restart ? "ui.remote.reconnected" : "ui.remote.reloaded"),
                    primaryDetail: machine.name,
                    secondaryDetail: nil)
            } catch is CancellationError {
                return
            } catch {
                guard self.remoteMachineStore.activeTarget == .remote(machine) else { return }
                let detail = switch error {
                case APIError.statusCode(401, _): self.tr("ui.dashboard.auth_failed")
                case APIError.statusCode(403, _): self.tr("ui.dashboard.forbidden")
                case APIError.invalidResponse, is DecodingError: self.tr("ui.dashboard.invalid_response")
                case APIError.statusCode(404, _), APIError.statusCode(405, _): self.tr("ui.remote.unsupported")
                case let error as URLError where error.code == .timedOut:
                    self.tr("ui.remote.timeout")
                default: error.localizedDescription
                }
                self.runModalAlert(
                    style: .warning,
                    message: self.tr("ui.remote.failed", self.tr(action.titleKey)),
                    informative: detail,
                    buttons: [self.tr("ui.action.ok")])
            }
        }
    }

    func performRemoteCoreAction(_ action: RemoteCoreAction) async throws {
        guard self.canPerformRemoteCoreAction else { throw CancellationError() }
        let client = try self.clientOrThrow()
        self.coreActionState = action.processingState
        self.startupRefreshTask?.cancel()
        self.activatedTabRefreshGeneration += 1
        self.cancelPolling()
        defer {
            self.coreActionState = .idle
            if client === self.apiClient, self.isRemoteTarget { self.startPolling() }
        }

        let name = self.tr(action.titleKey)
        do {
            // Only retry reads. Replaying the mutation could restart the same server twice.
            try await client.requestNoResponse(action.endpoint)
            if action == .restart {
                self.statusText = "Starting"
                self.resetTrafficPresentation()
                self.connectionsStore.connections = []
                self.connectionsStore.connectionsCount = 0
                self.memory = MemorySnapshot(inuse: 0)
                try await self.waitForRemoteCore(client)
            } else {
                guard client === self.apiClient else { throw CancellationError() }
                _ = try await self.fetchRuntimeConfigSnapshot()
            }
            guard client === self.apiClient else { throw CancellationError() }
            self.statusText = "Running"
            self.apiStatus = .healthy
            self.dashboardError = nil
            await self.refreshProxyGroups()
            guard client === self.apiClient else { throw CancellationError() }
            await self.refreshProvidersAndRules()
            guard client === self.apiClient else { throw CancellationError() }
            self.appendLog(level: "info", message: self.tr("log.action.success", name))
        } catch {
            guard client === self.apiClient, !Task.isCancelled else { throw CancellationError() }
            if self.statusText == "Starting" {
                self.statusText = "Failed"
                self.apiStatus = .degraded
                self.dashboardError = self.tr("ui.dashboard.unavailable")
            }
            self.appendLog(level: "error", message: self.tr("log.action.failed", name, error.localizedDescription))
            throw error
        }
    }

    private func waitForRemoteCore(_ client: MihomoAPIService) async throws {
        let deadline = ContinuousClock.now + .seconds(25)
        while ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(750))
            guard client === self.apiClient else { throw CancellationError() }
            do {
                let version: VersionInfo = try await client.request(.version)
                guard client === self.apiClient else { throw CancellationError() }
                _ = try await self.fetchRuntimeConfigSnapshot()
                self.version = version.version
                return
            } catch APIError.statusCode(500...599, _) {
                continue
            } catch let error as URLError where error.code != .cancelled {
                continue
            }
        }
        throw URLError(.timedOut)
    }
}
