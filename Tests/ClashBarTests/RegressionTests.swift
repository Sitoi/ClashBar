import Foundation
import Testing
@testable import ClashBar

struct RegressionTests {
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
        let patch = EditableSettingsSnapshot(config: config).coreSettingsPatch
            .mapValues { $0.jsonValue.foundationObject }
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
