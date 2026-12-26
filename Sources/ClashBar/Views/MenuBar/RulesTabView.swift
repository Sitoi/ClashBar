import SwiftUI

// swiftlint:disable:next type_name
private typealias T = MenuBarLayoutTokens

struct RulesTabView: TranslatingView {
    @EnvironmentObject var appViewModel: AppViewModel
    @EnvironmentObject var proxyStore: ProxyStore
    @StateObject private var viewModel = RulesViewModel()
    @AppStorage("clashbar.rules.group_by_policy.v1") private var storedGroupByPolicy = false
    @State private var hoveredRuleKey: String?
    @State private var hoveredGroupPolicy: String?
    @State private var expandedPolicies: Set<String> = []

    private let targetWidth: CGFloat = 158
    private let policyWidth: CGFloat = 94

    var body: some View {
        let output = self.viewModel.output
        let visibleRules = output.rules
        let providerLookup = output.providerLookup

        return VStack(alignment: .leading, spacing: T.space4) {
            self.rulesControlCard

            VStack(spacing: 0) {
                HStack(spacing: 0) {
                    Color.clear.frame(width: T.rowTextOffset, height: 0)
                    Text(self
                        .tr(self.viewModel.groupByPolicy ? "ui.rules.column.policy" : "ui.rules.column.target_type"))
                        .font(.app(size: T.FontSize.caption, weight: .medium))
                        .foregroundStyle(nativeSecondaryLabel)
                        .frame(width: self.targetWidth, alignment: .leading)
                        .padding(.trailing, T.space6)
                    if !self.viewModel.groupByPolicy {
                        Text(self.tr("ui.rules.column.policy"))
                            .font(.app(size: T.FontSize.caption, weight: .medium))
                            .foregroundStyle(nativeSecondaryLabel)
                            .frame(width: self.policyWidth, alignment: .leading)
                    }
                    Text(self.tr("ui.rules.column.stats"))
                        .font(.app(size: T.FontSize.caption, weight: .medium))
                        .foregroundStyle(nativeSecondaryLabel)
                        .frame(maxWidth: .infinity, alignment: .trailing)
                }
                .padding(.horizontal, T.space4)
                .padding(.vertical, T.space4)
                .overlay(alignment: .bottom) { self.hairline.padding(.horizontal, T.space4) }

                self.tabResults(
                    isEmpty: visibleRules.isEmpty,
                    message: self.tr(self.proxyStore.ruleItems.isEmpty ? "ui.empty.rules" : "ui.empty.rules.no_match"),
                    symbol: "arrow.left.arrow.right")
                {
                    if self.viewModel.groupByPolicy {
                        self.groupedRulesList(groups: output.groups, providerLookup: providerLookup)
                    } else {
                        self.flatRulesList(visibleRules: visibleRules, providerLookup: providerLookup)
                    }
                }
            }
        }
        .onAppear {
            self.viewModel.groupByPolicy = self.storedGroupByPolicy
            self.refreshData()
        }
        .onChange(of: self.proxyStore.ruleItems) { _ in self.refreshData() }
        .onChange(of: self.proxyStore.ruleProviders) { _ in self.refreshData() }
        .onChange(of: self.viewModel.filterText) { _ in self.refreshData() }
        .onChange(of: self.viewModel.typeFilter) { _ in self.refreshData() }
        .onChange(of: self.viewModel.policyFilter) { _ in self.refreshData() }
        .onChange(of: self.viewModel.groupByPolicy) { _ in self.refreshData() }
    }

    private func refreshData() {
        self.viewModel.updateVisibleRules(
            items: self.proxyStore.ruleItems,
            providers: self.proxyStore.ruleProviders)
    }

    var rulesControlCard: some View {
        self.listToolbar(
            placeholder: self.tr("ui.placeholder.filter_rule"),
            search: self.$viewModel.filterText,
            counts: (self.viewModel.output.rules.count, self.proxyStore.rulesCount))
        {
            self.filterMenu(
                title: self.tr(self.viewModel.typeFilter.titleKey),
                symbol: "line.3.horizontal.decrease.circle",
                isActive: self.viewModel.typeFilter != .all,
                help: self.tr("ui.rule.stats.rules"))
            {
                ForEach(RulesTypeFilter.allCases) { filter in
                    let count = self.viewModel.output.typeCounts[filter] ?? 0
                    let title = "\(self.tr(filter.titleKey))  \(count)"
                    self.filterMenuItem(title, selected: self.viewModel.typeFilter == filter) {
                        self.viewModel.typeFilter = filter
                    }
                }
            }
            self.rulesPolicyMenu
            self.rulesStatChip(
                title: self.tr("ui.rule.stats.sets"),
                value: self.proxyStore.providerRuleCount)
        } actions: {
            self.rulesGroupToggle
            self.rulesRefreshButton
        }
    }

