import Foundation
import os
import SwiftUI
import Testing
@testable import ClashBar

private final class ManagedTestCore: MihomoControlling {
    private let running = OSAllocatedUnfairLock(initialState: true)
    private let canStop: Bool

    init(canStop: Bool = true) {
        self.canStop = canStop
    }

    var status: CoreLifecycleStatus { self.isRunning ? .running(pid: 42) : .stopped }
    var isRunning: Bool { self.running.withLock { $0 } }
    var detectedBinaryPath: String? { nil }
    func validateConfigAsync(configPath: String) async throws {}
    func startAsync(configPath: String, controller: String) async throws -> CoreLifecycleStatus {
        self.running.withLock { $0 = true }
        return self.status
    }

    func restartAsync(configPath: String, controller: String) async throws -> CoreLifecycleStatus { self.status }
    func stop() { self.running.withLock { $0 = !self.canStop } }
    func stopAsync() async { self.stopImmediately() }
}

private final class DashboardStub: URLProtocol, @unchecked Sendable {
    static let requests = OSAllocatedUnfairLock(initialState: [String]())
    static let patches = OSAllocatedUnfairLock(initialState: [Data]())
    static let reloadBody = OSAllocatedUnfairLock(initialState: Data())
    static let restarting = OSAllocatedUnfairLock(initialState: false)
    static let rejectRestart = OSAllocatedUnfairLock(initialState: false)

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
        if authorized, operation == "PATCH /configs" {
            let data = self.readBody()
            Self.patches.withLock { $0.append(data) }
        }
        var status = authorized ? 200 : 401
        if authorized, operation == "PUT /configs" {
            let data = self.readBody()
            Self.reloadBody.withLock { $0 = data }
            Self.patches.withLock { $0.removeAll() }
            status = url.query == "force=true" ? 204 : 400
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
            processManager: process ?? MihomoProcessManager(workingDirectoryManager: directory),
            configService: ConfigService(
                configManager: ConfigDirectoryManager(workingDirectoryManager: directory),
                configImportService: ConfigImportService()),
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
