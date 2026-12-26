import SwiftUI

// swiftlint:disable:next type_name
private typealias T = MenuBarLayoutTokens

struct LogsTabView: TranslatingView {
    @EnvironmentObject var appViewModel: AppViewModel
    @EnvironmentObject var logsStore: LogsStore
    @StateObject private var viewModel = LogsViewModel()
    @State private var hoveredLogID: UUID?

    var body: some View {
        let logs = self.viewModel.visibleLogs

        return VStack(alignment: .leading, spacing: T.space4) {
            self.logsControlCard(filteredCount: logs.count)

            self.tabResults(
                isEmpty: logs.isEmpty,
                message: self.tr(self.logsStore.errorLogs.isEmpty ? "ui.empty.logs" : "ui.empty.logs.no_match"),
                symbol: "doc.text")
            {
                LazyVStack(alignment: .leading, spacing: 0) {
                    SeparatedForEach(data: logs) { log in
                        self.logEntryRow(log)
                            .menuRowPadding(vertical: T.space4)
                            .background(self.nativeHoverRowBackground(self.hoveredLogID == log.id))
                            .onHover {
                                self.hoveredLogID = self.nextHovered(
                                    current: self.hoveredLogID, target: log.id, isHovering: $0)
                            }
                    }
                }
            }
        }
        .onAppear { self.refreshData() }
        .onChange(of: self.logsStore.errorLogs) { _ in self.refreshData() }
        .onChange(of: self.viewModel.selectedSources) { _ in self.refreshData() }
        .onChange(of: self.viewModel.selectedLevels) { _ in self.refreshData() }
        .onChange(of: self.viewModel.searchText) { _ in self.refreshData() }
    }

    private func refreshData() {
        self.viewModel.updateVisibleLogs(
            from: self.logsStore.errorLogs,
            searchTextContent: { log in self.logSearchTextContent(for: log) },
            normalizedLevel: { level in self.normalizedLogLevel(level) },
            levelFilter: { level in self.logLevelFilter(level) })
    }

    func logsControlCard(filteredCount: Int) -> some View {
        self.listToolbar(
            placeholder: self.tr("ui.placeholder.search_logs"),
            search: self.$viewModel.searchText,
            counts: (filteredCount, self.logsStore.errorLogs.count))
        {
            self.logFilterMenu(
                symbol: "line.3.horizontal.decrease.circle",
                allTitle: self.tr("ui.log_source.all"),
                selection: self.$viewModel.selectedSources,
                title: { self.logSourceLabel($0) },
                toggle: self.viewModel.toggleSource)
            self.logFilterMenu(
                symbol: "slider.horizontal.3",
                allTitle: self.tr("ui.log_filter.all"),
                selection: self.$viewModel.selectedLevels,
                title: { self.tr($0.titleKey) },
                toggle: self.viewModel.toggleLevel)
            self.coreLogLevelMenu.fillControlWidth().frame(width: T.listAccessoryWidth)
        } actions: {
            self.compactTopIcon(
                "doc.on.doc",
                label: self.tr("ui.action.copy_all_logs"),
                toneOverride: T.accent)
            {
                self.appViewModel.copyAllLogs()
            }
            .help(self.tr("ui.action.copy_all_logs"))
            .disabled(self.logsStore.errorLogs.isEmpty)

            self.compactTopIcon(
                "trash",
                label: self.tr("ui.action.clear_all_logs"),
                role: .destructive,
                warning: true)
            {
                self.appViewModel.clearAllLogs()
            }
            .help(self.tr("ui.action.clear_all_logs"))
            .disabled(self.logsStore.errorLogs.isEmpty)
        }
    }

