import Foundation

@MainActor
extension AppViewModel {
    private var defaultControllerAddress: String {
        "127.0.0.1:9090"
    }

    func applyExternalControllerFromConfig(_ rawValue: String) {
        let trimmed = rawValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }

        guard self.isValidExternalController(trimmed) else {
            self.appendExternalControllerWarningOnce(
                key: "invalid:\(trimmed)",
                message: "Ignored invalid external-controller value: \(trimmed)")
            return
        }

        if externalControllerDisplay != trimmed {
            externalControllerDisplay = trimmed
        }
        localExternalControllerDisplay = trimmed

        if let host = controllerHost(from: trimmed), !isLoopbackHost(host) {
            self.appendExternalControllerWarningOnce(
                key: "risk:\(host.lowercased())",
                message: "[security] external-controller host is not loopback: \(host)")
        }

        let clientController = self.normalizedControllerForClientAccess(trimmed)
        let didChangeController = controller != clientController
        if didChangeController {
            controller = clientController
        }
        self.refreshControllerUIURL()
        if didChangeController || apiClient == nil {
            ensureAPIClient()
        }
    }

    private func isValidExternalController(_ value: String) -> Bool {
        guard let components = parsedControllerComponents(from: value),
              let scheme = components.scheme?.lowercased(),
              let host = components.host,
              !host.isEmpty,
              scheme == "http" || scheme == "https"
        else {
            return false
        }
        if let port = components.port {
            return (1...65535).contains(port)
        }
        return true
    }

    func controllerHost(from value: String) -> String? {
        self.parsedControllerComponents(from: value)?.host
    }

    private func isLoopbackHost(_ host: String) -> Bool {
        let normalized = host.trimmingCharacters(in: CharacterSet(charactersIn: "[]")).lowercased()
        return normalized == "localhost" || normalized == "127.0.0.1" || normalized == "::1"
    }

    private func appendExternalControllerWarningOnce(key: String, message: String) {
        if externalControllerWarningKeys.insert(key).inserted {
            appendLog(level: "warning", message: message)
        }
    }

    func normalizedControllerAddress(_ value: String) -> String {
        if value.hasPrefix("http://") || value.hasPrefix("https://") {
            return value
        }
        return "http://\(value)"
    }

    private func parsedControllerComponents(from value: String) -> URLComponents? {
        URLComponents(string: self.normalizedControllerAddress(value))
    }

    func localController(from data: Data) throws -> String {
        guard let raw = String(data: data, encoding: .utf8)
        else { throw CocoaError(.fileReadInapplicableStringEncoding) }
        guard let address = self.parseYAMLScalarValue(forKey: "external-controller", fromConfigContent: raw)
        else { return self.defaultControllerAddress }
        // -ext-ctl requires a listen address, not an API URL. A malformed value
        // must never redirect the app to whatever happens to answer on 9090.
        guard let components = URLComponents(string: "http://\(address)"),
              let host = components.host, !host.isEmpty,
              let port = components.port, (1...65535).contains(port),
              components.user == nil, components.password == nil, components.path.isEmpty,
              components.query == nil, components.fragment == nil
        else { throw LocalControllerError.invalidAddress }
        let literal = host.trimmingCharacters(in: CharacterSet(charactersIn: "[]"))
        if literal.lowercased() == "localhost" { return "127.0.0.1:\(port)" }
        var ipv4 = in_addr()
        var ipv6 = in6_addr()
        guard inet_pton(AF_INET, literal, &ipv4) == 1 || inet_pton(AF_INET6, literal, &ipv6) == 1
        else { throw LocalControllerError.invalidAddress }
        return address
    }

    func applyExternalControllerFromSelectedConfigFile(configPath: String) {
        do {
            let data = try Data(contentsOf: URL(fileURLWithPath: configPath))
            try self.applyLocalController(self.localController(from: data), config: data)
        } catch {
            self.appendLog(level: "error", message: self.coreErrorMessage(error))
        }
    }

    func applyLocalController(_ address: String, config: Data) {
        guard let raw = String(data: config, encoding: .utf8) else { return }
        self.applyExternalControllerFromConfig(address)
        self.applyControllerSecretFromConfig(self.parseYAMLScalarValue(forKey: "secret", fromConfigContent: raw))
        self.applyExternalUIConfiguration(
            enabled: self.parseYAMLScalarValue(forKey: "external-ui", fromConfigContent: raw) != nil
                || self.parseYAMLScalarValue(forKey: "external-ui-url", fromConfigContent: raw) != nil,
            name: self.parseYAMLScalarValue(forKey: "external-ui-name", fromConfigContent: raw))
    }

    private func applyControllerSecretFromConfig(_ rawValue: String?) {
        let normalizedSecret = self.normalizedControllerSecret(rawValue)
        let currentSecret = self.normalizedControllerSecret(controllerSecret)
        if normalizedSecret != currentSecret {
            controllerSecret = normalizedSecret
        }
        self.refreshControllerUIURL()
        ensureAPIClient()
    }

    func applyExternalUIConfiguration(enabled: Bool, name: String?) {
        self.configuredExternalUIName = self.normalizedExternalUIName(name)
        self.hasConfiguredExternalUI = enabled || self.configuredExternalUIName != nil
        self.refreshControllerUIURL()
    }

    func refreshControllerUIURL() {
        let nextURL = self.makeControllerUIURL(
            self.controller,
            secret: self.controllerSecret,
            hasConfiguredExternalUI: self.hasConfiguredExternalUI,
            externalUIName: self.configuredExternalUIName)
        if self.controllerUIURL != nextURL {
            self.controllerUIURL = nextURL
        }
    }

    private func parseYAMLScalarValue(forKey key: String, fromConfigContent raw: String) -> String? {
        var topLevelIndent: Int?
        for line in raw.split(whereSeparator: \.isNewline) {
            let lineText = String(line)
            let indent = self.leadingWhitespaceCount(in: lineText)
            let content = String(lineText.dropFirst(indent))
            let trimmedContent = content.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmedContent.isEmpty || trimmedContent.hasPrefix("#") {
                continue
            }

            if topLevelIndent == nil {
                topLevelIndent = indent
            }
            guard indent == topLevelIndent,
                  let value = extractYAMLScalarValue(key: key, fromYAMLLineContent: content)
            else {
                continue
            }
            return value
        }
        return nil
    }

    private func extractYAMLScalarValue(key: String, fromYAMLLineContent line: String) -> String? {
        guard let colon = line.firstIndex(of: ":") else { return nil }
        let name = line[..<colon].trimmingCharacters(in: .whitespaces)
        guard name == key || name == "\"\(key)\"" || name == "'\(key)'" else { return nil }
        var value = String(line[line.index(after: colon)...])
        value = self.stripYAMLInlineComment(value).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty else { return nil }

        if (value.hasPrefix("\"") && value.hasSuffix("\"")) || (value.hasPrefix("'") && value.hasSuffix("'")) {
            guard value.count >= 2 else { return value }
            value.removeFirst()
            value.removeLast()
            value = value.trimmingCharacters(in: .whitespacesAndNewlines)
        }

        guard !value.isEmpty else { return nil }
        if value == "~" || value.lowercased() == "null" {
            return nil
        }
        return value
    }

    private func normalizedControllerSecret(_ value: String?) -> String? {
        guard let value else { return nil }
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        if trimmed == "~" || trimmed.lowercased() == "null" {
            return nil
        }
        return trimmed
    }

    func normalizedExternalUIName(_ value: String?) -> String? {
        guard var trimmed = value?.trimmedNonEmpty else { return nil }

        while trimmed.hasPrefix("/") {
            trimmed.removeFirst()
        }
        while trimmed.hasSuffix("/") {
            trimmed.removeLast()
        }

        guard !trimmed.contains("\\"), !trimmed.contains("://"),
              !trimmed.split(separator: "/").contains(where: { $0 == "." || $0 == ".." })
        else { return nil }
        return trimmed.trimmedNonEmpty
    }

    private func leadingWhitespaceCount(in line: String) -> Int {
        line.prefix { $0 == " " || $0 == "\t" }.count
    }

    private func stripYAMLInlineComment(_ value: String) -> String {
        var inSingleQuote = false
        var inDoubleQuote = false
        var isEscaped = false
        var result = ""

        for char in value {
            if isEscaped {
                result.append(char)
                isEscaped = false
                continue
            }

            if char == "\\", inDoubleQuote {
                result.append(char)
                isEscaped = true
                continue
            }

            if char == "'", !inDoubleQuote {
                inSingleQuote.toggle()
                result.append(char)
                continue
            }

            if char == "\"", !inSingleQuote {
                inDoubleQuote.toggle()
                result.append(char)
                continue
            }

            if char == "#", !inSingleQuote, !inDoubleQuote {
                break
            }

            result.append(char)
        }

        return result
    }

    private func normalizedControllerForClientAccess(_ value: String) -> String {
        guard let components = self.parsedControllerComponents(from: value),
              let host = components.host, let port = components.port else { return value }
        switch host.trimmingCharacters(in: CharacterSet(charactersIn: "[]")) {
        case "0.0.0.0": return "127.0.0.1:\(port)"
        case "::", "0:0:0:0:0:0:0:0": return "[::1]:\(port)"
        default: return value
        }
    }
}
