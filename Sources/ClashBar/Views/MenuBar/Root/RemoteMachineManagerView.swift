import SwiftUI

// swiftlint:disable:next type_name
private typealias T = MenuBarLayoutTokens

private enum EditorMode: Hashable {
    case add
    case edit(RemoteMachine)

    var machine: RemoteMachine? {
        if case let .edit(machine) = self { return machine }
        return nil
    }
}

struct RemoteMachineManagerView: TranslatingView {
    @EnvironmentObject var appViewModel: AppViewModel
    @ObservedObject var store: RemoteMachineStore
    let localControllerDisplay: String
    let onSwitchTarget: (MachineTarget) -> Void

    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var editorMode: EditorMode?

    private var headerTitle: String {
        if let editorMode {
            return editorMode.machine == nil ? self.tr("ui.machine.add") : self.tr("ui.machine.edit")
        }
        return self.tr("ui.machine.manage")
    }

    var body: some View {
        VStack(spacing: T.space6) {
            self.menuSectionHeader(
                self.headerTitle,
                symbol: "server.rack",
                count: self.editorMode == nil && !self.store.machines.isEmpty ? String(self.store.machines.count) : nil)
            {
                if self.editorMode == nil {
                    if !self.store.machines.isEmpty {
                        self.menuTextAction(self.tr("ui.machine.add"), symbol: "plus") {
                            self.editorMode = .add
                        }
                    }
                    Button { self.dismiss() } label: {
                        Image(systemName: "xmark")
                            .font(.app(size: T.FontSize.caption, weight: .semibold))
                            .foregroundStyle(self.nativeSecondaryLabel)
                            .frame(width: T.listActionSize, height: T.listActionSize)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.borderless)
                    .help(self.tr("ui.action.close"))
                    .accessibilityLabel(self.tr("ui.action.close"))
                    .keyboardShortcut(.cancelAction)
                }
            }

            if let mode = self.editorMode {
                RemoteMachineEditorView(
                    store: self.store,
                    mode: mode,
                    onCancel: { self.editorMode = nil },
                    onComplete: self.didSave)
            } else {
                self.machineList
            }
        }
        .padding(T.panelInset)
        .frame(width: T.panelWidth)
        .background(AppMaterialSurface(cornerRadius: 0, fallbackStyle: .material(.regularMaterial), stroke: .clear))
        .animation(self.reduceMotion ? nil : .easeOut(duration: T.AnimationDuration.quick), value: self.editorMode)
        .onAppear {
            if self.appViewModel.needsRemoteMachine { self.editorMode = .add }
            self.store.startPeriodicConnectivityChecks()
        }
        .onDisappear { self.store.stopPeriodicConnectivityChecks() }
    }

    private var machineList: some View {
        let showLocal = !self.appViewModel.isRemoteOnly
        let visibleRows = min(self.store.machines.count, showLocal ? 6 : 7)

        return VStack(spacing: 0) {
            if showLocal {
                AttachedPopoverMenuItem(
                    title: self.tr("ui.machine.local"),
                    subtitle: self.localControllerDisplay,
                    leadingSymbol: "desktopcomputer",
                    selected: self.store.activeTarget.isLocal,
                    action: self.store.activeTarget.isLocal ? nil : { self.select(.local) })
            }

            if self.store.machines.isEmpty {
                self.emptyMachines
            } else {
                MenuSelectionList(selection: self.store.activeTargetID) {
                    LazyVStack(spacing: 0) {
                        ForEach(self.store.machines) { machine in
                            self.machineRow(machine)
                        }
                    }
                }
                .frame(height: CGFloat(visibleRows) * T.menuDetailRowHeight)
                .accessibilityLabel(self.tr("ui.machine.count", self.store.machines.count))
            }
        }
    }

    private var emptyMachines: some View {
        VStack(spacing: T.space6) {
            Image(systemName: "server.rack")
                .font(.system(size: 24, weight: .medium))
                .foregroundStyle(self.nativeAccent)
                .frame(width: 48, height: 48)
                .background(self.nativeAccent.opacity(T.Opacity.selection), in: Circle())
                .accessibilityHidden(true)
            Text(self.tr("ui.machine.empty"))
                .font(.app(size: T.FontSize.title3, weight: .semibold))
                .foregroundStyle(self.nativePrimaryLabel)
            Text(self.tr("ui.machine.empty_hint"))
                .font(.app(size: T.FontSize.callout))
                .foregroundStyle(self.nativeSecondaryLabel)
                .multilineTextAlignment(.center)
            Button {
                self.editorMode = .add
            } label: {
                Label(self.tr("ui.machine.add"), systemImage: "plus")
            }
            .appBorderedButtonStyle(prominent: true)
            .padding(.top, T.space8)
        }
        .padding(.vertical, T.sectionSpacing * 2)
        .padding(.horizontal, T.sectionSpacing)
        .frame(maxWidth: .infinity)
    }

