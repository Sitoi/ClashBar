import Foundation

struct ProviderSummary: Decodable, Equatable {
    let providers: [String: ProviderDetail]
}

struct ProviderDetail: Decodable, Equatable {
    let name: String?
    let vehicleType: String?
    let testUrl: String?
    let timeout: Int?
    let updatedAt: String?
    let ruleCount: Int?
    let subscriptionInfo: ProviderSubscriptionInfo?
    let proxies: [ProviderProxyNode]?

    init(
        name: String?,
        vehicleType: String?,
        testUrl: String?,
        timeout: Int?,
        updatedAt: String?,
        ruleCount: Int?,
        subscriptionInfo: ProviderSubscriptionInfo?,
        proxies: [ProviderProxyNode]?)
    {
        self.name = name
        self.vehicleType = vehicleType
        self.testUrl = testUrl.trimmedNonEmpty
        self.timeout = timeout.positiveOrNil
        self.updatedAt = updatedAt
        self.ruleCount = ruleCount
        self.subscriptionInfo = subscriptionInfo
        self.proxies = proxies
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: MihomoKey.self)
        self.name = try container.decodeIfPresent(String.self, forKey: "name")
        self.vehicleType = try container.decodeIfPresent(String.self, forKey: "vehicleType")
        self.testUrl = try container.decodeIfPresent(String.self, forKey: "testUrl").trimmedNonEmpty
        self.timeout = container.decodeFlexibleInt(forKey: "timeout").positiveOrNil
        self.updatedAt = try container.decodeIfPresent(String.self, forKey: "updatedAt")
        self.ruleCount = try container.decodeIfPresent(Int.self, forKey: "ruleCount")
            ?? container.decodeIfPresent(Int.self, forKey: "rulesCount")
            ?? container.decodeIfPresent(Int.self, forKey: "count")
        self.subscriptionInfo = try container.decodeIfPresent(ProviderSubscriptionInfo.self, forKey: "subscriptionInfo")
        self.proxies = try container.decodeIfPresent([ProviderProxyNode].self, forKey: "proxies")
    }

    func with(proxies: [ProviderProxyNode]?) -> ProviderDetail {
        ProviderDetail(
            name: self.name,
            vehicleType: self.vehicleType,
            testUrl: self.testUrl,
            timeout: self.timeout,
            updatedAt: self.updatedAt,
            ruleCount: self.ruleCount,
            subscriptionInfo: self.subscriptionInfo,
            proxies: proxies)
    }
}

struct ProviderSubscriptionInfo: Decodable, Equatable {
    let upload: Int64?
    let download: Int64?
    let total: Int64?
    let expire: Int64?

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: MihomoKey.self)
        self.upload = c.decodeInt64WithFallback(primary: "upload", fallback: "Upload")
        self.download = c.decodeInt64WithFallback(primary: "download", fallback: "Download")
        self.total = c.decodeInt64WithFallback(primary: "total", fallback: "Total")
        self.expire = c.decodeInt64WithFallback(primary: "expire", fallback: "Expire")
    }
}

struct ProviderProxyNode: Decodable, Equatable {
    let name: String
    let type: String?
    let delayHistory: [ProxyDelaySample]

    init(name: String, type: String? = nil, delayHistory: [ProxyDelaySample] = []) {
        self.name = name
        self.type = type
        self.delayHistory = delayHistory
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: MihomoKey.self)
        self.name = try container.decodeIfPresent(String.self, forKey: "name") ?? "-"
        self.type = try container.decodeIfPresent(String.self, forKey: "type")
        self.delayHistory = container.decodeDelayHistory(forKey: "history")
    }
}
