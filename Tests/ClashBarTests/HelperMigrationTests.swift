import Foundation
import ProxyHelperShared
import Testing
@testable import ClashBar

struct HelperMigrationTests {
    @Test func `the helper and both XPC endpoints use a distinct service name`() throws {
        let service = ProxyHelperConstants.machServiceName
        #expect(service == "com.clashbar.proxyhelper")
        #expect(ProxyHelperConstants.legacyServiceName == "com.clashbar.helper")
        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let url = root.appendingPathComponent("Sources/ProxyHelper/LaunchDaemons")
            .appendingPathComponent(ProxyHelperConstants.daemonPlistName)
        let data = try Data(contentsOf: url)
        let plist = try #require(PropertyListSerialization.propertyList(
            from: data, format: nil) as? [String: Any])
        #expect(plist["Label"] as? String == service)
        #expect(plist["MachServices"] as? [String: Bool] == [service: true])
        #expect(plist["Program"] as? String == ProxyHelperConstants.installedHelperPath)
        #expect(ProxyHelperConstants.installedHelperPath == "/Library/PrivilegedHelperTools/\(service)")
        #expect(ProxyHelperConstants.installedPlistPath == "/Library/LaunchDaemons/\(service).plist")
        #expect(ProxyHelperConstants.installedVersionPath == "/Library/PrivilegedHelperTools/\(service).version")
    }

    @Test func `migration starts the new job before retiring only the old helper`() throws {
        let command = ProxyHelperInstaller.installShellCommand(
            sourceBinary: "/app/helper", sourcePlist: "/app/plist", pending: "/pending", receipt: "/receipt")
        let start = try #require(command
            .range(of: "launchctl kickstart -k system/\(ProxyHelperConstants.machServiceName)"))
        let retire = try #require(command.range(of: "launchctl bootout system/com.clashbar.helper "))
        #expect(start.upperBound < retire.lowerBound)
        let cleanup = command[retire.lowerBound...]
        #expect(cleanup.contains("/Library/LaunchDaemons/com.clashbar.helper.plist"))
        #expect(cleanup.contains("/Library/PrivilegedHelperTools/com.clashbar.helper "))
        #expect(cleanup.contains("/Library/PrivilegedHelperTools/com.clashbar.helper.version"))
        #expect(!command.contains("resetbtm"))
    }
}

extension HelperMigrationTests {
    @Test(arguments: ["copy", "bootstrap", "kickstart", "no-reply", "success"])
    func `helper upgrade retains v3 until v4 acknowledges the switch`(_ outcome: String) throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }
        let service = ProxyHelperConstants.machServiceName
        let helper = "fixture/PrivilegedHelperTools/\(service)"
        let plist = "fixture/LaunchDaemons/\(service).plist"
        func write(_ name: String, _ data: String) throws {
            let url = root.appendingPathComponent(name)
            try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(data.utf8).write(to: url)
        }
        try write(helper, "v3")
        try write(helper + ".version", "3\n")
        try write(plist, "old plist")
        try write("loaded", "v3")
        if outcome != "copy" { try write("candidate", "v4") }
        try write("candidate.plist", "new plist")

        // Run only the file transaction in an isolated directory. No launchd, XPC or authorization.
        let script = ProxyHelperInstaller.installShellCommand(
            sourceBinary: "candidate", sourcePlist: "candidate.plist", pending: "pending", receipt: "receipt")
            .replacingOccurrences(of: "/Library/", with: "fixture/")
            .replacingOccurrences(of: "/bin/launchctl", with: "simulate_job")
            .replacingOccurrences(of: "/usr/sbin/chown", with: "true")
            .replacingOccurrences(of: "/usr/bin/plutil", with: "true")
            .replacingOccurrences(of: "/usr/bin/xattr", with: "false")
            .replacingOccurrences(of: "/bin/sleep 0.1", with: "true")
        try #require(!script.contains("/Library") && !script.contains("launchctl") && !script.contains("chown"))
        let mock = """
        simulate_job() {
            case "$1" in
            print) test -s loaded ;;
            bootout) if [ "$2" = system/\(service) ]; then : > loaded; fi ;;
            bootstrap)
                if [ "$scenario" = bootstrap ] && [ "$(cat \(helper))" = v4 ]; then return 1; fi
                cat \(helper) > loaded ;;
            kickstart)
                if [ "$scenario" = kickstart ]; then return 1; fi
                if [ "$scenario" = success ]; then : > receipt; fi ;;
            esac
        }
        """
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.environment = ["PATH": "/usr/bin:/bin", "scenario": outcome]
        process.currentDirectoryURL = root
        process.arguments = ["-c", mock + "\n" + script]
        process.standardError = FileHandle.nullDevice
        try process.run()
        process.waitUntilExit()
        let success = outcome == "success"
        #expect((process.terminationStatus == 0) == success)
        for (file, expected) in [
            (helper, success ? "v4" : "v3"), (helper + ".version", success ? "4\n" : "3\n"),
            (plist, success ? "new plist" : "old plist"), ("loaded", success ? "v4" : "v3"),
        ] {
            let actual = try String(contentsOf: root.appendingPathComponent(file), encoding: .utf8)
            #expect(actual == expected)
        }
        #expect(!fm.fileExists(atPath: root.appendingPathComponent("pending").path))
    }

    @Test func `helper authorization cancellation does not retry or start a probe`() async {
        var attempts = 0
        do {
            try await SystemProxyService.ensureHelperReady(
                installed: false,
                installIfNeeded: true,
                probe: {
                    Issue.record("No helper should be started after cancelling authorization")
                    return false
                },
                install: {
                    attempts += 1
                    throw SystemProxyServiceError.helperAuthorizationCancelled
                })
            Issue.record("Authorization cancellation was ignored")
        } catch SystemProxyServiceError.helperAuthorizationCancelled {
            #expect(attempts == 1)
        } catch {
            Issue.record(error)
        }
    }
}

