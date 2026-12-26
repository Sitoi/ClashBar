import SwiftUI

// swiftlint:disable:next type_name
private typealias T = MenuBarLayoutTokens

enum RootTab: String, CaseIterable, Hashable {
    case proxy
    case rules
    case connections
    case logs
    case system

    var titleKey: String {
        switch self {
        case .proxy: "ui.tab.proxy"
        case .rules: "ui.tab.rules"
        case .connections: "ui.tab.connections"
        case .logs: "ui.tab.logs"
        case .system: "ui.tab.system"
        }
    }

    var symbolName: String {
        switch self {
        case .proxy: "square.grid.2x2.fill"
        case .rules: "arrow.left.arrow.right"
        case .connections: "link"
        case .logs: "text.alignleft"
        case .system: "gearshape"
        }
    }
}

enum LogLevelFilter: Hashable, CaseIterable {
    case info
    case warning
    case error

    var titleKey: String {
        switch self {
        case .info: "ui.log_filter.info"
        case .warning: "ui.log_filter.warning"
        case .error: "ui.log_filter.error"
        }
    }
}

struct MenuBarRootView: TranslatingView {
    @EnvironmentObject var appViewModel: AppViewModel
    @EnvironmentObject var remoteMachineStore: RemoteMachineStore
    @EnvironmentObject var popoverLayoutModel: PopoverLayoutModel
    @Environment(\.colorScheme) var colorScheme
    @Environment(\.accessibilityReduceMotion) var reduceMotion

    @Namespace var segmentedSelectionNamespace

    @State var isSwitchingMachine = false
    @State var showRemoteMachineManager = false
    @State var hoveredTab: RootTab?
    @State var hoveredMode: CoreMode?
    @State var headerHeight: CGFloat = 0
    @State var footerHeight: CGFloat = 0
    @State var proxyHeight: CGFloat = 0

    var body: some View {
        VStack(spacing: 0) {
            VStack(spacing: 0) {
                MenuBarHeaderView(
                    showRemoteMachineManager: self.$showRemoteMachineManager,
                    isSwitchingMachine: self.$isSwitchingMachine)
                self.tabSection
            }
            .fixedSize(horizontal: false, vertical: true)
            .reportHeight { self.headerHeight = $0 }

            self.tabContent
                .id(self.appViewModel.activeMenuTab)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .padding(.top, T.space2)
                .disabled(self.appViewModel.isPerformingRemoteCoreAction)

            self.footerBar
                .fixedSize(horizontal: false, vertical: true)
                .reportHeight { self.footerHeight = $0 }
        }
        .padding(.horizontal, T.panelInset)
        .frame(width: T.panelWidth, height: self.popoverLayoutModel.resolvedPanelHeight, alignment: .top)
        .background(self.panelBackground)
        .clipShape(.rect(cornerRadius: T.panelCornerRadius, style: .continuous))
        .onChange(of: self.preferredPanelHeight) { height in
            if let height { self.popoverLayoutModel.requestPanelHeight(height) }
        }
        .task(id: self.appViewModel.activeMenuTab) {
            if self.appViewModel.activeMenuTab == .proxy, !self.appViewModel.showsDashboard {
                await self.appViewModel.refreshSystemProxyHelperRuntimeSnapshot()
            }
        }
    }

    @ViewBuilder
    private var tabContent: some View {
        switch self.appViewModel.activeMenuTab {
        case .proxy:
            ScrollView {
                Group {
                    if self.appViewModel.needsRemoteMachine {
                        self.dashboardSetup
                    } else {
                        ProxyTabView()
                    }
                }
                .frame(maxWidth: .infinity)
                .fixedSize(horizontal: false, vertical: true)
                .reportHeight { self.proxyHeight = $0 }
            }
            .scrollIndicators(.hidden)
            .onDisappear { self.proxyHeight = 0 }
        case .system:
            ScrollView {
                SystemTabView(showRemoteMachineManager: self.$showRemoteMachineManager, layout: self.settingsLayout)
            }
            .scrollIndicators(.hidden)
        case .rules:
            RulesTabView()
        case .connections:
            ConnectionsTabView()
        case .logs:
            LogsTabView()
        }
    }

    var panelBackground: some View {
        AppMaterialSurface(
            cornerRadius: T.panelCornerRadius,
            fallbackStyle: .material(.regularMaterial),
            stroke: nativeSeparator)
            .overlay(alignment: .topLeading) {
                self.panelTint
            }
            .shadow(
                color: self.nativeShadow.opacity(
                    T.Shadow.standard.opacity),
                radius: T.Shadow.standard.radius,
                x: T.Shadow.standard.x,
                y: T.Shadow.standard.y)
    }

    private var dashboardSetup: some View {
        VStack(spacing: T.space8) {
            Image(systemName: "network")
                .font(.system(size: 32, weight: .light))
                .foregroundStyle(self.nativeAccent)
            Text(self.tr("ui.startup.dashboard"))
                .font(.app(size: T.FontSize.title3, weight: .semibold))
            Text(self.tr("ui.dashboard.setup"))
                .font(.app(size: T.FontSize.body, weight: .regular))
                .foregroundStyle(self.nativeSecondaryLabel)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
            Button {
                self.showRemoteMachineManager = true
            } label: {
                Label(self.tr("ui.machine.add"), systemImage: "plus")
            }
            .appBorderedButtonStyle(prominent: true)
            .controlSize(.large)
        }
        .frame(maxWidth: .infinity)
        .padding()
    }
}
