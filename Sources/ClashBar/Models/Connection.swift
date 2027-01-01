import Foundation

struct ConnectionsSnapshot: Decodable, Equatable {
    let connections: [ConnectionSummary]

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: MihomoKey.self)
        self.connections = try container.decodeIfPresent([ConnectionSummary].self, forKey: "connections") ?? []
    }

    func retainedConnections(forDashboard: Bool) -> [ConnectionSummary] {
        forDashboard ? self.connections : Array(self.connections.prefix(120))
    }
}

struct ConnectionSummary: Decodable, Equatable, Identifiable {
    let id: String
    let upload: Int64?
    let download: Int64?
    let start: String?
    let startTimestamp: TimeInterval?
    let rule: String?
    let rulePayload: String?
    let chains: [String]?
    let metadata: ConnectionMetadata?

    static func parseTimestamp(_ start: String?) -> TimeInterval? {
        guard let value = start?.trimmingCharacters(in: .whitespaces), !value.isEmpty else { return nil }
        return ValueFormatter.parseISO8601Date(value)?.timeIntervalSince1970
    }

    init(
        id: String,
        upload: Int64?,
        download: Int64?,
        start: String?,
        rule: String?,
        rulePayload: String?,
        chains: [String]?,
        metadata: ConnectionMetadata?)
    {
        self.id = id
        self.upload = upload
        self.download = download
        self.start = start
        self.startTimestamp = Self.parseTimestamp(start)
        self.rule = rule
        self.rulePayload = rulePayload
        self.chains = chains
        self.metadata = metadata
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: MihomoKey.self)

        self.id = try container.decode(String.self, forKey: "id")
        self.upload = try container.decodeIfPresent(Int64.self, forKey: "upload")
        self.download = try container.decodeIfPresent(Int64.self, forKey: "download")
        self.start = try container.decodeIfPresent(String.self, forKey: "start")
        self.startTimestamp = Self.parseTimestamp(self.start)
        self.rule = try container.decodeIfPresent(String.self, forKey: "rule")
        self.metadata = try container.decodeIfPresent(ConnectionMetadata.self, forKey: "metadata")
        self.rulePayload = container.decodeString(
            keys: ["rulePayload", "rule_payload", "rulepayload", "payload"])
        self.chains = container.decodeStringArray(keys: ["chains", "chain"])
    }
}

struct ConnectionMetadata: Decodable, Equatable {
    let network: String?
    let sourceIP: String?
    let destinationIP: String?
    let host: String?

    init(network: String?, sourceIP: String?, destinationIP: String?, host: String?) {
        self.network = network
        self.sourceIP = sourceIP
        self.destinationIP = destinationIP
        self.host = host
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: MihomoKey.self)

        self.network = try container.decodeIfPresent(String.self, forKey: "network").trimmedNonEmpty
            ?? container.decodeString(keys: ["networkType", "type"])
        self.sourceIP = try container.decodeIfPresent(String.self, forKey: "sourceIP").trimmedNonEmpty
            ?? container.decodeString(keys: ["source_ip", "source", "clientIP"])
        self.destinationIP = try container.decodeIfPresent(String.self, forKey: "destinationIP").trimmedNonEmpty
            ?? container.decodeString(
                keys: ["destination_ip", "destination", "remoteIP", "remoteAddress"])
        self.host = try container.decodeIfPresent(String.self, forKey: "host").trimmedNonEmpty
            ?? container.decodeString(keys: ["destinationHost", "remoteHost", "addr"])
    }
}

extension KeyedDecodingContainer where Key == MihomoKey {
    fileprivate func decodeString(keys: [Key]) -> String? {
        for key in keys {
            if let value = self.decodeFlexibleString(forKey: key) { return value }
        }
        return nil
    }

    fileprivate func decodeStringArray(keys: [Key]) -> [String]? {
        for key in keys {
            if let rawValues = try? self.decodeIfPresent([String].self, forKey: key) {
                let values = rawValues.compactMap(\.trimmedNonEmpty)
                if !values.isEmpty {
                    return values
                }
            }

            if let rawValue = try? self.decodeIfPresent(String.self, forKey: key),
               let value = rawValue.trimmedNonEmpty
            {
                return [value]
            }
        }
        return nil
    }
}
