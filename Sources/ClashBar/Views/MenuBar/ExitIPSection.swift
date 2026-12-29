import SwiftUI

// swiftlint:disable:next type_name
private typealias T = MenuBarLayoutTokens

struct ExitIPSection: TranslatingView {
    @EnvironmentObject var appViewModel: AppViewModel
    @EnvironmentObject var proxyStore: ProxyStore
    @AppStorage("clashbar.exit_ip.sites") private var sites = ExitIPService.defaults.joined(separator: "\n")
    @AppStorage("clashbar.exit_ip.collapsed") private var collapsed = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var pendingRevision: Int?
    @State private var editing = false
    @State private var draft: [Site] = []
    @FocusState private var focusedSite: UUID?
    @State private var checks: [URL: Check] = [:]

    var measure: @Sendable (URL) async -> ExitIPService.Measurement = { await ExitIPService.check($0) }

    private struct Site: Identifiable {
        let id = UUID()
        var value: String
    }

    private struct Check {
        let id = UUID()
        var measurement: ExitIPService.Measurement?
    }

    private struct Route: Equatable {
        let mode: CoreMode
        let config: String
        let proxy: Bool
        let endpoint: String?
        let tun: Bool
        let stack: String?
        let running: Bool
        let switching: Bool
        let nodes: [String?]

        var allowsAutomaticCheck: Bool {
            self.running && !self.switching && self.mode != .direct && (self.proxy || self.tun)
        }
    }

    private var route: Route {
        Route(
            mode: self.appViewModel.currentMode,
            config: self.appViewModel.selectedConfigName,
            proxy: self.appViewModel.isSystemProxyEnabled,
            endpoint: self.appViewModel.systemProxyActiveDisplay,
            tun: self.appViewModel.isTunEnabled,
            stack: self.appViewModel.tunStack,
            running: self.appViewModel.canUseController && !self.appViewModel.showsDashboard,
            switching: self.appViewModel.isCoreActionProcessing || self.appViewModel.modeSwitchInFlight
                || self.proxyStore.isProxySyncing || self.appViewModel.isTunSyncing,
            nodes: self.proxyStore.proxyGroups.map(\.now))
    }

    var body: some View {
        let route = self.route
        let sites = self.sites.split(separator: "\n").map(String.init)
        let urls = ExitIPService.targets(sites) ?? []
        let ready = self.appViewModel.isPanelPresented && route.allowsAutomaticCheck
        let refresh = ready && !self.collapsed && !self.editing ? self.pendingRevision : nil
        return VStack(spacing: 0) {
            self.header(sites: sites, urls: urls, route: route)
            if !self.collapsed {
                ForEach(urls, id: \.self) { url in
                    self.row(url).disabled(route.switching)
                }
            }
        }
        .sheet(isPresented: self.$editing) { self.editor }
        .onChange(of: route) { route in
            self.checks.removeAll()
            if !route.allowsAutomaticCheck { self.pendingRevision = nil }
        }
        .onChange(of: self.proxyStore.selectionRevision) { revision in
            self.checks.removeAll()
            self.pendingRevision = ready ? revision : nil
        }
        .onChange(of: self.appViewModel.isPanelPresented) { presented in
            if !presented {
                self.pendingRevision = nil
                self.checks.removeAll()
            }
        }
        .onChange(of: self.collapsed) { collapsed in
            if collapsed { self.checks = self.checks.filter { $0.value.measurement != nil } }
        }
        .task(id: refresh) {
            guard let refresh else { return }
            try? await Task.sleep(for: .milliseconds(450))
            guard !Task.isCancelled, refresh == self.pendingRevision,
                  refresh == self.proxyStore.selectionRevision, self.route.allowsAutomaticCheck,
                  self.appViewModel.isPanelPresented, !self.collapsed else { return }
            self.checkAll(urls)
        }
    }

    private func checkAll(_ urls: [URL]) {
        self.pendingRevision = nil
        self.collapsed = false
        for url in urls { self.checks[url] = Check() }
    }

    private func header(sites: [String], urls: [URL], route: Route) -> some View {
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
                    isLoading: self.checks.values.contains { $0.measurement == nil },
                    size: T.listActionSize)
                {
                    self.checkAll(urls)
                }
                .disabled(route.switching || urls.isEmpty)
                self.sectionDisclosure(isCollapsed: self.$collapsed, reduceMotion: self.reduceMotion)
            }
        }
    }

    private func row(_ url: URL) -> some View {
        let check = self.checks[url]
        let measurement = check?.measurement
        let host = url.host ?? url.absoluteString
        return HStack(spacing: T.space4) {
            Group {
                if case let .address(address) = measurement?.result, let flag = address.flag {
                    Text(flag).accessibilityLabel(address.country ?? flag)
                } else {
                    Image(systemName: "globe").foregroundStyle(self.nativeSecondaryLabel)
                }
            }
            .frame(width: T.rowIconWidth)
            .padding(.trailing, T.space2)
            Text(host)
                .lineLimit(1).truncationMode(.middle)
                .help(url.absoluteString)
            Spacer(minLength: 0)
            self.status(measurement?.result)
                .font(.app(size: T.FontSize.caption, weight: .medium))
                .foregroundStyle(self.nativeSecondaryLabel)
            Group {
                if let ms = measurement?.milliseconds {
                    Text("\(ms) ms").foregroundStyle(self.latencyColor(ms))
                } else {
                    Text("—").foregroundStyle(self.nativeTertiaryLabel)
                }
            }
            .font(.app(size: T.FontSize.caption, weight: .medium))
            .monospacedDigit()
            .frame(width: T.listCountWidth, alignment: .trailing)
            .help(self.tr("ui.exit.latency"))
            self.compactAsyncIconButton(
                symbol: "arrow.clockwise",
                label: host + "\n" + self.tr("ui.exit.privacy"),
                tint: self.nativeAccent,
                isLoading: check != nil && measurement == nil,
                size: T.compactRowHeight,
                fontSize: T.FontSize.caption)
            {
                self.pendingRevision = nil
                self.checks[url] = Check()
            }
            .frame(width: T.listActionSize)
        }
        .font(.app(size: T.FontSize.callout, weight: .medium))
        .foregroundStyle(self.nativePrimaryLabel)
        .frame(height: T.compactRowHeight)
        .padding(.horizontal, T.space4)
        .task(id: check?.id) {
            guard let check, check.measurement == nil, !Task.isCancelled else { return }
            let result = await self.measure(url)
            guard !Task.isCancelled, self.checks[url]?.id == check.id else { return }
            self.checks[url]?.measurement = result
        }
    }

    @ViewBuilder
    private func status(_ result: ExitIPService.Result?) -> some View {
        switch result {
        case let .address(address):
            Text(address.ip)
                .monospacedDigit()
                .lineLimit(1).truncationMode(.middle)
                .textSelection(.enabled)
                .help(address.ip)
        case .unsupported:
            Text(self.tr("ui.exit.unsupported")).foregroundStyle(self.nativeSecondaryLabel)
        case .failed:
            Text(self.tr("ui.exit.failed")).foregroundStyle(self.nativeWarning)
        case nil:
            Text("—").foregroundStyle(self.nativeSecondaryLabel)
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
                Text(self.tr("ui.exit.invalid")).foregroundStyle(self.nativeWarning)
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
                    self.pendingRevision = nil
                    self.checks.removeAll()
                    self.sites = sites.joined(separator: "\n")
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
