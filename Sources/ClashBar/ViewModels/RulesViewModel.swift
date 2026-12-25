import Foundation
import SwiftUI

enum RulesTypeFilter: String, CaseIterable, Identifiable {
    case all
    case domain
    case ip
    case ruleSet
    case other

    var id: String {
        rawValue
    }

    var titleKey: String {
        switch self {
        case .all:
            "ui.rules.type.all"
        case .domain:
            "ui.rules.type.domain"
        case .ip:
            "ui.rules.type.ip"
        case .ruleSet:
            "ui.rules.type.ruleset"
        case .other:
            "ui.rules.type.other"
        }
    }

    static func category(for type: String?) -> Self {
        let normalized = type.trimmedOrEmpty.lowercased()
        if normalized.contains("rule-set") || normalized.contains("ruleset") {
            return .ruleSet
        }
        if normalized.contains("domain") || normalized.contains("geosite") {
            return .domain
        }
        return normalized.contains("ip") ? .ip : .other
    }
}

struct RulePolicyOption: Hashable, Identifiable {
    let name: String

    var id: String {
        self.name
    }

    var isAll: Bool {
        self.name.isEmpty
    }

    static let all = RulePolicyOption(name: "")
}

struct RuleGroup: Equatable, Identifiable {
    let policy: String
    let rules: [RuleItem]

    var id: String {
        self.policy
    }
}

struct PresentRulesOutput: Equatable {
    let rules: [RuleItem]
    let groups: [RuleGroup]
    let providerLookup: [String: ProviderDetail]
    let policyOptions: [RulePolicyOption]
    let typeCounts: [RulesTypeFilter: Int]

    static let empty = PresentRulesOutput(
        rules: [], groups: [], providerLookup: [:], policyOptions: [.all], typeCounts: [:])
}

@MainActor
final class RulesViewModel: ObservableObject {
    @Published var filterText: String = ""
    @Published var typeFilter: RulesTypeFilter = .all
    @Published var policyFilter: RulePolicyOption = .all
    @Published var groupByPolicy: Bool = false
    @Published private(set) var output: PresentRulesOutput = .empty

    init() {}

    func updateVisibleRules(items: [RuleItem], providers: [String: ProviderDetail]) {
        let policyOptions = self.makePolicyOptions(from: items)
        let keyword = self.filterText.trimmed
        if !self.policyFilter.isAll, !policyOptions.contains(self.policyFilter) {
            self.policyFilter = .all
        }
        let policyFilter = self.policyFilter
        let typeFilter = self.typeFilter
        let showAll = keyword.isEmpty && policyFilter.isAll && typeFilter == .all
        var filtered = showAll ? items : []
        var typeCounts: [RulesTypeFilter: Int] = [.all: 0]

        for rule in items {
            guard policyFilter.isAll || rule.proxy.trimmedOrEmpty == policyFilter.name,
                  keyword.isEmpty || self.searchText(for: rule).localizedStandardContains(keyword)
            else { continue }

            let category = RulesTypeFilter.category(for: rule.type)
            typeCounts[.all, default: 0] += 1
            typeCounts[category, default: 0] += 1
            if !showAll, typeFilter == .all || category == typeFilter {
                filtered.append(rule)
            }
        }

        let next = PresentRulesOutput(
            rules: filtered,
            groups: self.groupByPolicy ? self.makeGroups(from: filtered) : [],
            providerLookup: self.makeProviderLookup(from: providers),
            policyOptions: policyOptions,
            typeCounts: typeCounts)

        if next != self.output {
            self.output = next
        }
    }

    private func makeGroups(from rules: [RuleItem]) -> [RuleGroup] {
        var buckets: [String: [RuleItem]] = [:]
        for rule in rules {
            buckets[rule.proxy.trimmedOrEmpty, default: []].append(rule)
        }

        return buckets.map { RuleGroup(policy: $0.key, rules: $0.value) }.sorted { lhs, rhs in
            lhs.rules.count != rhs.rules.count
                ? lhs.rules.count > rhs.rules.count
                : lhs.policy.localizedStandardCompare(rhs.policy) == .orderedAscending
        }
    }

    private func searchText(for rule: RuleItem) -> String {
        "\(rule.payload.trimmedOrEmpty) \(rule.type.trimmedOrEmpty) \(rule.proxy.trimmedOrEmpty)"
    }

    private func makePolicyOptions(from items: [RuleItem]) -> [RulePolicyOption] {
        let names = Set(items.compactMap(\.proxy.trimmedNonEmpty))
            .sorted { $0.localizedStandardCompare($1) == .orderedAscending }
        return [.all] + names.map { RulePolicyOption(name: $0) }
    }

    private func makeProviderLookup(from providers: [String: ProviderDetail]) -> [String: ProviderDetail] {
        var map: [String: ProviderDetail] = [:]
        map.reserveCapacity(providers.count * 2)

        for (key, detail) in providers {
            map[key.lowercased()] = detail
            if let name = detail.name.trimmedNonEmpty {
                map[name.lowercased()] = detail
            }
        }

        return map
    }
}
