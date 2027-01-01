import SwiftUI

// swiftlint:disable:next type_name
private typealias T = MenuBarLayoutTokens

struct ExitIPSection: TranslatingView {
    @EnvironmentObject var appViewModel: AppViewModel
    @EnvironmentObject var proxyStore: ProxyStore
    @AppStorage("clashbar.exit_ip.sites") private var sites = ExitIPService.defaults.joined(separator: "\n")
    @AppStorage("clashbar.exit_ip.collapsed") private var collapsed = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @ObservedObject var store: ExitIPStore
    var showLatencyHistory = false
    @State private var editing = false
    @State private var draft: [Site] = []
    @FocusState private var focusedSite: UUID?

    var measure: @Sendable (URL) async -> ExitIPService.Measurement = { await ExitIPService.check($0) }

    private struct Site: Identifiable {
        let id = UUID()
        var value: String
    }

    private var route: ExitIPStore.Route {
        ExitIPStore.Route(
            revision: self.proxyStore.selectionRevision,
            mode: self.appViewModel.currentMode,
            config: self.appViewModel.selectedConfigName,
            proxy: self.appViewModel.isSystemProxyEnabled,
            endpoint: self.appViewModel.systemProxyActiveDisplay,
            tun: self.appViewModel.isTunEnabled,
            stack: self.appViewModel.tunStack,
            running: self.appViewModel.canUseController && !self.appViewModel.showsDashboard,
            switching: self.appViewModel.isCoreActionProcessing || self.appViewModel.modeSwitchInFlight
                || self.proxyStore.isProxySyncing || self.appViewModel.isTunSyncing,
            nodes: self.proxyStore.proxyGroups.reduce(into: [:]) { nodes, group in
                nodes[group.name] = group.now ?? ""
            },
            nodeTypes: self.proxyStore.proxyNodeTypes,
            rules: self.appViewModel.currentMode == .rule ? self.proxyStore.ruleItems : [],
            bypass: self.appViewModel.lastSavedSystemProxyExceptions,
            remoteProxy: self.appViewModel.isSystemProxyUsingRemoteCore)
    }

    var body: some View {
        let route = self.route
        let sites = self.sites.split(separator: "\n").map(String.init)
        let urls = ExitIPService.targets(sites) ?? []
        let ready = self.appViewModel.isPanelPresented && route.allowsAutomaticCheck
        let refresh = ready && !self.collapsed && !self.editing ? route : nil
        return VStack(spacing: 0) {
            self.header(sites: sites, urls: urls, route: route)
            if !self.collapsed {
                ForEach(urls, id: \.self) { url in
                    self.row(url).disabled(route.switching)
                }
            }
        }
        .sheet(isPresented: self.$editing) { self.editor }
        .onAppear { self.store.prepare(for: route) }
        .onChange(of: route) { self.store.prepare(for: $0) }
        .onChange(of: self.collapsed) { if $0 { self.store.cancelPending() } }
        .task(id: refresh) {
            guard let refresh, self.store.needsCheck(for: refresh.revision) else { return }
            try? await Task.sleep(for: .milliseconds(450))
            guard !Task.isCancelled, self.route == refresh, self.store.needsCheck(for: refresh.revision),
                  self.appViewModel.isPanelPresented, !self.collapsed, !self.editing else { return }
            let missing = urls.filter { self.store.checks[$0] == nil }
            self.store.check(missing, route: refresh, measure: self.measure)
        }
    }

    private func header(sites: [String], urls: [URL], route: ExitIPStore.Route) -> some View {
        self.menuSectionHeader(self.tr("ui.exit.title"), symbol: "globe.asia.australia", count: String(urls.count)) {
            HStack(spacing: T.space2) {
                if !route.proxy && !route.tun || route.mode == .direct {
                    Text(self.tr("ui.exit.direct"))
                        .font(.app(size: T.FontSize.caption))
                        .foregroundStyle(self.nativeSecondaryLabel)
                        .help(self.tr("ui.exit.privacy"))
                }
                self.compactAsyncIconButton(
                    symbol: "plus.circle",
                    label: self.tr("ui.exit.edit"),
                    tint: self.nativeAccent,
                    size: T.listActionSize)
                {
                    self.draft = sites.map { Site(value: $0) }
                    self.editing = true
                }
                self.compactAsyncIconButton(
                    symbol: "arrow.clockwise",
                    label: self.tr("ui.exit.all") + "\n" + self.tr("ui.exit.privacy"),
                    tint: self.nativeAccent,
                    isLoading: self.store.checks.values.contains { $0.loading },
                    size: T.listActionSize)
                {
                    self.collapsed = false
                    self.store.check(urls, route: self.route, measure: self.measure)
                }
                .disabled(route.switching || urls.isEmpty)
                self.sectionDisclosure(isCollapsed: self.$collapsed, reduceMotion: self.reduceMotion)
            }
        }
    }

