import Foundation

@MainActor
extension AppViewModel {
    enum EditableCoreSetting: String, CaseIterable, Identifiable {
        case allowLan = "allow-lan"
        case ipv6
        case tcpConcurrent = "tcp-concurrent"
        case logLevel = "log-level"

        var id: String {
            self.rawValue
        }

        var configKey: String {
            self.rawValue
        }
    }

    private func boolStateKeyPath(for setting: EditableCoreSetting) -> ReferenceWritableKeyPath<AppViewModel, Bool>? {
        switch setting {
        case .allowLan:
            \.settingsAllowLan
        case .ipv6:
            \.settingsIPv6
        case .tcpConcurrent:
            \.settingsTCPConcurrent
        case .logLevel:
            nil
        }
    }

    private func stringStateKeyPath(for setting: EditableCoreSetting)
    -> ReferenceWritableKeyPath<AppViewModel, String>? {
        switch setting {
        case .logLevel:
            \.settingsLogLevel
        case .allowLan, .ipv6, .tcpConcurrent:
            nil
        }
    }

    func boolValue(for setting: EditableCoreSetting) -> Bool {
        if let config = self.remoteConfig {
            switch setting {
            case .allowLan: return config.allowLan ?? false
            case .ipv6: return config.ipv6 ?? false
            case .tcpConcurrent: return config.tcpConcurrent ?? false
            case .logLevel: break
            }
        }
        guard let keyPath = self.boolStateKeyPath(for: setting) else {
            assertionFailure("Setting \(setting.configKey) does not store a Bool")
            return false
        }
        return self[keyPath: keyPath]
    }

    func stringValue(for setting: EditableCoreSetting) -> String {
        if self.isRemoteTarget { return self.remoteConfig?.logLevel ?? ConfigLogLevel.info.rawValue }
        guard let keyPath = self.stringStateKeyPath(for: setting) else {
            assertionFailure("Setting \(setting.configKey) does not store a String")
            return ""
        }
        return self[keyPath: keyPath]
    }

    func applyEditableCoreSetting(_ setting: EditableCoreSetting, to value: Bool) async {
        guard let keyPath = self.boolStateKeyPath(for: setting) else {
            assertionFailure("Setting \(setting.configKey) does not accept Bool updates")
            return
        }
        await self.applyBooleanSetting(keyPath, configKey: setting.configKey, value: value)
    }

    func applyEditableCoreSetting(_ setting: EditableCoreSetting, to value: String) async {
        guard self.stringStateKeyPath(for: setting) != nil else {
            assertionFailure("Setting \(setting.configKey) does not accept String updates")
            return
        }

        let normalized = value.trimmed
        if setting == .logLevel, ConfigLogLevel(rawValue: normalized) == nil {
            settingsErrorMessage = tr("app.settings.error.invalid_log_level", value)
            settingsSavedMessage = nil
            return
        }

        await self.patchSingleConfig(setting.configKey, value: .string(normalized))
    }

    func remotePortText(_ key: ProxyPortKey) -> String {
        if let draft = self.remotePortEdits[key] { return draft }
        guard let config = self.remoteConfig else { return "" }
        return key.value(in: config).map(String.init) ?? ""
    }

    func editRemotePort(_ key: ProxyPortKey, text: String) {
        guard self.isRemoteTarget, let config = self.remoteConfig else { return }
        self.settingsErrorMessage = nil
        self.remotePortEdits[key] = text == key.value(in: config).map(String.init) ? nil : text
        self.scheduleProxyPortsAutoSaveIfNeeded()
    }

    func applyProxyPorts(autoSaved: Bool = false) async {
        guard !self.needsRemoteMachine, !self.isCoreSettingSyncing, self.coreActionState != .stopping else { return }
        let fields: [SettingsPortField]
        if self.isRemoteTarget {
            guard !self.remotePortEdits.isEmpty else { return }
            fields = self.remotePortEdits.map { SettingsPortField(key: $0.key.rawValue, value: $0.value) }
        } else {
            fields = self.proxyPortFields
        }
        guard let body = self.validatedPortPatchBody(
            fields: fields,
            errorMessageKey: "app.settings.error.port_range",
            skipEmptyValues: false)
        else { return }

        let syncingKey = autoSaved ? "ports-auto" : "ports"
        let successMessage = autoSaved ? tr("app.settings.saved.ports_auto") : tr("app.settings.saved.ports")
        let edits = self.remotePortEdits
        let saved = await self.patchConfigBody(body, syncingKey: syncingKey, successMessage: successMessage)
        if saved, self.isRemoteTarget {
            for (key, value) in edits where self.remotePortEdits[key] == value {
                self.remotePortEdits.removeValue(forKey: key)
            }
        }
    }

