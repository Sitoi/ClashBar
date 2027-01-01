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
            HStack(spacing: T.space4) {
                filters()
                Spacer(minLength: 0)
                self.fractionSummaryBadge(current: counts.current, total: counts.total)
                    .frame(width: T.listCountWidth, alignment: .trailing)
            }
            .frame(height: T.listActionSize)
        }
        .padding(.horizontal, T.space4)
        .padding(.top, T.space2)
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
            if let symbol {
                Label(title, systemImage: symbol)
            } else {
                Text(title)
            }
        }
        .modifier(FilterMenuStyle(title: title, isActive: isActive, help: help))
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

private struct FilterMenuStyle: ViewModifier {
    let title: String
    let isActive: Bool
    let help: String

    func body(content: Content) -> some View {
        content
            .menuStyle(.borderlessButton)
            .controlSize(.small)
            .menuIndicator(.visible)
            .frame(width: T.listFilterWidth, height: T.listActionSize, alignment: .leading)
            .background(
                self.isActive ? T.accent.opacity(T.Opacity.selection) : .clear,
                in: .rect(cornerRadius: T.cornerRadius))
            .accessibilityLabel(self.help)
            .accessibilityValue(self.title)
            .help(self.title == self.help ? self.title : "\(self.help) · \(self.title)")
    }
}

private struct MenuSearchField: NSViewRepresentable {
    let placeholder: String
    @Binding var text: String

    func makeCoordinator() -> Coordinator {
        Coordinator(text: self.$text)
    }

    func makeNSView(context: Context) -> NSSearchField {
        let field = NSSearchField()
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
