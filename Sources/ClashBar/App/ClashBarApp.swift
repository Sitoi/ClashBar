import AppKit
import SwiftUI

@main
struct ClashBarApp: App {
    @NSApplicationDelegateAdaptor(ClashBarAppDelegate.self) private var appDelegate

    var body: some Scene {
        Settings {
            SettingsWindowSuppressor()
                .frame(width: 0, height: 0)
        }
        .commands {
            AppCommands(session: self.appDelegate.appViewModel, appDelegate: self.appDelegate)
        }
    }
}

private struct SettingsWindowSuppressor: NSViewRepresentable {
    func makeNSView(context: Context) -> NSView {
        SuppressorNSView()
    }

    func updateNSView(_ nsView: NSView, context: Context) {}

    private final class SuppressorNSView: NSView {
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            guard let window else { return }
            window.alphaValue = 0
            window.orderOut(nil)
            window.close()
        }
    }
}

private struct AppCommands: Commands {
    @ObservedObject var session: AppViewModel
    let appDelegate: ClashBarAppDelegate

    var body: some Commands {
        CommandGroup(replacing: .appSettings) {
            Button(self.tr("ui.tab.system")) {
                self.appDelegate.showSettingsPanel()
            }
            .keyboardShortcut(",", modifiers: .command)
        }

        CommandMenu(self.tr("ui.menu.quick")) {
            if !self.session.showsDashboard {
                Button(self.tr("ui.quick.system_proxy")) {
                    Task {
                        let target = !self.session.isSystemProxyEnabled
                        await self.session.toggleSystemProxy(target)
                        guard self.session.isSystemProxyEnabled == target else { return }
                        self.showBanner(
                            symbol: "network",
                            title: self.tr("ui.quick.system_proxy"),
                            detail: self.tr(target ? "log.system_proxy.enabled" : "log.system_proxy.disabled"))
                    }
                }
                .keyboardShortcut("s", modifiers: .command)
            }
            if !self.session.needsRemoteMachine {
                Button(self.session.isTunEnabled ? self.tr("ui.action.disable_tun") : self.tr("ui.action.enable_tun")) {
                    Task {
                        let target = !self.session.isTunEnabled
                        await self.session.toggleTunMode(target)
                        guard self.session.isTunEnabled == target else { return }
                        self.showBanner(
                            symbol: "point.3.connected.trianglepath.dotted",
                            title: self.tr("ui.quick.tun_mode"),
                            detail: self.tr(target ? "log.tun.enabled" : "log.tun.disabled"))
                    }
                }
                .keyboardShortcut("e", modifiers: .command)
                .disabled(!self.session.isTunToggleEnabled)

                Divider()
                ForEach(Self.modeShortcuts, id: \.mode) { entry in
                    Button(self.tr(entry.key)) {
                        Task {
                            await self.session.switchMode(to: entry.mode)
                            guard self.session.currentMode == entry.mode else { return }
                            self.showBanner(
                                symbol: entry.symbol,
                                title: self.tr("ui.banner.mode.title"),
                                detail: self.tr(entry.key))
                        }
                    }
                    .keyboardShortcut(entry.shortcut, modifiers: [.control, .command])
                    .disabled(!self.session.isModeSwitchEnabled)
                }
            }
            if self.session.isRemoteTarget {
                Divider()
                ForEach(RemoteCoreAction.allCases, id: \.self) { action in
                    Button(self.tr(action.titleKey)) { self.session.requestRemoteCoreAction(action) }
                        .keyboardShortcut("r", modifiers: action == .restart ? [.command, .shift] : .command)
                        .disabled(!self.session.canPerformRemoteCoreAction)
                }
            } else if !self.session.showsDashboard {
                Divider()

                Button(self.tr("ui.quick.copy_terminal")) { self.session.copyLocalProxyCommand() }
                    .keyboardShortcut("c", modifiers: .command)

                Button(self.tr("ui.quick.copy_terminal_current_endpoint")) {
                    self.session.copyManagedEndpointProxyCommand()
                }
                .keyboardShortcut("c", modifiers: [.command, .option])

                Divider()

                Button(self.session.primaryCoreActionLabel) {
                    let title = self.session.primaryCoreActionLabel
                    let symbol = self.session.primaryCoreActionIconName
                    Task {
                        await self.session.performPrimaryCoreAction()
                        guard self.session.isRuntimeRunning else { return }
                        self.showBanner(symbol: symbol, title: title, detail: self.session.selectedConfigName)
                    }
                }
                .keyboardShortcut("r", modifiers: [.command, .shift])
                .disabled(!self.session.isPrimaryCoreActionEnabled || self.session.isRemoteTarget)

                Button(self.tr("ui.action.stop")) {
                    Task {
                        await self.session.stopCore()
                        guard !self.session.isRuntimeRunning else { return }
                        self.showBanner(
                            symbol: "stop.fill",
                            title: self.tr("ui.action.stop"),
                            detail: self.session.selectedConfigName)
                    }
                }
                .keyboardShortcut(".", modifiers: [.command, .shift])
                .disabled(self.session.isRemoteTarget || self.session.isCoreActionProcessing)
            }
        }

        CommandMenu("Panel") {
            ForEach(Self.panelShortcuts.filter { self.session.availableTabs.contains($0.tab) }, id: \.tab) { entry in
                Button(self.tr(entry.key)) { self.session.setActiveMenuTab(entry.tab) }
                    .keyboardShortcut(entry.shortcut, modifiers: [.command, .option])
            }
            Button(self.tr("ui.tab.system")) { self.session.setActiveMenuTab(.system) }
                .keyboardShortcut("5", modifiers: [.command, .option])
        }
    }

    private static let modeShortcuts: [(mode: CoreMode, key: String, symbol: String, shortcut: KeyEquivalent)] = [
        (.rule, "ui.mode.rule", "shield.lefthalf.filled", "1"),
        (.global, "ui.mode.global", "globe", "2"),
        (.direct, "ui.mode.direct", "bolt.fill", "3"),
    ]

    @MainActor
    private func showBanner(symbol: String, title: String, detail: String) {
        self.session.statusItemBanner = StatusItemBanner(
            symbolName: symbol,
            title: title,
            primaryDetail: detail,
            secondaryDetail: nil)
    }

    private static let panelShortcuts: [(tab: RootTab, key: String, shortcut: KeyEquivalent)] = [
        (.proxy, "ui.tab.proxy", "1"),
        (.rules, "ui.tab.rules", "2"),
        (.connections, "ui.tab.connections", "3"),
        (.logs, "ui.tab.logs", "4"),
    ]

    private func tr(_ key: String) -> String {
        L10n.t(key, language: self.session.uiLanguage)
    }
}
