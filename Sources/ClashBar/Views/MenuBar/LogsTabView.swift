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
                LazyVStack(alignment: .leading, spacing: T.space4) {
                    ForEach(logs) { log in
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
        self.viewModel.updateVisibleLogs(from: self.logsStore.errorLogs, sourceLabel: self.logSourceLabel)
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
            self.filterMenu(
                title: self.appViewModel.stringValue(for: .logLevel).lowercased(),
                symbol: nil,
                isActive: false,
                help: self.tr("ui.settings.log_level"))
            {
                self.coreLogLevelPicker.pickerStyle(.inline)
            }
        } actions: {
            self.compactTopIcon(
                "doc.on.doc",
                label: self.tr("ui.action.copy_all_logs"),
                fontSize: T.FontSize.callout,
                toneOverride: T.accent)
            {
                self.appViewModel.copyAllLogs()
            }
            .disabled(self.logsStore.errorLogs.isEmpty)

            self.compactTopIcon(
                "trash",
                label: self.tr("ui.action.clear_all_logs"),
                role: .destructive,
                warning: true,
                fontSize: T.FontSize.callout)
            {
                self.appViewModel.clearAllLogs()
            }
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
            symbol: symbol,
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
        let level = LogLevelFilter(level: log.level)
        let (tone, symbol) = self.logLevelPresentation(level)
        let parsed = self.parseLogMessage(log.message)
        let timestamp = ValueFormatter.dateTime(log.timestamp)
        let today = Calendar.current.isDateInToday(log.timestamp)

        return HStack(alignment: .top, spacing: T.space8) {
            Image(systemName: symbol)
                .font(.app(size: T.FontSize.caption, weight: .semibold))
                .foregroundStyle(tone)
                .accessibilityLabel(self.tr(level.titleKey))
                .frame(width: T.rowIconWidth, height: T.space16)

            VStack(alignment: .leading, spacing: T.space2) {
                HStack(alignment: .firstTextBaseline, spacing: T.space4) {
                    Text(self.logSourceLabel(log.source))
                        .font(.app(size: T.FontSize.caption, weight: .semibold))
                        .foregroundStyle(level == .info ? nativeSecondaryLabel : nativePrimaryLabel)

                    if let protocolTag = parsed.protocolTag {
                        self.logMetadataSeparator
                        Text(protocolTag.dropFirst().dropLast())
                            .font(.app(size: T.FontSize.caption, weight: .medium))
                            .foregroundStyle(T.categoryColor)
                    }

                    Spacer(minLength: T.space4)
                    Text(today ? String(timestamp.suffix(8)) : timestamp)
                        .font(.app(size: T.FontSize.caption).monospacedDigit())
                        .help(timestamp)
                        .accessibilityLabel(timestamp)
                        .foregroundStyle(nativeSecondaryLabel)
                        .lineLimit(1)
                }
                .frame(height: T.space16)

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
                        .padding(.leading, T.space8)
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

    func logSourceLabel(_ source: AppLogSource) -> String {
        switch source {
        case .clashbar: self.tr("ui.log_source.clashbar")
        case .mihomo: self.tr("ui.log_source.mihomo")
        }
    }

    private func logLevelPresentation(_ level: LogLevelFilter) -> (color: Color, symbol: String) {
        switch level {
        case .error: (T.criticalColor, "exclamationmark.octagon.fill")
        case .warning: (T.warningColor, "exclamationmark.triangle.fill")
        case .info: (T.categoryColor, "info.circle")
        }
    }

    func parseLogMessage(_ raw: String) -> (protocolTag: String?, mainText: String, detailText: String?) {
        var message = raw.trimmed
        if message.isEmpty {
            return (nil, self.tr("ui.common.na"), nil)
        }

        if let extracted = firstRegexCapture(in: message, regex: CachedLogRegex.msgField), !extracted.isEmpty {
            message = extracted
        }

        var detailText: String?
        if let trailingBracket = firstRegexCapture(in: message, regex: CachedLogRegex.trailingBracket) {
            detailText = trailingBracket
            message = message.replacingOccurrences(of: trailingBracket, with: "").trimmed
        }

        let protocolTag = self.firstRegexCapture(in: message, regex: CachedLogRegex.protocolTag)
        if let protocolTag {
            message = message.replacingOccurrences(of: protocolTag, with: "").trimmed
        }

        if message.isEmpty {
            message = raw.trimmed
        }
        return (protocolTag, message, detailText)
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
}

private enum CachedLogRegex {
    static let msgField = try? NSRegularExpression(pattern: #"msg="([^"]+)""#, options: [])
    static let trailingBracket = try? NSRegularExpression(pattern: #"(?:\s|^)(\[[^\[\]]+\])\s*$"#, options: [])
    static let protocolTag = try? NSRegularExpression(pattern: #"(\[(?:TCP|UDP|DNS|HTTP|HTTPS)\])"#, options: [])
}
