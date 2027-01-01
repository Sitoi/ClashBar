import Foundation
import Testing
@testable import ClashBar

struct RegressionTests {
    @Test func `controller preflight tolerates delayed release without probing a free port`() throws {
        var attempts = 0
        try MihomoProcessManager.checkControllerPort(
            "127.0.0.1:9090",
            bindPort: { _ in
                attempts += 1
                return attempts < 3 ? EADDRINUSE : 0
            },
            probeListener: { _ in
                Issue.record("Unexpected probe")
                return 0
            },
            pause: { _ in })
        #expect(attempts == 3)
    }

    @Test func `controller preflight distinguishes residual bindings from listeners`() throws {
        for address in ["127.0.0.1:9090", "localhost:9090", "[::1]:9090"] {
            var attempts = 0
            try MihomoProcessManager.checkControllerPort(
                address,
                bindPort: { _ in
                    attempts += 1
                    return EADDRINUSE
                },
                probeListener: { _ in ECONNREFUSED },
                pause: { _ in })
            #expect(attempts == 4)
        }
    }

    @Test func `controller preflight blocks listeners and inconclusive probes`() {
        let address = "127.0.0.1:9090"
        for code: Int32 in [0, ETIMEDOUT, EACCES] {
            let failure = code == 0
                ? LocalControllerError.portInUse(address)
                : LocalControllerError.portCheckFailed(address, code)
            #expect(throws: failure) {
                try MihomoProcessManager.checkControllerPort(
                    address,
                    bindPort: { _ in EADDRINUSE },
                    probeListener: { _ in code },
                    pause: { _ in })
            }
        }
    }

    @Test func `controller preflight never probes external addresses or ignores system errors`() {
        for (address, code) in [
            ("0.0.0.0:9090", EADDRINUSE), ("[::]:9090", EADDRINUSE), ("192.0.2.1:9090", EADDRINUSE),
            ("127.0.0.1:9090", EACCES), ("[::1]:9090", EADDRNOTAVAIL), ("127.0.0.1:9090", EMFILE),
        ] {
            #expect(throws: LocalControllerError.portCheckFailed(address, code)) {
                try MihomoProcessManager.checkControllerPort(
                    address,
                    bindPort: { _ in code },
                    probeListener: { _ in
                        Issue.record("Unexpected probe")
                        return ECONNREFUSED
                    },
                    pause: { _ in #expect(code == EADDRINUSE) })
            }
        }
    }

    @Test func `controller paths encode individual names exactly once`() throws {
        let api = MihomoAPIService(controller: "127.0.0.1:9090", secret: nil)
        let name = "香港 01 / Tokyo + 50% #? 🇯🇵"
        let endpoints: [Endpoint] = [
            .switchProxy(name: name, target: "B"),
            .groupDelay(name: name, url: "https://example.test", timeout: 3000),
            .proxyDelay(name: name, url: "https://example.test", timeout: 3000),
            .updateRuleProvider(name: name),
            .updateProxyProvider(name: name),
        ]
        for endpoint in endpoints {
            let task = try api.makeWebSocketTask(for: endpoint)
            defer { task.cancel() }
            let url = try #require(task.originalRequest?.url)
            let path = try #require(URLComponents(url: url, resolvingAgainstBaseURL: false)?.percentEncodedPath)
            #expect(path.split(separator: "/").contains { $0.removingPercentEncoding == name })
        }
    }

    @Test func `invalid subscriptions cannot replace a config or expose response contents`() throws {
        let service = ConfigImportService()
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: url) }
        let original = Data("proxies: []".utf8)
        try original.write(to: url)
        for response in ["secret: sample-secret", "<html>proxies: sample-secret</html>", "# proxies: []"] {
            do {
                try service.writeConfigData(Data(response.utf8), to: url)
                Issue.record("Invalid subscription was saved")
            } catch {
                #expect(!error.localizedDescription.contains("sample-secret"))
            }
            #expect(try Data(contentsOf: url) == original)
        }
        #expect(try !service.isSupportedRemoteConfigURL(#require(URL(string: "https:///profile"))))
    }

    @Test func `configuration checks preserve supported key formats`() throws {
        let service = ConfigImportService()
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: url) }
        for text in ["\u{FEFF}proxies: []", "'proxy-providers': {}", "{mode: rule, proxy-groups: []}"] {
            try service.writeConfigData(Data(text.utf8), to: url)
            #expect(try Data(contentsOf: url) == Data(text.utf8))
        }
    }

    @Test func `traffic rates keep the displayed value and unit together`() {
        let idle = ValueFormatter.speed(0)
        let kilobytes = ValueFormatter.speed(1536)
        let megabytes = ValueFormatter.speed(1024 * 1024)
        #expect(idle.value == "0.00" && idle.unit == "KB/s")
        #expect(kilobytes.value == "1.50" && kilobytes.unit == "KB/s")
        #expect(megabytes.value == "1.00" && megabytes.unit == "MB/s")
    }

    @Test func `attached menu keeps the screen inset without covering the panel`() throws {
        let screen = CGRect(x: 0, y: 0, width: 1200, height: 850)
        let host = CGRect(x: 500, y: 100, width: 388, height: 720)
        let context = PanelAnchorContext(visibleFrame: screen, anchorFrameOnScreen: host, hostWindowFrame: host)
        func placement(_ width: CGFloat) throws -> PanelPlacement {
            try #require(context.sideAttachedPlacement(
                contentSize: CGSize(width: width, height: 200),
                preferredWidth: nil,
                maximumHeight: nil,
                screenPadding: MenuBarLayoutTokens.panelInset,
                edgeOverlap: 1))
        }

        let short = try placement(220)
        #expect(short.attachmentSide == .right)
        #expect(short.frame.width == 220)
        let medium = try placement(310)
        #expect(medium.attachmentSide == .left)
        #expect(medium.frame.width == 310)
        let long = try placement(560)
        #expect(long.frame.minX == MenuBarLayoutTokens.panelInset)
        #expect(long.frame.maxX == host.minX + 1)
    }

    @Test @MainActor func `panel restores the requested height after the screen limit changes`() {
        let layout = PopoverLayoutModel(maxPanelHeight: 640)
        layout.requestPanelHeight(640.25)
        #expect(layout.resolvedPanelHeight == 640)
        layout.updateMaximumPanelHeight(960)
        #expect(layout.resolvedPanelHeight == 641)
        layout.requestPanelHeight(640)
        #expect(layout.resolvedPanelHeight == 640)
        layout.requestPanelHeight(120)
        #expect(layout.resolvedPanelHeight == 280)
        layout.updateMaximumPanelHeight(250.75)
        #expect(layout.resolvedPanelHeight == 250)
    }

    @Test @MainActor func `proxy rows respect visibility and global mode`() {
        let store = ProxyStore()
        store.proxyGroups = [
            ProxyGroup(name: "global", all: []),
            ProxyGroup(name: "Auto", all: []),
            ProxyGroup(name: "Private", all: [], hidden: true),
        ]
        #expect(store.visibleProxyGroups(hideHiddenGroups: true, currentMode: .rule).map(\.name) == ["Auto"])
        #expect(store.visibleProxyGroups(hideHiddenGroups: false, currentMode: .rule).count == 2)
        #expect(store.visibleProxyGroups(hideHiddenGroups: false, currentMode: .global).count == 3)
    }

    @Test @MainActor func `log filters use the displayed levels for search and keep source order`() {
        let model = LogsViewModel()
        let warning = AppErrorLogEntry(source: .mihomo, level: " wArN ", message: "DNS")
        let error = AppErrorLogEntry(source: .mihomo, level: "ERR", message: "TCP")
        let logs = [
            warning,
            AppErrorLogEntry(level: "warning", message: "DNS"),
            AppErrorLogEntry(source: .mihomo, level: "debug", message: "UDP"),
            error,
        ]
        model.selectedSources = [.mihomo]
        model.selectedLevels = [.warning, .error]
        model.updateVisibleLogs(from: logs) { $0.rawValue }
        #expect(model.visibleLogs == [warning, error])

        model.searchText = " 内核 WARNING "
        model.updateVisibleLogs(from: logs) { $0 == .mihomo ? "内核" : "ClashBar" }
        #expect(model.visibleLogs == [warning])
        #expect(LogLevelFilter(level: "debug") == .info)
        #expect(LogLevelFilter(level: "warning: error") == .error)
    }

    @Test @MainActor func `log filters limit the input before searching`() {
        let model = LogsViewModel()
        let logs = (0...120).map { AppErrorLogEntry(level: "info", message: "row-\($0)") }
        model.updateVisibleLogs(from: logs) { $0.rawValue }
        #expect(model.visibleLogs == Array(logs.prefix(120)))
        model.searchText = "row-120"
        model.updateVisibleLogs(from: logs) { $0.rawValue }
        #expect(model.visibleLogs.isEmpty)
    }

    @Test @MainActor func `rule badges count matching policies before type filtering`() {
        let viewModel = RulesViewModel()
        let rules = ["GeoSite", "GeoIP", "Rule-Set", "Match"].map {
            RuleItem(type: $0, payload: "example", proxy: "Auto")
        } + [RuleItem(type: "IP-CIDR", payload: "example", proxy: "Direct")]
        viewModel.policyFilter = RulePolicyOption(name: "Auto")
        viewModel.typeFilter = .ip
        viewModel.updateVisibleRules(items: rules, providers: [:])
        #expect(viewModel.output.typeCounts == [.all: 4, .domain: 1, .ip: 1, .ruleSet: 1, .other: 1])
        #expect(viewModel.output.rules == [rules[1]])
        viewModel.updateVisibleRules(items: [rules[4]], providers: [:])
        #expect(viewModel.policyFilter == .all)
        #expect(viewModel.output.rules == [rules[4]])
    }

    @Test func `Mihomo replies keep legacy keys and flexible values`() throws {
        let decoder = JSONDecoder()
        let traffic = try decoder.decode(
            TrafficSnapshot.self,
            from: Data(#"{"upTotal":7,"uptotal":4,"downloadTotal":8}"#.utf8))
        #expect(traffic == TrafficSnapshot(up: 0, down: 0, upTotal: 7, downTotal: 8))
        let reply = """
        {"rulesCount":4,"timeout":"5000","subscriptionInfo":{"Upload":2,"download":3,"Total":5,"Expire":9},
         "proxies":[{"name":"a","history":[{"delay":"48"}]}]}
        """
        let provider = try decoder.decode(ProviderDetail.self, from: Data(reply.utf8))
        #expect(provider.ruleCount == 4 && provider.timeout == 5000)
        #expect(provider.proxies?.first?.delayHistory.first?.delay == 48)
        let info = try #require(provider.subscriptionInfo)
        #expect([info.upload, info.download, info.total, info.expire] == [2, 3, 5, 9])
        let config = try decoder.decode(
            ConfigSnapshot.self,
            from: Data(#"{"tun":{"enable":"yes","stack":" mixed "}}"#.utf8))
        #expect(config.tunEnabled == true && config.tun?.stack == "mixed")
    }

    @Test @MainActor func `connection aliases and sort tie breakers survive decoding`() throws {
        let reply = """
        {"connections":[
          {"id":"c","upload":1,"download":3,"rule_payload":12,"chain":" A ","metadata":{"type":"tcp","source_ip":"s"}},
          {"id":"b","upload":3,"download":1,"start":"2026-01-01T00:00:00Z","chains":[" B ",""]},
          {"id":"a","upload":3,"start":"2026-01-02T00:00:00Z"}]}
        """
        let rows = try JSONDecoder().decode(ConnectionsSnapshot.self, from: Data(reply.utf8)).connections
        try #require(rows.count == 3)
        #expect(rows[0].chains == ["A"] && rows[1].chains == ["B"])
        #expect(rows[0].metadata?.sourceIP == "s" && rows[0].metadata?.network == "tcp")
        #expect(rows[0].rulePayload == "12")
        let model = ConnectionsViewModel()
        for (sort, expected) in [
            (ConnectionsSortOption.default, "cba"), (.newest, "abc"), (.oldest, "bac"),
            (.uploadDesc, "abc"), (.downloadDesc, "cba"), (.totalDesc, "bca"),
        ] {
            model.sortOption = sort
            model.updateVisibleConnections(from: rows) { _ in "" }
            #expect(model.visibleConnections.map(\.id).joined() == expected)
        }
    }

    @Test func `controller request bodies preserve payload and nested patch types`() throws {
        func check(_ endpoint: Endpoint, _ expected: [String: Any]) throws {
            let data = try #require(endpoint.body)
            let actual = try #require(JSONSerialization.jsonObject(with: data) as? NSDictionary)
            #expect(actual.isEqual(to: expected))
        }
        try check(.putConfigs(force: true, path: "a", payload: ""), ["payload": ""])
        try check(.putConfigs(force: false, path: "a", payload: nil), ["path": "a"])
        try check(.switchProxy(name: "g", target: "日本"), ["name": "日本"])
        try check(.upgradeCore, ["path": "", "payload": ""])
        try check(
            .patchConfigs(body: ["port": .int(7890), "tun": .object(["enable": .bool(true)])]),
            ["port": 7890, "tun": ["enable": true]])
        #expect(Endpoint.getConfigs.body == nil)
    }

    @Test func `group delay includes missing and timed out nodes`() {
        let group = ProxyGroup(name: "auto", all: ["a", "b"])
        #expect(group.measuredDelays(["b": 42]) == ["a": 0, "b": 42])
        #expect(group.measuredDelays([:]) == ["a": 0, "b": 0])
        #expect(ProxyDelayHistory.isTestFailure(APIError.statusCode(504, "get delay: all proxies timeout")))
        #expect(ProxyDelayHistory.isTestFailure(APIError.statusCode(503, "An error occurred in the delay test")))
        #expect(ProxyDelayHistory.isTestFailure(URLError(.timedOut)))
        #expect(!ProxyDelayHistory.isTestFailure(APIError.statusCode(401, "Unauthorized")))
        #expect(!ProxyDelayHistory.isTestFailure(URLError(.cannotConnectToHost)))
        #expect(!ProxyDelayHistory.isTestFailure(CancellationError()))
    }

    @Test func `newer history replaces four successful samples`() throws {
        let payload = """
        {"name":"a","history":[
            {"delay":69,"time":"2026-11-07T19:06:00+08:00"},
            {"delay":0,"time":"2026-11-07T19:07:00.123456789+08:00"},
            {"delay":0,"time":"2026-11-07T19:08:00+08:00"},
            {"delay":"0","time":"2026-11-07T19:09:00.500Z"},
            {"delay":0,"time":"2026-11-07T19:10:00Z"}
        ]}
        """
        let api = try JSONDecoder().decode(ProxyGroup.self, from: Data(payload.utf8)).delayHistory
        #expect(api.compactMap(\.time).count == 4)
        let previous = [63, 67, 70, 69].map { ProxyDelaySample(delay: $0, time: .distantPast) }
        let merged = ProxyDelayHistory.merge(api: api, previous: previous)
        #expect(merged.map(\.delay) == [0, 0, 0, 0])
        #expect(ProxyDelayHistory.merge(api: previous, previous: merged) == merged)
    }

    @Test func `stale poll does not undo local timeout or duplicate it`() {
        let start = Date()
        let old = ProxyDelaySample(delay: 69, time: start.addingTimeInterval(-1))
        let timeout = ProxyDelaySample(delay: 0, time: start.addingTimeInterval(2), startedAt: start)
        let pending = ProxyDelayHistory.merge(api: [old], previous: [old, timeout])
        #expect(pending == [old, timeout])
        let confirmed = ProxyDelaySample(delay: 0, time: start.addingTimeInterval(1))
        let recovered = ProxyDelaySample(delay: 28, time: start.addingTimeInterval(3))
        let api = [old, confirmed, recovered]
        #expect(ProxyDelayHistory.merge(api: api, previous: pending) == api)
    }

    @Test func `untimed controller can report failure`() {
        let previous = [63, 67, 70, 69].map { ProxyDelaySample(delay: $0, time: nil) }
        let api = Array(repeating: ProxyDelaySample(delay: 0, time: nil), count: 4)
        #expect(ProxyDelayHistory.merge(api: api, previous: previous) == api)
    }

    @Test func `empty or changing config is not ready`() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: url) }
        try Data().write(to: url)
        #expect(!ConfigFileSignature(url: url).isStable(at: url))
        try Data("mode: rule".utf8).write(to: url)
        let signature = ConfigFileSignature(url: url)
        #expect(signature.isStable(at: url))
        try Data("mode: global".utf8).write(to: url)
        #expect(!signature.isStable(at: url))
    }

    @Test func `network probe rejects login pages and errors`() {
        #expect(NetworkRecoveryProbe.isSuccessful(status: 204, data: Data()))
        #expect(NetworkRecoveryProbe.isSuccessful(status: 200, data: Data("<BODY>Success</BODY>".utf8)))
        #expect(!NetworkRecoveryProbe.isSuccessful(status: 200, data: Data("<body>Login</body>".utf8)))
        #expect(!NetworkRecoveryProbe.isSuccessful(status: 503, data: Data()))
    }

    @Test func `update restores mode and core switches without overwriting ports`() throws {
        let data = Data(#"{"mode":"global","allow-lan":true,"ipv6":false,"tcp-concurrent":true,"mixed-port":7890}"#
            .utf8)
        let config = try JSONDecoder().decode(ConfigSnapshot.self, from: data)
        let body = EditableSettingsSnapshot(config: config).coreSettingsPatch
        let encoded = try #require(Endpoint.patchConfigs(body: body).body)
        let patch = try #require(JSONSerialization.jsonObject(with: encoded) as? [String: Any])
        #expect(patch["mode"] as? String == "global")
        #expect(patch["allow-lan"] as? Bool == true)
        #expect(patch["ipv6"] as? Bool == false)
        #expect(patch["tcp-concurrent"] as? Bool == true)
        #expect(patch["mixed-port"] == nil)
    }

    @Test func `stale helper registration is repaired once`() async throws {
        var installs = 0
        var probes = 0
        try await SystemProxyService.ensureHelperReady(
            installed: true,
            installIfNeeded: true,
            probe: {
                probes += 1
                return installs == 1
            },
            install: { installs += 1 })
        #expect(installs == 1)
        #expect(probes == 2)
    }

    @Test func `helper read does not prompt for authorization`() async throws {
        try await SystemProxyService.ensureHelperReady(
            installed: true,
            installIfNeeded: false,
            probe: { false },
            install: { Issue.record("Read-only checks must not install the helper") })
    }

    @Test func `helper must respond after installation`() async {
        var installs = 0
        do {
            try await SystemProxyService.ensureHelperReady(
                installed: false,
                installIfNeeded: true,
                probe: { false },
                install: { installs += 1 })
            Issue.record("An unreachable helper should fail readiness")
        } catch SystemProxyServiceError.helperStartTimedOut {
            #expect(installs == 1)
        } catch {
            Issue.record(error)
        }
    }
}
