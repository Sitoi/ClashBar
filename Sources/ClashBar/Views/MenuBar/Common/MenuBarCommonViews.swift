import SwiftUI

// swiftlint:disable:next type_name
private typealias T = MenuBarLayoutTokens

struct SeparatedForEach<Element: Identifiable, RowContent: View>: View {
    let data: [Element]
    @ViewBuilder let content: (Element) -> RowContent

    var body: some View {
        ForEach(self.data) { item in
            VStack(spacing: 0) {
                self.content(item)
                if item.id != self.data.last?.id {
                    self.rowSeparator
                }
            }
        }
    }
}

extension TranslatingView {
    func sectionDisclosure(isCollapsed: Binding<Bool>, reduceMotion: Bool) -> some View {
        let label = self.tr(isCollapsed.wrappedValue ? "ui.action.expand" : "ui.action.collapse")
        return Button {
            withAnimation(reduceMotion ? nil : .easeInOut(duration: T.AnimationDuration.quick)) {
                isCollapsed.wrappedValue.toggle()
            }
        } label: {
            Image(systemName: isCollapsed.wrappedValue ? "chevron.right" : "chevron.down")
                .font(.app(size: T.FontSize.caption, weight: .semibold))
                .foregroundStyle(self.nativeSecondaryLabel)
                .frame(width: T.listActionSize, height: T.listActionSize)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
        .help(label)
    }

    func machineStatusLabel(_ status: MachineConnectionStatus) -> some View {
        let title: String
        let detail: String
        switch status {
        case .unknown:
            title = self.tr("ui.machine.status.unknown")
            detail = title
        case .checking:
            title = self.tr("ui.machine.status.checking")
            detail = title
        case let .connected(version):
            title = self.tr("ui.machine.status.connected")
            detail = version
        case let .failed(reason):
            title = self.tr("ui.machine.status.failed")
            detail = reason
        }

        // Keep the status column stable while a probe changes state.
        return Text(self.tr("ui.machine.status.failed"))
            .padding(.leading, T.space6 + T.space4)
            .hidden()
            .overlay(alignment: .trailing) {
                VStack(alignment: .trailing, spacing: T.space2) {
                    HStack(spacing: T.space4) {
                        Circle().fill(self.machineStatusTint(status)).frame(width: T.space6, height: T.space6)
                        Text(title).foregroundStyle(self.nativePrimaryLabel)
                    }
                    if case let .connected(version) = status, !version.isEmpty {
                        Text(version.first?.isNumber == true ? "v\(version)" : version)
                            .fontWeight(.regular)
                            .foregroundStyle(self.nativeSecondaryLabel)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                }
                .fixedSize(horizontal: false, vertical: true)
            }
            .font(.app(size: T.FontSize.caption, weight: .medium))
            .fixedSize()
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(title)
            .accessibilityValue(detail == title ? "" : detail)
            .help(detail)
    }

    var coreLogLevelMenu: some View {
        let selection = Binding(
            get: { self.appViewModel.stringValue(for: .logLevel).lowercased() },
            set: { level in
                Task { await self.appViewModel.applyEditableCoreSetting(.logLevel, to: level) }
            })

        return Picker(self.tr("ui.settings.log_level"), selection: selection) {
            ForEach(ConfigLogLevel.allCases) { level in
                Text(level.rawValue).tag(level.rawValue)
            }
        }
        .labelsHidden()
        .pickerStyle(.menu)
        .controlSize(.small)
        .help(self.tr("ui.settings.log_level"))
    }

    var statusColor: Color {
        switch appViewModel.runtimeVisualStatus {
        case .runningHealthy: self.nativePositive
        case .runningDegraded: self.nativeWarning
        case .starting: self.nativeInfo
        case .failed: self.nativeCritical
        case .stopped: self.nativeSecondaryLabel
        }
    }
}

extension View {
    @ViewBuilder
    func fillControlWidth() -> some View {
        if #available(macOS 26, *) {
            self.buttonSizing(.flexible)
        } else {
            self
        }
    }

    var nativeAccent: Color {
        T.accent
    }

    var nativeInfo: Color {
        T.downloadColor
    }

    var nativePositive: Color {
        T.positiveColor
    }

    var nativeWarning: Color {
        T.warningColor
    }

    var nativeCritical: Color {
        T.criticalColor
    }

    var nativeTeal: Color {
        T.uploadColor
    }

    var nativePrimaryLabel: Color {
        T.primaryLabel
    }

    var nativeBadgeFill: Color {
        Color(nsColor: .quaternaryLabelColor)
    }

    var nativeSelectedMenuText: Color {
        Color(nsColor: .selectedMenuItemTextColor)
    }

    var nativeShadow: Color {
        Color(nsColor: .shadowColor)
    }

    var nativeSecondaryLabel: Color {
        T.secondaryLabel
    }

    var nativeTertiaryLabel: Color {
        Color(nsColor: .tertiaryLabelColor)
    }

    var nativeSeparator: Color {
        Color(nsColor: .separatorColor)
    }

    var nativeControlBorder: Color {
        Color(nsColor: .separatorColor)
    }

    var nativeHoverFill: Color {
        Color(nsColor: .selectedContentBackgroundColor)
    }

    func nativeHoverRowBackground(
        _ hovered: Bool,
        cornerRadius: CGFloat = T.cornerRadius) -> some View
    {
        RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
            .fill(self.nativeRowFill(active: false, hovered: hovered))
    }

    func nativeBadgeCapsule() -> some View {
        Capsule(style: .continuous).fill(self.nativeBadgeFill)
    }

    func nativeRowFill(active: Bool, hovered: Bool) -> Color {
        if active {
            return self.nativeAccent.opacity(T.Opacity.selection)
        }
        if hovered {
            return self.nativeBadgeFill
        }
        return .clear
    }

    func menuTextAction(_ title: String, symbol: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: T.space6) {
                Image(systemName: symbol).frame(width: T.rowIconWidth)
                Text(title)
            }
            .font(.app(size: T.FontSize.callout, weight: .medium))
            .foregroundStyle(self.nativeAccent)
            .frame(height: T.controlRowHeight)
            .contentShape(Rectangle())
        }
        .buttonStyle(.borderless)
        .fixedSize()
    }

    func controlRowLabel(symbol: String, title: String) -> some View {
        HStack(spacing: T.space6) {
            Image(systemName: symbol)
                .font(.app(size: T.FontSize.callout, weight: .medium))
                .foregroundStyle(self.nativeSecondaryLabel)
                .frame(width: T.rowIconWidth, alignment: .center)
            Text(title)
                .font(.app(size: T.FontSize.body))
                .foregroundStyle(self.nativePrimaryLabel)
                .lineLimit(1)
                .truncationMode(.tail)
        }
    }

    func controlRow(_ title: String, symbol: String, @ViewBuilder trailing: () -> some View) -> some View {
        trailing().modifier(ControlRow(title: title, symbol: symbol))
    }

    func menuSectionHeader(
        _ title: String,
        symbol: String,
        count: String? = nil,
        @ViewBuilder trailing: () -> some View = { EmptyView() }) -> some View
    {
        self.menuSectionHeader(
            title,
            count: count,
            leading: {
                Image(systemName: symbol)
                    .font(.app(size: T.FontSize.body, weight: .semibold))
                    .foregroundStyle(T.categoryColor)
            },
            trailing: trailing)
    }

    func menuSectionHeader(
        _ title: String,
        count: String?,
        @ViewBuilder leading: () -> some View,
        @ViewBuilder trailing: () -> some View) -> some View
    {
        HStack(spacing: T.space6) {
            leading().frame(width: T.rowIconWidth, height: T.rowIconWidth)

            Text(title)
                .font(.system(size: T.FontSize.body, weight: .semibold))
                .foregroundStyle(self.nativePrimaryLabel)
                .lineLimit(1)
                .accessibilityAddTraits(.isHeader)

            if let count {
                Text(count)
                    .font(.app(size: T.FontSize.callout, weight: .medium))
                    .monospacedDigit()
                    .foregroundStyle(self.nativeSecondaryLabel)
                    .fixedSize()
            }

            Spacer(minLength: 0)
            trailing()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .frame(height: T.sectionHeaderHeight)
        .padding(.horizontal, T.space4)
    }

    var rowSeparator: some View {
        self.hairline
            .opacity(0.45)
            .padding(.leading, T.rowTextOffset)
            .padding(.horizontal, T.space4)
    }

    var hairline: some View {
        Rectangle().fill(self.nativeSeparator).frame(height: T.stroke)
    }

    func emptyCard(_ text: String) -> some View {
        Text(text)
            .font(.app(size: T.FontSize.body, weight: .regular))
            .foregroundStyle(self.nativeSecondaryLabel)
            .frame(maxWidth: .infinity, alignment: .leading)
            .menuRowPadding()
    }

    func compactAsyncIconButton(
        symbol: String,
        label: String,
        tint: Color,
        baseTint: Color? = nil,
        role: ButtonRole? = nil,
        isLoading: Bool = false,
        size: CGFloat = T.rowIconWidth,
        fontSize: CGFloat = T.FontSize.body,
        hierarchicalSymbol: Bool = false,
        selected: Bool = false,
        action: @escaping () async -> Void) -> CompactAsyncIconButton
    {
        CompactAsyncIconButton(
            label: label,
            selected: selected,
            symbol: symbol,
            tint: tint,
            baseTint: baseTint ?? self.nativeSecondaryLabel,
            role: role,
            isLoading: isLoading,
            size: size,
            fontSize: fontSize,
            hierarchicalSymbol: hierarchicalSymbol,
            action: action)
    }

    func compactTopIcon(
        _ symbol: String,
        label: String,
        role: ButtonRole? = nil,
        warning: Bool = false,
        size: CGFloat = T.listActionSize,
        toneOverride: Color? = nil,
        selected: Bool = false,
        isLoading: Bool = false,
        action: @escaping () async -> Void) -> CompactAsyncIconButton
    {
        let tone: Color = if let toneOverride {
            toneOverride
        } else if warning {
            self.nativeCritical
        } else {
            self.nativeSecondaryLabel
        }

        return self.compactAsyncIconButton(
            symbol: symbol,
            label: label,
            tint: tone.opacity(T.Opacity.solid),
            baseTint: selected ? self.nativeAccent : nil,
            role: role,
            isLoading: isLoading,
            size: size,
            selected: selected,
            action: action)
    }

    func compareLatency(lhs: Int?, rhs: Int?, ascending: Bool) -> ComparisonResult {
        let leftAvailable = self.isProxyNodeAvailable(lhs)
        let rightAvailable = self.isProxyNodeAvailable(rhs)
        if leftAvailable != rightAvailable {
            return leftAvailable ? .orderedAscending : .orderedDescending
        }
        guard leftAvailable, rightAvailable, let lhs, let rhs, lhs != rhs else {
            return .orderedSame
        }
        return (ascending ? lhs < rhs : lhs > rhs) ? .orderedAscending : .orderedDescending
    }

    func isProxyNodeAvailable(_ latency: Int?) -> Bool {
        guard let latency else { return false }
        return latency > 0
    }

    func latencyColor(_ value: Int?) -> Color {
        guard let value else { return self.nativeTertiaryLabel }
        if value == 0 { return T.criticalColor }
        return value <= 400 ? T.positiveColor : T.warningColor
    }

    func nextHovered<V: Equatable>(current: V?, target: V, isHovering: Bool) -> V? {
        isHovering ? target : (current == target ? nil : current)
    }

    func machineStatusTint(_ status: MachineConnectionStatus) -> Color {
        switch status {
        case .unknown: self.nativeSecondaryLabel
        case .checking: self.nativeInfo
        case .connected: self.nativePositive
        case .failed: self.nativeCritical
        }
    }
}

