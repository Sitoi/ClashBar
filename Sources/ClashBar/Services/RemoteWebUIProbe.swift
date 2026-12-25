import Foundation

final class RemoteWebUIProbe: NSObject, URLSessionTaskDelegate {
    static func find(root: URL, session injected: URLSession?) async -> URL? {
        let session = injected ?? URLSessionFactory.makeEphemeralSession(options: .init(
            timeoutIntervalForRequest: 1.5,
            timeoutIntervalForResource: 2))
        defer { if injected == nil { session.invalidateAndCancel() } }

        // Check only public UI files on the selected controller, without its API credentials.
        for url in [root, root.appendingPathComponent("xd", isDirectory: true)] {
            guard !Task.isCancelled else { return nil }
            do {
                let (bytes, response) = try await session.bytes(from: url, delegate: RemoteWebUIProbe())
                guard let http = response as? HTTPURLResponse, http.url == url,
                      http.statusCode == 200, http.mimeType == "text/html"
                else { continue }
                // A directory listing can also be a successful HTML response.
                var prefix = Data()
                for try await byte in bytes.prefix(65536) { prefix.append(byte) }
                guard let html = String(data: prefix, encoding: .utf8)?.lowercased() else { continue }
                if html.contains("<script"), !html.contains("<form") { return url }
            } catch {
                return nil
            }
        }
        return nil
    }

    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest) async -> URLRequest?
    {
        nil
    }
}