    var rulesPolicyMenu: some View {
        self.compactSelectionMenu(.init(
            selection: self.viewModel.policyFilter,
            options: self.viewModel.output.policyOptions,
            isActive: !self.viewModel.policyFilter.isAll,
            symbol: "arrow.triangle.branch",
            helpText: self.tr("ui.rules.filter.policy"),
            optionTitle: { $0.isAll ? self.tr("ui.rules.policy.all") : $0.name },
            onSelect: { self.viewModel.policyFilter = $0 }))
    }

    var rulesGroupToggle: some View {
        let grouped = self.viewModel.groupByPolicy
        return self.compactTopIcon(
            grouped ? "rectangle.3.group.fill" : "list.bullet",
            label: self.tr("ui.rules.group.toggle"),
            toneOverride: T.accent,
            selected: grouped)
        {
            self.viewModel.groupByPolicy.toggle()
            self.storedGroupByPolicy = self.viewModel.groupByPolicy
        }
        .help(self.tr("ui.rules.group.toggle"))
    }

    func flatRulesList(visibleRules: [RuleItem], providerLookup: [String: ProviderDetail]) -> some View {
        LazyVStack(spacing: 0) {
            ForEach(visibleRules.indices, id: \.self) { index in
                self.rulesRow(rule: visibleRules[index], rowKey: "\(index)", providerLookup: providerLookup)
                    .overlay(alignment: .bottom) { self.rowSeparator }
            }
        }
    }

    func groupedRulesList(groups: [RuleGroup], providerLookup: [String: ProviderDetail]) -> some View {
        LazyVStack(spacing: 0) {
            ForEach(groups) { group in
                self.policyGroupHeader(group)
                    .overlay(alignment: .bottom) { self.rowSeparator }

                if self.expandedPolicies.contains(group.policy) {
                    ForEach(group.rules.indices, id: \.self) { index in
                        self.rulesRow(
                            rule: group.rules[index],
                            rowKey: "\(group.policy)#\(index)",
                            providerLookup: providerLookup,
                            showsPolicy: false)
                            .overlay(alignment: .bottom) { self.rowSeparator }
                    }
                }
            }
        }
    }

    func policyGroupHeader(_ group: RuleGroup) -> some View {
        let expanded = self.expandedPolicies.contains(group.policy)
        let hovered = self.hoveredGroupPolicy == group.policy
        let name = group.policy.trimmedNonEmpty ?? self.tr("ui.common.na")

        return Button {
            self.toggleGroup(group.policy)
        } label: {
            HStack(spacing: 0) {
                Image(systemName: expanded ? "chevron.down" : "chevron.right")
                    .font(.app(size: T.FontSize.caption, weight: .bold))
                    .foregroundStyle(hovered ? nativePrimaryLabel : nativeSecondaryLabel)
                    .frame(width: T.rowIconWidth)
                    .padding(.trailing, T.space6)

                Text(name)
                    .font(.app(size: T.FontSize.body, weight: .semibold))
                    .foregroundStyle(nativePrimaryLabel)
                    .lineLimit(1)
                    .truncationMode(.tail)

                Spacer(minLength: T.space4)

                Text("\(group.rules.count)")
                    .font(.app(size: T.FontSize.caption, weight: .bold))
                    .foregroundStyle(nativeSecondaryLabel)
                    .padding(.horizontal, T.space6)
                    .padding(.vertical, T.space1)
                    .background(nativeBadgeCapsule())
            }
            .padding(.horizontal, T.space4)
            .frame(height: T.sectionHeaderHeight)
            .contentShape(Rectangle())
            .background(nativeHoverRowBackground(hovered))
        }
        .buttonStyle(.plain)
        .onHover { self.hoveredGroupPolicy = self.nextHovered(
            current: self.hoveredGroupPolicy, target: group.policy, isHovering: $0) }
    }

    private func toggleGroup(_ policy: String) {
        if !self.expandedPolicies.insert(policy).inserted {
            self.expandedPolicies.remove(policy)
        }
    }

    func rulesStatChip(title: String, value: Int) -> some View {
        let format = IntegerFormatStyle<Int>.number.notation(.compactName)
            .precision(.significantDigits(1...3)).locale(Locale(identifier: self.language.localeIdentifier))
        return HStack(spacing: T.space4) {
            Text(title)
                .font(.app(size: T.FontSize.caption, weight: .semibold))
                .foregroundStyle(nativeSecondaryLabel)
            Text(value >= 100_000 ? value.formatted(format) : String(value))
                .font(.app(size: T.FontSize.callout, weight: .semibold).monospacedDigit())
                .foregroundStyle(nativePrimaryLabel)
        }
        .lineLimit(1)
        .minimumScaleFactor(T.minimumScale)
        .frame(width: T.listAccessoryWidth)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(title) \(value)")
        .help("\(title) \(value)")
    }

    var rulesRefreshButton: some View {
        self.compactTopIcon(
            "arrow.clockwise",
            label: self.tr("ui.action.refresh"),
            toneOverride: T.accent,
            isLoading: self.proxyStore.isRuleProvidersRefreshing)
        {
            await self.appViewModel.refreshRuleProviders()
        }
        .help(self.tr("ui.action.refresh"))
        .opacity(self.proxyStore.isRuleProvidersRefreshing ? 0.6 : 1)
    }

