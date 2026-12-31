import Foundation
import Testing
@testable import ClashBar

struct ExitIPTests {
    @Test func `resolve only unambiguous site policies`() async throws {
        let site = try #require(URL(string: "https://api.example.test/ip"))
        func route(
            _ rules: [RuleItem] = [],
            mode: CoreMode = .rule,
            target: String = "direct",
            bypass: [String] = [],
            remote: Bool = false) -> ExitIPStore.Route
        {
            ExitIPStore.Route(
                revision: 0,
                mode: mode,
                config: "test",
                proxy: true,
                endpoint: nil,
                tun: false,
                stack: nil,
                running: true,
                switching: false,
                nodes: ["GLOBAL": "Auto", "Auto": target, "Ads": "REJECT"],
                nodeTypes: ["Local": "Direct", "Block": "RejectDrop", "Reject": "VMess"],
                rules: rules,
                bypass: bypass,
                remoteProxy: remote)
        }
        let domain = RuleItem(type: "Domain", payload: "api.EXAMPLE.test", proxy: "Auto")
        let suffix = RuleItem(type: "DOMAIN-SUFFIX", payload: "example.test", proxy: "Ads")
        let fallback = RuleItem(type: "Match", payload: nil, proxy: "REJECT")
        #expect(await route([domain, suffix]).policy(for: site) == .direct)
        #expect(await route([suffix, domain]).policy(for: site) == .reject)
        let other = try #require(URL(string: "https://notexample.test"))
        #expect(await route([suffix]).policy(for: other) == nil)
        #expect(await route([domain, fallback], target: "Reject").policy(for: site) == nil)
        #expect(await route([fallback], bypass: ["*.example.test"]).policy(for: site) == nil)
        #expect(await route([fallback], remote: true).policy(for: site) == nil)
        for type in ["RuleSet", "GeoIP", "ProcessName", "IP-CIDR"] {
            let rule = RuleItem(type: type, payload: "unknown", proxy: "Auto")
            #expect(await route([rule, fallback]).policy(for: site) == nil)
        }
        #expect(await route([fallback], mode: .direct).policy(for: site) == .direct)
        #expect(await route(mode: .global, target: "Local").policy(for: site) == .direct)
        #expect(await route(mode: .global, target: "Block").policy(for: site) == .reject)
        #expect(await route(mode: .global, target: "reject-drop").policy(for: site) == .reject)
        #expect(await route(mode: .global, target: "GLOBAL").policy(for: site) == nil)
    }

    @Test func sites() throws {
        let defaults = try #require(ExitIPService.targets(ExitIPService.defaults))
        #expect(defaults.map(\.host) == ["x.com", "openai.com", "anthropic.com", "claude.ai"])
        #expect(defaults.allSatisfy { $0.scheme == "https" && $0.path == "/cdn-cgi/trace" })
        let input = [" X.COM ", "https://openai.com/cdn-cgi/trace", "anthropic.com", "claude.ai"]
        #expect(ExitIPService.targets(input) == defaults)
        #expect(ExitIPService.targets([]) == [])
        #expect(ExitIPService.targets(["https://example.org/ip"])?.first?.path == "/ip")
        #expect(ExitIPService.targets(["x.com", "https://X.COM/cdn-cgi/trace"]) == nil)
        for site in [
            "http://example.org",
            "example.org/path",
            "bad input",
            "https://",
            "https://a:b@example.org",
            "https://example.org/#frag",
            "example.org\nEXAMPLE.ORG",
            "https://example.org:99999",
        ] {
            #expect(ExitIPService.targets([site]) == nil)
        }
        #expect(ExitIPService.targets((1...11).map { "\($0).test" }) == nil)
    }

    @Test func `formats and flags`() {
        for (raw, ip, flag) in [
            ("fl=123\r\nip=203.0.113.42\ncolo=HKG\nloc=JP\n", "203.0.113.42", "🇯🇵"),
            (#"{"ip":"2001:db8::1","country":"US"}"#, "2001:db8::1", "🇺🇸"),
            (#"{"country":"Singapore","cc":"sg","ip":"192.0.2.8"}"#, "192.0.2.8", "🇸🇬"),
            (#"{"country":"XX","ip":"192.0.2.8"}"#, "192.0.2.8", nil),
            ("192.0.2.7\n", "192.0.2.7", nil),
        ] {
            guard case let .address(address) = ExitIPService.parse(Data(raw.utf8)) else {
                Issue.record("Expected a valid IP for \(raw)")
                continue
            }
            #expect(address.ip == ip)
            #expect(address.flag == flag)
        }
    }

    @Test func unsupported() {
        for raw in [
            "",
            "<html>192.0.2.1</html>",
            "192.0.2.1\n192.0.2.2",
            "ip=999.0.0.1\nloc=DE",
            #"{"ip":"192.0.2.1\u0000x"}"#,
            "ip=foo.test", "ip=192.0.2.1\nip=192.0.2.2",
            #"{"server":"192.0.2.1"}"#,
        ] {
            #expect(ExitIPService.parse(Data(raw.utf8)) == .unsupported)
        }
    }

    @Test func `offline responses`() async throws {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [ExitIPStub.self]
        let session = URLSession(configuration: config)
        defer { session.invalidateAndCancel() }
        for (path, expected) in [
            ("ok", ExitIPService.Result.address(.init(ip: "192.0.2.8", country: nil))),
            ("redirect", .unsupported), ("large", .unsupported), ("error", .failed), ("timeout", .failed),
        ] {
            let url = try #require(URL(string: "https://offline.test/\(path)"))
            let result = await ExitIPService.check(url, session: session)
            #expect(result.result == expected)
            if path == "timeout" {
                #expect(result.milliseconds == nil)
            } else {
                #expect((result.milliseconds ?? 0) > 0)
            }
        }
    }
}

private final class ExitIPStub: URLProtocol, @unchecked Sendable {
    override static func canInit(with request: URLRequest) -> Bool { true }
    override static func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        guard let url = self.request.url, url.path != "/timeout" else {
            self.client?.urlProtocol(self, didFailWithError: URLError(.timedOut))
            return
        }
        let status = url.path == "/redirect" ? 302 : url.path == "/error" ? 503 : 200
        guard let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: nil) else {
            return
        }
        let body = "192.0.2.8" + (url.path == "/large" ? String(repeating: " ", count: 16384) : "")
        self.client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        self.client?.urlProtocol(self, didLoad: Data(body.utf8))
        self.client?.urlProtocolDidFinishLoading(self)
    }
}