    func scheduleProxyPortsAutoSaveIfNeeded() {
        guard !self.needsRemoteMachine, !suppressSettingsPersistence else { return }
        let target = self.remoteMachineStore.activeTarget

        proxyPortsAutoSaveTask?.cancel()
        proxyPortsAutoSaveTask = Task { [weak self] in
            do {
                try await Task.sleep(nanoseconds: 750_000_000)
            } catch {
                return
            }

            guard let self, !Task.isCancelled, target == self.remoteMachineStore.activeTarget else { return }
            if self.isCoreSettingSyncing {
                self.scheduleProxyPortsAutoSaveIfNeeded()
                return
            }
            self.proxyPortsAutoSaveTask = nil
            await self.applyProxyPorts(autoSaved: true)
        }
    }

    func cancelProxyPortsAutoSave() {
        proxyPortsAutoSaveTask?.cancel()
        proxyPortsAutoSaveTask = nil
    }

    func syncEditableSettings(from config: ConfigSnapshot) {
        let incoming = EditableSettingsSnapshot(config: config)

        if preserveLocalSettingsOnNextSync {
            preserveLocalSettingsOnNextSync = false
            lastSyncedEditableSettings = incoming
            persistEditableSettingsSnapshot()
            return
        }

        guard let previous = lastSyncedEditableSettings else {
            self.applyEditableSettingsSnapshotToUI(incoming)
            lastSyncedEditableSettings = incoming
            persistEditableSettingsSnapshot()
            return
        }

        suppressSettingsPersistence = true
        self.syncEditableFields(
            from: previous,
            to: incoming,
            fields: [
                (\.settingsAllowLan, \.allowLan),
                (\.settingsIPv6, \.ipv6),
                (\.settingsTCPConcurrent, \.tcpConcurrent),
                (\.isTunEnabled, \.tunEnabled),
            ])

        self.syncEditableFields(
            from: previous,
            to: incoming,
            fields: [
                (\.settingsLogLevel, \.logLevel),
                (\.settingsPort, \.port),
                (\.settingsSocksPort, \.socksPort),
                (\.settingsMixedPort, \.mixedPort),
                (\.settingsRedirPort, \.redirPort),
                (\.settingsTProxyPort, \.tproxyPort),
            ])
        suppressSettingsPersistence = false

        lastSyncedEditableSettings = incoming
        persistEditableSettingsSnapshot()
    }

    func currentEditableSettingsSnapshot() -> EditableSettingsSnapshot {
        EditableSettingsSnapshot(
            mode: currentMode,
            allowLan: settingsAllowLan,
            ipv6: settingsIPv6,
            tcpConcurrent: settingsTCPConcurrent,
            tunEnabled: isTunEnabled,
            logLevel: settingsLogLevel,
            port: settingsPort,
            socksPort: settingsSocksPort,
            mixedPort: settingsMixedPort,
            redirPort: settingsRedirPort,
            tproxyPort: settingsTProxyPort)
    }

    func applyPendingAppLaunchSettingsOverlayIfNeeded(syncSystemProxyPort: Bool = true) async {
        guard let overlay = pendingAppLaunchOverlaySettings, apiStatus == .healthy else { return }
        pendingAppLaunchOverlaySettings = nil
        _ = await self.applyEditableSettingsOverlay(
            overlay,
            syncingKey: "app-launch-overlay",
            successMessage: "",
            syncSystemProxyPort: syncSystemProxyPort)
    }

    func syncEditableSettingsOverlayForCoreBootstrap(
        _ overlay: EditableSettingsSnapshot,
        syncingKey: String) async
    {
        self.deferredEditableSettingsOverlay = (snapshot: overlay, syncingKey: syncingKey)

        if await self.applyDeferredEditableSettingsOverlayIfPossible() {
            self.deferredEditableSettingsOverlayTask?.cancel()
            self.deferredEditableSettingsOverlayTask = nil
            return
        }

        self.scheduleDeferredEditableSettingsOverlaySync()
    }

    func cancelDeferredEditableSettingsOverlaySync() {
        self.deferredEditableSettingsOverlayTask?.cancel()
        self.deferredEditableSettingsOverlayTask = nil
        self.deferredEditableSettingsOverlay = nil
    }

