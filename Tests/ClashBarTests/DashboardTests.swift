import Foundation
import os
import Testing
@testable import ClashBar

private final class DashboardStub: URLProtocol, @unchecked Sendable {
    static let requests = OSAllocatedUnfairLock(initialState: [String]())

    override static func canInit(with request: URLRequest) -> Bool { true }
    override static func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        guard let url = self.request.url else { return }
        let operation = "\(self.request.httpMethod ?? "") \(url.path)"
        Self.requests.withLock { $0.append(operation) }
        let authorized = url.host == "router.test" && url.scheme == "https"
            && self.request.value(forHTTPHeaderField: "Authorization") == "Bearer test-secret"
        let body = switch operation {
        case "GET /version": #"{"version":"v1.19.32","meta":true}"#
        case "GET /configs":
            #"{"mode":"global","tun":{"enable":true},"mixed-port":7777,"ipv6":true,"log-level":"debug"}"#
        case "GET /providers/proxies": #"{"providers":{"Nodes":{"name":"Nodes","vehicleType":"HTTP"}}}"#
        case "GET /providers/rules": #"{"providers":{"Sites":{"name":"Sites"}}}"#
        case "GET /rules": #"{"rules":[{"type":"DOMAIN","payload":"example.test","proxy":"Auto"}]}"#
        case "GET /proxies": #"{"proxies":{"Auto":{"name":"Auto","now":"A","all":["A","B"]}}}"#
        default: "{}"
        }
        guard let response = HTTPURLResponse(
            url: url,
            statusCode: authorized ? 200 : 401,
            httpVersion: nil,
            headerFields: nil) else { return }
        self.client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        self.client?.urlProtocol(self, didLoad: Data(body.utf8))
        self.client?.urlProtocolDidFinishLoading(self)
    }
}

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

    private func makeModel(directory: WorkingDirectoryManager, store: RemoteMachineStore) -> AppViewModel {
        let dependencies = AppDependencies(
            processManager: MihomoProcessManager(workingDirectoryManager: directory),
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
        return AppViewModel(dependencies: dependencies)
    }

    @Test func `settings switch to remote mode immediately and remember the choice`() async throws {
        let key = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: key))
        defer { defaults.removePersistentDomain(forName: key) }
        let directory = WorkingDirectoryManager(homeDirectory: FileManager.default.temporaryDirectory
            .appendingPathComponent(key))
        let store = RemoteMachineStore(session: .shared, defaults: defaults)
        store.startupMode = .local
        let model = self.makeModel(directory: directory, store: store)
        defer { model.cancelOwnedTasks() }
        model.activeMenuTab = .system
        model.controllerSecret = "local"
        model.isTunEnabled = true
        model.isTunSyncing = true
        await model.setAppMode(.dashboard)
        #expect(store.startupMode == .local)
        model.isTunSyncing = false
        await model.setAppMode(.dashboard)
        #expect(model.isRemoteOnly)
        #expect(model.needsRemoteMachine)
        #expect(model.activeMenuTab == .proxy)
        #expect(!model.isTunEnabled)
        #expect(model.controller.isEmpty)
        #expect(model.controllerSecret == nil)
        #expect(model.apiClient == nil)
        #expect(RemoteMachineStore(session: .shared, defaults: defaults).startupMode == .dashboard)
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
        #expect(!model.isTunEnabled)
        #expect(!model.isTunToggleEnabled)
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
        await model.toggleTunMode(true)
        await model.selectTunStack("mixed")
        await model.applyProxyPorts()
        #expect(!model.isSystemProxyEnabled)
        #expect(!model.isTunEnabled)
        let calls = DashboardStub.requests.withLock { $0 }
        #expect(calls.contains("PUT /proxies/Auto"))
        #expect(calls.contains("DELETE /connections/abc"))
        #expect(calls.contains("DELETE /connections"))
        #expect(calls.contains("GET /rules"))
        #expect(!calls.contains("PATCH /configs"))
        await model.applyEditableCoreSetting(.logLevel, to: "warning")
        #expect(DashboardStub.requests.withLock { $0.filter { $0 == "PATCH /configs" }.count } == 1)
        #expect(!model.isTunEnabled)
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

        store.removeMachine(id: machine.id)
        model.activateRemoteDashboard(nil)
        #expect(model.needsRemoteMachine)
        #expect(model.apiClient == nil)
        #expect(model.controllerSecret == nil)
        #expect(model.proxyGroups.isEmpty)
        #expect(model.remoteConfig == nil)
        #expect(model.ruleItems.isEmpty)
        #expect(model.logsStreamLevelFilter() != "debug")
    }
}
