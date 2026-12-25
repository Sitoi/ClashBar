import Foundation

@MainActor
extension AppViewModel {
    func upgradeCore() async {
        guard self.canUseController, !self.isCoreActionProcessing, !self.isCoreSettingSyncing,
              !self.isTunSyncing, !self.modeSwitchInFlight else { return }

        self.coreUpgradeFeedbackClearTask?.cancel()
        self.coreUpgradeFeedbackClearTask = nil
        self.coreUpgradeState = .running
        self.settingsUpdateGeneration += 1
        self.settingsErrorMessage = nil

        let settings = self.currentEditableSettingsSnapshot()
        let target = self.remoteMachineStore.activeTarget
        let previousVersion = self.version
        do {
            let response: CoreUpgradeResponse = try await self.clientOrThrow().request(.upgradeCore)
            let state = self.coreUpgradeState(from: response)
            if case .succeeded = state {
                do {
                    try await self.restoreAfterCoreUpgrade(settings, target: target, previousVersion: previousVersion)
                } catch {
                    let message = self.tr("app.settings.error.upgrade_restore", error.localizedDescription)
                    self.settingsErrorMessage = message
                    self.statusItemBanner = StatusItemBanner(
                        symbolName: "exclamationmark.triangle.fill",
                        title: self.tr("log.core_upgrade.restore_failed"),
                        primaryDetail: error.localizedDescription,
                        secondaryDetail: nil)
                    self.applyCoreUpgradeState(.failed(message: message))
                    return
                }
            }
            self.applyCoreUpgradeState(state)
        } catch {
            self.applyCoreUpgradeState(self.coreUpgradeState(from: error))
        }
    }

    func upgradeGeo() async {
        guard !self.isGeoUpdateInFlight else { return }

        self.geoUpdateFeedbackClearTask?.cancel()
        self.geoUpdateFeedbackClearTask = nil
        self.geoUpdateState = .updating

        do {
            try await self.clientOrThrow().requestNoResponse(.upgradeGeo)
            self.applyGeoUpdateState(.succeeded)
        } catch {
            self.applyGeoUpdateState(.failed(message: self.geoUpdateFailureMessage(from: error)))
        }
    }

    func flushFakeIPCache() async {
        await runNoResponseAction(tr("log.action_name.flush_fakeip_cache")) {
            try await self.clientOrThrow().requestNoResponse(.flushFakeIPCache)
        }
    }

    func flushDNSCache() async {
        await runNoResponseAction(tr("log.action_name.flush_dns_cache")) {
            try await self.clientOrThrow().requestNoResponse(.flushDNSCache)
        }
    }

    var isCoreUpgradeInFlight: Bool {
        if case .running = self.coreUpgradeState {
            return true
        }
        return false
    }

    var isGeoUpdateInFlight: Bool {
        if case .updating = self.geoUpdateState {
            return true
        }
        return false
    }

    private func applyCoreUpgradeState(_ state: CoreUpgradeState) {
        self.coreUpgradeState = state

        switch state {
        case .idle, .running:
            return
        case .succeeded:
            self.appendLog(level: "info", message: tr("log.core_upgrade.updated"))
        case let .alreadyLatest(version):
            if let version, !version.isEmpty {
                self.version = AppSemanticVersion.normalizedDisplayVersion(from: version)
                self.appendLog(level: "info", message: tr("log.core_upgrade.latest_version", self.version))
            } else {
                self.appendLog(level: "info", message: tr("log.core_upgrade.latest"))
            }
        case let .failed(message):
            self.appendLog(level: "error", message: tr("log.core_upgrade.failed", message))
        }

        self.scheduleCoreUpgradeFeedbackAutoClear()
    }

    private func applyGeoUpdateState(_ state: GeoUpdateState) {
        self.geoUpdateState = state

        switch state {
        case .idle, .updating:
            return
        case .succeeded:
            self.appendLog(level: "info", message: tr("log.geo_update.updated"))
        case let .failed(message):
            self.appendLog(level: "error", message: tr("log.geo_update.failed", message))
        }

        self.scheduleGeoUpdateFeedbackAutoClear()
    }

    private func scheduleCoreUpgradeFeedbackAutoClear() {
        self.coreUpgradeFeedbackClearTask?.cancel()
        self.coreUpgradeFeedbackClearTask = Task { [weak self] in
            do {
                try await Task.sleep(nanoseconds: 4_000_000_000)
            } catch {
                return
            }

            guard let self, !self.isCoreUpgradeInFlight else { return }
            self.coreUpgradeState = .idle
        }
    }

    private func scheduleGeoUpdateFeedbackAutoClear() {
        self.geoUpdateFeedbackClearTask?.cancel()
        self.geoUpdateFeedbackClearTask = Task { [weak self] in
            do {
                try await Task.sleep(nanoseconds: 4_000_000_000)
            } catch {
                return
            }

            guard let self, !self.isGeoUpdateInFlight else { return }
            self.geoUpdateState = .idle
        }
    }

