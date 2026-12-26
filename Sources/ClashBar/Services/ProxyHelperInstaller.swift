import Darwin
import Foundation
import ProxyHelperShared
import ServiceManagement

enum ProxyHelperInstaller {
    static func installedHelperIsCurrent(allowLegacy: Bool = false) -> Bool {
        let recorded = try? String(contentsOfFile: ProxyHelperConstants.installedVersionPath, encoding: .utf8)
        let version = recorded?.trimmingCharacters(in: .whitespacesAndNewlines)
        return FileManager.default.isExecutableFile(atPath: ProxyHelperConstants.installedHelperPath)
            && FileManager.default.fileExists(atPath: ProxyHelperConstants.installedPlistPath)
            && (version == String(ProxyHelperConstants.helperVersion) || (allowLegacy && version == "3"))
            && !self.hasQuarantine(atPath: ProxyHelperConstants.installedHelperPath)
            && !self.hasQuarantine(atPath: ProxyHelperConstants.installedPlistPath)
    }

    static func hasQuarantine(atPath path: String) -> Bool {
        getxattr(path, "com.apple.quarantine", nil, 0, 0, 0) >= 0
    }

    @MainActor private static var installation: Task<Void, Error>?

    @MainActor static func installBundledHelper() async throws {
        if let installation { return try await installation.value }
        let task = Task { try await self.performInstallation() }
        self.installation = task
        defer { self.installation = nil }
        try await task.value
    }

    private static func performInstallation() async throws {
        let bundleURL = Bundle.main.bundleURL
        let receipt = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let pending = ProxyHelperConstants.installedVersionPath + ".pending." + receipt.lastPathComponent
        let command = self.installShellCommand(
            sourceBinary: bundleURL.appendingPathComponent(ProxyHelperConstants.helperBundleProgram).path,
            sourcePlist: bundleURL.appendingPathComponent(ProxyHelperConstants.helperBundlePlist).path,
            pending: pending,
            receipt: receipt.path)

        // Keep the original authorization open until this app can actually use the new XPC job.
        let verification = Task {
            while !FileManager.default.fileExists(atPath: pending) {
                try await Task.sleep(for: .milliseconds(150))
            }
            guard try await SystemProxyService().triggerHelperDemandLaunchAndWait() else { return }
            try Task.checkCancellation()
            try Data().write(to: receipt, options: .withoutOverwriting)
        }
        defer {
            verification.cancel()
            try? FileManager.default.removeItem(at: receipt)
        }

        try await Task.detached(priority: .userInitiated) {
            try AdministratorShell.run(
                command,
                cancelled: SystemProxyServiceError.helperAuthorizationCancelled,
                failed: SystemProxyServiceError.helperInstallFailed)
        }.value

        // Old ad-hoc builds may own the registration. Migration must work even if unregister fails.
        let legacyPlist = "\(ProxyHelperConstants.legacyServiceName).plist"
        try? await SMAppService.daemon(plistName: legacyPlist).unregister()
    }

    static func installShellCommand(
        sourceBinary: String,
        sourcePlist: String,
        pending: String,
        receipt: String) -> String
    {
        let pendingPath = AdministratorShell.shellQuoted(pending)
        let receiptPath = AdministratorShell.shellQuoted(receipt)
        let binary = AdministratorShell.shellQuoted(sourceBinary)
        let plist = AdministratorShell.shellQuoted(sourcePlist)
        let destBinary = AdministratorShell.shellQuoted(ProxyHelperConstants.installedHelperPath)
        let destPlist = AdministratorShell.shellQuoted(ProxyHelperConstants.installedPlistPath)
        let versionFile = AdministratorShell.shellQuoted(ProxyHelperConstants.installedVersionPath)
        let label = ProxyHelperConstants.machServiceName
        let legacy = ProxyHelperConstants.legacyServiceName

        return """
        set -e
        /bin/mkdir -p /Library/PrivilegedHelperTools /Library/LaunchDaemons
        work=$(/usr/bin/mktemp -d /Library/PrivilegedHelperTools/.clashbar.XXXXXXXX)
        swapping=0
        loaded=0
        restore_file() {
            if [ -f "$1" ]; then /bin/mv -f "$1" "$2"; else /bin/rm -f "$2"; fi
        }
        finish() {
            result=$?
            trap - EXIT
            if [ "$swapping" = 1 ]; then
                /bin/launchctl bootout system/\(label) >/dev/null 2>&1 || true
                restore_file "$work/old-helper" \(destBinary)
                restore_file "$work/old-plist" \(destPlist)
                restore_file "$work/old-version" \(versionFile)
                if [ "$loaded" = 1 ]; then
                    /bin/launchctl bootstrap system \(destPlist)
                fi
            fi
            /bin/rm -f \(pendingPath)
            /bin/rm -rf "$work"
            exit "$result"
        }
        trap finish EXIT
        trap 'exit 1' HUP INT TERM
        /bin/cp -X \(binary) "$work/helper"
        /bin/cp -X \(plist) "$work/plist"
        /usr/bin/plutil -lint "$work/plist" >/dev/null
        test -s "$work/helper"
        echo \(ProxyHelperConstants.helperVersion) > "$work/version"
        /usr/sbin/chown root:wheel "$work/helper" "$work/plist" "$work/version"
        /bin/chmod 755 "$work/helper"
        /bin/chmod 644 "$work/plist" "$work/version"
        for file in "$work/helper" "$work/plist"; do
            /usr/bin/xattr -c "$file" 2>/dev/null || true
            if /usr/bin/xattr -p com.apple.quarantine "$file" >/dev/null 2>&1; then
                echo "Failed to remove helper quarantine." >&2
                exit 1
            fi
        done
        if [ -f \(destBinary) ]; then /bin/cp -p \(destBinary) "$work/old-helper"; fi
        if [ -f \(destPlist) ]; then /bin/cp -p \(destPlist) "$work/old-plist"; fi
        if [ -f \(versionFile) ]; then /bin/cp -p \(versionFile) "$work/old-version"; fi
        if /bin/launchctl print system/\(label) >/dev/null 2>&1; then
            loaded=1
            /bin/launchctl bootout system/\(label)
        fi
        swapping=1
        /bin/mv -f "$work/helper" \(destBinary)
        /bin/mv -f "$work/plist" \(destPlist)
        /bin/launchctl enable system/\(label)
        if ! /bin/launchctl bootstrap system \(destPlist) 2>/dev/null; then
            /bin/sleep 0.1
            /bin/launchctl bootout system/\(label) >/dev/null 2>&1 || true
            /bin/launchctl bootstrap system \(destPlist)
        fi
        /bin/launchctl kickstart -k system/\(label)
        /bin/launchctl print system/\(label) >/dev/null
        /usr/bin/touch \(pendingPath)
        remaining=100
        while [ ! -f \(receiptPath) ]; do
            if [ "$remaining" -le 0 ]; then
                echo "The new helper did not confirm its XPC version." >&2
                exit 1
            fi
            remaining=$((remaining - 1))
            /bin/sleep 0.1
        done
        /bin/mv -f "$work/version" \(versionFile)
        swapping=0
        /bin/launchctl bootout system/\(legacy) >/dev/null 2>&1 || true
        /bin/rm -f /Library/LaunchDaemons/\(legacy).plist || true
        /bin/rm -f /Library/PrivilegedHelperTools/\(legacy) /Library/PrivilegedHelperTools/\(legacy).version || true
        """
    }
}
