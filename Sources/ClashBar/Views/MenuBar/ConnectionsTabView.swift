import SwiftUI

// swiftlint:disable:next type_name
private typealias T = MenuBarLayoutTokens

struct ConnectionsTabView: TranslatingView {
    @EnvironmentObject var appViewModel: AppViewModel
    @EnvironmentObject var connectionsStore: ConnectionsStore
    @AppStorage("clashbar.connections.transport_filter") private var storedTransportFilterRawValue =
        ConnectionsTransportFilter.all.rawValue
    @AppStorage("clashbar.connections.sort_option") private var storedSortOptionRawValue =
        ConnectionsSortOption.default.rawValue
    @StateObject private var viewModel = ConnectionsViewModel()

    private enum ConnectionsLayout {
        static let secondLineSpacing: CGFloat = T.space4
        static let rowLineHeight: CGFloat = 16
        static let rowContentWidth = T.contentWidth - T.rowTextOffset
    }

    var body: some View {
        let connections = self.viewModel.visibleConnections

        return VStack(alignment: .leading, spacing: T.space4) {
            self.connectionsControlCard

            self.tabResults(
                isEmpty: connections.isEmpty,
                message: self.tr(self.connectionsStore.connections.isEmpty
                    ? "ui.empty.connections"
                    : "ui.empty.connections.no_match"),
                symbol: "link")
            {
                LazyVStack(spacing: 0) {
                    SeparatedForEach(data: connections) { conn in
                        self.connectionRow(conn)
                    }
                }
            }
        }
        .onAppear {
            self.restoreStoredPreferences()
            self.refreshData()
        }
        .onChange(of: self.connectionsStore.connections) { _ in self.refreshData() }
        .onChange(of: self.viewModel.filterText) { _ in self.refreshData() }
        .onChange(of: self.viewModel.transportFilter) { _ in self.refreshData() }
        .onChange(of: self.viewModel.sortOption) { _ in self.refreshData() }
    }

    private func refreshData() {
        self.viewModel.updateVisibleConnections(
            from: self.connectionsStore.connections,
            searchText: { connection in self.connectionSearchText(for: connection) })
    }

    private func restoreStoredPreferences() {
        let transportFilter = ConnectionsTransportFilter(rawValue: self.storedTransportFilterRawValue) ?? .all
        let sortOption = ConnectionsSortOption(rawValue: self.storedSortOptionRawValue) ?? .default

        self.viewModel.transportFilter = transportFilter
        self.viewModel.sortOption = sortOption

        if self.storedTransportFilterRawValue != transportFilter.rawValue {
            self.storedTransportFilterRawValue = transportFilter.rawValue
        }
        if self.storedSortOptionRawValue != sortOption.rawValue {
            self.storedSortOptionRawValue = sortOption.rawValue
        }
    }

    private func selectTransportFilter(_ filter: ConnectionsTransportFilter) {
        self.viewModel.transportFilter = filter
        self.storedTransportFilterRawValue = filter.rawValue
    }

    private func selectSortOption(_ sortOption: ConnectionsSortOption) {
        self.viewModel.sortOption = sortOption
        self.storedSortOptionRawValue = sortOption.rawValue
    }

    var connectionsControlCard: some View {
        self.listToolbar(
            placeholder: self.tr("ui.placeholder.filter_connection"),
            search: self.$viewModel.filterText,
            counts: (self.viewModel.visibleConnections.count, self.connectionsStore.connections.count))
        {
            self.connectionsFilterMenu
            self.connectionsSortMenu
        } actions: {
            self.compactTopIcon(
                "xmark.circle",
                label: self.tr("ui.action.close_all"),
                warning: true)
            {
                await self.appViewModel.closeAllConnections()
            }
            .disabled(self.connectionsStore.connections.isEmpty)
        }
    }

    var connectionsFilterMenu: some View {
        self.compactSelectionMenu(.init(
            selection: self.viewModel.transportFilter,
            options: ConnectionsTransportFilter.allCases,
            isActive: self.viewModel.transportFilter != .all,
            symbol: "line.3.horizontal.decrease.circle",
            helpText: self.tr("ui.network.filter.transport"),
            optionTitle: { self.tr($0.titleKey) },
            onSelect: { self.selectTransportFilter($0) }))
    }

    var connectionsSortMenu: some View {
        self.compactSelectionMenu(.init(
            selection: self.viewModel.sortOption,
            options: ConnectionsSortOption.allCases,
            isActive: self.viewModel.sortOption != .default,
            symbol: "arrow.up.arrow.down",
            helpText: self.tr("ui.network.sort.label"),
            optionTitle: { self.tr($0.titleKey) },
            onSelect: { self.selectSortOption($0) }))
    }