    private func machineRow(_ machine: RemoteMachine) -> some View {
        let status = self.store.statusFor(machine.id)
        let active = self.store.activeTargetID == machine.id
        return AttachedPopoverMenuItem(
            title: machine.name,
            subtitle: machine.displayAddress,
            leadingSymbol: "server.rack",
            selected: active,
            status: { self.machineStatusLabel(status) },
            control: {
                Menu {
                    Button {
                        self.editorMode = .edit(machine)
                    } label: {
                        Label(self.tr("ui.machine.edit"), systemImage: "pencil")
                    }
                    Divider()
                    Button(role: .destructive) {
                        self.remove(machine)
                    } label: {
                        Label(self.tr("ui.action.delete"), systemImage: "trash")
                    }
                } label: {
                    Image(systemName: "ellipsis")
                        .font(.app(size: T.FontSize.body, weight: .semibold))
                        .frame(width: T.listActionSize, height: T.listActionSize)
                        .contentShape(Rectangle())
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .fixedSize()
                .help(self.tr("ui.machine.actions", machine.name))
                .accessibilityLabel(self.tr("ui.machine.actions", machine.name))
            },
            action: !active && status.isConnected ? { self.select(.remote(machine)) } : nil)
            .accessibilityValue(active ? self.tr("ui.machine.current") : "")
    }

    private func select(_ target: MachineTarget) {
        self.onSwitchTarget(target)
        self.dismiss()
    }

    private func didSave(_ machine: RemoteMachine) {
        self.editorMode = nil
        if self.appViewModel.needsRemoteMachine || self.store.activeTargetID == machine.id {
            self.select(.remote(machine))
        } else {
            self.store.checkConnectivity(for: machine)
        }
    }

    private func remove(_ machine: RemoteMachine) {
        let active = self.store.activeTargetID == machine.id
        self.store.removeMachine(id: machine.id)
        guard active else { return }
        if self.appViewModel.isRemoteOnly {
            self.appViewModel.activateRemoteDashboard(self.store.dashboardMachine)
        } else {
            self.onSwitchTarget(.local)
        }
    }
}

private struct RemoteMachineEditorView: TranslatingView {
    private enum Field: Hashable {
        case name, host, port, secret, webUI
    }

    @EnvironmentObject var appViewModel: AppViewModel
    let store: RemoteMachineStore
    let mode: EditorMode
    let onCancel: () -> Void
    let onComplete: (RemoteMachine) -> Void

    @State private var name = ""
    @State private var host = ""
    @State private var port = "9090"
    @State private var secret = ""
    @State private var externalUIName = ""
    @State private var useHTTPS = false
    @FocusState private var focusedField: Field?

    private var validPort: Int? {
        guard let value = Int(self.port), (1...65535).contains(value) else { return nil }
        return value
    }

    private var validationHint: String? {
        if self.validPort == nil { return self.tr("ui.machine.field.port_hint") }
        if self.externalUIName.trimmedNonEmpty != nil,
           self.appViewModel.normalizedExternalUIName(self.externalUIName) == nil
        {
            return self.tr("ui.machine.field.web_ui_invalid")
        }
        return nil
    }

    private var isFormValid: Bool {
        self.name.trimmedNonEmpty != nil && self.host.trimmedNonEmpty != nil && self.validationHint == nil
    }

