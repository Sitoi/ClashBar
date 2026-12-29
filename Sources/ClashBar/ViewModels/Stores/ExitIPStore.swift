import Combine
import Foundation

@MainActor
final class ExitIPStore: ObservableObject {
    struct Route: Equatable {
        let revision: Int
        let mode: CoreMode
        let config: String
        let proxy: Bool
        let endpoint: String?
        let tun: Bool
        let stack: String?
        let running: Bool
        let switching: Bool
        let nodes: [String?]

        var allowsAutomaticCheck: Bool {
            self.running && !self.switching && self.mode != .direct && (self.proxy || self.tun)
        }
    }

    struct Check {
        var measurement: ExitIPService.Measurement?
        var samples: [Int] = []
        var loading = false
    }

    @Published private(set) var checks: [URL: Check] = [:]
    private var tasks: [URL: Task<Void, Never>] = [:]
    private var route: Route?
    private var lastCheckedRevision: Int?

    func prepare(for route: Route) {
        guard self.route != route else { return }
        self.cancelPending()
        guard !route.switching else { return }
        self.route = route
        self.checks.removeAll()
        // A switch interrupted by Direct mode must not replay when the user leaves it.
        if route.mode == .direct, self.lastCheckedRevision != nil {
            self.lastCheckedRevision = route.revision
        }
    }

    func cancelPending() {
        for (url, task) in self.tasks {
            task.cancel()
            if self.checks[url]?.measurement == nil {
                self.lastCheckedRevision = nil
                self.checks[url] = nil
            } else {
                self.checks[url]?.loading = false
            }
        }
        self.tasks.removeAll()
    }

    func updateSites(_ urls: [URL]) {
        self.cancelPending()
        self.checks = self.checks.filter { urls.contains($0.key) }
        self.lastCheckedRevision = nil
    }

    func needsCheck(for revision: Int) -> Bool {
        self.lastCheckedRevision != revision
    }

    func check(
        _ urls: [URL],
        route: Route,
        measure: @escaping @Sendable (URL) async -> ExitIPService.Measurement)
    {
        guard !route.switching else { return }
        self.prepare(for: route)
        self.lastCheckedRevision = route.revision
        for url in urls where self.tasks[url] == nil {
            self.checks[url, default: Check()].loading = true
            self.tasks[url] = Task { [weak self] in
                guard !Task.isCancelled else { return }
                let result = await measure(url)
                guard let self, !Task.isCancelled, var check = self.checks[url] else { return }
                check.measurement = result
                check.loading = false
                if let ms = result.milliseconds {
                    check.samples = Array((check.samples + [ms]).suffix(ProxyDelayHistory.limit))
                } else {
                    check.samples.removeAll()
                }
                self.tasks[url] = nil
                self.checks[url] = check
            }
        }
    }
}
