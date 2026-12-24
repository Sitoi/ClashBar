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
        let command = ProxyHelperInstaller.installShellCommand(sourceBinary: "/app/helper", sourcePlist: "/app/plist")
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
