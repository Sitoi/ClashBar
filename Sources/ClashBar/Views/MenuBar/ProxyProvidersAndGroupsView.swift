import SwiftUI

// swiftlint:disable:next type_name
private typealias T = MenuBarLayoutTokens

private struct QuotaProgressStyle: ProgressViewStyle {
    let tint: Color

    func makeBody(configuration: Configuration) -> some View {
        Capsule()
            .fill(self.tint.opacity(0.12))
            .overlay(alignment: .leading) {
                GeometryReader { proxy in
                    Capsule().fill(self.tint)
                        .frame(width: proxy.size.width * (configuration.fractionCompleted ?? 0))
                }
            }
            .frame(height: 4)
    }
}

extension ProxyTabView {
    var proxyProvidersSection: some View {
        let providerCount = proxyStore.proxyProvidersDetail.count

        return VStack(alignment: .leading, spacing: T.space2) {
            self.menuSectionHeader(
                tr("ui.section.proxy_providers"),
                symbol: "externaldrive.fill",
                tint: .indigo,
                count: "\(providerCount)")
            {
                let label = tr(isProxyProvidersCollapsed ? "ui.action.expand" : "ui.action.collapse")
                Button {
                    withAnimation(.easeInOut(duration: 0.16)) {
                        isProxyProvidersCollapsed.toggle()
                    }
                } label: {
                    Image(systemName: isProxyProvidersCollapsed ? "chevron.right" : "chevron.down")
                        .font(.app(size: T.FontSize.caption, weight: .semibold))
                        .foregroundStyle(nativeSecondaryLabel)
                        .frame(width: T.rowIconWidth, height: T.rowIconWidth)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(label)
                .help(label)
            }

            if !isProxyProvidersCollapsed {
                VStack(spacing: T.space2) {
                    ForEach(proxyStore.sortedProxyProviderNames, id: \.self) { name in
                        self.proxyProviderRow(name: name, detail: proxyStore.proxyProvidersDetail[name])
                    }
                }
            }
        }
    }

    func proxyProviderRow(name: String, detail: ProviderDetail?) -> some View {
        let nodeCount = detail?.proxies?.count ?? 0
        let updatedText = ValueFormatter.relativeTime(from: detail?.updatedAt, language: language)
        let expireSeconds = detail?.subscriptionInfo?.expire
        let expireText = ValueFormatter.daysUntilExpiryShort(from: expireSeconds, language: language)
        let expiresSoon = expireSeconds
            .map { $0 > 0 && TimeInterval($0) < Date.now.timeIntervalSince1970 + 86400 } ?? false
        let upload = detail?.subscriptionInfo?.upload
        let download = detail?.subscriptionInfo?.download
        let total = detail?.subscriptionInfo?.total
        let usedRatio: Double? = {
            guard let total, total > 0, let upload, let download else { return nil }
            let used = upload + download
            return min(max(Double(used) / Double(total), 0), 1)
        }()
        let quotaWarning: Color? = if let usedRatio, usedRatio >= 0.75 {
            usedRatio >= 0.9 ? self.nativeCritical : self.nativeWarning
        } else {
            nil
        }
        let rowHorizontalPadding = T.space4
        let isUpdating = proxyStore.providerUpdating.contains(name)
        let hovered = hoveredProviderName == name

        let hasSubscription = detail?.subscriptionInfo != nil

        return VStack(alignment: .leading, spacing: T.space4) {
            HStack(alignment: .center, spacing: T.space6) {
                Image(systemName: "shippingbox")
                    .foregroundStyle(self.nativeSecondaryLabel)
                    .frame(width: T.rowIconWidth)
                HStack(alignment: .center, spacing: T.space4) {
                    HStack(alignment: .center, spacing: T.space4) {
                        Text(name)
                            .help(name)
                            .font(.app(size: T.FontSize.body, weight: .semibold))
                            .foregroundStyle(nativePrimaryLabel)
                            .lineLimit(1)
                            .layoutPriority(1)

                        Text("\(nodeCount)")
                            .font(.app(size: T.FontSize.caption, weight: .semibold))
                            .foregroundStyle(nativeSecondaryLabel)
                            .fixedSize()
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)

                    if detail?.updatedAt != nil {
                        Text(updatedText)
                            .font(.app(size: T.FontSize.caption))
                            .foregroundStyle(nativeSecondaryLabel)
                            .lineLimit(1)
                            .fixedSize()
                    }
                }
                .frame(maxWidth: .infinity)

                self.providerActionButton(.refresh, isLoading: isUpdating) {
                    await appViewModel.updateProxyProvider(name: name)
                }
            }

            if hasSubscription {
                VStack(alignment: .leading, spacing: T.space4) {
                    HStack(spacing: 0) {
                        Text(expireText)
                            .font(.app(size: T.FontSize.caption, weight: .regular))
                            .foregroundStyle(expiresSoon ? nativeWarning : nativeSecondaryLabel)
                        Spacer(minLength: T.space4)
                        if let upload, let download, let total {
                            let used = upload + download
                            let quotaText =
                                "\(ValueFormatter.bytesCompactNoSpace(used)) / " +
                                "\(ValueFormatter.bytesCompactNoSpace(total))"
                            Text(quotaText)
                                .font(.app(size: T.FontSize.caption, weight: .regular))
                                .foregroundStyle(quotaWarning ?? nativeSecondaryLabel)
                                .lineLimit(1)
                        }
                    }

                    if let usedRatio {
                        ProgressView(value: usedRatio)
                            .progressViewStyle(QuotaProgressStyle(tint: quotaWarning ?? self.nativeAccent))
                            .accessibilityLabel(name)
                    }
                }
                .padding(.leading, T.rowTextOffset)
            }
        }
        .padding(.horizontal, rowHorizontalPadding)
        .padding(.vertical, T.space4)
        .background(nativeHoverRowBackground(hovered))
        .onHover { hoveredProviderName = self.nextHovered(
            current: hoveredProviderName,
            target: name,
            isHovering: $0) }
    }

    enum ProviderAction {
        case healthcheck
        case refresh

        var symbol: String {
            switch self {
            case .healthcheck: "gauge.with.dots.needle.50percent"
            case .refresh: "arrow.triangle.2.circlepath"
            }
        }

        var labelKey: String {
            switch self {
            case .healthcheck: "ui.action.test_latency"
            case .refresh: "ui.action.refresh"
            }
        }
    }

    func providerActionButton(
        _ kind: ProviderAction,
        isLoading: Bool = false,
        action: @escaping () async -> Void) -> some View
    {
        let tone = kind == .healthcheck ? nativeTeal : nativeInfo
        return self.compactAsyncIconButton(
            symbol: kind.symbol,
            label: tr(kind.labelKey),
            tint: tone.opacity(T.Opacity.solid),
            isLoading: isLoading,
            size: T.rowIconWidth,
            fontSize: T.FontSize.caption,
            hierarchicalSymbol: true,
            action: action)
    }

    var proxyGroupsSection: some View {
        let groups = proxyStore.visibleProxyGroups(
            hideHiddenGroups: hideHiddenProxyGroups,
            currentMode: appViewModel.currentMode)

        return VStack(alignment: .leading, spacing: T.space2) {
            self.menuSectionHeader(
                tr("ui.section.proxy_groups"),
                symbol: "point.3.connected.trianglepath.dotted",
                count: "\(groups.count)")
            {
                HStack(spacing: T.space6) {
                    self.compactTopIcon(
                        sortGroupNodesByLatency ? "timer" : "list.number",
                        label: tr(
                            sortGroupNodesByLatency
                                ? "ui.action.sort_nodes_default"
                                : "ui.action.sort_nodes_by_latency"),
                        toneOverride: nativeTeal,
                        selected: sortGroupNodesByLatency)
                    {
                        sortGroupNodesByLatency.toggle()
                    }
                    .help(
                        tr(
                            sortGroupNodesByLatency
                                ? "ui.action.sort_nodes_default"
                                : "ui.action.sort_nodes_by_latency"))

                    self.compactTopIcon(
                        showLatencyHistory ? "chart.bar.xaxis" : "chart.bar",
                        label: tr(
                            showLatencyHistory
                                ? "ui.action.hide_latency_history"
                                : "ui.action.show_latency_history"),
                        toneOverride: nativeTeal,
                        selected: showLatencyHistory)
                    {
                        showLatencyHistory.toggle()
                    }
                    .help(
                        tr(
                            showLatencyHistory
                                ? "ui.action.hide_latency_history"
                                : "ui.action.show_latency_history"))

                    self.compactTopIcon(
                        hideHiddenProxyGroups ? "eye.slash" : "eye",
                        label: tr(
                            hideHiddenProxyGroups
                                ? "ui.action.show_hidden_proxy_groups"
                                : "ui.action.hide_hidden_proxy_groups"),
                        toneOverride: nativeIndigo,
                        selected: !hideHiddenProxyGroups)
                    {
                        hideHiddenProxyGroups.toggle()
                    }
                    .help(
                        tr(
                            hideHiddenProxyGroups
                                ? "ui.action.show_hidden_proxy_groups"
                                : "ui.action.hide_hidden_proxy_groups"))

                    self.compactTopIcon(
                        "gauge",
                        label: tr("ui.action.test_latency"),
                        toneOverride: nativeTeal)
                    {
                        await appViewModel.refreshAllGroupLatencies(includeHiddenGroups: !hideHiddenProxyGroups)
                    }
                    .help(tr("ui.action.test_latency"))
                }
            }

            if groups.isEmpty {
                emptyCard(tr("ui.empty.proxy_groups"))
            } else {
                // Reserve the full height without constructing offscreen popovers.
                LazyVStack(spacing: 0) {
                    ForEach(groups, id: \.name) { group in
                        self.proxyGroupInlineRow(group)
                    }
                }
                .frame(height: CGFloat(groups.count) * T.proxyGroupRowHeight)
            }
        }
    }

    private func groupSymbol(_ group: ProxyGroup) -> String {
        switch group.type?.lowercased() {
        case "urltest", "url-test": "bolt"
        case "fallback": "arrow.triangle.swap"
        case "loadbalance", "load-balance": "arrow.triangle.branch"
        case "relay": "link"
        default: "circle.grid.2x2"
        }
    }

    func proxyGroupInlineRow(_ group: ProxyGroup) -> some View {
        let currentNode = group.now ?? tr("ui.common.na")
        let delaySamples = appViewModel.delaySamples(
            group: group.name,
            node: currentNode,
            fallbackToGroupHistory: true)
        let delayValue = delaySamples.last
        let delayText = appViewModel.delayText(
            group: group.name,
            node: currentNode,
            fallbackToGroupHistory: true)
        let iconURL = self.proxyGroupIconURL(group)

        return AttachedPopoverMenu { isHovered in
            HStack(spacing: T.space6) {
                if let iconURL {
                    self.proxyGroupLeadingIcon(iconURL)
                } else {
                    Image(systemName: self.groupSymbol(group))
                        .font(.app(size: T.FontSize.callout, weight: .medium))
                        .foregroundStyle(isHovered ? self.nativeAccent : self.nativeSecondaryLabel)
                        .frame(width: T.rowIconWidth)
                }

                Text(group.name)
                    .font(.app(size: T.FontSize.body, weight: .medium))
                    .foregroundStyle(nativePrimaryLabel)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .minimumScaleFactor(T.minimumScale)
                    .frame(maxWidth: T.contentWidth / 3, alignment: .leading)
                    .fixedSize(horizontal: true, vertical: false)
                    .help(group.name)

                Text(currentNode)
                    .font(.app(size: T.FontSize.callout))
                    .foregroundStyle(nativeSecondaryLabel)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .minimumScaleFactor(T.minimumScale)
                    .frame(maxWidth: .infinity, alignment: .trailing)
                    .help(currentNode)

                Group {
                    if delayValue != nil {
                        delayBadge(
                            samples: delaySamples,
                            fallbackText: delayText,
                            showsHistory: showLatencyHistory)
                    } else {
                        Text(delayText)
                            .font(.app(size: T.FontSize.caption, weight: .regular))
                            .foregroundStyle(latencyColor(delayValue))
                            .lineLimit(1)
                            .minimumScaleFactor(T.minimumScale)
                    }
                }
                .frame(width: NodeMenuSnapshot.delayWidth, alignment: .trailing)

                self.providerActionButton(
                    .healthcheck,
                    isLoading: proxyStore.groupLatencyLoading.contains(group.name))
                {
                    await appViewModel.refreshGroupLatency(group)
                }
            }
            .frame(height: T.proxyGroupRowHeight)
            .padding(.horizontal, T.space4)
            .background(nativeHoverRowBackground(isHovered))
        } content: { dismiss in
            self.nodeMenuContent(group, dismiss: dismiss)
        }
    }

    func nodeMenuContent(_ group: ProxyGroup, dismiss: @escaping () -> Void) -> some View {
        FrozenPopoverNodesList(
            nodes: self.sortGroupNodesByLatency ? self.sortedGroupNodes(group) : self.defaultGroupNodes(group),
            types: proxyStore.proxyNodeTypes,
            emptyText: tr("ui.common.na"))
        { count in
            self.menuSectionHeader(group.name, count: "\(count)") {
                if let iconURL = self.proxyGroupIconURL(group) {
                    self.proxyGroupLeadingIcon(iconURL)
                } else {
                    Image(systemName: "point.3.connected.trianglepath.dotted")
                        .font(.app(size: T.FontSize.body, weight: .semibold))
                        .foregroundStyle(self.nativeAccent)
                }
            } trailing: {
                self.providerActionButton(
                    .healthcheck,
                    isLoading: proxyStore.groupLatencyLoading.contains(group.name))
                {
                    await appViewModel.refreshGroupLatency(group)
                }
            }
        } row: { node in
            AttachedPopoverMenuItem(
                title: node,
                selected: node == group.now,
                status: { self.nodeStatus(group: group.name, node: node) },
                control: {
                    self.providerActionButton(
                        .healthcheck,
                        isLoading: appViewModel.isProxyLatencyTesting(group: group.name, node: node))
                    {
                        await appViewModel.refreshProxyLatency(group: group.name, node: node)
                    }
                },
                action: {
                    dismiss()
                    Task { await appViewModel.switchProxy(group: group.name, target: node) }
                })
        }
    }

    private func nodeStatus(group: String, node: String) -> some View {
        let samples = appViewModel.delaySamples(group: group, node: node)
        let delay = appViewModel.delayText(group: group, node: node)
        return HStack(spacing: T.space4) {
            if let type = proxyStore.proxyNodeTypes[node].trimmedNonEmpty {
                Text(type)
                    .font(.app(size: T.FontSize.caption))
                    .foregroundStyle(self.nativeSecondaryLabel)
                    .lineLimit(1)
                    .minimumScaleFactor(T.minimumScale)
                    .frame(maxWidth: NodeMenuSnapshot.typeLimit, alignment: .trailing)
                    .fixedSize(horizontal: true, vertical: false)
            }
            Group {
                if samples.isEmpty {
                    Text(delay)
                        .font(.app(size: T.FontSize.caption))
                        .foregroundStyle(self.latencyColor(nil))
                        .lineLimit(1)
                } else {
                    self.delayBadge(samples: samples, fallbackText: delay, showsHistory: showLatencyHistory)
                }
            }
            .frame(width: NodeMenuSnapshot.delayWidth, alignment: .trailing)
            .monospacedDigit()
        }
        .layoutPriority(1)
    }

    func proxyGroupLeadingIcon(_ iconURL: URL) -> some View {
        ProxyGroupIconView(url: iconURL)
            .frame(
                width: T.rowIconWidth,
                height: T.rowIconWidth,
                alignment: .center)
    }

    func proxyGroupIconURL(_ group: ProxyGroup) -> URL? {
        guard let icon = group.icon else { return nil }
        return URL(string: icon)
    }

    func orderedUniqueNames(_ names: [String]) -> [String] {
        var seen: Set<String> = []
        var ordered: [String] = []
        ordered.reserveCapacity(names.count)
        for name in names where !name.isEmpty {
            if seen.insert(name).inserted {
                ordered.append(name)
            }
        }
        return ordered
    }

    func sortedGroupNodes(_ group: ProxyGroup) -> [String] {
        self.sortedNodes(names: group.all, latencyForNode: { appViewModel.delayValue(group: group.name, node: $0) })
    }

    func defaultGroupNodes(_ group: ProxyGroup) -> [String] {
        let unique = self.orderedUniqueNames(group.all)
        guard appViewModel.hideUnavailableProxyNodes else { return unique }
        return unique.filter { self.isProxyNodeAvailable(appViewModel.delayValue(group: group.name, node: $0)) }
    }

    private func sortedNodes(names: [String], latencyForNode: (String) -> Int?) -> [String] {
        let unique = self.orderedUniqueNames(names)
        let sorted = unique.sorted { lhs, rhs in
            let cmp = self.compareLatency(lhs: latencyForNode(lhs), rhs: latencyForNode(rhs), ascending: true)
            if cmp != .orderedSame {
                return cmp == .orderedAscending
            }
            return lhs.localizedStandardCompare(rhs) == .orderedAscending
        }
        guard appViewModel.hideUnavailableProxyNodes else { return sorted }
        return sorted.filter { self.isProxyNodeAvailable(latencyForNode($0)) }
    }
}

/// LazyVStack only measures visible rows. Size the menu once, including offscreen names,
/// and keep both the width and order stable while latency results change.
private final class NodeMenuSnapshot: ObservableObject {
    static let typeLimit: CGFloat = 84
    static let delayWidth: CGFloat = 56
    let nodes: [String]
    let rowWidth: CGFloat

