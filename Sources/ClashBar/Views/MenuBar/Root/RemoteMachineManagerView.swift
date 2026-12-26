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

private let machineRowHeight: CGFloat = 48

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
            HStack(spacing: T.space6) {
                Image(systemName: "server.rack")
                    .foregroundStyle(self.nativeAccent)
                    .frame(width: T.rowIconWidth)
                Text(self.headerTitle)
                    .accessibilityAddTraits(.isHeader)
                Spacer()
                if self.editorMode == nil {
                    Button { self.dismiss() } label: {
                        Image(systemName: "xmark.circle.fill")
                            .foregroundStyle(self.nativeSecondaryLabel)
                            .frame(width: T.rowIconWidth, height: T.rowIconWidth)
                    }
                    .buttonStyle(.plain)
                    .help(self.tr("ui.action.close"))
                    .accessibilityLabel(self.tr("ui.action.close"))
                    .keyboardShortcut(.cancelAction)
                }
            }
            .font(.app(size: T.FontSize.title3, weight: .semibold))
            .frame(height: T.controlRowHeight)
            .menuRowPadding(vertical: T.space4)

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
        .background(self.panelTint)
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

        return VStack(spacing: T.space6) {
            if showLocal {
                MachineRow(
                    target: .local,
                    address: self.localControllerDisplay,
                    active: self.store.activeTarget.isLocal,
                    onSelect: { self.select(.local) })
            }

            if self.store.machines.isEmpty {
                VStack(spacing: T.space6) {
                    Image(systemName: "network")
                        .font(.system(size: 26, weight: .light))
                        .foregroundStyle(self.nativeAccent)
                    Text(self.tr("ui.machine.empty"))
                        .font(.app(size: T.FontSize.body, weight: .semibold))
                    Text(self.tr("ui.machine.empty_hint"))
                        .font(.app(size: T.FontSize.callout))
                        .foregroundStyle(self.nativeSecondaryLabel)
                        .multilineTextAlignment(.center)
                }
                .padding(.vertical, T.sectionSpacing * 2)
                .padding(.horizontal, T.sectionSpacing)
            } else {
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(self.store.machines) { machine in
                            MachineRow(
                                target: .remote(machine),
                                address: machine.displayAddress,
                                active: self.store.activeTargetID == machine.id,
                                status: self.store.statusFor(machine.id),
                                onSelect: { self.select(.remote(machine)) },
                                onEdit: { self.editorMode = .edit(machine) },
                                onDelete: { self.remove(machine) })
                        }
                    }
                }
                .frame(height: CGFloat(visibleRows) * machineRowHeight)
            }

            HStack(spacing: T.space6) {
                Image(systemName: "network")
                    .frame(width: T.rowIconWidth)
                    .foregroundStyle(self.nativeSecondaryLabel)
                Text(self.tr("ui.machine.count", self.store.machines.count))
                    .foregroundStyle(self.nativeSecondaryLabel)
                Spacer()
                Button {
                    self.editorMode = .add
                } label: {
                    Label(self.tr("ui.machine.add"), systemImage: "plus")
                }
                .appBorderedButtonStyle(prominent: true)
            }
            .font(.app(size: T.FontSize.callout))
            .menuRowPadding(vertical: T.space8)
            .overlay(alignment: .top) { self.hairline.padding(.horizontal, T.space4) }
        }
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

private struct MachineRow: TranslatingView {
    @EnvironmentObject var appViewModel: AppViewModel
    let target: MachineTarget
    let address: String
    let active: Bool
    var status: MachineConnectionStatus?
    let onSelect: () -> Void
    var onEdit: (() -> Void)?
    var onDelete: (() -> Void)?

    @State private var isHovered = false
    @State private var isHoveringEdit = false
    @State private var isHoveringDelete = false

    private var name: String {
        if case let .remote(machine) = self.target { return machine.name }
        return self.tr("ui.machine.local")
    }

    var body: some View {
        let enabled = !self.active && (self.target.isLocal || self.status?.isConnected == true)
        HStack(spacing: T.space6) {
            if enabled {
                Button(action: self.onSelect) { self.machineLabel }
                    .buttonStyle(.plain)
            } else {
                self.machineLabel
                    .accessibilityElement(children: .combine)
                    .accessibilityAddTraits(self.active ? .isSelected : [])
            }

            if let onEdit, let onDelete {
                self.rowAction(
                    "pencil",
                    title: self.tr("ui.machine.edit"),
                    hovered: self.isHoveringEdit,
                    action: onEdit)
                    .onHover { self.isHoveringEdit = $0 }
                self.rowAction(
                    "trash",
                    title: self.tr("ui.action.delete"),
                    hovered: self.isHoveringDelete,
                    destructive: true,
                    action: onDelete)
                    .onHover { self.isHoveringDelete = $0 }
            }
        }
        .padding(.horizontal, T.space4)
        .background(
            self.nativeRowFill(active: self.active, hovered: self.isHovered && enabled),
            in: .rect(cornerRadius: T.cornerRadius))
        .onHover { self.isHovered = $0 }
    }