    private func row(_ url: URL) -> some View {
        let check = self.store.checks[url]
        let measurement = check?.measurement
        let host = url.host ?? url.absoluteString
        return HStack(spacing: T.space8) {
            Group {
                if case let .address(address) = measurement?.result, let flag = address.flag {
                    Text(flag).accessibilityLabel(address.country ?? flag)
                } else {
                    Image(systemName: "globe").foregroundStyle(self.nativeSecondaryLabel)
                }
            }
            .frame(width: T.rowIconWidth)
            Text(host)
                .lineLimit(1).truncationMode(.middle)
                .help(url.absoluteString)
            Spacer(minLength: 0)
            self.status(check)
                .font(.app(size: T.FontSize.caption, weight: .medium))
                .foregroundStyle(self.nativeSecondaryLabel)
                .lineLimit(1)
            HStack(spacing: T.space2) {
                if let samples = check?.samples, !samples.isEmpty {
                    self.delayBadge(samples, showHistory: self.showLatencyHistory, hint: self.tr("ui.exit.latency"))
                }
                self.compactAsyncIconButton(
                    symbol: "arrow.clockwise",
                    label: host + "\n" + self.tr("ui.exit.privacy"),
                    tint: self.nativeAccent,
                    isLoading: check?.loading == true,
                    size: T.listActionSize,
                    fontSize: T.FontSize.caption)
                {
                    self.store.check([url], route: self.route, measure: self.measure)
                }
                .disabled(check?.policy == .reject)
            }
            .fixedSize(horizontal: true, vertical: false)
        }
        .font(.app(size: T.FontSize.callout, weight: .medium))
        .foregroundStyle(self.nativePrimaryLabel)
        .frame(height: T.proxyGroupRowHeight)
        .padding(.horizontal, T.space4)
    }

    @ViewBuilder
    private func status(_ check: ExitIPStore.Check?) -> some View {
        if check?.policy == .reject {
            Text(self.tr("ui.exit.rejected")).help(self.tr("ui.exit.rejected_hint"))
        } else {
            if check?.policy == .direct {
                Text(self.tr("ui.exit.direct_route"))
            }
            switch check?.measurement?.result {
            case let .address(address):
                Text(address.ip)
                    .monospacedDigit()
                    .truncationMode(.middle)
                    .textSelection(.enabled)
                    .help(address.ip)
            case .unsupported:
                Text(self.tr("ui.exit.unsupported")).help(self.tr("ui.exit.format"))
            case .failed:
                Text(self.tr("ui.exit.failed")).foregroundStyle(self.nativePrimaryLabel)
            case nil:
                Text(self.tr(check?.loading == true ? "ui.machine.status.checking" : "ui.exit.pending"))
            }
        }
    }

    private var editor: some View {
        let sites = self.draft.map(\.value.trimmed).filter { !$0.isEmpty }
        let valid = ExitIPService.targets(sites) != nil
        return VStack(alignment: .leading, spacing: T.sectionSpacing) {
            Text(self.tr("ui.exit.edit")).font(.headline)
            Text(self.tr("ui.exit.format")).foregroundStyle(self.nativeSecondaryLabel)
            VStack(spacing: T.space6) {
                ForEach(self.$draft) { $site in
                    HStack(spacing: T.space8) {
                        Image(systemName: "globe").foregroundStyle(self.nativeSecondaryLabel)
                        TextField("example.com", text: $site.value)
                            .focused(self.$focusedSite, equals: site.id)
                            .disableAutocorrection(true)
                        Button {
                            self.draft.removeAll { $0.id == site.id }
                        } label: {
                            Image(systemName: "minus.circle")
                        }
                        .buttonStyle(.borderless)
                        .help(self.tr("ui.exit.remove"))
                        .accessibilityLabel(self.tr("ui.exit.remove") + " " + site.value)
                    }
                }
            }
            HStack {
                self.menuTextAction(self.tr("ui.exit.add"), symbol: "plus") {
                    let site = Site(value: "")
                    self.draft.append(site)
                    self.focusedSite = site.id
                }
                .disabled(self.draft.count >= ExitIPService.maxSites)
                Spacer()
                Text("\(self.draft.count) / \(ExitIPService.maxSites)")
                    .monospacedDigit()
                    .foregroundStyle(self.nativeSecondaryLabel)
            }
            if !valid {
                Text(self.tr("ui.exit.invalid")).foregroundStyle(self.nativePrimaryLabel)
            }
            Label(self.tr("ui.exit.privacy"), systemImage: "hand.raised")
                .font(.callout).foregroundStyle(self.nativeSecondaryLabel)
            HStack {
                Button(self.tr("ui.action.restore_defaults")) {
                    self.draft = ExitIPService.defaults.map { Site(value: $0) }
                }
                Spacer()
                Button(self.tr("ui.action.cancel")) { self.editing = false }
                    .keyboardShortcut(.cancelAction)
                Button(self.tr("ui.machine.save")) {
                    let updated = sites.joined(separator: "\n")
                    if updated != self.sites, let urls = ExitIPService.targets(sites) {
                        self.store.updateSites(urls)
                        self.sites = updated
                    }
                    self.editing = false
                }
                .keyboardShortcut(.defaultAction)
                .disabled(!valid)
            }
        }
        .padding(20)
        .frame(width: 438)
        .fixedSize(horizontal: false, vertical: true)
    }
}