    init(nodes: [String], types: [String: String]) {
        self.nodes = nodes
        let titleFont = NSFont.monospacedDigitSystemFont(ofSize: T.FontSize.body, weight: .semibold)
        let typeFont = NSFont.monospacedDigitSystemFont(ofSize: T.FontSize.caption, weight: .regular)
        let controls = T.rowTextOffset + T.space6 + Self.delayWidth + T.space4 + T.rowIconWidth
        var typeWidths: [String: CGFloat] = [:]
        var widest: CGFloat = 0
        for node in nodes {
            var width = ceil((node as NSString).size(withAttributes: [.font: titleFont]).width)
            if let type = types[node].trimmedNonEmpty {
                let typeWidth = typeWidths[type] ??
                    ceil((type as NSString).size(withAttributes: [.font: typeFont]).width)
                typeWidths[type] = typeWidth
                width += T.space4 + min(typeWidth, Self.typeLimit)
            }
            widest = max(widest, width)
        }
        // Allow a little extra room for SwiftUI's fallback fonts in mixed-script names.
        self.rowWidth = 2 * T.space4 + controls + widest + T.space6
    }
}

struct FrozenPopoverNodesList<Header: View, Row: View>: View {
    @StateObject private var snapshot: NodeMenuSnapshot
    let emptyText: String
    @ViewBuilder let header: (Int) -> Header
    @ViewBuilder let row: (String) -> Row

