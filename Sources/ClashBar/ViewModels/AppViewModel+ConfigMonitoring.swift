import Darwin
import Foundation

struct ConfigFileSignature: Equatable {
    let modifiedAt: Date?
    let size: Int
    let fileNumber: UInt64?

    init(url: URL) {
        let attributes = try? FileManager.default.attributesOfItem(atPath: url.resolvingSymlinksInPath().path)
        self.modifiedAt = attributes?[.modificationDate] as? Date
        self.size = attributes?[.size] as? Int ?? -1
        self.fileNumber = attributes?[.systemFileNumber] as? UInt64
    }

    /// A paused writer need not change mtime or size. Exclude our O_EVTONLY
    /// watcher and ask only whether this user still has the selected file open.
    nonisolated static func hasOpenHandle(at url: URL) -> Bool {
        var pid: pid_t = 0
        let bytes = proc_listpidspath(
            UInt32(PROC_UID_ONLY),
            getuid(),
            url.path,
            UInt32(PROC_LISTPIDSPATH_EXCLUDE_EVTONLY),
            &pid,
            Int32(MemoryLayout<pid_t>.stride))
        return bytes > 0
    }

    func isStable(at url: URL) -> Bool {
        self.size > 0 && self == Self(url: url)
    }
}

@MainActor
extension AppViewModel {
    func startConfigDirectoryMonitoringIfNeeded() {
        guard self.configDirectoryMonitor == nil,
              let directoryURL = self.ensureConfigDirectoryAvailable() else { return }

        _ = self.configService.reloadConfigs()
        self.configFileSignatureSnapshot = Self.configFileSignatureSnapshot(for: self.configService.availableConfigs)
        self.configDirectoryMonitor = ConfigDirectoryMonitor(
            directoryURL: directoryURL,
            selectedFileURL: self.configService.selectedConfig)
        { [weak self] in
            Task { @MainActor [weak self] in
                self?.scheduleConfigDirectoryRefresh()
            }
        }
    }

    func recordConfigWrite(to url: URL) {
        guard let monitor = self.configDirectoryMonitor else { return }
        self.configFileSignatureSnapshot[url.lastPathComponent] = ConfigFileSignature(url: url)
        guard self.configService.isSelected(url) else { return }
        self.pendingConfigChangeRestart = false
        monitor.updateSelectedFile(url)
        self.scheduleConfigDirectoryRefresh()
    }

    func stopConfigDirectoryMonitoring() {
        self.configDirectoryMonitor?.cancel()
        self.configDirectoryMonitor = nil
        self.configDirectoryDebounceTask?.cancel()
        self.configDirectoryDebounceTask = nil
        self.configFileSignatureSnapshot = [:]
        self.pendingConfigChangeRestart = false
    }

    private func scheduleConfigDirectoryRefresh(delayNanoseconds: UInt64 = 1_000_000_000) {
        guard !self.isRemoteOnly else { return }
        self.configDirectoryDebounceTask?.cancel()
        self.configDirectoryDebounceTask = Task { [weak self] in
            guard await (try? Task.sleep(nanoseconds: delayNanoseconds)) != nil else { return }
            await self?.handleConfigDirectoryChangesIfNeeded()
        }
    }

