import Foundation

struct ProxyDelaySample: Equatable {
    let delay: Int
    let time: Date?
    /// Only local measurements have a request window. Mihomo may report the same test on the next poll.
    var startedAt: Date?
}

struct FlexibleDelayHistoryEntry: Decodable {
    let delay: Int?
    let time: String?

    private enum CodingKeys: String, CodingKey {
        case delay, time
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.delay = container.decodeFlexibleInt(forKey: .delay)
        self.time = try? container.decode(String.self, forKey: .time)
    }

    var sample: ProxyDelaySample? {
        guard let delay else { return nil }
        let date = self.time.flatMap {
            (try? Date($0, strategy: Date.ISO8601FormatStyle(includingFractionalSeconds: true)))
                ?? (try? Date($0, strategy: .iso8601))
        }
        return ProxyDelaySample(delay: delay, time: date)
    }
}

enum ProxyDelayHistory {
    static let limit = 4

    static func merge(api: [ProxyDelaySample], previous: [ProxyDelaySample]) -> [ProxyDelaySample] {
        guard let latest = api.last else { return previous }
        // Older controllers omit time. A changed history must still displace stale values.
        guard latest.time != nil else {
            let known = previous.filter { $0.startedAt == nil }
            if !known.isEmpty, api.suffix(known.count).elementsEqual(known) { return previous }
            return Array(api.suffix(self.limit))
        }

        var samples = api
        for sample in previous {
            guard let time = sample.time else { continue }
            if let start = sample.startedAt {
                let window = start...max(start, time)
                if api.contains(where: { $0.delay == sample.delay && window.contains($0.time ?? .distantPast) }) {
                    continue
                }
            } else if api.contains(where: { $0.time == time }) {
                continue
            }
            samples.append(sample)
        }
        return Array(samples.sorted { ($0.time ?? .distantPast) < ($1.time ?? .distantPast) }.suffix(self.limit))
    }

    static func isTestFailure(_ error: Error) -> Bool {
        if let error = error as? URLError { return error.code == .timedOut }
        guard case let APIError.statusCode(code, message) = error, code != 401, code != 403,
              code != 404 else { return false }
        let detail = message.lowercased()
        return code == 504 || code == 408 || detail.contains("timeout") || detail.contains("delay test")
    }
}

struct ProxyGroupsResponse: Decodable, Equatable {
    let proxies: [String: ProxyGroup]
}

struct ProxyGroup: Decodable, Equatable {
    let name: String
    let type: String?
    let now: String?
    let all: [String]
    let testUrl: String?
    let timeout: Int?
    let icon: String?
    let hidden: Bool?
    let delayHistory: [ProxyDelaySample]

    init(
        name: String,
        type: String? = nil,
        now: String? = nil,
        all: [String],
        testUrl: String? = nil,
        timeout: Int? = nil,
        icon: String? = nil,
        hidden: Bool? = nil,
        delayHistory: [ProxyDelaySample] = [])
    {
        self.name = name
        self.type = type
        self.now = now
        self.all = all
        self.testUrl = testUrl.trimmedNonEmpty
        self.timeout = timeout.positiveOrNil
        self.icon = icon.trimmedNonEmpty
        self.hidden = hidden
        self.delayHistory = delayHistory
    }

    func measuredDelays(_ response: [String: Int]) -> [String: Int] {
        var delays = response
        for name in self.all where delays[name] == nil {
            delays[name] = 0
        }
        return delays
    }

    private enum CodingKeys: String, CodingKey {
        case name
        case type
        case now
        case all
        case testUrl
        case timeout
        case icon
        case hidden
        case history
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.name = try container.decodeIfPresent(String.self, forKey: .name) ?? "Unknown"
        self.type = try container.decodeIfPresent(String.self, forKey: .type)
        self.now = try container.decodeIfPresent(String.self, forKey: .now)
        self.all = try container.decodeIfPresent([String].self, forKey: .all) ?? []
        self.testUrl = try container.decodeIfPresent(String.self, forKey: .testUrl).trimmedNonEmpty
        self.timeout = container.decodeFlexibleInt(forKey: .timeout).positiveOrNil
        self.icon = try container.decodeIfPresent(String.self, forKey: .icon).trimmedNonEmpty
        self.hidden = try container.decodeIfPresent(Bool.self, forKey: .hidden)
        self.delayHistory = container.decodeDelayHistory(forKey: .history)
    }
}

struct ConfigSnapshot: Codable, Equatable {
    struct TunConfig: Codable, Equatable {
        let enable: Bool?
        let stack: String?

        private enum CodingKeys: String, CodingKey {
            case enable
            case stack
        }

        init(enable: Bool?, stack: String?) {
            self.enable = enable
            self.stack = stack
        }

        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            self.enable = container.decodeFlexibleBool(forKey: .enable)
            self.stack = container.decodeFlexibleString(forKey: .stack)
        }
    }

    let allowLan: Bool?
    let mode: String?
    let logLevel: String?
    let ipv6: Bool?
    let tcpConcurrent: Bool?
    let port: Int?
    let socksPort: Int?
    let redirPort: Int?
    let tproxyPort: Int?
    let mixedPort: Int?
    let tun: TunConfig?
    let externalController: String?
    let externalUI: String?
    let externalUIURL: String?
    let externalUIName: String?

    var tunEnabled: Bool? {
        self.tun?.enable
    }

    private enum CodingKeys: String, CodingKey {
        case allowLan = "allow-lan"
        case mode
        case logLevel = "log-level"
        case ipv6
        case tcpConcurrent = "tcp-concurrent"
        case port
        case socksPort = "socks-port"
        case redirPort = "redir-port"
        case tproxyPort = "tproxy-port"
        case mixedPort = "mixed-port"
        case tun
        case externalController = "external-controller"
        case externalUI = "external-ui"
        case externalUIURL = "external-ui-url"
        case externalUIName = "external-ui-name"
    }
}