private struct ControlRow: ViewModifier {
    let title: String
    let symbol: String

    func body(content: Content) -> some View {
        HStack(spacing: T.space6) {
            content.controlRowLabel(symbol: self.symbol, title: self.title)
                .minimumScaleFactor(T.minimumScale)
                .layoutPriority(1)
            Spacer(minLength: 0)
            content
        }
        .padding(.horizontal, T.space4)
        .frame(height: T.controlRowHeight)
    }
}

struct CompactAsyncIconButton: View {
    let label: String
    let selected: Bool
    let symbol: String
    let tint: Color
    let baseTint: Color
    let role: ButtonRole?
    let isLoading: Bool
    let size: CGFloat
    let fontSize: CGFloat
    let hierarchicalSymbol: Bool
    let action: () async -> Void

    @State private var hovered = false

    var body: some View {
        Button(role: self.role) {
            Task { await self.action() }
        } label: {
            ZStack {
                Image(systemName: self.symbol)
                    .font(.app(size: self.fontSize, weight: .semibold))
                    .foregroundStyle(self.hovered ? self.tint : self.baseTint)
                    .symbolRenderingMode(self.hierarchicalSymbol ? .hierarchical : .monochrome)
                    .opacity(self.isLoading ? 0 : 1)

                if self.isLoading {
                    ProgressView().controlSize(.mini)
                }
            }
            .frame(width: self.size, height: self.size)
            .contentShape(Rectangle())
        }
        .buttonStyle(.borderless)
        .background(
            self.hovered && !self.isLoading ? self.tint.opacity(T.Opacity.selection) : .clear,
            in: .rect(cornerRadius: T.cornerRadius))
        .disabled(self.isLoading)
        .onHover { self.hovered = $0 }
        .accessibilityLabel(self.label)
        .help(self.label)
        .background(
            self.selected ? self.nativeAccent.opacity(T.Opacity.selection) : .clear,
            in: .rect(cornerRadius: T.cornerRadius))
        .accessibilityAddTraits(self.selected ? .isSelected : [])
    }
}
