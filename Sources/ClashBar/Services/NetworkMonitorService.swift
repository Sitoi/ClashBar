import Foundation
import Network

enum NetworkReachabilityStatus: Equatable {
    case unknown
    case online
    case offline

    init(pathStatus: NWPath.Status) {
        if pathStatus == .satisfied {
            self = .online
        } else {
            self = .offline
        }
    }
}

final class NetworkReachabilityMonitor {
    typealias StatusHandler = @Sendable (NetworkReachabilityStatus) -> Void

    private let queue: DispatchQueue
    private var monitor: NWPathMonitor?
    private var statusHandler: StatusHandler?

    init(queue: DispatchQueue = DispatchQueue(label: "com.clashbar.network-reachability", qos: .utility)) {
        self.queue = queue
    }

    deinit {
        self.stop()
    }

    func start(handler: @escaping StatusHandler) {
        self.stop()

        self.statusHandler = handler
        let monitor = NWPathMonitor()
        monitor.pathUpdateHandler = { path in
            handler(NetworkReachabilityStatus(pathStatus: path.status))
        }
        monitor.start(queue: self.queue)
        self.monitor = monitor
    }

    func restartIfNeeded() {
        guard let statusHandler else { return }
        self.start(handler: statusHandler)
    }

    func stop() {
        self.monitor?.cancel()
        self.monitor = nil
        self.statusHandler = nil
    }
}

enum NetworkRecoveryProbe {
    static func canReachInternet() async -> Bool {
        let configuration = URLSessionFactory.makeEphemeralConfiguration(options: .init(
            timeoutIntervalForRequest: 3,
            timeoutIntervalForResource: 5))
        // The local proxy may still be configured while its core is stopped.
        configuration.connectionProxyDictionary = [:]
        let session = URLSession(configuration: configuration)
        defer { session.invalidateAndCancel() }

        for endpoint in ["https://www.gstatic.com/generate_204", "https://captive.apple.com/hotspot-detect.html"] {
            guard !Task.isCancelled, let url = URL(string: endpoint) else { return false }
            guard let (data, response) = try? await session.data(from: url),
                  let http = response as? HTTPURLResponse,
                  http.url == url
            else { continue }
            if self.isSuccessful(status: http.statusCode, data: data) { return true }
        }
        return false
    }

    static func isSuccessful(status: Int, data: Data) -> Bool {
        if status == 204 { return true }
        guard status == 200, let html = String(data: data, encoding: .utf8) else { return false }
        return html.localizedCaseInsensitiveContains("<body>Success</body>")
    }
}