    private func logFilterMenu<Item: Hashable & CaseIterable>(
        symbol: String,
        allTitle: String,
        selection: Binding<Set<Item>>,
        title: @escaping (Item) -> String,
        toggle: @escaping (Item) -> Void) -> some View
    {
        let items = Array(Item.allCases)
        let selected = selection.wrappedValue
        let labels = items.filter(selected.contains).map(title)
        let summary = labels.first.map { labels.count > 1 ? "\($0) +\(labels.count - 1)" : $0 } ?? allTitle
        return self.filterMenu(
            title: summary,
            symbol: labels.count > 1 ? nil : symbol,
            isActive: !selected.isEmpty,
            help: labels.isEmpty ? allTitle : labels.joined(separator: ", "))
        {
            self.filterMenuItem(allTitle, selected: selected.isEmpty) {
                selection.wrappedValue = []
            }
            Divider()
            ForEach(items, id: \.self) { item in
                self.filterMenuItem(title(item), selected: selected.contains(item)) {
                    toggle(item)
                }
            }
        }
    }

    func logEntryRow(_ log: AppErrorLogEntry) -> some View {
        let level = self.normalizedLogLevel(log.level)
        let levelInfo = self.logLevelPresentation(level)
        let parsed = self.parseLogMessage(log.message)
        let tone = levelInfo.color
        let symbol = levelInfo.symbol
        let timestamp = ValueFormatter.dateTime(log.timestamp)
        let today = Calendar.current.isDateInToday(log.timestamp)

        return HStack(alignment: .top, spacing: T.space6) {
            Image(systemName: symbol)
                .font(.app(size: T.FontSize.caption, weight: .semibold))
                .foregroundStyle(tone)
                .accessibilityLabel(levelInfo.label)
                .frame(width: T.rowIconWidth, height: 14)

            VStack(alignment: .leading, spacing: T.space2) {
                HStack(spacing: T.space4) {
                    Text(self.logSourceLabel(log.source))
                        .font(.app(size: T.FontSize.caption, weight: .semibold))
                        .foregroundStyle(levelInfo.filter == .info ? nativeSecondaryLabel : nativePrimaryLabel)

                    if let protocolTag = parsed.protocolTag {
                        self.logMetadataSeparator
                        Text(protocolTag)
                            .font(.app(size: T.FontSize.caption, weight: .semibold))
                            .foregroundStyle(parsed.protocolColor)
                    }

                    Spacer(minLength: T.space4)
                    Text(today ? String(timestamp.suffix(8)) : timestamp)
                        .font(.app(size: T.FontSize.caption).monospacedDigit())
                        .help(timestamp)
                        .accessibilityLabel(timestamp)
                        .foregroundStyle(nativeSecondaryLabel)
                        .lineLimit(1)
                }

                Text(parsed.mainText)
                    .font(.app(size: T.FontSize.callout))
                    .foregroundStyle(nativePrimaryLabel)
                    .fixedSize(horizontal: false, vertical: true)

                if let detailText = parsed.detailText {
                    Text(detailText)
                        .font(.app(size: T.FontSize.caption, weight: .regular))
                        .foregroundStyle(nativeSecondaryLabel)
                        .lineLimit(2)
                        .help(detailText)
                        .padding(.leading, T.space6)
                        .overlay(alignment: .leading) {
                            Rectangle()
                                .fill(tone.opacity(T.Opacity.tint))
                                .frame(width: T.space1)
                        }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .contentShape(Rectangle())
        .contextMenu {
            Button {
                self.appViewModel.copyLogMessage(log)
            } label: {
                Label(self.tr("ui.action.copy_log_message"), systemImage: "doc.on.doc")
            }

            Button {
                self.appViewModel.copyLogEntry(log)
            } label: {
                Label(self.tr("ui.action.copy_log_entry"), systemImage: "doc.plaintext")
            }
        }
    }

    var logMetadataSeparator: some View {
        Text("•")
            .font(.app(size: T.FontSize.caption, weight: .regular))
            .foregroundStyle(nativeTertiaryLabel)
    }

    func normalizedLogLevel(_ raw: String) -> String {
        let lower = raw.trimmed.lowercased()
        if lower.contains("error") || lower.contains("err") {
            return "ERROR"
        }
        if lower.contains("warn") {
            return "WARNING"
        }
        return "INFO"
    }

    func logSourceLabel(_ source: AppLogSource) -> String {
        switch source {
        case .clashbar: self.tr("ui.log_source.clashbar")
        case .mihomo: self.tr("ui.log_source.mihomo")
        }
    }

    func logLevelPresentation(_ normalizedLevel: String)
        -> (filter: LogLevelFilter, label: String, color: Color, symbol: String)
    {
        let filter = self.logLevelFilter(normalizedLevel)
        switch filter {
        case .error:
            return (
                LogLevelFilter.error,
                self.tr("ui.log_filter.error"),
                T.criticalColor,
                "exclamationmark.octagon.fill")
        case .warning:
            return (
                LogLevelFilter.warning,
                self.tr("ui.log_filter.warning"),
                T.warningColor,
                "exclamationmark.triangle.fill")
        case .info:
            return (
                LogLevelFilter.info,
                self.tr("ui.log_filter.info"),
                T.accent,
                "info.circle.fill")
        }
    }

    func logLevelFilter(_ normalizedLevel: String) -> LogLevelFilter {
        switch normalizedLevel {
        case "ERROR":
            .error
        case "WARNING":
            .warning
        default:
            .info
        }
    }

    func parseLogMessage(_ raw: String)
    -> (protocolTag: String?, protocolColor: Color, mainText: String, detailText: String?) {
        var message = raw.trimmed
        if message.isEmpty {
            return (nil, nativeSecondaryLabel, self.tr("ui.common.na"), nil)
        }

        if let extracted = firstRegexCapture(in: message, regex: CachedLogRegex.msgField), !extracted.isEmpty {
            message = extracted
        }

        var detailText: String?
        if let trailingBracket = firstRegexCapture(in: message, regex: CachedLogRegex.trailingBracket) {
            detailText = trailingBracket
            message = message.replacingOccurrences(of: trailingBracket, with: "").trimmed
        }

        var protocolTag: String?
        var protocolColor = T.accent
        if let tag = firstRegexCapture(in: message, regex: CachedLogRegex.protocolTag) {
            protocolTag = tag
            message = message.replacingOccurrences(of: tag, with: "").trimmed

            let upper = tag.uppercased()
            if upper.contains("UDP") {
                protocolColor = T.warningColor
            }
            if upper.contains("DNS") {
                protocolColor = T.positiveColor
            }
            if upper.contains("HTTP") {
                protocolColor = T.accent
            }
        }

        if message.isEmpty {
            message = raw.trimmed
        }
        return (protocolTag, protocolColor, message, detailText)
    }

    func firstRegexCapture(in text: String, regex: NSRegularExpression?) -> String? {
        guard let regex else { return nil }
        let nsText = text as NSString
        let range = NSRange(location: 0, length: nsText.length)
        guard let match = regex.firstMatch(in: text, options: [], range: range), match.numberOfRanges > 1 else {
            return nil
        }
        let captureRange = match.range(at: 1)
        guard captureRange.location != NSNotFound else { return nil }
        return nsText.substring(with: captureRange)
    }

    func logSearchTextContent(for log: AppErrorLogEntry) -> String {
        let source = self.logSourceLabel(log.source)
        let level = self.normalizedLogLevel(log.level)
        let time = ValueFormatter.dateTime(log.timestamp)
        let message = log.message
        return "\(source) \(level) \(time) \(message)"
    }
}

private enum CachedLogRegex {
    static let msgField = try? NSRegularExpression(pattern: #"msg="([^"]+)""#, options: [])
    static let trailingBracket = try? NSRegularExpression(pattern: #"(?:\s|^)(\[[^\[\]]+\])\s*$"#, options: [])
    static let protocolTag = try? NSRegularExpression(pattern: #"(\[(?:TCP|UDP|DNS|HTTP|HTTPS)\])"#, options: [])
}