    private var machineLabel: some View {
        HStack(spacing: T.space6) {
            Image(systemName: self.target.isLocal ? "desktopcomputer" : "server.rack")
                .font(.app(size: T.FontSize.body, weight: .medium))
                .frame(width: T.rowIconWidth)
                .foregroundStyle(self.active ? self.nativeAccent : self.nativeSecondaryLabel)
            VStack(alignment: .leading, spacing: T.space2) {
                HStack(spacing: T.space4) {
                    Text(self.name)
                        .font(.app(size: T.FontSize.body, weight: .semibold))
                    if self.active {
                        Image(systemName: "checkmark.circle.fill")
                            .font(.app(size: T.FontSize.caption))
                            .foregroundStyle(self.nativeAccent)
                            .accessibilityLabel(self.tr("ui.machine.current"))
                    }
                }
                Text(self.address)
                    .font(.app(size: T.FontSize.caption))
                    .foregroundStyle(self.nativeSecondaryLabel)
                    .truncationMode(.middle)
            }
            .help("\(self.name)\n\(self.address)")
            .lineLimit(1)
            .frame(maxWidth: .infinity, alignment: .leading)
            if let status = self.status {
                self.machineStatusLabel(status)
                    .padding(.trailing, T.space6)
            }
        }
        .frame(height: machineRowHeight)
        .contentShape(Rectangle())
    }

    private func rowAction(
        _ symbol: String,
        title: String,
        hovered: Bool,
        destructive: Bool = false,
        action: @escaping () -> Void) -> some View
    {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.app(size: T.FontSize.callout, weight: .medium))
                .frame(width: T.rowIconWidth, height: T.controlRowHeight)
                .background(
                    self.nativeActionBackground(hovered: hovered, destructive: destructive),
                    in: .rect(cornerRadius: T.cornerRadius))
        }
        .buttonStyle(.borderless)
        .foregroundStyle(self.nativeActionForeground(hovered: hovered, destructive: destructive))
        .help(title)
        .accessibilityLabel("\(title) \(self.name)")
    }
}

private struct RemoteMachineEditorView: TranslatingView {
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
    @FocusState private var isNameFocused: Bool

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
        return VStack(spacing: T.space8) {
            self.field(self.tr("ui.machine.field.name"), symbol: "tag") {
                TextField(self.tr("ui.machine.field.name_hint"), text: self.$name)
                    .focused(self.$isNameFocused)
            }
            self.field(self.tr("ui.machine.field.host"), symbol: "network") {
                TextField("controller.example.com", text: self.$host)
            }
            self.field(self.tr("ui.machine.field.port"), symbol: "point.3.connected.trianglepath.dotted") {
                TextField("9090", text: self.$port)
            }
            self.field(self.tr("ui.machine.field.secret"), symbol: "key") {
                SecureField(self.tr("ui.machine.field.optional"), text: self.$secret)
            }
            self.field(self.tr("ui.machine.field.web_ui"), symbol: "safari") {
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

            HStack(spacing: T.space6) {
                Image(systemName: hint != nil ? "exclamationmark.triangle.fill" : "link")
                    .frame(width: T.rowIconWidth)
                Text(preview)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            .font(.app(size: T.FontSize.callout))
            .foregroundStyle(hint != nil ? self.nativeWarning : self.nativeSecondaryLabel)
            .frame(maxWidth: .infinity, alignment: .leading)
            .frame(height: T.controlRowHeight)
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
            .padding(.vertical, T.space8)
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
                self.isNameFocused = true
            }
        }
    }

    private func field(_ title: String, symbol: String, @ViewBuilder content: () -> some View) -> some View {
        HStack(spacing: T.space8) {
            self.controlRowLabel(symbol: symbol, title: title)
                .frame(width: 116, alignment: .leading)
            content()
                .textFieldStyle(.roundedBorder)
                .font(.app(size: T.FontSize.body))
                .accessibilityLabel(title)
        }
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
