import Foundation
import os
import SwiftUI
import Testing
@testable import ClashBar

@MainActor
private final class SimulatedSystemProxy: SystemProxyControlling {
    var host = "127.0.0.1"
    var ports = SystemProxyPorts.disabled
    var failuresRemaining = 0
    var writes = 0
    var clears = 0
    var onEnable: (() -> Void)?
    var dropWriteReply = false
    var verificationFails = false
    var cancelAuthorization = false
    var exceptionInstallRequests = 0

    func apply(enabled: Bool, host: String, ports: SystemProxyPorts) async throws {
        if self.cancelAuthorization { throw SystemProxyServiceError.helperAuthorizationCancelled }
        self.writes += 1
        self.host = host
        self.ports = enabled ? ports : .disabled
        if enabled { self.onEnable?() }
        if enabled, self.dropWriteReply {
            throw UnconfirmedProxyWrite(cause: SystemProxyServiceError.helperConnectionFailed("offline"))
        }
    }

    func restoreIfDisabled(host: String, ports: SystemProxyPorts) async throws -> Bool {
        guard !self.ports.hasEnabledPort else { return false }
        try await self.apply(enabled: true, host: host, ports: ports)
        return true
    }

    func clearMatching(host: String, ports: SystemProxyPorts) async throws -> Bool {
        self.clears += 1
        if self.failuresRemaining > 0 {
            self.failuresRemaining -= 1
            throw SystemProxyServiceError.helperOperationFailed("offline")
        }
        guard self.host == host, self.ports == ports else { return false }
        self.ports = .disabled
        return true
    }

    nonisolated func clearBlocking(host: String, ports: SystemProxyPorts, timeout: TimeInterval) -> Bool? {
        nil
    }

    func isConfigured(host: String, ports: SystemProxyPorts) async throws -> Bool {
        if self.verificationFails { throw SystemProxyServiceError.helperConnectionFailed("offline") }
        return self.host == host && self.ports == ports
    }

    func isEnabled() async -> Bool { self.ports.hasEnabledPort }
    func readActiveDisplay() async -> String? { self.ports.primaryPort.map { "\(self.host):\($0)" } }
    func readExceptionsList() async -> [String] { [] }
    func setExceptionsList(_ exceptions: [String], installIfNeeded: Bool) async {
        if installIfNeeded { self.exceptionInstallRequests += 1 }
    }

    func readHelperHealthSnapshot() async -> SystemProxyHelperHealthSnapshot {
        .init(helperInstalled: true, processRunning: true, failureReason: nil, rawMessage: nil)
    }
}