    private func handleConfigDirectoryChangesIfNeeded() async {
        guard let directoryURL = self.ensureConfigDirectoryAvailable() else { return }

        let previousSelectedPath = self.configService.selectedConfig?.path
        let scan = await Task.detached(priority: .utility) {
            let files = ConfigDirectoryManager.scanConfigFiles(in: directoryURL)
            let signatures = Self.configFileSignatureSnapshot(for: files)
            return (files, signatures)
        }.value
        guard !Task.isCancelled else { return }

        let changedFileNames = self.changedConfigFileNames(
            previous: self.configFileSignatureSnapshot,
            current: scan.1)
        var selectedConfigChanged = false
        if !changedFileNames.isEmpty {
            self.configService.applyScannedConfigs(scan.0)
            self.configFileSignatureSnapshot = scan.1
            let nextSelectedPath = self.syncSelectedConfigStateForMonitoring()
            self.syncConfigDisplayState()

            let involvedSelectedFileNames = Set([
                self.configFileName(fromPath: previousSelectedPath),
                self.configFileName(fromPath: nextSelectedPath),
            ].compactMap(\.self))
            selectedConfigChanged = !involvedSelectedFileNames.isDisjoint(with: changedFileNames)
        }

        guard !self.isRemoteTarget else {
            self.pendingConfigChangeRestart = false
            return
        }
        guard self.pendingConfigChangeRestart || selectedConfigChanged else { return }
        if self.isCoreActionProcessing {
            if selectedConfigChanged, !self.isTunSyncing {
                self.pendingConfigChangeRestart = true
            }
            self.scheduleConfigDirectoryRefresh(delayNanoseconds: 500_000_000)
            return
        }

        guard self.isRuntimeRunning else {
            self.pendingConfigChangeRestart = false
            return
        }

        // Leave the debounce task cancellable through the entire quiet period.
        // Replacing a truncated file too early strands the writer on the old inode.
        if let selected = self.configService.selectedConfig {
            guard let signature = scan.1[selected.lastPathComponent],
                  let revision = try? LocalConfigRevision(file: selected) else { return }
            self.pendingConfigChangeRestart = true
            let quietPeriod: Duration = revision.isBlank ? .seconds(15) : .milliseconds(500)
            guard await (try? Task.sleep(for: quietPeriod)) != nil else { return }
            var waitSeconds = 1
            while await Task.detached(priority: .utility, operation: {
                ConfigFileSignature.hasOpenHandle(at: selected)
            }).value {
                guard self.isRuntimeRunning, !self.isRemoteTarget, self.configService.isSelected(selected) else {
                    self.pendingConfigChangeRestart = false
                    return
                }
                guard await (try? Task.sleep(for: .seconds(waitSeconds))) != nil else { return }
                waitSeconds = min(8, waitSeconds * 2)
            }
            guard !Task.isCancelled else { return }
            guard self.configService.selectedConfig == selected else {
                self.pendingConfigChangeRestart = false
                return
            }
            guard signature == ConfigFileSignature(url: selected), !self.isCoreActionProcessing,
                  (try? LocalConfigRevision(file: selected)) == revision
            else {
                self.scheduleConfigDirectoryRefresh()
                return
            }
            guard self.isRuntimeRunning, !self.isRemoteTarget,
                  revision != (try? self.workingDirectoryManager.readLastGoodConfig())
            else {
                self.pendingConfigChangeRestart = false
                return
            }
        }
        self.configDirectoryDebounceTask = nil
        self.pendingConfigChangeRestart = false
        self.appendLog(level: "info", message: self.tr("log.config.changed_restart"))
        await self.restartCore(trigger: .configSwitch)
    }

    private nonisolated static func configFileSignatureSnapshot(for files: [URL]) -> [String: ConfigFileSignature] {
        Dictionary(uniqueKeysWithValues: files.map { ($0.lastPathComponent, ConfigFileSignature(url: $0)) })
    }

    private func changedConfigFileNames(
        previous: [String: ConfigFileSignature],
        current: [String: ConfigFileSignature]) -> Set<String>
    {
        let allNames = Set(previous.keys).union(current.keys)
        return Set(allNames.filter { previous[$0] != current[$0] })
    }

    private func configFileName(fromPath path: String?) -> String? {
        guard let path, !path.isEmpty else { return nil }
        return URL(fileURLWithPath: path).lastPathComponent
    }

    @discardableResult
    private func syncSelectedConfigStateForMonitoring() -> String? {
        guard let path = self.syncSelectedConfigSelection(self.configService.selectedConfig) else {
            self.selectedConfigName = "-"
            self.defaults.removeObject(forKey: self.selectedConfigKey)
            return nil
        }
        return path
    }
}
