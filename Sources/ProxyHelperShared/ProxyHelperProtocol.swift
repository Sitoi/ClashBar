import Foundation

public enum ProxyHelperConstants {
    // The SMAppService job from 0.3.4 may still claim the old name at boot.
    public static let legacyServiceName = "com.clashbar.helper"
    public static let machServiceName = "com.clashbar.proxyhelper"
    public static let daemonPlistName = "\(machServiceName).plist"
    public static let helperBundleProgram = "Contents/Library/HelperTools/\(machServiceName)"
    public static let helperBundlePlist = "Contents/Library/LaunchDaemons/\(daemonPlistName)"
    public static let installedHelperPath = "/Library/PrivilegedHelperTools/\(machServiceName)"
    public static let installedPlistPath = "/Library/LaunchDaemons/\(daemonPlistName)"
    public static let installedVersionPath = "\(installedHelperPath).version"
    public static let helperVersion = 4
    public static let allowedClientBundleIdentifier = "com.clashbar"
    public static let allowedClientRequirement = "identifier \"\(allowedClientBundleIdentifier)\""
}

@objc(ProxyHelperProtocol)
public protocol ProxyHelperProtocol {
    func ping(completion: @escaping (Bool, String?) -> Void)
    func setSystemProxy(
        host: String,
        httpPort: Int,
        httpsPort: Int,
        socksPort: Int,
        completion: @escaping (Bool, String?) -> Void)
    func restoreSystemProxyIfDisabled(
        host: String,
        httpPort: Int,
        httpsPort: Int,
        socksPort: Int,
        completion: @escaping (Bool, Bool, String?) -> Void)
    func clearSystemProxy(completion: @escaping (Bool, String?) -> Void)
    func clearMatchingSystemProxy(
        host: String,
        httpPort: Int,
        httpsPort: Int,
        socksPort: Int,
        completion: @escaping (Bool, Bool, String?) -> Void)
    func getSystemProxyState(completion: @escaping (Bool, Bool, String?) -> Void)
    func getSystemProxyActiveTarget(completion: @escaping (Bool, String?, Int, String?) -> Void)
    func isSystemProxyConfigured(
        host: String,
        httpPort: Int,
        httpsPort: Int,
        socksPort: Int,
        completion: @escaping (Bool, Bool, String?) -> Void)
    func getSystemProxyExceptions(completion: @escaping (Bool, String?, String?) -> Void)
    func setSystemProxyExceptions(serializedExceptions: String, completion: @escaping (Bool, String?) -> Void)
}