private struct SimulatedTunPermissions: TunPermissionChecking {
    func validateCurrentPermissions(binaryPath: String) throws {}
    func grantPermissions(binaryPath: String) async throws { Issue.record("Unexpected permission request") }
}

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
    static let captivePortal = OSAllocatedUnfairLock(initialState: false)
    static let directFailures = OSAllocatedUnfairLock(initialState: 0)
    static let groupFailures = OSAllocatedUnfairLock(initialState: 0)
    static let ignoredPatches = OSAllocatedUnfairLock(initialState: 0)
    static let acceptReload = OSAllocatedUnfairLock(initialState: false)
    static let stopOnVersion = OSAllocatedUnfairLock<ManagedTestCore?>(initialState: nil)
    static let stopOnReload = OSAllocatedUnfairLock<ManagedTestCore?>(initialState: nil)
    static let uiPages = OSAllocatedUnfairLock(initialState: [String: String]())
    static let emptyConfig = OSAllocatedUnfairLock(initialState: false)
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
        if Self.emptyConfig.withLock({ $0 }) { return "{}" }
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
        if authorized, operation == "GET /version" {
            Self.stopOnVersion.withLock { $0?.stopImmediately() }
        }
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
            let ignored = Self.ignoredPatches.withLock { remaining in
                guard remaining > 0 else { return false }
                remaining -= 1
                return true
            }
            if !ignored { Self.patches.withLock { $0.append(data) } }
        }
        var status = authorized || operation == "GET /subscription.yaml" ? 200 : 401
        let loginPage = Self.captivePortal.withLock { $0 }
        if operation == "GET /generate_204" { status = loginPage ? 200 : 204 }
        if operation == "GET /hotspot-detect.html" { status = 200 }
        if operation == "GET /proxies/DIRECT/delay" || operation == "GET /group/Auto/delay" {
            let failures = operation == "GET /proxies/DIRECT/delay" ? Self.directFailures : Self.groupFailures
            if failures.withLock({ count in
                guard count > 0 else { return false }
                count -= 1
                return true
            }) { status = 504 }
        }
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
        let isUI = url.path == "/ui" || url.path.hasPrefix("/ui/")
        let page = Self.uiPages.withLock { $0[url.absoluteString] }
        if isUI { status = token == nil && page != nil ? 200 : 404 }
        let body = page ?? self.responseBody(operation, loginPage: loginPage)
        guard let response = HTTPURLResponse(
            url: url,
            statusCode: status,
            httpVersion: nil,
            headerFields: isUI ? ["Content-Type": "text/html; charset=utf-8"] : nil) else { return }
        self.client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        self.client?.urlProtocol(self, didLoad: Data(body.utf8))
        self.client?.urlProtocolDidFinishLoading(self)
    }

    private func responseBody(_ operation: String, loginPage: Bool) -> String {
        switch operation {
        case "PUT /proxies/Login": "<!DOCTYPE html><html>Login</html>"
        case "GET /generate_204", "GET /hotspot-detect.html": loginPage ? "<body>Login</body>" : ""
        case "GET /proxies/DIRECT/delay": #"{"delay":18}"#
        case "GET /subscription.yaml": "proxy-groups: []"
        case "GET /group/Auto/delay": #"{"A":35}"#
        case "GET /group/Game/delay": #"{"B":22}"#
        case "PUT /configs": ""
        case "POST /upgrade", "POST /restart": #"{"status":"ok"}"#
        case "GET /version": #"{"version":"v1.19.32","meta":true}"#
        case "GET /configs": self.configResponse()
        case "GET /providers/proxies": #"{"providers":{"Nodes":{"name":"Nodes","vehicleType":"HTTP"}}}"#
        case "GET /providers/rules": #"{"providers":{"Sites":{"name":"Sites"}}}"#
        case "GET /rules": #"{"rules":[{"type":"DOMAIN","payload":"example.test","proxy":"Auto"}]}"#
        case "GET /proxies": #"{"proxies":{"Auto":{"name":"Auto","type":"Selector","now":"A","all":["A","B"]}}}"#
        default: "{}"
        }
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
        try #require(model.statusBarDisplayMode == .iconOnly && !model.isPanelPresented)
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
            await model.handleUnexpectedCoreExit(1)
            #expect(model.statusText == "Running")
            await model.runRefresh {
                core.stopImmediately()
                await model.handleUnexpectedCoreExit(9)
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

    private func withManagedProxy(
        canStop: Bool = true,
        _ test: (AppViewModel, ManagedTestCore, SimulatedSystemProxy) async throws -> Void) async throws
    {
        let core = ManagedTestCore(canStop: canStop)
        try await self.withStubModel(process: core) { model in
            let proxy = try #require(model.systemProxyService as? SimulatedSystemProxy)
            let folder = try #require(model.ensureConfigDirectoryAvailable())
            let saved = LocalConfigRevision(name: "A.yaml", data: Data(self.workingYAML.utf8))
            try saved.data.write(to: folder.appendingPathComponent(saved.name))
            try model.workingDirectoryManager.saveLastGoodConfig(saved)
            model.reloadConfigFileList()
            model.ensureAPIClient()
            model.mihomoBinaryPath = "/offline/simulated"
            model.lastCoreFailureAlertKey = "core-process-terminated"
            model.lastCoreFailureAlertAt = Date()
            proxy.ports = .init(httpPort: 8080, httpsPort: 8080, socksPort: 8080)
            model.managedSystemProxy = ManagedProxyTarget(host: proxy.host, ports: proxy.ports)
            model.isSystemProxyEnabled = true
            model.isTunEnabled = true
            DashboardStub.patches.withLock { $0.removeAll() }
            defer { DashboardStub.patches.withLock { $0.removeAll() } }
            try await test(model, core, proxy)
        }
    }

    @Test func `managed proxy is released on exit even when the UI missed the enable`() async throws {
        try await self.withManagedProxy { model, core, proxy in
            model.isSystemProxyEnabled = false
            proxy.failuresRemaining = 1
            core.stopImmediately()
            await model.handleUnexpectedCoreExit(9)
            #expect(proxy.clears == 2)
            #expect(proxy.ports == .disabled)
            #expect(model.managedSystemProxy == nil)
            #expect(!model.isTunEnabled)
            #expect(model.pendingCoreFeatureRecoveryState?.systemProxyEnabled == true)
            #expect(model.pendingCoreFeatureRecoveryState?.tunEnabled == true)
            await model.restoreCoreFeaturesAfterStartupIfNeeded()
            #expect(proxy.writes == 0)
            #expect(DashboardStub.patches.withLock { $0.isEmpty })
            await model.startCore()
            #expect(model.canUseController)
            #expect(model.isTunEnabled)
            #expect(model.managedSystemProxy?.ports == proxy.ports)
            #expect(proxy.ports.hasEnabledPort)
            #expect(model.pendingCoreFeatureRecoveryState == nil)
        }
    }

    @Test func `managed proxy cleanup failure leaves the old child serving traffic`() async throws {
        try await self.withManagedProxy { model, core, proxy in
            proxy.failuresRemaining = 3
            model.lastCoreFailureAlertKey = "core-restart-failed"
            await model.restartCore()
            await model.stopCore()
            #expect(model.canUseController)
            #expect(core.launches.withLock { $0.isEmpty })
            #expect(model.isTunEnabled)
            #expect(model.isSystemProxyEnabled)
            #expect(model.managedSystemProxy?.ports == proxy.ports)
            #expect(model.systemProxyOpenFailureHint != nil)
        }
    }

    @Test func `managed proxy recovery never replaces another application proxy`() async throws {
        try await self.withManagedProxy { model, core, proxy in
            core.stopImmediately()
            await model.handleUnexpectedCoreExit(9)
            proxy.host = "other.example"
            proxy.ports = .init(httpPort: 8888, httpsPort: 8888, socksPort: nil)
            await model.startCore()
            #expect(model.canUseController)
            #expect(proxy.writes == 0)
            #expect(proxy.host == "other.example")
            #expect(proxy.ports.httpPort == 8888)
            #expect(model.managedSystemProxy == nil)
            #expect(model.pendingCoreFeatureRecoveryState == nil)
        }
    }

    @Test func `managed proxy no longer matching at exit loses recovery rights`() async throws {
        try await self.withManagedProxy { model, core, proxy in
            proxy.host = "other.example"
            core.stopImmediately()
            await model.handleUnexpectedCoreExit(9)
            #expect(proxy.ports.httpPort == 8080)
            #expect(model.managedSystemProxy == nil)
            #expect(model.pendingCoreFeatureRecoveryState?.systemProxyEnabled == false)
            #expect(model.pendingCoreFeatureRecoveryState?.tunEnabled == true)
        }
    }

    @Test func `managed proxy late enable is undone after the child disappears`() async throws {
        try await self.withManagedProxy { model, core, proxy in
            proxy.onEnable = { core.stopImmediately() }
            await #expect(throws: CancellationError.self) {
                try await model.applySystemProxy(enabled: true, host: proxy.host, ports: proxy.ports)
            }
            #expect(model.managedSystemProxy == nil)
            #expect(proxy.ports == .disabled)
        }
    }

    @Test func `managed proxy and TUN return on the verified rollback child`() async throws {
        try await self.withManagedProxy { model, core, proxy in
            let folder = try #require(model.ensureConfigDirectoryAvailable())
            let candidate = self.workingYAML.replacingOccurrences(of: "local-test", with: "wrong")
            try Data(candidate.utf8).write(to: folder.appendingPathComponent("B.yaml"))
            model.reloadConfigFileList()
            await model.selectConfigFile(named: "B.yaml")
            #expect(core.launches.withLock { $0 } == ["B.yaml", "A.yaml"])
            #expect(model.canUseController)
            #expect(model.isTunEnabled)
            #expect(proxy.clears == 1)
            #expect(proxy.writes == 1)
            #expect(model.managedSystemProxy?.ports == proxy.ports)
            #expect(proxy.ports.primaryPort == model.mixedPort)
            #expect(try model.workingDirectoryManager.readLastGoodConfig()?.name == "A.yaml")
        }
    }

    @Test func `managed proxy remains detached if startup and rollback both fail`() async throws {
        try await self.withManagedProxy { model, core, proxy in
            let folder = try #require(model.ensureConfigDirectoryAvailable())
            let bad = Data((self.workingYAML + "# launch-error").utf8)
            let saved = LocalConfigRevision(name: "A.yaml", data: bad)
            try model.workingDirectoryManager.saveLastGoodConfig(saved)
            try bad.write(to: folder.appendingPathComponent("A.yaml"))
            try bad.write(to: folder.appendingPathComponent("B.yaml"))
            model.reloadConfigFileList()
            model.lastCoreFailureAlertKey = "core-restart-failed"
            await model.selectConfigFile(named: "B.yaml")
            #expect(core.launches.withLock { $0 } == ["B.yaml", "A.yaml"])
            #expect(!model.canUseController)
            #expect(!model.isTunEnabled)
            #expect(proxy.ports == .disabled)
            #expect(proxy.writes == 0)
            #expect(model.pendingCoreFeatureRecoveryState?.systemProxyEnabled == true)
            #expect(model.pendingCoreFeatureRecoveryState?.tunEnabled == true)
            #expect(try model.workingDirectoryManager.readLastGoodConfig() == saved)
        }
    }

    @Test func `managed proxy is restored when the old process cannot stop`() async throws {
        try await self.withManagedProxy(canStop: false) { model, core, proxy in
            await model.stopCore()
            #expect(core.isRunning)
            #expect(proxy.clears == 1)
            #expect(proxy.writes == 1)
            #expect(model.managedSystemProxy?.ports == proxy.ports)
            #expect(model.isTunEnabled)
            #expect(model.pendingCoreFeatureRecoveryState == nil)
        }
    }

    @Test func `managed proxy cleanup failure identifies the affected endpoint and keeps ownership`() async throws {
        try await self.withManagedProxy { model, core, proxy in
            proxy.failuresRemaining = 2
            core.stopImmediately()
            await model.handleUnexpectedCoreExit(1)
            #expect(proxy.clears == 2)
            #expect(model.startupErrorMessage?.contains("127.0.0.1:8080") == true)
            #expect(model.managedSystemProxy != nil)
            #expect(!model.isTunEnabled)
            await model.stopCore()
            #expect(proxy.ports == .disabled)
            #expect(model.managedSystemProxy == nil)
        }
    }

    @Test func `managed proxy and TUN recovery wait for connectivity and respect missing permissions`() async throws {
        try await self.withManagedProxy { model, _, proxy in
            await model.stopCore()
            let patches = DashboardStub.patches.withLock { $0 }
            let patch = try #require(patches.last)
            let body = try JSONDecoder().decode([String: [String: Bool]].self, from: patch)
            #expect(body["tun"]?["enable"] == false)
            model.networkReachabilityStatus = .offline
            await model.startCore()
            #expect(!model.isTunEnabled)
            #expect(proxy.ports == .disabled)
            #expect(model.pendingCoreFeatureRecoveryState?.systemProxyEnabled == true)
            model.networkReachabilityStatus = .online
            model.mihomoBinaryPath = "-"
            await model.restoreCoreFeaturesAfterStartupIfNeeded()
            #expect(model.isSystemProxyEnabled)
            #expect(!model.isTunEnabled)
            #expect(model.pendingCoreFeatureRecoveryState?.tunEnabled == true)
            #expect(model.pendingCoreFeatureRecoveryState?.systemProxyEnabled == false)
        }
    }

    @Test func `managed proxy cleanup during remote preview leaves remote state alone`() async throws {
        try await self.withManagedProxy { model, core, proxy in
            let remote = RemoteMachine(name: "Preview", host: "router.test")
            model.remoteMachineStore.addMachine(remote)
            model.remoteMachineStore.selectTarget(.remote(remote))
            try #require(model.showsDashboard)
            model.controller = remote.controllerAddress
            core.stopImmediately()
            await model.handleUnexpectedCoreExit(9)
            #expect(proxy.ports == .disabled)
            #expect(model.statusText == "Running")
            #expect(model.controller == remote.controllerAddress)
            #expect(model.isTunEnabled)
            #expect(DashboardStub.patches.withLock { $0.isEmpty })
        }
    }

    @Test func `managed proxy write is verified after a lost reply without replay`() async throws {
        try await self.withManagedProxy { model, core, proxy in
            let ports = proxy.ports
            _ = try await model.releaseManagedSystemProxy()
            proxy.dropWriteReply = true
            let applied = try await model.applySystemProxy(
                enabled: true, host: proxy.host, ports: ports, onlyIfDisabled: true)
            #expect(applied)
            #expect(proxy.writes == 1)
            #expect(model.managedSystemProxy?.ports == ports)
            core.stopImmediately()
            await model.handleUnexpectedCoreExit(9)
            #expect(proxy.ports == .disabled)
            #expect(model.defaults.data(forKey: model.managedSystemProxyKey) == nil)
        }
    }

    @Test func `managed proxy interrupted writes are cleaned even if verification fails`() async throws {
        try await self.withManagedProxy { model, _, proxy in
            let ports = proxy.ports
            _ = try await model.releaseManagedSystemProxy()
            proxy.dropWriteReply = true
            proxy.verificationFails = true
            await #expect(throws: SystemProxyServiceError.self) {
                try await model.applySystemProxy(enabled: true, host: proxy.host, ports: ports)
            }
            #expect(proxy.writes == 1)
            #expect(proxy.ports == .disabled)
            #expect(model.managedSystemProxy == nil)
        }
    }

    @Test func `managed proxy background exceptions never request installation`() async throws {
        try await self.withManagedProxy { model, _, proxy in
            try await model.applyCurrentSystemProxyExceptionsIfNeeded()
            #expect(proxy.exceptionInstallRequests == 0)
        }
    }

    @Test func `managed proxy port migration restores only the new listener`() async throws {
        try await self.withManagedProxy { model, _, proxy in
            await model.syncSystemProxyPortIfNeeded(shouldSync: true, previousPorts: proxy.ports)
            #expect(proxy.ports.primaryPort == 7777)
            #expect(model.managedSystemProxy?.ports == proxy.ports)
            #expect(model.isSystemProxyEnabled)
            #expect(proxy.clears == 1)
            #expect(proxy.writes == 1)
        }
    }

    @Test func `managed proxy port migration releases the obsolete port if the helper disappears`() async throws {
        try await self.withManagedProxy { model, _, proxy in
            proxy.cancelAuthorization = true
            await model.syncSystemProxyPortIfNeeded(shouldSync: true, previousPorts: proxy.ports)
            #expect(proxy.ports == .disabled)
            #expect(model.managedSystemProxy == nil)
            #expect(!model.isSystemProxyEnabled)
        }
    }

    @Test func `managed proxy port migration leaves a replacement proxy untouched`() async throws {
        try await self.withManagedProxy { model, _, proxy in
            proxy.host = "other.example"
            await model.syncSystemProxyPortIfNeeded(shouldSync: true, previousPorts: proxy.ports)
            #expect(proxy.host == "other.example")
            #expect(proxy.writes == 0)
            #expect(model.managedSystemProxy == nil)
        }
    }

    @Test func `managed proxy cancellation leaves the previously installed target intact`() async throws {
        try await self.withManagedProxy { model, core, proxy in
            let before = proxy.ports
            proxy.cancelAuthorization = true
            await #expect(throws: SystemProxyServiceError.self) {
                try await model.applySystemProxy(
                    enabled: true, host: proxy.host, ports: .init(httpPort: 7890, httpsPort: 7890, socksPort: nil))
            }
            #expect(core.isRunning)
            #expect(proxy.writes == 0)
            #expect(proxy.clears == 0)
            #expect(model.managedSystemProxy?.ports == before)
            #expect(proxy.ports == before)
        }
    }

    @Test func `managed proxy timed out at shutdown remains recoverable on next launch`() async throws {
        try await self.withManagedProxy { model, core, proxy in
            model.hasStartedLocalSession = true
            model.shutdownForTermination()
            #expect(!core.isRunning)
            #expect(!model.defaults.bool(forKey: model.systemProxyEnabledOnQuitKey))
            let record = try #require(model.decodeFromDefaults(
                ManagedProxyTarget.self, key: model.managedSystemProxyKey))
            #expect(record.ports == proxy.ports)
            model.managedSystemProxy = record
            await model.recoverFeaturesAfterCoreExit()
            #expect(proxy.ports == .disabled)
            #expect(model.defaults.data(forKey: model.managedSystemProxyKey) == nil)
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

    private func withStartupModel(_ test: (AppViewModel, ManagedTestCore) async throws -> Void) async throws {
        let core = ManagedTestCore(running: false)
        try await self.withStubModel(process: core) { model in
            let file = try #require(model.ensureConfigDirectoryAvailable()).appendingPathComponent("A.yaml")
            try Data(self.workingYAML.utf8).write(to: file)
            model.reloadConfigFileList()
            model.lastCoreFailureAlertKey = "core-start-failed"
            model.lastCoreFailureAlertAt = Date()
            try await test(model, core)
        }
    }

    @Test func `startup retries a temporarily unavailable controller without switching files`() async throws {
        try await self.withStartupModel { model, core async throws in
            DashboardStub.restarting.withLock { $0 = true }
            defer { DashboardStub.restarting.withLock { $0 = false } }
            await model.startCore()
            #expect(model.canUseController)
            #expect(core.launches.withLock { $0 } == ["A.yaml"])
            #expect(try model.workingDirectoryManager.readLastGoodConfig()?.name == "A.yaml")
        }
    }

    @Test func `an empty controller response cannot become a recovery point`() async throws {
        try await self.withStartupModel { model, core async throws in
            DashboardStub.emptyConfig.withLock { $0 = true }
            defer { DashboardStub.emptyConfig.withLock { $0 = false } }
            await model.startCore()
            #expect(!core.isRunning)
            #expect(model.statusText == "Failed")
            #expect(try model.workingDirectoryManager.readLastGoodConfig() == nil)
        }
    }

    @Test func `an unverified child that cannot stop never counts as a rollback`() async throws {
        let core = ManagedTestCore(canStop: false, running: false)
        try await self.withStubModel(process: core) { model in
            let folder = try #require(model.ensureConfigDirectoryAvailable())
            let saved = LocalConfigRevision(name: "Z.yaml", data: Data(self.workingYAML.utf8))
            try saved.data.write(to: folder.appendingPathComponent(saved.name))
            try model.workingDirectoryManager.saveLastGoodConfig(saved)
            let candidate = self.workingYAML.replacingOccurrences(of: "local-test", with: "wrong")
            try Data(candidate.utf8).write(to: folder.appendingPathComponent("A.yaml"))
            model.reloadConfigFileList()
            model.lastCoreFailureAlertKey = "core-start-failed"
            model.lastCoreFailureAlertAt = Date()
            await model.startCore()
            #expect(core.isRunning && !model.canUseController)
            #expect(model.statusText == "Failed")
            #expect(model.apiClient == nil)
            #expect(model.startupErrorMessage != nil)
            #expect(model.statusItemBanner == nil)
            #expect(model.selectedConfigName == "A.yaml")
            #expect(core.launches.withLock { $0 } == ["A.yaml"])
            #expect(try model.workingDirectoryManager.readLastGoodConfig() == saved)
        }
    }

    @Test func `cancelling controller startup cannot leave a phantom starting state`() async throws {
        try await self.withStartupModel { model, core async throws in
            DashboardStub.refusedConnections.withLock { $0 = 100 }
            defer { DashboardStub.refusedConnections.withLock { $0 = 0 } }
            let launch = Task { await model.startCore() }
            let deadline = ContinuousClock.now + .seconds(2)
            while !core.isRunning, ContinuousClock.now < deadline {
                await Task.yield()
            }
            #expect(core.isRunning)
            launch.cancel()
            await launch.value
            #expect(!core.isRunning)
            #expect(model.statusText == "Stopped")
            #expect(model.apiClient == nil)
            #expect(!model.isCoreActionProcessing)
            #expect(try model.workingDirectoryManager.readLastGoodConfig() == nil)
        }
    }

    @Test func `a late exit callback cannot undo a completed stop`() async throws {
        try await self.withStubModel { model in
            model.lastCoreFailureAlertKey = "core-process-terminated"
            model.lastCoreFailureAlertAt = Date()
            model.startupErrorMessage = "previous failure"
            await model.stopCore()
            await model.handleUnexpectedCoreExit(9)
            #expect(model.statusText == "Stopped")
            #expect(model.apiStatus == .unknown)
            #expect(model.startupErrorMessage == nil)
        }
    }

    @Test func `startup stops querying a child that exits during the version check`() async throws {
        try await self.withStartupModel { model, core async throws in
            DashboardStub.requests.withLock { $0.removeAll() }
            DashboardStub.stopOnVersion.withLock { $0 = core }
            defer { DashboardStub.stopOnVersion.withLock { $0 = nil } }
            await model.startCore()
            #expect(DashboardStub.requests.withLock { $0 } == ["GET /version"])
            #expect(!model.canUseController)
            #expect(model.statusText == "Failed")
            #expect(try model.workingDirectoryManager.readLastGoodConfig() == nil)
        }
    }

    @Test func `restart preserves the verified session when the old child refuses to stop`() async throws {
        let core = ManagedTestCore(canStop: false)
        try await self.withStubModel(process: core) { model in
            let folder = try #require(model.ensureConfigDirectoryAvailable())
            let saved = LocalConfigRevision(name: "A.yaml", data: Data(self.workingYAML.utf8))
            try saved.data.write(to: folder.appendingPathComponent(saved.name))
            try model.workingDirectoryManager.saveLastGoodConfig(saved)
            let candidate = self.workingYAML.replacingOccurrences(of: "local-test", with: "different")
            try Data(candidate.utf8).write(to: folder.appendingPathComponent("B.yaml"))
            model.reloadConfigFileList()
            model.ensureAPIClient()
            let original = try #require(model.apiClient)
            model.lastCoreFailureAlertKey = "core-restart-failed"
            model.lastCoreFailureAlertAt = Date()
            await model.selectConfigFile(named: "B.yaml")
            #expect(model.selectedConfigName == saved.name)
            #expect(model.canUseController)
            #expect(model.apiClient === original)
            #expect(!model.preserveLocalSettingsOnNextSync)
            #expect(model.controllerSecret == "local-test")
            #expect(core.launches.withLock { $0.isEmpty })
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

    @Test func `ExitIP revision tracks committed config switches only`() async throws {
        try await self.withStubModel { model in
            let folder = try #require(model.ensureConfigDirectoryAvailable())
            for name in ["A.yaml", "B.yaml"] {
                try Data(self.workingYAML.utf8).write(to: folder.appendingPathComponent(name))
            }
            model.reloadConfigFileList()
            await model.selectConfigFile(named: "B.yaml")
            #expect(model.selectedConfigName == "B.yaml")
            #expect(model.proxyStore.selectionRevision == 1)
            await model.selectConfigFile(named: "B.yaml")
            #expect(model.proxyStore.selectionRevision == 1)
        }
    }

    @Test func `ExitIP first visit and tab changes share one in-flight request per site`() async throws {
        try await self.withStubModel { model in
            let calls = OSAllocatedUnfairLock(initialState: [URL]())
            let expected = try #require(ExitIPService.targets(ExitIPService.defaults))
            model.isPanelPresented = true
            model.isSystemProxyEnabled = true
            model.currentMode = .rule
            let panel = NSPanel(
                contentRect: CGRect(x: 0, y: 0, width: 372, height: 140),
                styleMask: [.borderless], backing: .buffered, defer: false)
            defer { panel.contentView = nil }

            @MainActor func openTab() {
                let root = ExitIPSection(store: model.exitIPStore) { url in
                    calls.withLock { $0.append(url) }
                    try? await Task.sleep(for: .milliseconds(350))
                    return .init(result: .unsupported, milliseconds: 42)
                }
                .environmentObject(model)
                .environmentObject(model.proxyStore)
                .defaultAppStorage(model.defaults)
                panel.contentView = NSHostingView(rootView: root)
                panel.contentView?.layoutSubtreeIfNeeded()
            }

            openTab()
            for _ in 0..<60 {
                if calls.withLock({ $0.count }) == expected.count { break }
                try await Task.sleep(for: .milliseconds(25))
            }
            #expect(Set(calls.withLock { $0 }) == Set(expected))
            panel.contentView = nil
            openTab()
            try await Task.sleep(for: .milliseconds(650))
            #expect(model.exitIPStore.checks.values.allSatisfy { $0.samples == [42] && !$0.loading })
            model.isPanelPresented = false
            panel.contentView = nil
            try await Task.sleep(for: .milliseconds(50))
            model.isPanelPresented = true
            openTab()
            try await Task.sleep(for: .milliseconds(650))
            #expect(calls.withLock { $0.count } == expected.count)
            #expect(model.exitIPStore.checks.count == expected.count)
            #expect(model.exitIPStore.checks.values.allSatisfy { $0.measurement?.result == .unsupported })

            panel.contentView = nil
            let sites = ExitIPService.defaults + ["offline.test"]
            let updated = try #require(ExitIPService.targets(sites))
            model.defaults.set(sites.joined(separator: "\n"), forKey: "clashbar.exit_ip.sites")
            model.exitIPStore.updateSites(updated)
            openTab()
            try await Task.sleep(for: .milliseconds(550))
            model.exitIPStore.cancelPending()
            panel.contentView = nil
            #expect(model.exitIPStore.checks.count == expected.count)
            openTab()
            try await Task.sleep(for: .milliseconds(1000))
            #expect(calls.withLock { $0.filter { $0.host == "offline.test" }.count } == 2)
            #expect(calls.withLock { $0.count } == expected.count + 2)
            #expect(model.exitIPStore.checks.count == updated.count)
        }
    }

    @Test func `ExitIP checks direct sites and skips rejected sites across policy changes`() async throws {
        try await self.withStubModel { model in
            let urls = try #require(ExitIPService.targets(ExitIPService.defaults))
            let calls = OSAllocatedUnfairLock(initialState: [URL]())
            model.isPanelPresented = true
            model.isTunEnabled = true
            model.currentMode = .rule
            model.ruleItems = [
                RuleItem(type: "DomainSuffix", payload: "x.com", proxy: "Auto"),
                RuleItem(type: "DomainKeyword", payload: "openai", proxy: "DIRECT"),
                RuleItem(type: "Domain", payload: "anthropic.com", proxy: "REJECT"),
                RuleItem(type: "Match", payload: nil, proxy: "Normal"),
            ]
            model.proxyGroups = [ProxyGroup(name: "Auto", now: "DIRECT", all: ["DIRECT", "REJECT"])]
            let address = ExitIPService.Result.address(.init(ip: "192.0.2.8", country: "JP"))
            let root = ExitIPSection(store: model.exitIPStore) { url in
                calls.withLock { $0.append(url) }
                return .init(result: url == urls[0] ? address : .unsupported, milliseconds: 42)
            }
            .environmentObject(model)
            .environmentObject(model.proxyStore)
            .defaultAppStorage(model.defaults)
            let panel = NSPanel(
                contentRect: CGRect(x: 0, y: 0, width: 372, height: 140),
                styleMask: [.borderless],
                backing: .buffered,
                defer: false)
            panel.contentView = NSHostingView(rootView: root)
            defer { panel.contentView = nil }
            panel.contentView?.layoutSubtreeIfNeeded()
            let store = model.exitIPStore
            try await Task.sleep(for: .milliseconds(700))
            #expect(store.checks[urls[0]]?.policy == .direct)
            #expect(store.checks[urls[0]]?.measurement?.result == address)
            #expect(store.checks[urls[0]]?.samples == [42])
            #expect(store.checks[urls[1]]?.policy == .direct)
            #expect(store.checks[urls[1]]?.measurement?.result == .unsupported)
            #expect(store.checks[urls[2]]?.policy == .reject)
            #expect(store.checks[urls[3]]?.policy == nil)
            #expect(Set(calls.withLock { $0 }) == [urls[0], urls[1], urls[3]])
            calls.withLock { $0.removeAll() }
            model.proxyGroups = [ProxyGroup(name: "Auto", now: "REJECT", all: ["DIRECT", "REJECT"])]
            try await Task.sleep(for: .milliseconds(700))
            #expect(store.checks[urls[0]]?.policy == .reject)
            #expect(store.checks[urls[0]]?.measurement == nil)
            #expect(store.checks[urls[0]]?.samples == [])
            #expect(!calls.withLock { $0.contains(urls[0]) || $0.contains(urls[2]) })
            model.ruleItems = [RuleItem(type: "Match", payload: nil, proxy: "DIRECT")]
            try await Task.sleep(for: .milliseconds(700))
            #expect(store.checks[urls[0]]?.measurement?.result == address)
            #expect(store.checks[urls[2]]?.policy == .direct)
            #expect(calls.withLock { $0.contains(urls[2]) })
        }
    }

    @Test func `ExitIP refresh coalesces switches and waits for expansion`() async throws {
        try await self.withStubModel { model in
            let calls = OSAllocatedUnfairLock(initialState: [URL]())
            model.isPanelPresented = true
            model.isTunEnabled = true
            model.currentMode = .rule
            model.defaults.set(true, forKey: "clashbar.exit_ip.collapsed")
            let root = ExitIPSection(store: model.exitIPStore) { url in
                calls.withLock { $0.append(url) }
                return .init(result: .unsupported, milliseconds: 32)
            }
            .environmentObject(model)
            .environmentObject(model.proxyStore)
            .defaultAppStorage(model.defaults)
            let panel = NSPanel(
                contentRect: CGRect(x: 0, y: 0, width: 372, height: 140),
                styleMask: [.borderless], backing: .buffered, defer: false)
            let view = NSHostingView(rootView: root)
            panel.contentView = view
            defer { panel.contentView = nil }
            view.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .milliseconds(60))
            let collapsed = view.fittingSize.height
            await model.switchProxy(group: "Auto", target: "B")
            #expect(model.proxyStore.selectionRevision == 1)
            try await Task.sleep(for: .milliseconds(550))
            #expect(calls.withLock { $0.isEmpty })
            model.defaults.set(false, forKey: "clashbar.exit_ip.collapsed")
            try await Task.sleep(for: .milliseconds(650))
            #expect(view.fittingSize.height == collapsed + 4 * MenuBarLayoutTokens.compactRowHeight)
            let expected = try #require(ExitIPService.targets(ExitIPService.defaults))
            #expect(Set(calls.withLock { $0 }) == Set(expected))
            calls.withLock { $0.removeAll() }
            for _ in 0..<3 {
                model.proxyStore.selectionRevision += 1
                try await Task.sleep(for: .milliseconds(75))
            }
            try await Task.sleep(for: .milliseconds(600))
            #expect(calls.withLock { $0.count } == expected.count)
            model.proxyStore.selectionRevision += 1
            try await Task.sleep(for: .milliseconds(75))
            model.currentMode = .direct
            try await Task.sleep(for: .milliseconds(75))
            model.currentMode = .rule
            try await Task.sleep(for: .milliseconds(550))
            #expect(calls.withLock { $0.count } == expected.count)
            model.isTunEnabled = false
            model.proxyStore.selectionRevision += 1
            try await Task.sleep(for: .milliseconds(550))
            #expect(calls.withLock { $0.count } == expected.count)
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
            #expect(model.proxyStore.selectionRevision == 0)
            #expect(try Data(contentsOf: bad) == Data(wrongSecret.utf8))
            #expect(model.startupErrorMessage == nil)
        }
    }

    @Test func `a slow in-place save cannot trigger a rollback or lose its open writer`() async throws {
        let core = ManagedTestCore()
        try await self.withStubModel(process: core) { model in
            let file = try #require(model.ensureConfigDirectoryAvailable()).appendingPathComponent("A.yaml")
            let good = Data(self.workingYAML.utf8)
            try good.write(to: file)
            let manager = model.workingDirectoryManager
            try manager.saveLastGoodConfig(LocalConfigRevision(name: "A.yaml", data: good))
            model.reloadConfigFileList()
            model.startConfigDirectoryMonitoringIfNeeded()
            defer { model.stopConfigDirectoryMonitoring() }
            let writer = try FileHandle(forWritingTo: file)
            try writer.truncate(atOffset: 0)
            try await Task.sleep(for: .milliseconds(2600))
            #expect(try Data(contentsOf: file).isEmpty)
            #expect(model.pendingConfigChangeRestart)
            let updated = Data((self.workingYAML + "# saved").utf8)
            try writer.write(contentsOf: updated)
            try writer.close()
            #expect(try Data(contentsOf: file) == updated)
            let deadline = ContinuousClock.now + .seconds(5)
            while try manager.readLastGoodConfig()?.data != updated, ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(50))
            }
            #expect(try manager.readLastGoodConfig()?.data == updated)
            #expect(core.launches.withLock { $0 } == ["A.yaml"])
            let files = try FileManager.default.contentsOfDirectory(atPath: manager.recoveryDirectory.path)
            #expect(!files.contains { $0.hasPrefix("rejected-") })
        }
    }

    @Test func `upgrade cannot report success when the controller ignores the settings patch`() async throws {
        try await self.withStubModel { model in
            model.version = "v1.19.31"
            model.currentMode = .rule
            model.settingsAllowLan = true
            DashboardStub.patches.withLock { $0.removeAll() }
            DashboardStub.ignoredPatches.withLock { $0 = 2 }
            defer {
                DashboardStub.ignoredPatches.withLock { $0 = 0 }
                DashboardStub.patches.withLock { $0.removeAll() }
            }
            await model.upgradeCore()
            guard case .failed = model.coreUpgradeState else {
                Issue.record("An ignored patch must fail the restore step")
                return
            }
            #expect(model.settingsErrorMessage != nil)
            #expect(model.currentMode == .rule)
            #expect(model.settingsAllowLan)
        }
    }

    @Test func `network recovery waits for direct access then retries a timed out group`() async throws {
        let core = ManagedTestCore()
        try await self.withStubModel(process: core) { model in
            try #require(model.apiSession != nil)
            model.proxyGroups = [ProxyGroup(name: "Auto", all: ["A"])]
            model.networkReachabilityStatus = .online
            model.shouldResumeCoreAfterNetworkRecovery = true
            DashboardStub.requests.withLock { $0.removeAll() }
            DashboardStub.directFailures.withLock { $0 = 2 }
            DashboardStub.groupFailures.withLock { $0 = 1 }
            defer {
                model.stopNetworkReachabilityMonitoring()
                DashboardStub.directFailures.withLock { $0 = 0 }
                DashboardStub.groupFailures.withLock { $0 = 0 }
            }
            model.scheduleAutoStartForNetworkRecoveryIfNeeded()
            try await Task.sleep(for: .milliseconds(350))
            #expect(model.shouldResumeCoreAfterNetworkRecovery)
            #expect(!DashboardStub.requests.withLock { $0.contains("GET /providers/proxies") })
            let deadline = ContinuousClock.now + .seconds(7)
            while model.shouldResumeCoreAfterNetworkRecovery, ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(50))
            }
            let calls = DashboardStub.requests.withLock { $0 }
            #expect(!model.shouldResumeCoreAfterNetworkRecovery)
            #expect(calls.filter { $0 == "GET /proxies/DIRECT/delay" }.count >= 3)
            #expect(calls.filter { $0 == "GET /group/Auto/delay" }.count == 2)
            #expect(calls.filter { $0 == "PUT /providers/rules/Sites" }.count == 1)
            #expect(model.delayValue(group: "Auto", node: "A") == 35)
            #expect(core.launches.withLock { $0.isEmpty })
        }
    }

    @Test func `successful upgrade verifies all controls without replacing new ports`() async throws {
        try await self.withStubModel { model in
            model.version = "v1.19.31"
            model.currentMode = .direct
            model.settingsAllowLan = true
            model.settingsIPv6 = false
            model.settingsTCPConcurrent = true
            DashboardStub.patches.withLock { $0.removeAll() }
            defer { DashboardStub.patches.withLock { $0.removeAll() } }
            await model.upgradeCore()
            #expect(model.coreUpgradeState == .succeeded)
            #expect(model.currentMode == .direct)
            #expect(model.settingsAllowLan)
            #expect(!model.settingsIPv6)
            #expect(model.settingsTCPConcurrent)
            #expect(!model.isTunEnabled)
            #expect(model.settingsMixedPort == "7777")
            #expect(model.settingsErrorMessage == nil)
        }
    }

    @Test func `a login page prevents automatic startup and cancelling recovery stops retries`() async throws {
        let core = ManagedTestCore(running: false)
        try await self.withStubModel(process: core) { model in
            try #require(model.apiSession != nil)
            model.networkReachabilityStatus = .online
            model.shouldResumeCoreAfterNetworkRecovery = true
            DashboardStub.requests.withLock { $0.removeAll() }
            DashboardStub.captivePortal.withLock { $0 = true }
            defer { DashboardStub.captivePortal.withLock { $0 = false } }
            model.scheduleAutoStartForNetworkRecoveryIfNeeded()
            let task = model.networkAutoStartTask
            try await Task.sleep(for: .milliseconds(350))
            #expect(model.shouldResumeCoreAfterNetworkRecovery)
            model.stopNetworkReachabilityMonitoring()
            await task?.value
            #expect(DashboardStub.requests.withLock { $0 } == ["GET /generate_204", "GET /hotspot-detect.html"])
            #expect(core.launches.withLock { $0.isEmpty })
            #expect(!model.shouldResumeCoreAfterNetworkRecovery)
        }
    }

    @Test func `a permanently blank watched file still rolls back once`() async throws {
        let core = ManagedTestCore()
        try await self.withStubModel(process: core) { model in
            let file = try #require(model.ensureConfigDirectoryAvailable()).appendingPathComponent("A.yaml")
            let manager = model.workingDirectoryManager
            let good = Data(self.workingYAML.utf8)
            try good.write(to: file)
            try manager.saveLastGoodConfig(LocalConfigRevision(name: "A.yaml", data: good))
            model.reloadConfigFileList()
            model.startConfigDirectoryMonitoringIfNeeded()
            defer { model.stopConfigDirectoryMonitoring() }
            try Data().write(to: file, options: .atomic)
            let deadline = ContinuousClock.now + .seconds(21)
            while try Data(contentsOf: file).isEmpty, ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(100))
            }
            #expect(try Data(contentsOf: file) == good)
            #expect(!model.pendingConfigChangeRestart)
            #expect(core.launches.withLock { $0.isEmpty })
            let files = try FileManager.default.contentsOfDirectory(atPath: manager.recoveryDirectory.path)
            #expect(files.filter { $0.hasPrefix("rejected-") }.count == 1)
        }
    }

    @Test func `a partial invalid save stays untouched while a writer holds the file open`() async throws {
        let core = ManagedTestCore()
        try await self.withStubModel(process: core) { model in
            let file = try #require(model.ensureConfigDirectoryAvailable()).appendingPathComponent("A.yaml")
            let good = Data(self.workingYAML.utf8)
            try good.write(to: file)
            try model.workingDirectoryManager.saveLastGoodConfig(LocalConfigRevision(name: "A.yaml", data: good))
            model.reloadConfigFileList()
            model.startConfigDirectoryMonitoringIfNeeded()
            defer { model.stopConfigDirectoryMonitoring() }
            let writer = try FileHandle(forWritingTo: file)
            try writer.truncate(atOffset: 0)
            let partial = Data("# invalid".utf8)
            try writer.write(contentsOf: partial)
            try await Task.sleep(for: .milliseconds(2800))
            #expect(try Data(contentsOf: file) == partial)
            try writer.close()
            let deadline = ContinuousClock.now + .seconds(6)
            while try Data(contentsOf: file) != good, ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(50))
            }
            #expect(try Data(contentsOf: file) == good)
            #expect(core.launches.withLock { $0.isEmpty })
        }
    }

    @Test func `an ignored settings patch rolls back a subscription without losing the snapshot`() async throws {
        let core = ManagedTestCore()
        try await self.withStubModel(process: core) { model in
            let file = try #require(model.ensureConfigDirectoryAvailable()).appendingPathComponent("A.yaml")
            let good = LocalConfigRevision(name: "A.yaml", data: Data(self.workingYAML.utf8))
            try good.data.write(to: file)
            try model.workingDirectoryManager.saveLastGoodConfig(good)
            model.reloadConfigFileList()
            model.currentMode = .direct
            model.settingsAllowLan = true
            model.settingsTCPConcurrent = true
            model.remoteConfigSubscriptions["A.yaml"] = RemoteConfigSubscription(
                urlString: "https://example.test/subscription.yaml")
            DashboardStub.requests.withLock { $0.removeAll() }
            DashboardStub.acceptReload.withLock { $0 = true }
            DashboardStub.ignoredPatches.withLock { $0 = 2 }
            defer {
                DashboardStub.acceptReload.withLock { $0 = false }
                DashboardStub.ignoredPatches.withLock { $0 = 0 }
                DashboardStub.patches.withLock { $0.removeAll() }
            }
            await model.refreshRemoteConfigFile(named: "A.yaml")
            #expect(model.remoteConfigMenuState(for: "A.yaml").phase == .reloadFailed)
            #expect(try Data(contentsOf: file) == good.data)
            #expect(try model.workingDirectoryManager.readLastGoodConfig() == good)
            #expect(model.currentMode == .direct)
            #expect(model.settingsAllowLan)
            #expect(model.settingsTCPConcurrent)
            #expect(core.launches.withLock { $0.isEmpty })
            #expect(DashboardStub.requests.withLock { $0.filter { $0 == "PUT /configs" }.count } == 2)
        }
    }

    @Test func `remote WebUI uses controller paths even without a download URL`() async throws {
        try await self.withStubModel { model in
            let machine = RemoteMachine(name: "Router", host: "router.test", port: 9093, secret: "test-secret")
            model.remoteMachineStore.addMachine(machine)
            model.remoteMachineStore.selectTarget(.remote(machine))
            model.controller = machine.controllerAddress
            model.controllerSecret = machine.secret
            for (json, path) in [
                (#"{"external-ui-name":"xd"}"#, "xd/"),
                (#"{"external-ui":"/etc/mihomo"}"#, ""),
                (#"{"external-ui-url":"https://download.test/ui.zip","external-ui-name":"/A B/"}"#, "A%20B/"),
                (#"{"external-ui":"/etc/mihomo","external-ui-name":"../other"}"#, ""),
            ] {
                try model.applyRuntimeConfigSnapshot(JSONDecoder().decode(ConfigSnapshot.self, from: Data(json.utf8)))
                #expect(model.controllerUIURL == "http://router.test:9093/ui/\(path)")
            }
        }
    }

    @Test func `remote WebUI discovers an unreported dashboard only on demand`() async throws {
        try await self.withStubModel { model in
            let machine = RemoteMachine(
                name: "Router", host: "router.test", port: 9093, secret: "test-secret", useHTTPS: true)
            model.remoteMachineStore.addMachine(machine)
            model.remoteMachineStore.selectTarget(.remote(machine))
            model.controller = machine.controllerAddress
            model.controllerSecret = machine.secret
            DashboardStub.requests.withLock { $0.removeAll() }
            defer { DashboardStub.uiPages.withLock { $0.removeAll() } }
            try model.applyRuntimeConfigSnapshot(JSONDecoder().decode(ConfigSnapshot.self, from: Data("{}".utf8)))
            #expect(DashboardStub.requests.withLock { $0.isEmpty })

            let root = "https://router.test:9093/ui/"
            let app = #"<html><script type="module" src="./app.js"></script></html>"#
            DashboardStub.uiPages.withLock { $0 = [root: #"<pre><a href="xd/">xd/</a></pre>"#, root + "xd/": app] }
            #expect(await model.resolvedControllerWebUI()?.absoluteString == root + "xd/")
            DashboardStub.uiPages.withLock { $0 = [root: app] }
            #expect(await model.resolvedControllerWebUI()?.absoluteString == root)
            DashboardStub.uiPages.withLock { $0 = [root: "<html><form>Login</form><script></script></html>"] }
            #expect(await model.resolvedControllerWebUI()?.host == "metacubex.github.io")

            let change = Task { @MainActor in model.remoteMachineStore.selectTarget(.local) }
            let stale = await model.resolvedControllerWebUI()
            await change.value
            #expect(stale == nil)
        }
    }

    @Test func `remote WebUI honors saved folder over polling and reads legacy machines`() async throws {
        try await self.withStubModel { model in
            let json = #"{"id":"6A197F14-11A8-4E5B-A700-F51657814E89","name":"Old","host":"router.test","port":9090,"useHTTPS":false}"#
            var machine = try JSONDecoder().decode(RemoteMachine.self, from: Data(json.utf8))
            #expect(machine.externalUIName == nil)
            machine.externalUIName = "custom #1"
            model.remoteMachineStore.addMachine(machine)
            model.remoteMachineStore.selectTarget(.remote(machine))
            model.controller = machine.controllerAddress
            DashboardStub.requests.withLock { $0.removeAll() }
            for response in ["{}", #"{"external-ui-name":"xd"}"#] {
                try model.applyRuntimeConfigSnapshot(JSONDecoder().decode(
                    ConfigSnapshot.self,
                    from: Data(response.utf8)))
                #expect(await model.resolvedControllerWebUI()?
                    .absoluteString == "http://router.test:9090/ui/custom%20%231/")
            }
            #expect(DashboardStub.requests.withLock { $0.isEmpty })
        }
    }

    @Test func `local WebUI preserves the file setting without remote discovery`() async throws {
        try await self.withStubModel { model in
            DashboardStub.requests.withLock { $0.removeAll() }
            let config = self.workingYAML + "external-ui: ./ui\nexternal-ui-name: local\n"
            model.applyLocalController(model.controller, config: Data(config.utf8))
            try model.applyRuntimeConfigSnapshot(JSONDecoder().decode(ConfigSnapshot.self, from: Data("{}".utf8)))
            #expect(await model.resolvedControllerWebUI()?.absoluteString == "http://127.0.0.1:9909/ui/local/")
            model.applyLocalController(model.controller, config: Data(self.workingYAML.utf8))
            #expect(await model.resolvedControllerWebUI()?.host == "metacubex.github.io")
            #expect(DashboardStub.requests.withLock { $0.isEmpty })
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
            // Dashboard polls can recover from Failed independently of the local child.
            let machine = RemoteMachine(name: "Router", host: "router.test")
            model.remoteMachineStore.addMachine(machine)
            model.remoteMachineStore.selectTarget(.remote(machine))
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
            #expect(model.proxyStore.selectionRevision == 0)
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
            systemProxyService: SimulatedSystemProxy(),
            tunPermissionService: SimulatedTunPermissions(),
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

    @Test func `buffered logs keep the newest entries across the visibility limit`() async throws {
        try await self.withStubModel { model in
            model.errorLogs = [AppErrorLogEntry(source: .clashbar, level: "info", message: "old")]
            let limit = model.hiddenPanelMaxInMemoryLogEntries
            for index in 0...limit {
                model.appendMihomoLog(level: "info", message: String(index))
            }
            model.flushPendingMihomoLogsIfNeeded()
            #expect(model.errorLogs.map(\.message) == (1...limit).reversed().map(String.init))

            model.isPanelPresented = true
            model.appendLog(level: "info", message: "new")
            #expect(model.errorLogs.count == limit + 1)
            #expect(model.errorLogs.first?.message == "new")
            #expect(model.errorLogs.last?.message == "1")
        }
    }

    @Test func `panel text keeps contrast across macOS appearances`() throws {
        typealias T = MenuBarLayoutTokens
        let systemRoles: [(Color, NSColor)] = [
            (T.primaryLabel, .labelColor),
            (T.detailLabel, .controlTextColor),
            (T.secondaryLabel, .secondaryLabelColor),
            (T.categoryColor, .secondaryLabelColor),
            (T.segmentFill, .controlColor),
            (T.positiveColor, .systemGreen),
            (T.warningColor, .systemOrange),
            (T.criticalColor, .systemRed),
            (T.downloadColor, .systemBlue),
            (T.uploadColor, .systemTeal),
        ]
        func linear(_ value: CGFloat) -> CGFloat {
            value <= 0.04045 ? value / 12.92 : pow((value + 0.055) / 1.055, 2.4)
        }
        func luminance(_ rgb: NSColor) -> CGFloat {
            0.2126 * linear(rgb.redComponent) + 0.7152 * linear(rgb.greenComponent) + 0.0722 * linear(rgb.blueComponent)
        }

        for name: NSAppearance.Name in [
            .aqua,
            .darkAqua,
            .accessibilityHighContrastAqua,
            .accessibilityHighContrastDarkAqua,
        ] {
            let appearance = try #require(NSAppearance(named: name))
            appearance.performAsCurrentDrawingAppearance {
                guard let window = NSColor.windowBackgroundColor.usingColorSpace(.sRGB) else {
                    Issue.record("Cannot resolve the window background")
                    return
                }
                for (token, systemColor) in systemRoles {
                    let actual = NSColor(token).usingColorSpace(.sRGB)
                    let expected = systemColor.usingColorSpace(.sRGB)
                    #expect(actual != nil && actual == expected, "\(name.rawValue) · \(systemColor)")
                }

                // Primary content and status text use labels. Indicators follow the system palette.
                let background = luminance(window)
                for label in [T.primaryLabel, T.detailLabel] {
                    guard let ink = NSColor(label).usingColorSpace(.sRGB) else {
                        Issue.record("Cannot resolve \(label)")
                        continue
                    }
                    let text = luminance(ink) * ink.alphaComponent + background * (1 - ink.alphaComponent)
                    let ratio = (max(text, background) + 0.05) / (min(text, background) + 0.05)
                    #expect(ratio >= 4.5, "\(name.rawValue) · \(label)")
                }
            }
        }
    }

    @Test func `proxy group labels keep configured icons and split only leading emoji`() {
        let cases: [(String, Character?, String)] = [
            ("美国节点", nil, "美国节点"),
            ("1 号备用", nil, "1 号备用"),
            ("🇺🇸美国节点", "🇺🇸", "美国节点"),
            ("🛡️  隐私保护", "🛡️", "隐私保护"),
            ("🧑🏽‍💻", "🧑🏽‍💻", ""),
        ]
        for (name, emoji, title) in cases {
            let label = ProxyTabView.groupLabelParts(ProxyGroup(name: name, all: []))
            #expect(label.icon == nil)
            #expect(label.emoji == emoji)
            #expect(label.title == title)
        }
        let group = ProxyGroup(name: "🚀 手动切换", all: [], icon: "https://example.invalid/icon.png")
        let label = ProxyTabView.groupLabelParts(group)
        #expect(label.icon?.absoluteString == group.icon)
        #expect(label.emoji == nil)
        #expect(label.title == group.name)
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
        #expect(short.width == 168)
        let title = String(repeating: "W", count: 24)
        let row = NSHostingView(rootView: AttachedPopoverMenuItem(title: title) {}).fittingSize
        #expect(measure(title).width == row.width + 2 * MenuBarLayoutTokens.panelInset)
        #expect(short.height == MenuBarLayoutTokens.proxyGroupRowHeight + 2 * MenuBarLayoutTokens.panelInset)
        #expect(address.width > short.width && address.width < longest.width)
        #expect(address.height == MenuBarLayoutTokens.menuDetailRowHeight + 2 * MenuBarLayoutTokens.panelInset)
        #expect(longest.width == 560)
        #expect(longest.height == short.height)
    }

    private func measureNodeMenu(_ nodes: [String], types: [String: String] = [:]) -> CGSize {
        let menu = AttachedMenuSurface(maxHeight: .infinity) {
            FrozenPopoverNodesList(nodes: nodes, types: types, emptyText: "-") { _ in
                Text("Tokyo").frame(height: MenuBarLayoutTokens.sectionHeaderHeight)
            } row: { name in
                AttachedPopoverMenuItem(title: name) {}
            }
        }
        return NSHostingView(rootView: menu).fittingSize
    }

    @Test func `node menu grows past 480 points and scrolls only at the screen limit`() throws {
        typealias T = MenuBarLayoutTokens
        let host = CGRect(x: 850, y: 100, width: T.panelWidth, height: 700)
        let context = PanelAnchorContext(
            visibleFrame: CGRect(x: 0, y: 24, width: 1440, height: 900),
            anchorFrameOnScreen: CGRect(x: 870, y: 140, width: 350, height: 23),
            hostWindowFrame: host)
        for count in [1, 26, 200] {
            let nodes = (1...count).map { "Tokyo \($0)" }
            let size = self.measureNodeMenu(nodes)
            let content = T.sectionHeaderHeight + CGFloat(count) * T.proxyGroupRowHeight + 2 * T.panelInset
            let available = context.visibleFrame.height - 2 * T.panelInset
            let placement = try #require(context.sideAttachedPlacement(
                contentSize: size,
                preferredWidth: nil,
                maximumHeight: .infinity,
                screenPadding: T.panelInset,
                edgeOverlap: 1))
            #expect(placement.frame.height == min(content, available))
            #expect(placement.frame.minY >= context.visibleFrame.minY + T.panelInset)
            #expect(placement.frame.maxY <= context.visibleFrame.maxY - T.panelInset)
        }
    }

    @Test func `node menu opens on the current node below a fixed heading`() async throws {
        typealias T = MenuBarLayoutTokens
        let nodes = (1...45).map { "Tokyo \($0)" }
        let menu = AttachedMenuSurface(maxHeight: .infinity) {
            FrozenPopoverNodesList(nodes: nodes, types: [:], selection: nodes[27], emptyText: "-") { _ in
                Text("Tokyo").frame(height: T.sectionHeaderHeight)
            } row: { name in
                AttachedPopoverMenuItem(title: name) {}
            }
        }
        let panel = NSPanel(
            contentRect: CGRect(x: 0, y: 0, width: 300, height: 470),
            styleMask: [.borderless], backing: .buffered, defer: false)
        let view = NSHostingView(rootView: menu)
        panel.contentView = view
        defer { panel.contentView = nil }
        panel.setContentSize(CGSize(width: 300, height: 470))

        func scrollView(in view: NSView) -> NSScrollView? {
            if let scroll = view as? NSScrollView { return scroll }
            for child in view.subviews {
                if let scroll = scrollView(in: child) { return scroll }
            }
            return nil
        }

        view.layoutSubtreeIfNeeded()
        let scroll = try #require(scrollView(in: view))
        let center = 27.5 * T.proxyGroupRowHeight
        for _ in 0..<20 where abs(scroll.documentVisibleRect.midY - center) > 1 {
            try await Task.sleep(for: .milliseconds(10))
            view.layoutSubtreeIfNeeded()
        }
        #expect(scroll.frame.height == 470 - T.sectionHeaderHeight - 2 * T.panelInset)
        #expect(abs(scroll.documentVisibleRect.midY - center) <= 1)
    }

    @Test func `offscreen nodes size the menu regardless of list order`() {
        let short = (1...200).map { "HK \($0)" }
        let name = "香港 01 · 深港专线 · Streaming & Gaming"
        let wide = self.measureNodeMenu(short + [name])
        #expect(wide.width > self.measureNodeMenu(short).width)
        #expect(wide == self.measureNodeMenu([name] + short))
        #expect(wide.width < self.measureNodeMenu(short + [name], types: [name: "Shadowsocks"]).width)
        let extreme = String(repeating: "Switzerland ", count: 30)
        #expect(self.measureNodeMenu(short + [extreme]).width == 560)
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
        #expect(full.height - one.height == 5 * MenuBarLayoutTokens.menuDetailRowHeight)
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

        func searchFrame(in container: NSView) -> CGRect? {
            if let field = container as? NSSearchField { return view.convert(field.bounds, from: field) }
            for child in container.subviews {
                if let frame = searchFrame(in: child) { return frame }
            }
            return nil
        }

        let first = await height(.rules)
        let field = try #require(searchFrame(in: view))
        #expect(field.width > MenuBarLayoutTokens.contentWidth / 2)
        let settings = await height(.system)
        #expect(first == settings)
        app.settingsErrorMessage = String(repeating: "Long settings warning ", count: 10)
        let withFeedback = await height(.system)
        #expect(withFeedback == settings)
        app.settingsErrorMessage = nil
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
        app.systemProxyOpenFailureHint = String(repeating: "Helper unavailable ", count: 5)
        let withHint = await height(.proxy)
        #expect(withHint > providers)
        app.systemProxyOpenFailureHint = nil
        let restored = await height(.proxy)
        #expect(restored == providers)

        app.proxyStore.rulesCount = 123_456
        for tab in [RootTab.logs, .connections, .rules] {
            let value = await height(tab)
            #expect(value == settings)
            #expect(searchFrame(in: view) == field)
        }
    }
}