    func connectionRow(_ conn: ConnectionSummary) -> some View {
        let visual = self.connectionVisual(for: conn)
        let hovered = self.viewModel.hoveredConnectionID == conn.id
        let hostText = conn.metadata?.host.trimmedNonEmpty
            ?? conn.metadata?.destinationIP.trimmedNonEmpty
            ?? self.tr("ui.common.na")
        let networkType = conn.metadata?.network.trimmedNonEmpty?.uppercased() ?? "--"
        let timeText = self.connectionTimeOnly(conn.start)
        let upText = ValueFormatter.bytesCompactNoSpace(conn.upload ?? 0)
        let downText = ValueFormatter.bytesCompactNoSpace(conn.download ?? 0)
        let parsedRule = self.parseConnectionRule(conn.rule)
        let rulePayload = conn.rulePayload.trimmedNonEmpty ?? parsedRule?.payload.trimmedNonEmpty

        return HStack(alignment: .top, spacing: T.space6) {
            Image(systemName: visual.symbol)
                .font(.app(size: T.FontSize.body, weight: .semibold))
                .foregroundStyle(visual.color)
                .frame(
                    width: T.rowIconWidth,
                    height: ConnectionsLayout.rowLineHeight,
                    alignment: .center)

            VStack(alignment: .leading, spacing: T.space1) {
                self.connectionRowTopLine(host: hostText, rule: parsedRule?.type, payload: rulePayload)
                self.connectionRowMetrics(time: timeText, network: networkType, up: upText, down: downText)
                HStack(spacing: T.space6) {
                    self.connectionsChainsLine(parts: self.connectionChainsParts(conn.chains))
                    self.connectionRowCloseButton(id: conn.id, hovered: hovered)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .menuRowPadding(vertical: T.space4)
        .contentShape(Rectangle())
        .background(nativeHoverRowBackground(hovered))
        .onHover { self.viewModel.hoveredConnectionID = self.nextHovered(
            current: self.viewModel.hoveredConnectionID, target: conn.id, isHovering: $0) }
        .contextMenu { self.connectionRowContextMenu(conn) }
    }

    private func connectionRowTopLine(host: String, rule: String?, payload: String?) -> some View {
        HStack(spacing: T.space6) {
            Text(host)
                .font(.app(size: T.FontSize.body, weight: .semibold))
                .foregroundStyle(nativePrimaryLabel)
                .frame(minWidth: ConnectionsLayout.rowContentWidth / 2, maxWidth: .infinity, alignment: .leading)
                .help(host)

            if rule != nil || payload != nil {
                HStack(spacing: T.space4) {
                    if let rule { Text(rule).fontWeight(.medium) }
                    if let payload { Text(payload) }
                }
                .font(.app(size: T.FontSize.caption))
                .foregroundStyle(self.nativeSecondaryLabel)
                .minimumScaleFactor(T.minimumScale)
                .layoutPriority(1)
                .help([rule, payload].compactMap(\.self).joined(separator: " "))
            }
        }
        .lineLimit(1)
        .truncationMode(.middle)
        .frame(height: ConnectionsLayout.rowLineHeight)
    }

    private func connectionRowMetrics(time: String, network: String, up: String, down: String) -> some View {
        let columnWidth = max(
            (ConnectionsLayout.rowContentWidth - (ConnectionsLayout.secondLineSpacing * 3)) / 4,
            0)

        return HStack(spacing: ConnectionsLayout.secondLineSpacing) {
            self.connectionsMetricColumn(
                symbol: "clock",
                text: time,
                fallback: self.tr("ui.common.na"),
                width: columnWidth)
            self.connectionsMetricColumn(
                symbol: "network",
                text: network,
                fallback: self.tr("ui.common.na"),
                width: columnWidth)
            self.connectionsMetricColumn(
                symbol: "arrow.down",
                text: down,
                symbolColor: T.downloadColor,
                truncation: .tail,
                alignment: .trailing,
                width: columnWidth)
            self.connectionsMetricColumn(
                symbol: "arrow.up",
                text: up,
                symbolColor: T.uploadColor,
                truncation: .tail,
                alignment: .trailing,
                width: columnWidth)
        }
        .frame(height: ConnectionsLayout.rowLineHeight)
    }

    private func connectionRowCloseButton(id: String, hovered: Bool) -> some View {
        Button {
            Task { await self.appViewModel.closeConnection(id: id) }
        } label: {
            Image(systemName: "xmark")
                .font(.app(size: T.FontSize.caption, weight: .semibold))
                .frame(width: T.rowIconWidth, height: ConnectionsLayout.rowLineHeight)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(self.tr("ui.action.close_connection"))
        .help(self.tr("ui.action.close_connection"))
        .foregroundStyle(hovered ? nativeSecondaryLabel : nativeTertiaryLabel)
        .opacity(hovered ? 1 : 0)
    }

    @ViewBuilder
    private func connectionRowContextMenu(_ conn: ConnectionSummary) -> some View {
        Button(role: .destructive) {
            Task { await self.appViewModel.closeConnection(id: conn.id) }
        } label: {
            Label(self.tr("ui.action.close_connection"), systemImage: "xmark.circle")
        }

        if let host = appViewModel.resolvedConnectionHost(for: conn) {
            Button {
                self.appViewModel.copyConnectionHost(host)
            } label: {
                Label(self.tr("ui.action.copy_host"), systemImage: "doc.on.doc")
            }
        }

        Button {
            self.appViewModel.copyConnectionID(conn.id)
        } label: {
            Label(self.tr("ui.action.copy_connection_id"), systemImage: "number")
        }
    }

    func connectionsMetricColumn(
        symbol: String,
        text: String,
        symbolColor: Color = .secondary,
        fallback: String? = nil,
        truncation: Text.TruncationMode = .middle,
        alignment: Alignment = .leading,
        width: CGFloat) -> some View
    {
        let renderedText = text.isEmpty ? (fallback ?? "") : text

        return HStack(spacing: T.space4) {
            Image(systemName: symbol)
                .font(.app(size: T.FontSize.caption, weight: .semibold))
                .foregroundStyle(symbolColor)
                .frame(width: 10, alignment: .leading)
            Text(renderedText)
                .font(.app(size: T.FontSize.caption).monospacedDigit())
                .foregroundStyle(self.nativeSecondaryLabel)
                .lineLimit(1)
                .truncationMode(truncation)
                .minimumScaleFactor(T.minimumScale)
        }
        .frame(width: width, alignment: alignment)
    }

    func connectionsChainsLine(parts: [String]) -> some View {
        let chainText = parts.joined(separator: "  ›  ")
        let displayText = parts.isEmpty ? self.tr("ui.common.na") : chainText

        return HStack(spacing: T.space4) {
            Image(systemName: "point.3.connected.trianglepath.dotted")
                .font(.app(size: T.FontSize.caption, weight: .semibold))
                .foregroundStyle(nativeSecondaryLabel)
                .frame(width: 10, alignment: .leading)

            Text(displayText)
                .help(displayText)
                .font(.app(size: T.FontSize.caption, weight: .regular))
                .foregroundStyle(nativeSecondaryLabel)
                .lineLimit(1)
                .truncationMode(.middle)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .frame(height: ConnectionsLayout.rowLineHeight, alignment: .leading)
    }

    func connectionChainsParts(_ chains: [String]?) -> [String] {
        Array((chains ?? []).compactMap(\.trimmedNonEmpty).reversed())
    }

    func parseConnectionRule(_ raw: String?) -> (type: String, payload: String?)? {
        guard let raw = raw.trimmedNonEmpty else {
            return nil
        }

        if let open = raw.firstIndex(of: "("), let close = raw.lastIndex(of: ")"), open < close {
            let type = raw[..<open].trimmed
            let payload = raw[raw.index(after: open)..<close].trimmed
            if let type = type.nonEmpty {
                return (type, payload.nonEmpty)
            }
        }

        let commaParts = raw.split(separator: ",", maxSplits: 1, omittingEmptySubsequences: false)
        if commaParts.count == 2 {
            let type = commaParts[0].trimmed
            let payload = commaParts[1].trimmed
            if let type = type.nonEmpty {
                return (type, payload.nonEmpty)
            }
        }

        return (raw, nil)
    }

    func connectionTimeOnly(_ input: String?) -> String {
        let full = ValueFormatter.dateTimeFromISO(input)
        guard full != "--" else { return full }
        return full.split(separator: " ").last.map(String.init) ?? full
    }

    func connectionVisual(for conn: ConnectionSummary) -> (symbol: String, color: Color) {
        let host = conn.metadata?.host?.lowercased() ?? ""
        let network = conn.metadata?.network?.lowercased() ?? ""

        if host.contains("google") || host.contains("gstatic") {
            return ("shield.fill", nativeSecondaryLabel)
        }
        if host.contains("icloud") || host.contains("apple") {
            return ("icloud.fill", T.accent)
        }
        if host.contains("github") {
            return ("terminal.fill", nativeSecondaryLabel)
        }
        if host.contains("twitter") || host.contains("x.com") {
            return ("lock.fill", T.positiveColor)
        }
        if host.contains("amazon") {
            return ("cart.fill", T.warningColor)
        }
        if network.contains("udp") {
            return ("dot.radiowaves.left.and.right", T.uploadColor)
        }
        if network.contains("tcp") {
            return ("network", T.accent)
        }
        return ("globe", nativeSecondaryLabel)
    }

    func connectionSearchText(for conn: ConnectionSummary) -> String {
        let host = conn.metadata?.host ?? ""
        let destinationIP = conn.metadata?.destinationIP ?? ""
        let sourceIP = conn.metadata?.sourceIP ?? ""
        let network = conn.metadata?.network ?? ""
        let id = conn.id
        let rule = conn.rule ?? ""
        let rulePayload = conn.rulePayload ?? ""
        let chains = self.connectionChainsParts(conn.chains).joined(separator: " > ")
        let start = conn.start ?? ""
        return "\(host) \(destinationIP) \(sourceIP) \(network) \(id) \(rule) \(rulePayload) \(chains) \(start)"
    }
}
