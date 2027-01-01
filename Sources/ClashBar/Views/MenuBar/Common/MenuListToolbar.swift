import SwiftUI

// swiftlint:disable:next type_name
private typealias T = MenuBarLayoutTokens

struct CompactSelectionMenuConfiguration<Option: Hashable & Identifiable> {
    let selection: Option
    let options: [Option]
    let isActive: Bool
    let symbol: String
    let helpText: String
    let optionTitle: (Option) -> String
    let onSelect: (Option) -> Void
}

extension View {
    @ViewBuilder
    func tabResults(
        isEmpty: Bool,
        message: String,
        symbol: String,
        @ViewBuilder content: () -> some View) -> some View
    {
        if isEmpty {
            VStack(spacing: T.space8) {
                Image(systemName: symbol)
                    .font(.system(size: 24, weight: .light))
                    .accessibilityHidden(true)
                Text(message)
                    .font(.app(size: T.FontSize.body))
                    .multilineTextAlignment(.center)
            }
            .foregroundStyle(self.nativeSecondaryLabel)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            ScrollView { content() }
                .scrollIndicators(.hidden)
        }
    }

    func listToolbar(
        placeholder: String,
        search: Binding<String>,
        counts: (current: Int, total: Int),
        @ViewBuilder filters: () -> some View,
        @ViewBuilder actions: () -> some View) -> some View
    {
        VStack(spacing: T.space4) {
            HStack(spacing: T.space8) {
                MenuSearchField(placeholder: placeholder, text: search)
                    .frame(height: T.controlRowHeight)
                HStack(spacing: T.space4) { actions() }
                    .frame(width: T.listActionWidth, alignment: .trailing)
            }
            HStack(spacing: T.space8) {
                filters()
                self.fractionSummaryBadge(current: counts.current, total: counts.total)
                    .frame(maxWidth: .infinity, alignment: .trailing)
            }
            .frame(height: T.listActionSize)
        }
        .padding(.horizontal, T.space4)
        .padding(.vertical, T.space2)
    }

    func filterMenu(
        title: String,
        symbol: String?,
        isActive: Bool,
        help: String,
        @ViewBuilder content: () -> some View) -> some View
    {
        Menu {
            content()
        } label: {
            HStack(spacing: T.space4) {
                if let symbol {
                    Image(systemName: symbol)
                        .font(.app(size: T.FontSize.callout, weight: .medium))
                        .frame(width: T.rowIconWidth)
                        .padding(.trailing, T.space4)
                        .accessibilityHidden(true)
                }
                Text(title)
                    .font(.app(size: T.FontSize.caption, weight: .medium))
                    .foregroundStyle(T.primaryLabel)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .minimumScaleFactor(T.minimumScale)
                    .frame(maxWidth: .infinity, alignment: .leading)
                Image(systemName: "chevron.down")
                    .font(.system(size: 9, weight: .semibold))
                    .frame(width: T.space12)
                    .accessibilityHidden(true)
            }
            .foregroundStyle(isActive ? T.accent : T.secondaryLabel)
            .frame(width: symbol == nil ? T.listAccessoryWidth : T.listFilterWidth, height: T.listActionSize)
            .contentShape(Rectangle())
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .accessibilityLabel(help)
        .accessibilityValue(title)
        .help(title == help ? title : "\(help) · \(title)")
    }

    func filterMenuItem(_ title: String, selected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            if selected {
                Label(title, systemImage: "checkmark")
            } else {
                Text(title)
            }
        }
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    func fractionSummaryBadge(current: Int, total: Int) -> some View {
        let value = Text(verbatim: String(current)).fontWeight(.semibold)
            .foregroundColor(current == total ? self.nativePrimaryLabel : T.accent)
        return ViewThatFits(in: .horizontal) {
            Text("\(value) / \(String(total))")
            value
        }
        .foregroundStyle(self.nativeSecondaryLabel)
        .font(.app(size: T.FontSize.caption).monospacedDigit())
        .lineLimit(1)
        .minimumScaleFactor(T.minimumScale)
        .accessibilityLabel("\(current) / \(total)")
        .help("\(current) / \(total)")
    }

    func compactSelectionMenu(
        _ configuration: CompactSelectionMenuConfiguration<some Hashable & Identifiable>) -> some View
    {
        self.filterMenu(
            title: configuration.optionTitle(configuration.selection),
            symbol: configuration.symbol,
            isActive: configuration.isActive,
            help: configuration.helpText)
        {
            ForEach(configuration.options) { option in
                self.filterMenuItem(configuration.optionTitle(option), selected: configuration.selection == option) {
                    configuration.onSelect(option)
                }
            }
        }
    }
}

private struct MenuSearchField: NSViewRepresentable {
    let placeholder: String
    @Binding var text: String

    func makeCoordinator() -> Coordinator {
        Coordinator(text: self.$text)
    }

    private final class AlignedSearchField: NSSearchField {
        override var searchTextBounds: NSRect {
            var rect = super.searchTextBounds
            let cancel = self.cancelButtonBounds
            if !cancel.isEmpty {
                rect.size.width = max(0, min(rect.width, cancel.minX - T.space6 - rect.minX))
            }
            let offset = max(0, T.rowTextOffset - rect.minX)
            return rect.divided(atDistance: offset, from: .minXEdge).remainder
        }
    }

    func makeNSView(context: Context) -> NSSearchField {
        let field = AlignedSearchField()
        field.isBezeled = false
        field.drawsBackground = false
        field.font = .systemFont(ofSize: T.FontSize.callout)
        field.sendsSearchStringImmediately = true
        field.target = context.coordinator
        field.action = #selector(Coordinator.search(_:))
        field.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        return field
    }

    func updateNSView(_ field: NSSearchField, context: Context) {
        context.coordinator.text = self.$text
        field.placeholderString = self.placeholder
        field.setAccessibilityLabel(self.placeholder)
        field.isEnabled = context.environment.isEnabled
        if field.stringValue != self.text { field.stringValue = self.text }
    }

    @MainActor
    final class Coordinator: NSObject {
        var text: Binding<String>

        init(text: Binding<String>) {
            self.text = text
        }

        @objc func search(_ sender: NSSearchField) {
            self.text.wrappedValue = sender.stringValue
        }
    }
}
