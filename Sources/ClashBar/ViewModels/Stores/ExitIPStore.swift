import Combine
import Foundation

@MainActor
final class ExitIPStore: ObservableObject {
    enum Policy {
        case direct, reject
    }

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
        let nodes: [String: String]
        let nodeTypes: [String: String]
        let rules: [RuleItem]
        let bypass: [String]
        let remoteProxy: Bool

        var allowsAutomaticCheck: Bool {
            self.running && !self.switching && self.mode != .direct && (self.proxy || self.tun)
        }

        @concurrent
        func policy(for url: URL) async -> Policy? {
            guard self.running, self.proxy || self.tun, !self.remoteProxy, let host = url.host?.lowercased() else {
                return nil
            }
            if self.proxy, !self.tun, self.bypass.contains(where: {
                NSPredicate(format: "SELF LIKE[c] %@", $0).evaluate(with: host)
            }) { return nil }
            if self.mode == .direct { return .direct }
            guard var name = self.mode == .global ? "GLOBAL" : self.matchingProxy(for: host) else { return nil }
            var visited = Set<String>()
            while let next = self.nodes[name] {
                guard visited.insert(name).inserted, !next.isEmpty else { return nil }
                name = next
            }
            switch (self.nodeTypes[name] ?? name).uppercased() {
            case "DIRECT": return .direct
            case "REJECT", "REJECT-DROP", "REJECTDROP": return .reject
            default: return nil
            }
        }

        /// Preserve first-match precedence. A rule set or IP-based rule might win before a later domain rule.
        private func matchingProxy(for host: String) -> String? {
            for rule in self.rules {
                guard !Task.isCancelled, let type = rule.type?.uppercased() else { return nil }
                if type == "MATCH" || type == "FINAL" { return rule.proxy }
                guard let value = rule.payload?.lowercased(), !value.isEmpty else { return nil }
                switch type {
                case "DOMAIN": if host == value { return rule.proxy }
                case "DOMAINSUFFIX", "DOMAIN-SUFFIX":
                    if host == value || host.hasSuffix("." + value) { return rule.proxy }
                case "DOMAINKEYWORD", "DOMAIN-KEYWORD": if host.contains(value) { return rule.proxy }
                default: return nil
                }
            }
            return nil
        }
    }

    struct Check {
        var policy: Policy?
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
        // A switch interrupted by Direct mode must not replay when the user leaves it.
        if route.mode == .direct, self.lastCheckedRevision != nil || self.route?.allowsAutomaticCheck == true {
            self.lastCheckedRevision = route.revision
        } else if self.route?.allowsAutomaticCheck == true, route.allowsAutomaticCheck {
            // The controller can update rules or selections without a local switch.
            self.lastCheckedRevision = nil
        }
        self.route = route
        self.checks.removeAll()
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
                let policy = await route.policy(for: url)
                guard !Task.isCancelled else { return }
                let result = policy == .reject ? nil : await measure(url)
                guard let self, !Task.isCancelled, var check = self.checks[url] else { return }
                check.policy = policy
                check.measurement = result
                check.loading = false
                if let ms = result?.milliseconds {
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
