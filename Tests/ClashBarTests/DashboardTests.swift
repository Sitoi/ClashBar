import Foundation
import os
import SwiftUI
import Testing
@testable import ClashBar

private final class ManagedTestCore: MihomoControlling {
    private let running = OSAllocatedUnfairLock(initialState: true)
    private let canStop: Bool

    init(canStop: Bool = true, running: Bool = true) {
        self.canStop = canStop
        self.running.withLock { $0 = running }
    }

    var status: CoreLifecycleStatus { self.isRunning ? .running(pid: 42) : .stopped }
    var isRunning: Bool { self.running.withLock { $0 } }
    var detectedBinaryPath: String? { nil }
    let launches = OSAllocatedUnfairLock(initialState: [String]())

    func validateConfigAsync(configPath: String) async throws {
        if try String(contentsOfFile: configPath, encoding: .utf8).contains("# invalid") {
            throw MihomoConfigValidationError.failed(exitCode: 1, details: "invalid test configuration")
        }
    }

    func startAsync(configPath: String, controller: String) async throws -> CoreLifecycleStatus {
        self.launches.withLock { $0.append(URL(fileURLWithPath: configPath).lastPathComponent) }
        if try String(contentsOfFile: configPath, encoding: .utf8).contains("# launch-error") {
            throw CocoaError(.fileReadCorruptFile)
        }
        self.running.withLock { $0 = true }
        return self.status
    }

    func restartAsync(configPath: String, controller: String) async throws -> CoreLifecycleStatus {
        self.stopImmediately()
        return try await self.startAsync(configPath: configPath, controller: controller)
    }

    func stop() { self.running.withLock { $0 = !self.canStop } }
    func stopAsync() async { self.stopImmediately() }
}

private final class DashboardStub: URLProtocol, @unchecked Sendable {
    static let requests = OSAllocatedUnfairLock(initialState: [String]())
    static let patches = OSAllocatedUnfairLock(initialState: [Data]())
    static let reloadBody = OSAllocatedUnfairLock(initialState: Data())
    static let restarting = OSAllocatedUnfairLock(initialState: false)
    static let rejectRestart = OSAllocatedUnfairLock(initialState: false)
    static let acceptReload = OSAllocatedUnfairLock(initialState: false)
    static let stopOnReload = OSAllocatedUnfairLock<ManagedTestCore?>(initialState: nil)
    static let refusedConnections = OSAllocatedUnfairLock(initialState: 0)

    private func readBody() -> Data {
        if let body = self.request.httpBody { return body }
        guard let stream = self.request.httpBodyStream else { return Data() }
        stream.open()
        defer { stream.close() }
        var bytes = [UInt8](repeating: 0, count: 1024)
        var data = Data()
        while true {
            let count = stream.read(&bytes, maxLength: bytes.count)
            guard count > 0 else { return data }
            data.append(contentsOf: bytes.prefix(count))
        }
    }

    private func configResponse() -> String {
        var result: [String: Any] = [
            "mode": "global", "tun": ["enable": true, "stack": "system"],
            "mixed-port": 7777, "ipv6": true, "log-level": "debug",
        ]
        if self.request.url?.host == "127.0.0.1" {
            result["tun"] = ["enable": false]
        }
        for patch in Self.patches.withLock({ $0 }) {
            guard let values = try? JSONSerialization.jsonObject(with: patch) as? [String: Any] else { continue }
            result.merge(values) { _, value in value }
        }
        guard let data = try? JSONSerialization.data(withJSONObject: result) else { return "{}" }
        return String(data: data, encoding: .utf8) ?? "{}"
    }

    override static func canInit(with request: URLRequest) -> Bool { true }
    override static func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        guard let url = self.request.url else { return }
        let operation = "\(self.request.httpMethod ?? "") \(url.path)"
        Self.requests.withLock { $0.append(operation) }
        let token = self.request.value(forHTTPHeaderField: "Authorization")
        let authorized = (url.host == "router.test" && url.scheme == "https" && token == "Bearer test-secret")
            || (url.host == "127.0.0.1" && url.port == 9909 && token == "Bearer local-test")
        if authorized, operation == "GET /version", Self.refusedConnections.withLock({ count in
            guard count > 0 else { return false }
            count -= 1
            return true
        }) {
            self.client?.urlProtocol(self, didFailWithError: URLError(.cannotConnectToHost))
            return
        }
        if authorized, operation == "PATCH /configs" {
            let data = self.readBody()
            Self.patches.withLock { $0.append(data) }
        }
        var status = authorized || operation == "GET /subscription.yaml" ? 200 : 401
        if authorized, operation == "PUT /configs" {
            Self.stopOnReload.withLock { $0?.stopImmediately() }
            let data = self.readBody()
            Self.reloadBody.withLock { $0 = data }
            Self.patches.withLock { $0.removeAll() }
            status = url.query == "force=true" || Self.acceptReload.withLock { $0 } ? 204 : 400
        }
        if authorized, operation == "POST /restart" {
            if Self.rejectRestart.withLock({ $0 }) {
                status = 405
            } else {
                Self.restarting.withLock { $0 = true }
            }
        }
        if operation == "GET /version", Self.restarting.withLock({ $0 }) {
            Self.restarting.withLock { $0 = false }
            status = 503
        }
        let body = switch operation {
        case "PUT /proxies/Login": "<!DOCTYPE html><html>Login</html>"
        case "GET /subscription.yaml": "proxy-groups: []"
        case "GET /group/Auto/delay": #"{"A":35}"#
        case "GET /group/Game/delay": #"{"B":22}"#
        case "PUT /configs": ""
        case "POST /restart": #"{"status":"ok"}"#
        case "GET /version": #"{"version":"v1.19.32","meta":true}"#
        case "GET /configs": self.configResponse()
        case "GET /providers/proxies": #"{"providers":{"Nodes":{"name":"Nodes","vehicleType":"HTTP"}}}"#
        case "GET /providers/rules": #"{"providers":{"Sites":{"name":"Sites"}}}"#
        case "GET /rules": #"{"rules":[{"type":"DOMAIN","payload":"example.test","proxy":"Auto"}]}"#
        case "GET /proxies": #"{"proxies":{"Auto":{"name":"Auto","type":"Selector","now":"A","all":["A","B"]}}}"#
        default: "{}"
        }
        guard let response = HTTPURLResponse(
            url: url,
            statusCode: status,
            httpVersion: nil,
            headerFields: nil) else { return }
        self.client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        self.client?.urlProtocol(self, didLoad: Data(body.utf8))
        self.client?.urlProtocolDidFinishLoading(self)
    }
}