    func rulesRow(
        rule: RuleItem,
        rowKey: String,
        providerLookup: [String: ProviderDetail],
        showsPolicy: Bool = true) -> some View
    {
        let hovered = self.hoveredRuleKey == rowKey
        let typeText = (rule.type.trimmedNonEmpty ?? self.tr("ui.common.na")).uppercased()
        let fallback = typeText == "MATCH" || typeText == "FINAL"
        let targetText = rule.payload.trimmedNonEmpty
            ?? self.tr(fallback ? "ui.rules.remaining_traffic" : "ui.common.na")
        let policyText = rule.proxy.trimmedNonEmpty ?? self.tr("ui.common.na")
        let iconSpec = self.ruleTypeIcon(for: typeText)
        let badge = self.rulePolicyBadge(for: policyText)
        let stats = self.ruleStats(payload: rule.payload ?? "", providerLookup: providerLookup)

        return HStack(spacing: 0) {
            Image(systemName: iconSpec.symbol)
                .font(.app(size: T.FontSize.body, weight: .medium))
                .foregroundStyle(iconSpec.color)
                .frame(width: T.rowIconWidth)
                .padding(.trailing, T.space6)

            VStack(alignment: .leading, spacing: T.space1) {
                Text(targetText)
                    .font(.app(size: T.FontSize.body, weight: .medium))
                    .foregroundStyle(nativePrimaryLabel)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .help(targetText)
                Text(typeText)
                    .font(.app(size: T.FontSize.caption, weight: .regular))
                    .foregroundStyle(nativeSecondaryLabel)
                    .lineLimit(1)
            }
            .frame(width: self.targetWidth + (showsPolicy ? 0 : self.policyWidth + T.space6), alignment: .leading)
            .padding(.trailing, T.space6)

            if showsPolicy {
                HStack(spacing: T.space1) {
                    if let symbol = badge.symbol {
                        Image(systemName: symbol)
                            .font(.app(size: T.FontSize.caption, weight: .semibold))
                            .foregroundStyle(badge.color)
                    }
                    Text(policyText)
                        .help(policyText)
                        .font(.app(size: T.FontSize.callout, weight: .medium))
                        .foregroundStyle(badge.color)
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
                .frame(width: self.policyWidth, alignment: .leading)
            }

            VStack(alignment: .trailing, spacing: T.space1) {
                if stats.hasProvider {
                    Text("\(stats.count)")
                        .font(.app(size: T.FontSize.callout))
                        .foregroundStyle(nativePrimaryLabel)
                        .lineLimit(1)
                        .minimumScaleFactor(T.minimumScale)
                }
                if let updatedText = stats.updatedText {
                    Text(updatedText)
                        .font(.app(size: T.FontSize.caption, weight: .regular))
                        .foregroundStyle(nativeSecondaryLabel)
                        .lineLimit(1)
                }
            }
            .frame(maxWidth: .infinity, alignment: .trailing)
        }
        .padding(.horizontal, T.space4)
        .frame(height: T.rowHeight + T.space4)
        .background(nativeHoverRowBackground(hovered))
        .onHover { self.hoveredRuleKey = self.nextHovered(
            current: self.hoveredRuleKey, target: rowKey, isHovering: $0) }
    }

    func ruleTypeIcon(for type: String) -> (symbol: String, color: Color) {
        switch RulesTypeFilter.category(for: type) {
        case .ip: ("globe.americas.fill", T.downloadColor)
        case .domain: ("network", T.accent)
        case .ruleSet: ("list.bullet.rectangle.fill", T.uploadColor)
        case .all, .other: ("circle.grid.2x2.fill", self.nativeSecondaryLabel)
        }
    }

    func rulePolicyBadge(for policy: String) -> (symbol: String?, color: Color) {
        let lower = policy.lowercased()
        if lower.contains("fishy") {
            return (
                symbol: "exclamationmark.triangle.fill",
                color: nativeAccent.opacity(T.Opacity.solid))
        }
        return (
            symbol: nil,
            color: nativeSecondaryLabel)
    }

    func ruleStats(
        payload: String,
        providerLookup: [String: ProviderDetail]) -> (count: Int, updatedText: String?, hasProvider: Bool)
    {
        let payloadTrimmed = payload.trimmed
        guard !payloadTrimmed.isEmpty, payloadTrimmed != self.tr("ui.common.na") else {
            return (count: 0, updatedText: nil, hasProvider: false)
        }

        if let provider = providerLookup[payloadTrimmed.lowercased()] {
            let count = max(0, provider.ruleCount ?? 0)
            return (
                count: count,
                updatedText: ValueFormatter.relativeTime(from: provider.updatedAt, language: self.language),
                hasProvider: true)
        }
        return (count: 0, updatedText: nil, hasProvider: false)
    }
}