    @discardableResult
    func applyEditableSettingsOverlay(
        _ overlay: EditableSettingsSnapshot,
        syncingKey: String,
        successMessage: String,
        syncSystemProxyPort: Bool = true) async -> Bool
    {
        guard !self.showsDashboard else { return false }
        let fallback = lastSyncedEditableSettings
        let resolvedLogLevel = overlay.logLevel.trimmed.isEmpty
            ? (fallback?.logLevel ?? ConfigLogLevel.info.rawValue)
            : overlay.logLevel

        guard ConfigLogLevel(rawValue: resolvedLogLevel) != nil else {
            settingsErrorMessage = tr("app.settings.error.overlay_invalid_log_level", resolvedLogLevel)
            settingsSavedMessage = nil
            return false
        }

        let resolvedPortFields = [
            SettingsPortField(key: "port", value: overlay.port.trimmedNonEmpty ?? fallback?.port.trimmed ?? ""),
            SettingsPortField(
                key: "socks-port",
                value: overlay.socksPort.trimmedNonEmpty ?? fallback?.socksPort.trimmed ?? ""),
            SettingsPortField(
                key: "mixed-port",
                value: overlay.mixedPort.trimmedNonEmpty ?? fallback?.mixedPort.trimmed ?? ""),
            SettingsPortField(
                key: "redir-port",
                value: overlay.redirPort.trimmedNonEmpty ?? fallback?.redirPort.trimmed ?? ""),
            SettingsPortField(
                key: "tproxy-port",
                value: overlay.tproxyPort.trimmedNonEmpty ?? fallback?.tproxyPort.trimmed ?? ""),
        ]
        guard let portBody = validatedPortPatchBody(
            fields: resolvedPortFields,
            errorMessageKey: "app.settings.error.overlay_port_range",
            skipEmptyValues: true)
        else { return false }

        var body = overlay.coreSettingsPatch
        body["log-level"] = .string(resolvedLogLevel)
        let tunBody = await self.tunOverlayPatchBody(enabled: overlay.tunEnabled)
        body["tun"] = .object(tunBody)
        for (key, value) in portBody {
            body[key] = value
        }

        return await self.patchConfigBody(
            body,
            syncingKey: syncingKey,
            successMessage: successMessage,
            syncSystemProxyPort: syncSystemProxyPort)
    }

    func restoreCoreSettingsAfterUpdate(_ snapshot: EditableSettingsSnapshot, target: MachineTarget) async throws {
        var body = snapshot.coreSettingsPatch
        let tun = await self.tunOverlayPatchBody(enabled: snapshot.tunEnabled)
        body["tun"] = .object(tun)
        try Task.checkCancellation()
        guard target == self.remoteMachineStore.activeTarget,
              self.canUseController else { throw APIError.invalidResponse }
        let client = try self.clientOrThrow()
        for attempt in 0..<2 {
            try await client.requestNoResponse(.patchConfigs(body: body.mapValues(\.jsonValue)))
            let config: ConfigSnapshot = try await client.request(.getConfigs)
            try Task.checkCancellation()
            guard client === self.apiClient, target == self.remoteMachineStore.activeTarget, self.canUseController
            else { throw APIError.invalidResponse }
            if self.normalizeMode(config.mode) == snapshot.mode,
               config.allowLan == snapshot.allowLan,
               config.ipv6 == snapshot.ipv6,
               config.tcpConcurrent == snapshot.tcpConcurrent,
               (config.tunEnabled ?? false) == snapshot.tunEnabled
            {
                self.applyRuntimeConfigSnapshot(config)
                break
            }
            guard attempt == 0 else {
                throw NSError(domain: "ClashBar.Settings", code: 409, userInfo: [
                    NSLocalizedDescriptionKey: self.tr("app.settings.error.restore_mismatch"),
                ])
            }
            try await Task.sleep(for: .milliseconds(300))
            guard client === self.apiClient, self.canUseController else { throw APIError.invalidResponse }
        }
        self.currentMode = snapshot.mode
        self.settingsAllowLan = snapshot.allowLan
        self.settingsIPv6 = snapshot.ipv6
        self.settingsTCPConcurrent = snapshot.tcpConcurrent
        self.isTunEnabled = snapshot.tunEnabled
        self.persistEditableSettingsSnapshot()
    }
}

extension EditableSettingsSnapshot {
    /// Subscription files still control ports and log level on hot reload.
    var coreSettingsPatch: [String: ConfigPatchValue] {
        [
            "mode": .string(self.mode.rawValue),
            "allow-lan": .bool(self.allowLan),
            "ipv6": .bool(self.ipv6),
            "tcp-concurrent": .bool(self.tcpConcurrent),
        ]
    }
}