private final class SimulatedHelper: NSObject, ProxyHelperProtocol {
    var version: String?
    var matches = false
    var calls: [String] = []

    func ping(completion: @escaping (Bool, String?) -> Void) {
        self.calls.append("ping")
        completion(true, self.version)
    }

    func isSystemProxyConfigured(
        host: String, httpPort: Int, httpsPort: Int, socksPort: Int,
        completion: @escaping (Bool, Bool, String?) -> Void)
    {
        self.calls.append("check")
        #expect(host == "127.0.0.1" && httpPort == 7890 && httpsPort == 7890 && socksPort == 0)
        completion(true, self.matches, nil)
    }

    func clearSystemProxy(completion: @escaping (Bool, String?) -> Void) {
        self.calls.append("clear")
        completion(true, nil)
    }

    func clearMatchingSystemProxy(
        host: String, httpPort: Int, httpsPort: Int, socksPort: Int,
        completion: @escaping (Bool, Bool, String?) -> Void)
    {
        self.calls.append("clearMatching")
        completion(true, self.matches, nil)
    }

    func setSystemProxy(
        host: String, httpPort: Int, httpsPort: Int, socksPort: Int,
        completion: @escaping (Bool, String?) -> Void) { Issue.record("Unexpected proxy write") }
    func restoreSystemProxyIfDisabled(
        host: String, httpPort: Int, httpsPort: Int, socksPort: Int,
        completion: @escaping (Bool, Bool, String?) -> Void) { Issue.record("Unexpected restore") }
    func getSystemProxyState(completion: @escaping (Bool, Bool, String?) -> Void) {}
    func getSystemProxyActiveTarget(completion: @escaping (Bool, String?, Int, String?) -> Void) {}
    func getSystemProxyExceptions(completion: @escaping (Bool, String?, String?) -> Void) {}
    func setSystemProxyExceptions(serializedExceptions: String, completion: @escaping (Bool, String?) -> Void) {}
}

extension HelperMigrationTests {
    @Test func `cleanup negotiates with the live helper and never clears a mismatched legacy proxy`() {
        for (version, matches, expected) in [
            (nil, false, ["ping", "check"]), (nil, true, ["ping", "check", "clear"]),
            ("4", true, ["ping", "clearMatching"]), ("4", false, ["ping", "clearMatching"]),
            ("unknown", true, ["ping"]),
        ] {
            let helper = SimulatedHelper()
            helper.version = version
            helper.matches = matches
            var result: Bool?
            SystemProxyService.clearMatching(
                using: helper, host: "127.0.0.1", ports: .init(httpPort: 7890, httpsPort: 7890, socksPort: nil))
            { success, cleared, _ in
                result = success && cleared
            }
            #expect(helper.calls == expected)
            #expect(result == (matches && version != "unknown"))
        }
    }
}
