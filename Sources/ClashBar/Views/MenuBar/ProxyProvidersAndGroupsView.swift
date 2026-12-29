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
                    Capsule().fill(self.tint.opacity(0.78))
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
                count: "\(providerCount)")
            {
                let label = tr(isProxyProvidersCollapsed ? "ui.action.expand" : "ui.action.collapse")
                Button {
                    withAnimation(self.reduceMotion ? nil : .easeInOut(duration: T.AnimationDuration.quick)) {
                        isProxyProvidersCollapsed.toggle()
                    }
                } label: {
                    Image(systemName: isProxyProvidersCollapsed ? "chevron.right" : "chevron.down")
                        .font(.app(size: T.FontSize.caption, weight: .semibold))
                        .foregroundStyle(nativeSecondaryLabel)
                        .frame(width: T.listActionSize, height: T.listActionSize)
                        .contentShape(Rectangle())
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
            usedRatio >= 0.9 ? T.criticalColor : T.warningColor
        } else {
            nil
        }
        let isUpdating = proxyStore.providerUpdating.contains(name)
        let hovered = hoveredProviderName == name

        let hasSubscription = detail?.subscriptionInfo != nil

        return VStack(alignment: .leading, spacing: T.space2) {
            HStack(alignment: .center, spacing: T.space6) {
                Image(systemName: "shippingbox")
                    .font(.app(size: T.FontSize.callout, weight: .medium))
                    .foregroundStyle(self.nativeSecondaryLabel)
                    .frame(width: T.rowIconWidth)
                HStack(alignment: .center, spacing: T.space4) {
                    HStack(alignment: .center, spacing: T.space4) {
                        Text(name)
                            .help(name)
                            .font(.app(size: T.FontSize.body, weight: .medium))
                            .foregroundStyle(nativePrimaryLabel)
                            .lineLimit(1)
                            .layoutPriority(1)

                        Text("\(nodeCount)")
                            .font(.app(size: T.FontSize.caption, weight: .medium))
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
                HStack(spacing: T.space8) {
                    Text(expireText)
                        .foregroundStyle(expiresSoon ? nativeWarning : nativeSecondaryLabel)
                        .frame(minWidth: 64, alignment: .leading)
                    if let usedRatio {
                        ProgressView(value: usedRatio)
                            .progressViewStyle(QuotaProgressStyle(tint: quotaWarning ?? T.categoryColor))
                            .accessibilityLabel(name)
                            .layoutPriority(-1)
                    } else {
                        Spacer(minLength: 0)
                    }
                    if let upload, let download, let total {
                        let quotaText =
                            "\(ValueFormatter.bytesCompactNoSpace(upload + download)) / " +
                            "\(ValueFormatter.bytesCompactNoSpace(total))"
                        Text(quotaText)
                            .foregroundStyle(quotaWarning ?? nativeSecondaryLabel)
                            .frame(minWidth: 104, alignment: .trailing)
                            .help(quotaText)
                    }
                }
                .font(.app(size: T.FontSize.caption))
                .lineLimit(1)
                .minimumScaleFactor(T.minimumScale)
                .padding(.leading, T.rowTextOffset)
            }
        }
        .menuRowPadding(vertical: T.space4)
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
            size: T.listActionSize,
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
                HStack(spacing: T.space4) {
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

                    self.compactTopIcon(
                        hideHiddenProxyGroups ? "eye.slash" : "eye",
                        label: tr(
                            hideHiddenProxyGroups
                                ? "ui.action.show_hidden_proxy_groups"
                                : "ui.action.hide_hidden_proxy_groups"),
                        toneOverride: nativeAccent,
                        selected: !hideHiddenProxyGroups)
                    {
                        hideHiddenProxyGroups.toggle()
                    }

                    self.compactTopIcon(
                        "gauge",
                        label: tr("ui.action.test_latency"),
                        toneOverride: nativeTeal)
                    {
                        await appViewModel.refreshAllGroupLatencies(includeHiddenGroups: !hideHiddenProxyGroups)
                    }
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

    func proxyGroupInlineRow(_ group: ProxyGroup) -> some View {
        let currentNode = group.now ?? tr("ui.common.na")
        let delaySamples = appViewModel.delaySamples(
            group: group.name,
            node: currentNode,
            fallbackToGroupHistory: true)

        // The side panel clamps this menu to the anchor screen's visible frame.
        return AttachedPopoverMenu(maxHeight: .infinity) { isHovered in
            HStack(spacing: T.space6) {
                self.proxyGroupLabel(group)

                Text(currentNode)
                    .font(.app(size: T.FontSize.callout))
                    .foregroundStyle(T.detailLabel)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .allowsTightening(true)
                    .minimumScaleFactor(T.FontSize.statusBar / T.FontSize.callout)
                    .frame(maxWidth: .infinity, alignment: .trailing)
                    .help(currentNode)

                HStack(spacing: T.space2) {
                    self.delayBadge(delaySamples)
                    self.providerActionButton(
                        .healthcheck,
                        isLoading: proxyStore.groupLatencyLoading.contains(group.name))
                    {
                        await appViewModel.refreshGroupLatency(group)
                    }
                }
                .fixedSize(horizontal: true, vertical: false)
            }
            .frame(height: T.proxyGroupRowHeight)
            .padding(.horizontal, T.space4)
            .background(nativeHoverRowBackground(isHovered))
        } content: { dismiss in
            self.nodeMenuContent(group, dismiss: dismiss)
        }
    }

    private func proxyGroupLabel(_ group: ProxyGroup) -> some View {
        let label = Self.groupLabelParts(group)
        return HStack(spacing: T.space6) {
            self.proxyGroupLeadingIcon(label.icon, emoji: label.emoji)
            if !label.title.isEmpty {
                Text(label.title)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .minimumScaleFactor(T.minimumScale)
                    .frame(maxWidth: T.contentWidth / 3, alignment: .leading)
            }
        }
        .font(.app(size: T.FontSize.body, weight: .medium))
        .foregroundStyle(self.nativePrimaryLabel)
        .fixedSize(horizontal: true, vertical: false)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(group.name)
        .help(group.name)
    }

    /// Only split the displayed label. Proxy actions still use the exact configured name.
    static func groupLabelParts(_ group: ProxyGroup) -> (icon: URL?, emoji: Character?, title: String) {
        let icon = group.icon.flatMap { URL(string: $0) }
        guard icon == nil, let first = group.name.first,
              first.unicodeScalars.contains(where: { $0.properties.isEmojiPresentation || $0 == "\u{FE0F}" })
        else { return (icon, nil, group.name) }
        return (nil, first, String(group.name.dropFirst().drop(while: \.isWhitespace)))
    }

    func nodeMenuContent(_ group: ProxyGroup, dismiss: @escaping () -> Void) -> some View {
        FrozenPopoverNodesList(
            nodes: self.sortGroupNodesByLatency ? self.sortedGroupNodes(group) : self.defaultGroupNodes(group),
            types: proxyStore.proxyNodeTypes,
            selection: group.now,
            emptyText: tr("ui.common.na"))
        { count in
            let label = Self.groupLabelParts(group)
            self.menuSectionHeader(label.title, count: String(count)) {
                self.proxyGroupLeadingIcon(label.icon, emoji: label.emoji)
            } trailing: {
                HStack(spacing: T.space4) {
                    if !self.proxyStore.proxyNodeTypes.isEmpty {
                        Text(self.tr("ui.nodes.protocol"))
                    }
                    Text(self.tr(self.showLatencyHistory ? "ui.nodes.latency_ms" : "ui.nodes.latency"))
                        .frame(width: NodeMenuSnapshot.delayWidth, alignment: .trailing)
                    self.providerActionButton(
                        .healthcheck,
                        isLoading: proxyStore.groupLatencyLoading.contains(group.name))
                    {
                        await appViewModel.refreshGroupLatency(group)
                    }
                }
                .font(.app(size: T.FontSize.caption, weight: .medium))
                .foregroundStyle(self.nativeSecondaryLabel)
                .fixedSize()
            }
            .help(group.name)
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
        return HStack(spacing: T.space4) {
            if let type = proxyStore.proxyNodeTypes[node].trimmedNonEmpty {
                Text(type)
                    .font(.app(size: T.FontSize.caption))
                    .foregroundStyle(T.categoryColor)
                    .lineLimit(1)
                    .minimumScaleFactor(T.minimumScale)
                    .help(type)
                    .frame(maxWidth: NodeMenuSnapshot.typeLimit, alignment: .trailing)
                    .fixedSize(horizontal: true, vertical: false)
            }
            self.delayBadge(samples)
        }
    }

    private func delayBadge(_ samples: [Int]) -> some View {
        let value = samples.last
        let text = self.appViewModel.delayText(value)
        let label = if let value, value > 0, self.showLatencyHistory { String(value) } else { text }
        let tone = switch value {
        case nil: self.nativeSecondaryLabel
        case 0: self.nativeCritical
        default: self.nativePrimaryLabel
        }
        return HStack(spacing: T.space4) {
            Text(label)
                .font(.app(size: T.FontSize.caption, weight: .medium))
                .foregroundStyle(tone)
                .lineLimit(1)
                .allowsTightening(true)
                .minimumScaleFactor(T.minimumScale)
            if self.showLatencyHistory {
                LatencySignalBars(samples: samples)
                    .opacity(value == nil ? 0 : 1)
            } else {
                Circle()
                    .fill(self.latencyColor(value))
                    .frame(width: T.space6, height: T.space6)
                    .opacity(value == nil ? 0 : 1)
            }
        }
        .frame(width: NodeMenuSnapshot.delayWidth, alignment: .trailing)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(text)
        .help(text)
    }

    private func proxyGroupLeadingIcon(_ iconURL: URL?, emoji: Character?) -> some View {
        ZStack {
            if let iconURL {
                ProxyGroupIconView(url: iconURL)
                    .environment(\.proxyGroupIconCache, self.appViewModel.proxyGroupIconCache)
            } else if let emoji {
                Text(String(emoji))
            }
        }
        .frame(width: T.rowIconWidth, height: T.rowIconWidth)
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
    static let delayWidth: CGFloat = 54
    let nodes: [String]
    let rowWidth: CGFloat

    init(nodes: [String], types: [String: String]) {
        self.nodes = nodes
        let titleFont = NSFont.monospacedDigitSystemFont(ofSize: T.FontSize.body, weight: .semibold)
        let typeFont = NSFont.monospacedDigitSystemFont(ofSize: T.FontSize.caption, weight: .regular)
        let controls = T.rowTextOffset + T.space6 + Self.delayWidth + T.space4 + T.listActionSize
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
    let selection: String?
    let emptyText: String
    @ViewBuilder let header: (Int) -> Header
    @ViewBuilder let row: (String) -> Row

    init(
        nodes: @autoclosure @escaping () -> [String],
        types: [String: String],
        selection: String? = nil,
        emptyText: String,
        @ViewBuilder header: @escaping (Int) -> Header,
        @ViewBuilder row: @escaping (String) -> Row)
    {
        self._snapshot = StateObject(wrappedValue: NodeMenuSnapshot(nodes: nodes(), types: types))
        self.selection = selection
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
            MenuSelectionList(selection: self.selection) {
                LazyVStack(spacing: 0) {
                    ForEach(self.snapshot.nodes, id: \.self) { node in
                        self.row(node)
                    }
                }
                .frame(idealWidth: self.snapshot.rowWidth)
                .frame(height: CGFloat(self.snapshot.nodes.count) * T.proxyGroupRowHeight)
            }
        }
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