    private func restoreAfterCoreUpgrade(
        _ settings: EditableSettingsSnapshot,
        target: MachineTarget,
        previousVersion: String) async throws
    {
        // The old controller may still answer briefly after accepting the upgrade.
        let deadline = ContinuousClock.now + .seconds(30)
        while ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(750))
            guard target == self.remoteMachineStore.activeTarget, self.isRuntimeRunning else {
                throw APIError.invalidResponse
            }
            do {
                let info: VersionInfo = try await self.clientOrThrow().request(.version)
                guard target == self.remoteMachineStore.activeTarget else { throw CancellationError() }
                if info.version == previousVersion { continue }
                self.version = info.version
                try await self.restoreCoreSettingsAfterUpdate(settings, target: target)
                return
            } catch let error as URLError where error.code != .cancelled {
                continue
            } catch APIError.statusCode(502...504, _) {
                continue
            }
        }
        throw URLError(.timedOut)
    }

    private func coreUpgradeState(from response: CoreUpgradeResponse) -> CoreUpgradeState {
        if let status = response.status?.trimmedNonEmpty,
           status.caseInsensitiveCompare("ok") == .orderedSame
        {
            return .succeeded
        }

        if let message = response.message?.trimmedNonEmpty {
            return self.coreUpgradeState(fromMessage: message)
        }

        return .failed(message: tr("ui.common.unknown"))
    }

    private func coreUpgradeState(from error: Error) -> CoreUpgradeState {
        if let apiError = error as? APIError,
           case let .statusCode(_, responseBody) = apiError
        {
            if let data = responseBody.data(using: .utf8),
               let response = try? JSONDecoder().decode(CoreUpgradeResponse.self, from: data)
            {
                let state = self.coreUpgradeState(from: response)
                if case let .failed(message) = state, message == tr("ui.common.unknown") {
                    return self.coreUpgradeState(fromMessage: responseBody)
                }
                return state
            }

            return self.coreUpgradeState(fromMessage: responseBody)
        }

        return self.coreUpgradeState(fromMessage: error.localizedDescription)
    }

    private func geoUpdateFailureMessage(from error: Error) -> String {
        let raw: String = if let apiError = error as? APIError,
                             case let .statusCode(_, responseBody) = apiError
        {
            responseBody
        } else {
            error.localizedDescription
        }

        let trimmed = raw.trimmed
        return trimmed.isEmpty ? tr("ui.common.unknown") : trimmed
    }

    private func coreUpgradeState(fromMessage message: String) -> CoreUpgradeState {
        let trimmedMessage = message.trimmed
        guard !trimmedMessage.isEmpty else {
            return .failed(message: tr("ui.common.unknown"))
        }

        if self.isAlreadyLatestCoreUpgradeMessage(trimmedMessage) {
            return .alreadyLatest(version: self.latestVersion(in: trimmedMessage))
        }

        return .failed(message: trimmedMessage)
    }

    private func isAlreadyLatestCoreUpgradeMessage(_ message: String) -> Bool {
        message.range(
            of: "already using latest version",
            options: [.caseInsensitive, .diacriticInsensitive]) != nil
    }

    private func latestVersion(in message: String) -> String? {
        let pattern = #"v?\d+(?:\.\d+)+"#
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return nil }
        let range = NSRange(message.startIndex..<message.endIndex, in: message)
        guard let match = regex.matches(in: message, range: range).last,
              let swiftRange = Range(match.range, in: message)
        else {
            return nil
        }

        let raw = String(message[swiftRange])
        return AppSemanticVersion.normalizedDisplayVersion(from: raw)
    }
}

extension AppViewModel {
    var currentAppVersionText: String {
        let short = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String
        let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String
        if let short, !short.isEmpty {
            return short
        }
        if let build, !build.isEmpty {
            return build
        }
        return "0.0.1"
    }

    var availableAppUpdate: AppReleaseInfo? {
        guard let latestAppReleaseInfo, !latestAppReleaseInfo.isDraft, !latestAppReleaseInfo.isPrerelease,
              AppSemanticVersion.isNewerRelease(
                  tagName: latestAppReleaseInfo.tagName,
                  than: self.currentAppVersionText)
        else {
            return nil
        }
        return latestAppReleaseInfo
    }

    var appReleaseIndexURL: URL? {
        URL(string: "https://github.com/Sitoi/ClashBar/releases")
    }

    func refreshLatestAppRelease() async {
        guard !self.isLatestAppReleaseCheckInFlight else { return }

        self.isLatestAppReleaseCheckInFlight = true
        defer {
            self.isLatestAppReleaseCheckInFlight = false
        }

        do {
            let release = try await AppReleaseService.fetchLatestRelease(currentVersion: self.currentAppVersionText)
            guard !Task.isCancelled, self.latestAppReleaseInfo != release else { return }
            self.latestAppReleaseInfo = release
        } catch {
            guard !Task.isCancelled else { return }
        }
    }
}