    init(
        nodes: @autoclosure @escaping () -> [String],
        types: [String: String],
        emptyText: String,
        @ViewBuilder header: @escaping (Int) -> Header,
        @ViewBuilder row: @escaping (String) -> Row)
    {
        self._snapshot = StateObject(wrappedValue: NodeMenuSnapshot(nodes: nodes(), types: types))
        self.emptyText = emptyText
        self.header = header
        self.row = row
    }

    var body: some View {
        self.header(self.snapshot.nodes.count)
        if self.snapshot.nodes.isEmpty {
            Text(self.emptyText)
                .font(.app(size: T.FontSize.caption, weight: .regular))
                .foregroundStyle(self.nativeSecondaryLabel)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.leading, T.space4 + T.rowTextOffset)
                .frame(height: T.proxyGroupRowHeight)
        } else {
            LazyVStack(spacing: 0) {
                ForEach(self.snapshot.nodes, id: \.self) { node in
                    self.row(node)
                }
            }
            .frame(idealWidth: self.snapshot.rowWidth)
        }
    }
}

extension View {
    fileprivate func delayBadge(samples: [Int], fallbackText: String, showsHistory: Bool) -> some View {
        let value = samples.last ?? 0
        return HStack(spacing: T.space4) {
            if showsHistory {
                LatencySignalBars(samples: samples)
            } else {
                Circle().fill(self.latencyColor(value)).frame(width: 6, height: 6)
            }
            Text(showsHistory && value > 0 ? "\(value)" : fallbackText)
                .font(.app(size: T.FontSize.caption, weight: .medium))
                .foregroundStyle(self.nativePrimaryLabel)
                .lineLimit(1)
                .minimumScaleFactor(T.minimumScale)
                .monospacedDigit()
                .frame(width: showsHistory ? 34 : 44, alignment: .trailing)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(fallbackText)
    }
}

private struct LatencySignalBars: View {
    let samples: [Int]
    private static let barCount = ProxyDelayHistory.limit
    private static let barWidth: CGFloat = 2
    private static let barSpacing: CGFloat = 1.5
    private static let heights: [CGFloat] = [4, 7, 10, 13]

    var body: some View {
        HStack(alignment: .bottom, spacing: Self.barSpacing) {
            ForEach(0..<Self.barCount, id: \.self) { index in
                RoundedRectangle(cornerRadius: 0.75, style: .continuous)
                    .fill(self.barColor(at: index))
                    .frame(width: Self.barWidth, height: Self.heights[index])
            }
        }
        .frame(height: Self.heights.last, alignment: .bottom)
        .accessibilityHidden(true)
    }

    private func barColor(at index: Int) -> Color {
        let offset = Self.barCount - self.samples.count
        let sampleIndex = index - offset
        guard sampleIndex >= 0, sampleIndex < self.samples.count else {
            return Color(nsColor: .quaternaryLabelColor).opacity(0.35)
        }
        return self.latencyColor(self.samples[sampleIndex])
    }
}