    var body: some View {
        let hint = self.validationHint
        let preview = hint ?? self.connectionPreview
        return VStack(spacing: T.space6) {
            self.field(.name, self.tr("ui.machine.field.name"), symbol: "tag") {
                TextField(self.tr("ui.machine.field.name_hint"), text: self.$name)
            }
            HStack(spacing: T.space4) {
                self.field(.host, self.tr("ui.machine.endpoint"), symbol: "network") {
                    TextField("controller.example.com", text: self.$host)
                }
                Text(":").foregroundStyle(self.nativeSecondaryLabel)
                self.input(.port, title: self.tr("ui.machine.field.port")) {
                    TextField("9090", text: self.$port)
                        .multilineTextAlignment(.center)
                }
                .frame(width: 60)
            }
            self.field(.secret, self.tr("ui.machine.field.secret"), symbol: "key") {
                SecureField(self.tr("ui.machine.field.optional"), text: self.$secret)
            }
            self.field(.webUI, self.tr("ui.machine.field.web_ui"), symbol: "safari") {
                TextField(self.tr("ui.machine.field.web_ui_hint"), text: self.$externalUIName)
            }
            HStack {
                self.controlRowLabel(symbol: "lock.shield", title: "HTTPS")
                Spacer()
                Toggle("HTTPS", isOn: self.$useHTTPS)
                    .labelsHidden()
                    .toggleStyle(.switch)
                    .controlSize(.small)
            }
            .frame(height: T.controlRowHeight)

            HStack(alignment: .firstTextBaseline, spacing: T.space6) {
                Image(systemName: hint != nil ? "exclamationmark.triangle.fill" : "link")
                    .foregroundStyle(hint != nil ? self.nativeWarning : T.categoryColor)
                    .frame(width: T.rowIconWidth)
                Text(preview)
                    .textSelection(.enabled)
                    .lineLimit(2)
                    .truncationMode(.middle)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .font(.app(size: T.FontSize.caption))
            .foregroundStyle(T.detailLabel)
            .frame(maxWidth: .infinity, alignment: .leading)
            .frame(minHeight: T.controlRowHeight)
            .help(preview)

            HStack(spacing: T.space8) {
                Spacer()
                Button(self.tr("ui.action.cancel"), action: self.onCancel)
                    .keyboardShortcut(.cancelAction)
                Button(self.tr("ui.machine.save"), action: self.save)
                    .appBorderedButtonStyle(prominent: true)
                    .keyboardShortcut(.defaultAction)
                    .disabled(!self.isFormValid)
            }
            .padding(.top, T.space8)
            .overlay(alignment: .top) { self.hairline }
        }
        .padding(.horizontal, T.space4)
        .onAppear {
            if let machine = self.mode.machine {
                self.name = machine.name
                self.host = machine.host
                self.port = "\(machine.port)"
                self.secret = machine.secret ?? ""
                self.useHTTPS = machine.useHTTPS
                self.externalUIName = machine.externalUIName ?? ""
            } else {
                self.focusedField = .name
            }
        }
    }

    private func field(
        _ field: Field,
        _ title: String,
        symbol: String,
        @ViewBuilder content: () -> some View) -> some View
    {
        HStack(spacing: T.space8) {
            self.controlRowLabel(symbol: symbol, title: title)
                .frame(width: 106, alignment: .leading)
            self.input(field, title: field == .host ? self.tr("ui.machine.field.host") : title, content: content)
        }
    }

    private func input(_ field: Field, title: String, @ViewBuilder content: () -> some View) -> some View {
        content()
            .textFieldStyle(.plain)
            .focused(self.$focusedField, equals: field)
            .font(.app(size: T.FontSize.body))
            .padding(.horizontal, T.space8)
            .frame(height: T.controlRowHeight)
            .background {
                RoundedRectangle(cornerRadius: T.cornerRadius)
                    .fill(self.nativeBadgeFill)
                    .onTapGesture { self.focusedField = field }
            }
            .overlay {
                if self.focusedField == field {
                    RoundedRectangle(cornerRadius: T.cornerRadius)
                        .strokeBorder(self.nativeAccent, lineWidth: 1)
                        .allowsHitTesting(false)
                }
            }
            .accessibilityLabel(title)
    }

    private var connectionPreview: String {
        let address = self.tr(
            "ui.machine.preview",
            self.useHTTPS ? "https" : "http",
            self.host.trimmedNonEmpty ?? "controller.example.com",
            self.port.trimmedNonEmpty ?? "9090")
        guard let name = self.appViewModel.normalizedExternalUIName(self.externalUIName) else { return address }
        return "\(address)/ui/\(name)/"
    }

    private func save() {
        guard let name = self.name.trimmedNonEmpty, let host = self.host.trimmedNonEmpty,
              let port = self.validPort
        else {
            return
        }
        let machine = RemoteMachine(
            id: self.mode.machine?.id ?? UUID(),
            name: name,
            host: host,
            port: port,
            secret: self.secret.trimmingCharacters(in: .whitespaces).nonEmpty,
            useHTTPS: self.useHTTPS,
            externalUIName: self.appViewModel.normalizedExternalUIName(self.externalUIName))

        if self.mode.machine != nil {
            self.store.updateMachine(machine)
        } else {
            self.store.addMachine(machine)
        }
        self.onComplete(machine)
    }
}