@Suite(.serialized)
@MainActor
struct DashboardTests {
    @Test func `stopping remote probes restores the last known status`() throws {
        let key = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: key))
        defer { defaults.removePersistentDomain(forName: key) }
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [DashboardStub.self]
        let store = RemoteMachineStore(session: URLSession(configuration: config), defaults: defaults)
        let machine = RemoteMachine(name: "Router", host: "router.test")
        store.addMachine(machine)
        store.checkAllConnectivity()
        store.stopPeriodicConnectivityChecks()
        #expect(store.statusFor(machine.id) == .unknown)
        store.machineStatuses[machine.id] = .connected(version: "1.0")
        store.checkAllConnectivity()
        store.checkAllConnectivity()
        store.stopPeriodicConnectivityChecks()
        #expect(store.statusFor(machine.id) == .connected(version: "1.0"))
    }

    private func withStubModel(
        process: (any MihomoControlling)? = nil,
        _ test: (AppViewModel) async throws -> Void) async throws
    {
        let key = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: key))
        defer { defaults.removePersistentDomain(forName: key) }
        let directory = WorkingDirectoryManager(homeDirectory: FileManager.default.temporaryDirectory
            .appendingPathComponent(key))
        defer { try? FileManager.default.removeItem(at: directory.homeDirectory) }
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [DashboardStub.self]
        let session = URLSession(configuration: config)
        let store = RemoteMachineStore(session: session, defaults: defaults)
        let model = self.makeModel(
            directory: directory, store: store, process: process ?? ManagedTestCore(), defaults: defaults,
            apiSession: session)
        defer { model.cancelOwnedTasks() }
        model.controller = "127.0.0.1:9909"
        model.controllerSecret = "local-test"
        model.version = "v1.19.32"
        model.statusText = model.processManager.isRunning ? "Running" : "Stopped"
        try await test(model)
    }

    @Test func `a saved selection wins over the first alphabetical file on first launch`() async throws {
        try await self.withStubModel { model in
            let folder = try #require(model.ensureConfigDirectoryAvailable())
            for name in ["A.yaml", "Z.yaml"] {
                try Data("proxies: []".utf8).write(to: folder.appendingPathComponent(name))
            }
            model.defaults.set("Z.yaml", forKey: model.selectedConfigKey)
            model.restoreSavedConfigDirectory()
            #expect(model.selectedConfigName == "Z.yaml")
            #expect(model.configService.selectedConfig?.lastPathComponent == "Z.yaml")
        }
    }

    private let workingYAML = "external-controller: 127.0.0.1:9909\nsecret: local-test\nproxies: []\n"

    @Test func `invalid local controller cannot fall back to another core`() async throws {
        let core = ManagedTestCore()
        core.stopImmediately()
        try await self.withStubModel(process: core) { model in
            let directory = try #require(model.ensureConfigDirectoryAvailable())
            let file = directory.appendingPathComponent("A.yaml")
            model.lastCoreFailureAlertKey = "core-start-failed"
            model.lastCoreFailureAlertAt = Date()
            DashboardStub.requests.withLock { $0.removeAll() }
            for address in ["127.0.0.1:0", "localhost", "127.0.0.1:65536", "127.0.0.1:9090/path"] {
                let config = self.workingYAML.replacingOccurrences(of: "127.0.0.1:9909", with: address)
                try Data(config.utf8).write(to: file)
                model.reloadConfigFileList()
                await model.startCore()
                #expect(!core.isRunning)
                #expect(try Data(contentsOf: file) == Data(config.utf8))
            }
            #expect(core.launches.withLock { $0.isEmpty })
            #expect(DashboardStub.requests.withLock { $0.isEmpty })
            #expect(try model.workingDirectoryManager.readLastGoodConfig() == nil)
        }
    }

    @Test func `a stale running label cannot authorize local controller access`() async throws {
        let core = ManagedTestCore()
        try await self.withStubModel(process: core) { model in
            model.ensureAPIClient()
            core.stopImmediately()
            #expect(!model.isRuntimeRunning)
            #expect(throws: (any Error).self) { _ = try model.clientOrThrow() }
        }
    }

    @Test func `an unexpected exit retires old state and ignores late replies`() async throws {
        let core = ManagedTestCore()
        try await self.withStubModel(process: core) { model in
            model.lastCoreFailureAlertKey = "core-process-terminated"
            model.lastCoreFailureAlertAt = Date()
            model.proxyGroups = [ProxyGroup(name: "Old", all: ["A"])]
            model.connectionsStore.connectionsCount = 2
            model.rulesCount = 5
            model.handleUnexpectedCoreExit(1)
            #expect(model.statusText == "Running")
            await model.runRefresh {
                core.stopImmediately()
                model.handleUnexpectedCoreExit(9)
            }
            #expect(model.apiClient == nil)
            #expect(model.statusText == "Failed")
            #expect(model.apiStatus == .failed)
            #expect(model.startupErrorMessage != nil)
            #expect(model.proxyGroups.isEmpty)
            #expect(model.connectionsStore.connectionsCount == 0)
            #expect(model.rulesCount == 0)
        }
    }

    @Test func `local addresses and quoted YAML cannot silently redirect the client`() async throws {
        try await self.withStubModel { model in
            let address = try model.localController(from: Data("'external-controller': 'localhost:9909'".utf8))
            #expect(address == "127.0.0.1:9909")
            let ipv6 = Data("external-controller: '[::]:9909'".utf8)
            try model.applyLocalController(model.localController(from: ipv6), config: ipv6)
            #expect(model.controller == "[::1]:9909")
            for value in ["'", "\"", "127.0.0.1:0", "invalid.example:80"] {
                let bytes = Data("\"external-controller\": \(value)".utf8)
                #expect(throws: LocalControllerError.self) { _ = try model.localController(from: bytes) }
            }
            #expect(try model.localController(from: Data("proxies: []".utf8)) == "127.0.0.1:9090")
        }
    }

    @Test func `a subscription with a bad controller never reaches the running core`() async throws {
        try await self.withStubModel { model in
            let file = try #require(model.ensureConfigDirectoryAvailable()).appendingPathComponent("A.yaml")
            let good = Data(self.workingYAML.utf8)
            try good.write(to: file)
            model.reloadConfigFileList()
            let broken = Data(self.workingYAML.replacingOccurrences(of: "9909", with: "0").utf8)
            DashboardStub.requests.withLock { $0.removeAll() }
            await #expect(throws: LocalControllerError.self) {
                try await model.installConfigData(broken, at: file, expected: ConfigFileSignature(url: file))
            }
            #expect(DashboardStub.requests.withLock { $0.isEmpty })
            #expect(try Data(contentsOf: file) == good)
        }
    }

    @Test func `observing a proxy does not give this session ownership`() async throws {
        try await self.withStubModel { model in
            model.isSystemProxyEnabled = true
            #expect(model.managedSystemProxy == nil)
            let released = try await model.releaseManagedSystemProxy()
            #expect(!released)
            #expect(model.managedSystemProxy == nil)
        }
    }

    @Test func `an invalid controller edit rolls back without interrupting the original child`() async throws {
        let core = ManagedTestCore()
        try await self.withStubModel(process: core) { model in
            let file = try #require(model.ensureConfigDirectoryAvailable()).appendingPathComponent("A.yaml")
            let good = Data(self.workingYAML.utf8)
            let saved = LocalConfigRevision(name: "A.yaml", data: good)
            try model.workingDirectoryManager.saveLastGoodConfig(saved)
            try Data(self.workingYAML.replacingOccurrences(of: "9909", with: "0").utf8).write(to: file)
            model.reloadConfigFileList()
            DashboardStub.requests.withLock { $0.removeAll() }
            await model.restartCore(trigger: .configSwitch)
            #expect(core.isRunning)
            #expect(core.launches.withLock { $0.isEmpty })
            #expect(DashboardStub.requests.withLock { $0.isEmpty })
            #expect(model.controller == "127.0.0.1:9909")
            #expect(try Data(contentsOf: file) == good)
            #expect(try model.workingDirectoryManager.readLastGoodConfig() == saved)
        }
    }

    @Test func `first launch failure preserves the file and a fixed configuration can start`() async throws {
        let core = ManagedTestCore()
        core.stopImmediately()
        try await self.withStubModel(process: core) { model in
            let directory = try #require(model.ensureConfigDirectoryAvailable())
            let file = directory.appendingPathComponent("A.yaml")
            let bad = Data((self.workingYAML + "# launch-error").utf8)
            try bad.write(to: file)
            try Data(self.workingYAML.utf8).write(to: directory.appendingPathComponent("Other.yaml"))
            model.restoreSavedConfigDirectory()
            // Suppress the modal error dialog while testing the first-run failure state.
            model.lastCoreFailureAlertKey = "core-start-failed"
            model.lastCoreFailureAlertAt = Date()
            await model.startCore(trigger: .auto)
            #expect(!core.isRunning)
            #expect(core.launches.withLock { $0 } == ["A.yaml"])
            #expect(model.startupErrorMessage != nil)
            #expect(!model.isCoreActionProcessing)
            #expect(try model.workingDirectoryManager.readLastGoodConfig() == nil)
            #expect(try Data(contentsOf: file) == bad)

            try Data(self.workingYAML.utf8).write(to: file)
            DashboardStub.refusedConnections.withLock { $0 = 3 }
            defer { DashboardStub.refusedConnections.withLock { $0 = 0 } }
            await model.startCore()
            #expect(core.isRunning)
            #expect(core.launches.withLock { $0 } == ["A.yaml", "A.yaml"])
            #expect(model.startupErrorMessage == nil)
            #expect(try model.workingDirectoryManager.readLastGoodConfig()?.name == "A.yaml")
        }
    }

    @Test func `a successful hot reload becomes the next recovery point`() async throws {
        let core = ManagedTestCore()
        try await self.withStubModel(process: core) { model in
            let file = try #require(model.ensureConfigDirectoryAvailable()).appendingPathComponent("A.yaml")
            try Data(self.workingYAML.utf8).write(to: file)
            model.reloadConfigFileList()
            let update = Data((self.workingYAML + "# updated").utf8)
            DashboardStub.acceptReload.withLock { $0 = true }
            defer { DashboardStub.acceptReload.withLock { $0 = false } }
            try await model.installConfigData(update, at: file, expected: ConfigFileSignature(url: file))
            #expect(try model.workingDirectoryManager.readLastGoodConfig()?.data == update)
            try Data("# invalid".utf8).write(to: file)
            await model.restartCore(trigger: .configSwitch)
            #expect(try Data(contentsOf: file) == update)
            #expect(core.launches.withLock { $0.isEmpty })
        }
    }

    @Test func `a crash during subscription reload restarts the previous configuration`() async throws {
        let core = ManagedTestCore()
        try await self.withStubModel(process: core) { model in
            let file = try #require(model.ensureConfigDirectoryAvailable()).appendingPathComponent("A.yaml")
            let good = Data(self.workingYAML.utf8)
            try good.write(to: file)
            model.reloadConfigFileList()
            model.remoteConfigSubscriptions["A.yaml"] = RemoteConfigSubscription(
                urlString: "https://example.test/subscription.yaml")
            DashboardStub.stopOnReload.withLock { $0 = core }
            defer { DashboardStub.stopOnReload.withLock { $0 = nil } }
            await model.refreshRemoteConfigFile(named: "A.yaml")
            #expect(model.remoteConfigMenuState(for: "A.yaml").phase == .reloadFailed)
            #expect(core.isRunning)
            #expect(core.launches.withLock { $0 } == ["A.yaml"])
            #expect(try Data(contentsOf: file) == good)
            #expect(try model.workingDirectoryManager.readLastGoodConfig()?.data == good)
        }
    }

    @Test func `a failed recovery stops after one fallback attempt and keeps the snapshot`() async throws {
        let core = ManagedTestCore()
        core.stopImmediately()
        try await self.withStubModel(process: core) { model in
            let folder = try #require(model.ensureConfigDirectoryAvailable())
            let saved = LocalConfigRevision(name: "Z.yaml", data: Data((self.workingYAML + "# launch-error").utf8))
            try model.workingDirectoryManager.saveLastGoodConfig(saved)
            try saved.data.write(to: folder.appendingPathComponent(saved.name))
            try Data((self.workingYAML + "# launch-error").utf8).write(to: folder.appendingPathComponent("A.yaml"))
            model.reloadConfigFileList()
            model.lastCoreFailureAlertKey = "core-start-failed"
            model.lastCoreFailureAlertAt = Date()
            await model.startCore(trigger: .auto)
            #expect(core.launches.withLock { $0 } == ["A.yaml", "Z.yaml"])
            #expect(!core.isRunning)
            #expect(!model.isCoreActionProcessing)
            #expect(model.startupErrorMessage != nil)
            #expect(try model.workingDirectoryManager.readLastGoodConfig() == saved)
        }
    }

    @Test func `a failed switch restores the last working core and selection`() async throws {
        let core = ManagedTestCore()
        core.stopImmediately()
        try await self.withStubModel(process: core) { model in
            let folder = try #require(model.ensureConfigDirectoryAvailable())
            let original = folder.appendingPathComponent("A.yaml")
            let bad = folder.appendingPathComponent("B.yaml")
            try Data(self.workingYAML.utf8).write(to: original)
            try Data((self.workingYAML + "# launch-error").utf8).write(to: bad)
            model.reloadConfigFileList()
            await model.startCore()
            #expect(try model.workingDirectoryManager.readLastGoodConfig()?.data == Data(self.workingYAML.utf8))
            await model.selectConfigFile(named: "B.yaml")
            #expect(core.launches.withLock { $0 } == ["A.yaml", "B.yaml", "A.yaml"])
            let wrongSecret = self.workingYAML.replacingOccurrences(of: "local-test", with: "wrong")
            try Data(wrongSecret.utf8).write(to: bad)
            await model.selectConfigFile(named: "B.yaml")
            #expect(core.launches.withLock { $0 } == ["A.yaml", "B.yaml", "A.yaml", "B.yaml", "A.yaml"])
            #expect(core.isRunning)
            #expect(model.controllerSecret == "local-test")
            #expect(model.defaults.string(forKey: model.selectedConfigKey) == "A.yaml")
            #expect(model.selectedConfigName == "A.yaml")
            #expect(try Data(contentsOf: bad) == Data(wrongSecret.utf8))
            #expect(model.startupErrorMessage == nil)
        }
    }

    @Test func `invalid edits are archived and restored without stopping a healthy core`() async throws {
        let core = ManagedTestCore()
        core.stopImmediately()
        try await self.withStubModel(process: core) { model in
            let file = try #require(model.ensureConfigDirectoryAvailable()).appendingPathComponent("A.yaml")
            let good = Data(self.workingYAML.utf8)
            try good.write(to: file)
            model.reloadConfigFileList()
            await model.startCore()
            model.startConfigDirectoryMonitoringIfNeeded()
            defer { model.stopConfigDirectoryMonitoring() }
            let invalid = Data("# invalid".utf8)
            try invalid.write(to: file, options: .atomic)
            let deadline = ContinuousClock.now + .seconds(5)
            while try Data(contentsOf: file) != good, ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(50))
            }
            #expect(!model.pendingConfigChangeRestart)
            #expect(model.configFileSignatureSnapshot["A.yaml"] == ConfigFileSignature(url: file))
            #expect(core.isRunning)
            #expect(core.launches.withLock { $0 } == ["A.yaml"])
            #expect(try Data(contentsOf: file) == good)
            let manager = model.workingDirectoryManager
            let copies = try FileManager.default.contentsOfDirectory(
                at: manager.recoveryDirectory, includingPropertiesForKeys: nil)
            let copy = try #require(copies.first { $0.lastPathComponent.hasPrefix("rejected-") })
            #expect(try Data(contentsOf: copy) == invalid)
            #expect(throws: CocoaError.self) {
                _ = try manager.restoreConfig(good, at: file, replacing: invalid, archiveEdit: true)
            }
            #expect(try Data(contentsOf: file) == good)
        }
    }

    @Test func `cold start recovers a truncated file from disk`() async throws {
        let core = ManagedTestCore()
        core.stopImmediately()
        try await self.withStubModel(process: core) { model in
            let file = try #require(model.ensureConfigDirectoryAvailable()).appendingPathComponent("A.yaml")
            let good = Data(self.workingYAML.utf8)
            try model.workingDirectoryManager.saveLastGoodConfig(LocalConfigRevision(name: "A.yaml", data: good))
            try Data().write(to: file)
            model.restoreSavedConfigDirectory()
            await model.startCore(trigger: .auto)
            #expect(try Data(contentsOf: file) == good)
            #expect(core.launches.withLock { $0 } == ["A.yaml"])
            #expect(core.isRunning)
        }
    }

    @Test func `invalid downloads and concurrent edits leave the file untouched`() async throws {
        try await self.withStubModel(process: ManagedTestCore()) { model in
            let file = try #require(model.ensureConfigDirectoryAvailable()).appendingPathComponent("A.yaml")
            let good = Data(self.workingYAML.utf8)
            try good.write(to: file)
            let expected = ConfigFileSignature(url: file)
            let invalid = Data((self.workingYAML + "# invalid").utf8)
            await #expect(throws: MihomoConfigValidationError.self) {
                try await model.installConfigData(invalid, at: file, expected: expected)
            }
            #expect(try Data(contentsOf: file) == good)
            try invalid.write(to: file, options: .atomic)
            await #expect(throws: CocoaError.self) {
                try await model.installConfigData(good, at: file, expected: expected)
            }
            #expect(try Data(contentsOf: file) == invalid)
            #expect(!model.isCoreActionProcessing)
        }
    }

    @Test func `duplicate group checks and invalid node results preserve working measurements`() async throws {
        try await self.withStubModel { model in
            let group = ProxyGroup(name: "Auto", all: ["A"])
            model.proxyGroups = [group]
            model.proxyDelaySamples = ["A": [ProxyDelaySample(delay: 42, time: .now)]]
            model.groupLatencyLoading = [group.name]
            await model.refreshGroupLatency(group)
            #expect(model.groupLatencyLoading.contains(group.name))
            #expect(model.delayValue(group: group.name, node: "A") == 42)

            // The stub returns an empty JSON object for an unsupported endpoint.
            await model.refreshProxyLatency(group: group.name, node: "A")
            #expect(model.delayValue(group: group.name, node: "A") == 42)
            #expect(!model.isProxyLatencyTesting(group: group.name, node: "A"))
            #expect(model.errorLogs.contains { $0.level == "error" })
        }
    }

    @Test func `bulk latency checks refresh the list once for all groups`() async throws {
        try await self.withStubModel { model in
            model.proxyGroups = [ProxyGroup(name: "Auto", all: ["A"]), ProxyGroup(name: "Game", all: ["B"])]
            DashboardStub.requests.withLock { $0.removeAll() }
            await model.refreshAllGroupLatencies()
            let calls = DashboardStub.requests.withLock { $0 }
            #expect(calls.filter { $0 == "GET /proxies" }.count == 1)
            #expect(calls.filter { $0 == "GET /providers/proxies" }.count == 1)
            #expect(model.delayValue(group: "Auto", node: "A") == 35)
            #expect(model.delayValue(group: "Game", node: "B") == 22)
            #expect(model.groupLatencyLoading.isEmpty)
        }
    }

    @Test func `batch update marks invalid subscriptions failed without exposing the URL`() async throws {
        try await self.withStubModel { model in
            let folder = try #require(model.ensureConfigDirectoryAvailable())
            let file = "example.yaml"
            let original = Data("proxies: []".utf8)
            try original.write(to: folder.appendingPathComponent(file))
            model.reloadConfigFileList()
            model.remoteConfigSubscriptions[file] = RemoteConfigSubscription(urlString: "invalid://sample-secret")
            await model.updateAllRemoteConfigFiles()
            #expect(model.remoteConfigMenuState(for: file).phase == .failed)
            #expect(!model.errorLogs.contains { $0.message.contains("sample-secret") })
            #expect(try Data(contentsOf: folder.appendingPathComponent(file)) == original)
        }
    }

    @Test func `cancelled and superseded operations leave no misleading status or logs`() async throws {
        try await self.withStubModel { model in
            model.apiStatus = .healthy
            let initialLogs = model.errorLogs
            await model.runRefresh(isDashboardRefresh: true) { throw URLError(.cancelled) }
            await model.runNoResponseAction("cancelled") { throw CancellationError() }
            await model.runNoResponseAction("old machine") { model.apiClient = nil }
            await model.runNoResponseAction("old error") {
                model.apiClient = nil
                throw APIError.invalidResponse
            }
            #expect(model.apiStatus == .healthy)
            #expect(model.dashboardError == nil)
            #expect(model.errorLogs == initialLogs)

            await model.runRefresh(isDashboardRefresh: true) { throw APIError.statusCode(401, "Unauthorized") }
            let logged = model.errorLogs.count
            await model.runRefresh {}
            #expect(model.dashboardError == model.tr("ui.dashboard.auth_failed"))
            #expect(model.apiStatus == .degraded)
            await model.runRefresh(isDashboardRefresh: true) { throw APIError.statusCode(401, "Unauthorized") }
            #expect(model.errorLogs.count == logged)
            await model.runRefresh(isDashboardRefresh: true) { throw APIError.statusCode(403, "Forbidden") }
            #expect(model.dashboardError == model.tr("ui.dashboard.forbidden"))
            await model.runRefresh(isDashboardRefresh: true) { throw APIError.invalidResponse }
            #expect(model.dashboardError == model.tr("ui.dashboard.invalid_response"))
            await model.runRefresh(isDashboardRefresh: true) {}
            #expect(model.apiStatus == .healthy)
            #expect(model.dashboardError == nil)
        }
    }

    @Test func `a login page cannot confirm a proxy switch`() async throws {
        try await self.withStubModel { model in
            DashboardStub.requests.withLock { $0.removeAll() }
            await model.switchProxy(group: "Login", target: "A")
            #expect(model.errorLogs.first?.level == "error")
            #expect(DashboardStub.requests.withLock { $0 } == ["PUT /proxies/Login"])
        }
    }

    @Test func `rejected hot reload stays visible and retries unchanged subscriptions`() async throws {
        try await self.withStubModel { model in
            let folder = try #require(model.ensureConfigDirectoryAvailable())
            let file = "example.yaml"
            let url = folder.appendingPathComponent(file)
            try Data("proxies: []".utf8).write(to: url)
            model.reloadConfigFileList()
            model.statusText = "Running"
            model.remoteConfigSubscriptions[file] = RemoteConfigSubscription(
                urlString: "https://example.test/subscription.yaml")
            DashboardStub.requests.withLock { $0.removeAll() }

            // The controller accepts forced reloads only. The local hot reload must not be forced.
            await model.updateAllRemoteConfigFiles()
            #expect(try Data(contentsOf: url) == Data("proxies: []".utf8))
            #expect(model.remoteConfigMenuState(for: file).phase == .reloadFailed)
            await model.refreshRemoteConfigFile(named: file)
            #expect(model.remoteConfigMenuState(for: file).phase == .reloadFailed)
            #expect(DashboardStub.requests.withLock { $0.filter { $0 == "PUT /configs" }.count } == 2)
        }
    }

    @Test func `restores last remote and never falls back to local`() throws {
        let key = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: key))
        defer { defaults.removePersistentDomain(forName: key) }
        let store = RemoteMachineStore(session: .shared, defaults: defaults)
        #expect(store.startupMode == nil)
        store.startupMode = .dashboard
        let first = RemoteMachine(name: "First", host: "first.test")
        let last = RemoteMachine(name: "Last", host: "last.test")
        store.addMachine(first)
        store.addMachine(last)
        store.selectTarget(.remote(last))
        let restored = RemoteMachineStore(session: .shared, defaults: defaults)
        #expect(restored.startupMode == .dashboard)
        #expect(restored.dashboardMachine == last)
        restored.removeMachine(id: last.id)
        #expect(restored.dashboardMachine == first)
        restored.removeMachine(id: first.id)
        #expect(restored.dashboardMachine == nil)
        #expect(restored.startupMode == .dashboard)
        restored.startupMode = .local
        #expect(RemoteMachineStore(session: .shared, defaults: defaults).startupMode == .local)
    }

    @Test func `large remote connection lists remain searchable past the local limit`() throws {
        let data = try JSONSerialization.data(withJSONObject: ["connections": (0..<160).map { ["id": String($0)] }])
        let snapshot = try JSONDecoder().decode(ConnectionsSnapshot.self, from: data)
        #expect(snapshot.retainedConnections(forDashboard: false).count == 120)
        let viewModel = ConnectionsViewModel()
        viewModel.filterText = "159"
        viewModel.updateVisibleConnections(from: snapshot.retainedConnections(forDashboard: true)) { $0.id }
        #expect(viewModel.visibleConnections.map(\.id) == ["159"])
    }

    private func makeModel(
        directory: WorkingDirectoryManager,
        store: RemoteMachineStore,
        process: (any MihomoControlling)? = nil,
        defaults: UserDefaults = .standard,
        apiSession: URLSession? = nil) -> AppViewModel
    {
        let dependencies = AppDependencies(
            processManager: process ?? ManagedTestCore(running: false),
            configService: ConfigService(
                configManager: ConfigDirectoryManager(workingDirectoryManager: directory),
                configImportService: ConfigImportService(session: apiSession)),
            systemProxyService: SystemProxyService(),
            tunPermissionService: TunPermissionService(),
            launchAtLoginService: AppLaunchService(),
            workingDirectoryManager: directory,
            networkReachabilityMonitor: NetworkReachabilityMonitor(),
            ssidMonitorService: SSIDMonitorService(),
            remoteMachineStore: store,
            proxyGroupIconCache: .unavailable,
            clashbarLogStore: AppLogStore(logFileURL: directory.logsDirectoryURL.appendingPathComponent("app.log")),
            mihomoLogStore: AppLogStore(logFileURL: directory.logsDirectoryURL.appendingPathComponent("core.log")))
        return AppViewModel(dependencies: dependencies, defaults: defaults, apiSession: apiSession)
    }

    @Test func `settings switch to remote mode immediately and remember the choice`() async throws {
        let key = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: key))
        defer { defaults.removePersistentDomain(forName: key) }
        let directory = WorkingDirectoryManager(homeDirectory: FileManager.default.temporaryDirectory
            .appendingPathComponent(key))
        let store = RemoteMachineStore(session: .shared, defaults: defaults)
        store.startupMode = .local
        let core = ManagedTestCore()
        let model = self.makeModel(directory: directory, store: store, process: core, defaults: defaults)
        defer { model.cancelOwnedTasks() }
        model.activeMenuTab = .system
        model.controllerSecret = "local"
        model.isTunEnabled = true
        model.isTunSyncing = true
        await model.setAppMode(.dashboard) { true }
        #expect(store.startupMode == .local)
        #expect(core.isRunning)
        model.isTunSyncing = false
        await model.setAppMode(.dashboard) { false }
        #expect(store.startupMode == .local)
        #expect(core.isRunning)
        #expect(model.isTunEnabled)
        #expect(defaults.data(forKey: model.suspendedLocalSessionKey) == nil)
        await model.setAppMode(.dashboard) { true }
        let state = model.decodeFromDefaults(LocalSessionState.self, key: model.suspendedLocalSessionKey)
        #expect(state?.settings?.tunEnabled == true)
        #expect(!core.isRunning)
        #expect(model.isRemoteOnly)
        #expect(model.needsRemoteMachine)
        #expect(model.activeMenuTab == .proxy)
        #expect(!model.isTunEnabled)
        #expect(model.controller.isEmpty)
        #expect(model.controllerSecret == nil)
        #expect(model.apiClient == nil)
        #expect(RemoteMachineStore(session: .shared, defaults: defaults).startupMode == .dashboard)
    }

    @Test func `remote mode is not committed if the managed core cannot exit`() async throws {
        let key = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: key))
        defer { defaults.removePersistentDomain(forName: key) }
        let directory = WorkingDirectoryManager(homeDirectory: FileManager.default.temporaryDirectory
            .appendingPathComponent(key))
        let store = RemoteMachineStore(session: .shared, defaults: defaults)
        store.startupMode = .local
        let model = self.makeModel(
            directory: directory, store: store, process: ManagedTestCore(canStop: false), defaults: defaults)
        defer { model.cancelOwnedTasks() }
        await model.setAppMode(.dashboard) { true }
        #expect(store.startupMode == .local)
        #expect(!model.isRemoteOnly)
        #expect(model.settingsErrorMessage == model.tr("app.remote.local_stop_failed"))
        #expect(model.canSwitchMachine)
    }

    @Test(arguments: [true, false], [true, false])
    func `local session survives switching modes`(running: Bool, relaunch: Bool) async throws {
        let key = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: key))
        defer { defaults.removePersistentDomain(forName: key) }
        let home = FileManager.default.temporaryDirectory.appendingPathComponent(key)
        let directory = WorkingDirectoryManager(homeDirectory: home)
        try directory.bootstrapDirectories()
        defer { try? FileManager.default.removeItem(at: home) }
        let file = directory.configDirectoryURL.appendingPathComponent("Resume.yaml")
        try Data("external-controller: 127.0.0.1:9909\nsecret: local-test\n".utf8).write(to: file)
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [DashboardStub.self]
        let session = URLSession(configuration: config)
        defer { session.invalidateAndCancel() }
        DashboardStub.patches.withLock { $0.removeAll() }
        DashboardStub.requests.withLock { $0.removeAll() }
        defer { DashboardStub.patches.withLock { $0.removeAll() } }

        let store = RemoteMachineStore(session: session, defaults: defaults)
        store.startupMode = .local
        let core = ManagedTestCore()
        if !running { core.stopImmediately() }
        let local = self.makeModel(
            directory: directory, store: store, process: core, defaults: defaults, apiSession: session)
        defer { local.cancelOwnedTasks() }
        local.configService.setConfigDirectory(directory.configDirectoryURL)
        local.configService.selectConfig(file)
        local.currentMode = .direct
        local.settingsMixedPort = "8111"
        let group = #"{"name":"Auto","type":"Selector","now":"B","all":["A","B"]}"#
        local.proxyGroups = try [JSONDecoder().decode(ProxyGroup.self, from: Data(group.utf8))]
        let machine = RemoteMachine(
            name: "Router",
            host: "router.test",
            port: 443,
            secret: "test-secret",
            useHTTPS: true)
        store.addMachine(machine)
        if relaunch {
            await local.switchToMachineTarget(.remote(machine))
            await local.startupRefreshTask?.value
            #expect(local.currentMode == .global)
            #expect(local.isTunEnabled)
        }
        await local.setAppMode(.dashboard) { true }
        #expect(!core.isRunning)
        let resumed: AppViewModel
        if relaunch {
            local.cancelOwnedTasks()
            let restoredStore = RemoteMachineStore(session: session, defaults: defaults)
            resumed = self.makeModel(
                directory: directory, store: restoredStore, process: core, defaults: defaults, apiSession: session)
            resumed.start()
        } else {
            resumed = local
        }
        defer { resumed.cancelOwnedTasks() }
        await resumed.startupRefreshTask?.value
        #expect(resumed.isTunEnabled)
        #expect(resumed.isRemoteOnly)
        #expect(!core.isRunning)
        await resumed.setAppMode(.local)
        await resumed.startupLatencyTask?.value
        await resumed.providerRefreshTask?.value
        #expect(!resumed.showsDashboard)
        #expect(core.isRunning == running)
        #expect(resumed.autoStartTask == nil)
        #expect(resumed.configService.selectedConfig?.lastPathComponent == "Resume.yaml")
        #expect(resumed.currentMode == .direct)
        if running {
            let client = try resumed.clientOrThrow()
            let runtime: ConfigSnapshot = try await client.request(.getConfigs)
            #expect(runtime.mixedPort == 8111)
        }
        #expect(resumed.settingsMixedPort == "8111")
        #expect(!resumed.isTunEnabled)
        #expect(DashboardStub.requests.withLock { $0.contains("PUT /proxies/Auto") } == running)
        #expect(defaults.data(forKey: resumed.suspendedLocalSessionKey) == nil)
    }

    private func checkRemoteEdits(_ model: AppViewModel) async throws {
        let localPort = model.settingsMixedPort
        model.editRemotePort(.mixed, text: "65536")
        await model.applyProxyPorts()
        #expect(model.settingsErrorMessage != nil)
        #expect(DashboardStub.patches.withLock { $0.isEmpty })
        model.editRemotePort(.mixed, text: "9000")
        await model.refreshFromAPI(includeSlowCalls: false)
        #expect(model.remotePortText(.mixed) == "9000")
        await model.applyProxyPorts()
        #expect(model.remoteConfig?.mixedPort == 9000)
        #expect(model.remotePortEdits.isEmpty)
        #expect(model.settingsMixedPort == localPort)

        #expect(model.isTunEnabled)
        #expect(model.isTunToggleEnabled)
        #expect(model.tunStack == "system")
        await model.toggleTunMode(false)
        #expect(!model.isTunEnabled)
        await model.toggleTunMode(true)
        #expect(model.isTunEnabled)
        await model.selectTunStack("mixed")
        #expect(model.tunStack == "mixed")
        let patches = DashboardStub.patches.withLock { $0 }
        try #require(patches.count == 4)
        #expect(try JSONDecoder().decode([String: Int].self, from: patches[0]) == ["mixed-port": 9000])
        #expect(try JSONDecoder().decode([String: [String: Bool]].self, from: patches[1]) == ["tun": ["enable": false]])
        #expect(try JSONDecoder().decode([String: [String: Bool]].self, from: patches[2]) == ["tun": ["enable": true]])
        #expect(try JSONDecoder().decode(ConfigSnapshot.self, from: patches[3]).tun?.stack == "mixed")

        model.editRemotePort(.http, text: "8888")
        model.editRemotePort(.socks, text: "8889")
        model.editRemotePort(.redir, text: "8890")
        model.editRemotePort(.tproxy, text: "8891")
        await model.proxyPortsAutoSaveTask?.value
        let saved = try #require(DashboardStub.patches.withLock { $0.last })
        let expected = ["port": 8888, "socks-port": 8889, "redir-port": 8890, "tproxy-port": 8891]
        #expect(try JSONDecoder().decode([String: Int].self, from: saved) == expected)
        #expect(model.remotePortEdits.isEmpty)
    }

    @Test func `remote reload and restart never use a local path or replay a restart`() async throws {
        let key = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: key))
        defer { defaults.removePersistentDomain(forName: key) }
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [DashboardStub.self]
        let session = URLSession(configuration: config)
        defer { session.invalidateAndCancel() }
        let directory = WorkingDirectoryManager(homeDirectory: FileManager.default.temporaryDirectory
            .appendingPathComponent(key))
        let store = RemoteMachineStore(session: session, defaults: defaults)
        store.startupMode = .dashboard
        let model = self.makeModel(directory: directory, store: store)
        defer { model.cancelOwnedTasks() }
        model.start()
        #expect(!model.canPerformRemoteCoreAction)
        let machine = RemoteMachine(
            name: "Router",
            host: "router.test",
            port: 443,
            secret: "test-secret",
            useHTTPS: true)
        store.addMachine(machine)
        model.activateRemoteDashboard(machine)
        model.startupRefreshTask?.cancel()
        model.apiClient = MihomoAPIService(
            controller: machine.controllerAddress,
            secret: machine.secret,
            session: session)
        await model.refreshFromAPI(includeSlowCalls: false)
        model.editRemotePort(.mixed, text: "9111")
        #expect(!model.canPerformRemoteCoreAction)
        await model.applyProxyPorts()
        #expect(model.remoteConfig?.mixedPort == 9111)
        DashboardStub.requests.withLock { $0.removeAll() }
        try await model.performRemoteCoreAction(.reload)
        let data = DashboardStub.reloadBody.withLock { $0 }
        #expect(try JSONDecoder().decode([String: String].self, from: data) == ["path": ""])
        #expect(model.remoteConfig?.mixedPort == 7777)
        #expect(model.ruleItems.first?.payload == "example.test")
        #expect(!model.isCoreActionProcessing)

        try await model.performRemoteCoreAction(.restart)
        let calls = DashboardStub.requests.withLock { $0 }
        #expect(calls.filter { $0 == "PUT /configs" }.count == 1)
        #expect(calls.filter { $0 == "POST /restart" }.count == 1)
        #expect(calls.filter { $0 == "GET /version" }.count == 2)
        #expect(!calls.contains("PATCH /configs"))
        #expect(model.canPerformRemoteCoreAction)
        #expect(model.isRuntimeRunning)
        #expect(model.apiStatus == .healthy)
        #expect(!FileManager.default.fileExists(atPath: directory.coreDirectoryURL.path))

        DashboardStub.rejectRestart.withLock { $0 = true }
        defer { DashboardStub.rejectRestart.withLock { $0 = false } }
        do {
            try await model.performRemoteCoreAction(.restart)
            Issue.record("Expected an unsupported restart error")
        } catch APIError.statusCode(405, _) {}
        #expect(model.canSwitchMachine)
        #expect(model.coreActionState == .idle)
    }

    @Test func `dashboard starts without core and uses remote API`() async throws {
        let key = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: key))
        defer { defaults.removePersistentDomain(forName: key) }
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [DashboardStub.self]
        let session = URLSession(configuration: config)
        defer { session.invalidateAndCancel() }
        let directory = WorkingDirectoryManager(homeDirectory: FileManager.default.temporaryDirectory
            .appendingPathComponent(key))
        let store = RemoteMachineStore(session: session, defaults: defaults)
        store.startupMode = .dashboard
        let model = self.makeModel(directory: directory, store: store)
        defer { model.cancelOwnedTasks() }
        model.start()
        #expect(model.needsRemoteMachine)
        #expect(!model.shouldPresentInitialNoCoreSetupGuide())
        #expect(model.configDirectoryMonitor == nil)
        #expect(!model.isSSIDStrategyMonitoring)
        #expect(!model.isNetworkReachabilityMonitoring)
        #expect(model.autoStartTask == nil)
        #expect(model.apiClient == nil)
        #expect(throws: APIError.self) { try model.clientOrThrow() }
        #expect(model.availableTabs == [.proxy, .system])
        #expect(!FileManager.default.fileExists(atPath: directory.coreDirectoryURL.path))

        let machine = RemoteMachine(
            name: "Router",
            host: "router.test",
            port: 443,
            secret: "test-secret",
            useHTTPS: true)
        store.addMachine(machine)
        model.activateRemoteDashboard(machine)
        model.startupRefreshTask?.cancel()
        model.apiClient = MihomoAPIService(
            controller: machine.controllerAddress,
            secret: machine.secret,
            session: session)
        DashboardStub.requests.withLock { $0.removeAll() }
        DashboardStub.patches.withLock { $0.removeAll() }
        await model.refreshFromAPI(includeSlowCalls: true)
        #expect(model.availableTabs == RootTab.allCases)
        #expect(model.ruleItems.first?.payload == "example.test")
        #expect(model.ruleProviders["Sites"] != nil)
        #expect(model.proxyProvidersDetail["Nodes"] != nil)
        #expect(model.logsStreamLevelFilter() == "debug")
        #expect(model.remoteConfig?.mixedPort == 7777)
        #expect(model.boolValue(for: .ipv6))
        #expect(model.apiStatus == .healthy)
        #expect(model.currentMode == .global)
        #expect(model.version == "v1.19.32")
        #expect(model.proxyGroups.first?.all == ["A", "B"])
        #expect(model.isTunEnabled)
        #expect(model.isTunToggleEnabled)
        #expect(model.settingsMixedPort != "7777")
        let api = try model.clientOrThrow()
        let streams: [Endpoint] = [.traffic, .memory, .connections(interval: 1000), .logs(level: "debug")]
        for endpoint in streams {
            let task = try api.makeWebSocketTask(for: endpoint)
            let request = try #require(task.originalRequest)
            #expect(request.url?.scheme == "wss")
            #expect(request.url?.host == machine.host)
            #expect(request.url?.path == endpoint.path)
            #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer test-secret")
            task.cancel()
        }
        await model.switchProxy(group: "Auto", target: "B")
        await model.closeConnection(id: "abc")
        await model.closeAllConnections()
        await model.toggleSystemProxy(true)
        await model.applyProxyPorts()
        #expect(!model.isSystemProxyEnabled)
        let calls = DashboardStub.requests.withLock { $0 }
        #expect(calls.contains("PUT /proxies/Auto"))
        #expect(calls.contains("DELETE /connections/abc"))
        #expect(calls.contains("DELETE /connections"))
        #expect(calls.contains("GET /rules"))
        #expect(!calls.contains("PATCH /configs"))
        try await self.checkRemoteEdits(model)
        await model.applyEditableCoreSetting(.logLevel, to: "warning")
        #expect(DashboardStub.requests.withLock { $0.filter { $0 == "PATCH /configs" }.count } == 6)
        #expect(model.isTunEnabled)
        #expect(model.settingsMixedPort != "7777")
        await model.switchToMachineTarget(.local)
        #expect(model.controller == machine.controllerAddress)
        model.controllerSecret = "wrong"
        await model.refreshFromAPI(includeSlowCalls: false)
        #expect(model.dashboardError == model.tr("ui.dashboard.auth_failed"))

        model.pendingTrafficPayload = Data(#"{"up":2048,"down":4096}"#.utf8)
        model.flushPendingTrafficSnapshotIfNeeded(immediately: true)
        #expect(model.isRuntimeRunning)
        #expect(model.menuBarSpeedLines.up == model.compactMenuBarRate(2048) + "↑")
        #expect(model.menuBarSpeedLines.down == model.compactMenuBarRate(4096) + "↓")

        model.editRemotePort(.socks, text: "8888")
        store.removeMachine(id: machine.id)
        model.activateRemoteDashboard(nil)
        #expect(model.remotePortEdits.isEmpty)
        #expect(model.proxyPortsAutoSaveTask == nil)
        #expect(!model.isTunEnabled)
        #expect(model.tunStack == nil)
        #expect(model.needsRemoteMachine)
        #expect(model.apiClient == nil)
        #expect(model.controllerSecret == nil)
        #expect(model.proxyGroups.isEmpty)
        #expect(model.remoteConfig == nil)
        #expect(model.ruleItems.isEmpty)
        #expect(model.logsStreamLevelFilter() != "debug")
    }

    @Test func `attached menus fit the content within compact bounds`() {
        func measure(_ title: String, subtitle: String? = nil) -> CGSize {
            let menu = AttachedMenuSurface {
                AttachedPopoverMenuItem(title: title, subtitle: subtitle) {}
            }
            return NSHostingView(rootView: menu).fittingSize
        }

        let short = measure("Tokyo")
        let address = measure("Tokyo", subtitle: "backup-remote-controller.production-east.example.com:9443")
        let longest = measure(String(repeating: "Long title ", count: 20))
        #expect(short.width == 208)
        #expect(short.height == MenuBarLayoutTokens.proxyGroupRowHeight + 2 * MenuBarLayoutTokens.space6)
        #expect(address.width > short.width && address.width < longest.width)
        #expect(address.height > short.height)
        #expect(longest.width == 560)
        #expect(longest.height == short.height)
    }

    @Test func `offscreen nodes size the menu regardless of list order`() {
        func measure(_ nodes: [String], types: [String: String] = [:]) -> CGSize {
            let menu = AttachedMenuSurface {
                FrozenPopoverNodesList(nodes: nodes, types: types, emptyText: "-") { _ in
                    EmptyView()
                } row: { name in
                    AttachedPopoverMenuItem(title: name) {}
                }
            }
            return NSHostingView(rootView: menu).fittingSize
        }

        let short = (1...200).map { "HK \($0)" }
        let name = "香港 01 · 深港专线 · Streaming & Gaming"
        let wide = measure(short + [name])
        #expect(wide.width > measure(short).width)
        #expect(wide == measure([name] + short))
        #expect(wide.width < measure(short + [name], types: [name: "Shadowsocks"]).width)
        #expect(wide.height == 480)
    }

    @Test func `machine manager grows with its rows and caps long lists`() throws {
        let key = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: key))
        defer { defaults.removePersistentDomain(forName: key) }
        let directory = WorkingDirectoryManager(homeDirectory: FileManager.default.temporaryDirectory
            .appendingPathComponent(key))
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [DashboardStub.self]
        let store = RemoteMachineStore(session: URLSession(configuration: config), defaults: defaults)
        defer { store.stopPeriodicConnectivityChecks() }
        let app = self.makeModel(directory: directory, store: store, defaults: defaults)

        func measure(_ count: Int) -> CGSize {
            store.machines = (0..<count).map { index in
                RemoteMachine(name: "Server \(index)", host: String(repeating: "long.", count: 20) + "test")
            }
            let manager = RemoteMachineManagerView(store: store, localControllerDisplay: "localhost:9090") { _ in }
                .environmentObject(app)
            return NSHostingView(rootView: manager).fittingSize
        }

        let one = measure(1)
        let full = measure(6)
        #expect(one.width == MenuBarLayoutTokens.panelWidth)
        #expect(full.height > one.height)
        #expect(measure(20) == full)
    }

    @Test func `settings viewport matches the rendered rows`() throws {
        let key = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: key))
        defer { defaults.removePersistentDomain(forName: key) }
        let directory = WorkingDirectoryManager(homeDirectory: FileManager.default.temporaryDirectory
            .appendingPathComponent(key))
        let store = RemoteMachineStore(session: .shared, defaults: defaults)
        let app = self.makeModel(directory: directory, store: store, defaults: defaults)
        for layout in [
            SettingsLayout(local: true, hasConfig: true),
            SettingsLayout(local: false, hasConfig: true),
            SettingsLayout(local: false, hasConfig: false),
        ] {
            let settings = SystemTabView(showRemoteMachineManager: .constant(false), layout: layout)
                .environmentObject(app)
                .environmentObject(store)
                .frame(width: MenuBarLayoutTokens.panelWidth - 2 * MenuBarLayoutTokens.panelInset)
            #expect(NSHostingView(rootView: settings).fittingSize.height == layout.contentHeight)
        }
    }

    @Test func `list tabs share settings height before and after a changing proxy page`() async throws {
        let key = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: key))
        defer { defaults.removePersistentDomain(forName: key) }
        let directory = WorkingDirectoryManager(homeDirectory: FileManager.default.temporaryDirectory
            .appendingPathComponent(key))
        let store = RemoteMachineStore(session: .shared, defaults: defaults)
        let app = self.makeModel(directory: directory, store: store, defaults: defaults)
        let layout = PopoverLayoutModel(maxPanelHeight: 950)
        app.activeMenuTab = .rules
        let root = MenuBarRootView()
            .environmentObject(app)
            .environmentObject(app.proxyStore)
            .environmentObject(app.trafficStore)
            .environmentObject(app.logsStore)
            .environmentObject(app.connectionsStore)
            .environmentObject(store)
            .environmentObject(layout)
            .defaultAppStorage(defaults)
        let panel = NSPanel(
            contentRect: CGRect(x: 0, y: 0, width: MenuBarLayoutTokens.panelWidth, height: layout.resolvedPanelHeight),
            styleMask: [.borderless], backing: .buffered, defer: false)
        let view = NSHostingView(rootView: root)
        panel.contentView = view
        defer { panel.contentView = nil }

        func height(_ tab: RootTab) async -> CGFloat {
            app.activeMenuTab = tab
            view.layoutSubtreeIfNeeded()
            await Task.yield()
            view.layoutSubtreeIfNeeded()
            return layout.resolvedPanelHeight
        }

        let first = await height(.rules)
        let settings = await height(.system)
        #expect(first == settings)
        let empty = await height(.proxy)
        let rows = (0..<5).map { ProxyGroup(name: "Group \($0)", all: ["Tokyo"]) }
        app.proxyStore.proxyGroups = [rows[0]]
        let single = await height(.proxy)
        app.proxyStore.proxyGroups = rows
        let groups = await height(.proxy)
        #expect(groups > empty)
        #expect(groups - single == 4 * MenuBarLayoutTokens.proxyGroupRowHeight)
        app.proxyStore.proxyProvidersDetail = try ["Provider": JSONDecoder().decode(
            ProviderDetail.self, from: Data("{}".utf8))]
        let providers = await height(.proxy)
        #expect(providers > groups)
        #expect(providers != settings)
        for tab in [RootTab.logs, .connections, .rules] {
            let value = await height(tab)
            #expect(value == settings)
        }
    }
}
