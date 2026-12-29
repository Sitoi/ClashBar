import Foundation
import Network

final class ExitIPService: NSObject, URLSessionTaskDelegate {
    static let defaults = ["x.com", "openai.com", "anthropic.com", "claude.ai"]
    static let maxSites = 10

    struct Address: Equatable {
        let ip: String
        let country: String?

        var flag: String? {
            guard let country else { return nil }
            let symbols = country.unicodeScalars.compactMap { UnicodeScalar($0.value + 127_397) }
            return String(String.UnicodeScalarView(symbols))
        }
    }

    enum Result: Equatable {
        case address(Address)
        case unsupported
        case failed
    }

    struct Measurement: Equatable {
        let result: Result
        let milliseconds: Int?

        static let failed = Measurement(result: .failed, milliseconds: nil)
    }

    static func targets(_ sites: [String]) -> [URL]? {
        guard sites.count <= self.maxSites else { return nil }
        var urls: [URL] = []
        for site in sites {
            let value = site.trimmed
            let explicit = value.contains("://")
            guard !value.isEmpty, !value.contains(where: \.isWhitespace),
                  !value.contains("\\"),
                  explicit || !value.contains(where: { "/?#".contains($0) }),
                  var parts = URLComponents(string: explicit ? value : "https://\(value)"),
                  parts.scheme?.lowercased() == "https", let host = parts.host, !host.isEmpty,
                  parts.user == nil, parts.password == nil, parts.fragment == nil,
                  (1...65535).contains(parts.port ?? 443) else { return nil }
            parts.scheme = "https"
            parts.host = host.lowercased()
            if !explicit { parts.path = "/cdn-cgi/trace" }
            if parts.path.isEmpty { parts.path = "/" }
            guard let url = parts.url, !urls.contains(url) else { return nil }
            urls.append(url)
        }
        return urls
    }

    /// Keep the request on the named site, even when it redirects to a sign-in page or another IP service.
    func urlSession(
        _: URLSession,
        task _: URLSessionTask,
        willPerformHTTPRedirection _: HTTPURLResponse,
        newRequest _: URLRequest) async -> URLRequest?
    {
        nil
    }

    static func check(_ url: URL, session injected: URLSession? = nil) async -> Measurement {
        guard !Task.isCancelled else { return .failed }
        let session = injected ?? URLSessionFactory.makeEphemeralSession(options: .init(
            timeoutIntervalForRequest: 6,
            timeoutIntervalForResource: 10))
        defer { if injected == nil { session.invalidateAndCancel() } }
        do {
            var request = URLRequest(url: url)
            request.setValue("no-cache", forHTTPHeaderField: "Cache-Control")
            let start = ContinuousClock.now
            let (bytes, response) = try await session.bytes(for: request, delegate: ExitIPService())
            guard let http = response as? HTTPURLResponse, http.url == url else { return .failed }
            // Measure through response headers, independently of body size and parsing time.
            let ms = max(1, Int((start.duration(to: .now) / .milliseconds(1)).rounded()))
            guard http.statusCode == 200 else {
                let unsupported = (300...399).contains(http.statusCode) || http.statusCode == 404
                return Measurement(result: unsupported ? .unsupported : .failed, milliseconds: ms)
            }
            var data = Data()
            for try await byte in bytes {
                guard data.count < 16384 else { return Measurement(result: .unsupported, milliseconds: ms) }
                data.append(byte)
            }
            return Measurement(result: self.parse(data), milliseconds: ms)
        } catch {
            return .failed
        }
    }

    static func parse(_ data: Data) -> Result {
        guard let text = String(data: data, encoding: .utf8)?.trimmedNonEmpty,
              !text.utf8.contains(0) else { return .unsupported }
        var ip = text
        var codes: [String?] = []
        if let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            guard let value = json["ip"] as? String else { return .unsupported }
            ip = value.trimmed
            codes = ["cc", "country_code", "countryCode", "country"].map { json[$0] as? String }
        } else if text.contains("=") {
            let lines = text.split(whereSeparator: \.isNewline)
            let addresses = lines.filter { $0.hasPrefix("ip=") }
            guard lines.allSatisfy({ $0.contains("=") }),
                  addresses.count == 1, let line = addresses.first else { return .unsupported }
            ip = String(line.dropFirst(3))
            codes = [lines.first(where: { $0.hasPrefix("loc=") }).map { String($0.dropFirst(4)) }]
        }
        guard !ip.contains("%"), !ip.utf8.contains(0),
              IPv4Address(ip) != nil || IPv6Address(ip) != nil else { return .unsupported }
        let country = codes.compactMap { $0?.trimmed.uppercased() }.first {
            $0.utf8.count == 2 && $0 != "XX" && $0 != "ZZ" && Locale.Region.isoRegions.contains(Locale.Region($0))
        }
        return .address(Address(ip: ip, country: country))
    }
}
