import AppKit
import SwiftUI

// swiftlint:disable:next type_name
private typealias T = MenuBarLayoutTokens

struct AttachedPopoverMenu<Label: View, Content: View>: View {
    let width: CGFloat?
    let maxHeight: CGFloat?
    let expandAnchor: Bool
    let onWillPresent: (() -> Void)?
    let label: (_ isHovered: Bool) -> Label
    let content: (_ dismiss: @escaping () -> Void) -> Content

    @State private var isAnchorHovered = false
    @State private var isPopoverRequested = false
    @State private var suppressAutoOpen = false
    @State private var shouldBuildPopoverContent = false
    @State private var popoverOpenTask: Task<Void, Never>?

    init(
        width: CGFloat? = nil,
        maxHeight: CGFloat? = nil,
        expandAnchor: Bool = true,
        onWillPresent: (() -> Void)? = nil,
        @ViewBuilder label: @escaping (_ isHovered: Bool) -> Label,
        @ViewBuilder content: @escaping (_ dismiss: @escaping () -> Void) -> Content)
    {
        self.width = width
        self.maxHeight = maxHeight
        self.expandAnchor = expandAnchor
        self.onWillPresent = onWillPresent
        self.label = label
        self.content = content
    }

    var body: some View {
        Button(action: self.activateAnchor) {
            self.anchorLabel
        }
        .buttonStyle(.plain)
        .onHover { hovering in
            self.isAnchorHovered = hovering

            if hovering, !self.suppressAutoOpen {
                if self.shouldBuildPopoverContent {
                    self.isPopoverRequested = true
                } else {
                    self.popoverOpenTask?.cancel()
                    self.popoverOpenTask = Task { @MainActor in
                        try? await Task.sleep(nanoseconds: 150_000_000)
                        if !Task.isCancelled, self.isAnchorHovered, !self.suppressAutoOpen {
                            self.requestOpen()
                        }
                    }
                }
            } else {
                self.popoverOpenTask?.cancel()
                self.popoverOpenTask = nil
                self.isPopoverRequested = false
            }
            if !hovering {
                self.suppressAutoOpen = false
            }
        }
        .onDisappear {
            self.popoverOpenTask?.cancel()
            self.popoverOpenTask = nil
        }
        .background(
            SideAttachedPopoverHost(
                anchorHovered: self.$isAnchorHovered,
                popoverRequested: self.$isPopoverRequested,
                suppressAutoOpen: self.$suppressAutoOpen,
                width: self.width,
                maxHeight: self.maxHeight,
                onVisibilityChanged: { visible in
                    self.shouldBuildPopoverContent = visible
                },
                content: self.popoverContent))
    }

    var anchorLabel: some View {
        Group {
            if self.expandAnchor {
                self.label(self.isAnchorHovered)
                    .frame(maxWidth: .infinity, alignment: .leading)
            } else {
                self.label(self.isAnchorHovered)
            }
        }
        .contentShape(Rectangle())
    }

    @ViewBuilder
    var popoverContent: some View {
        if self.shouldBuildPopoverContent {
            AttachedMenuSurface(width: self.width, maxHeight: self.maxHeight) {
                self.content { self.dismissPopover() }
            }
        }
    }

    private func requestOpen() {
        self.popoverOpenTask?.cancel()
        self.popoverOpenTask = nil
        self.onWillPresent?()
        self.shouldBuildPopoverContent = true
        self.isPopoverRequested = true
    }

    private func activateAnchor() {
        self.popoverOpenTask?.cancel()
        self.popoverOpenTask = nil
        self.requestOpen()
        self.suppressAutoOpen = false
        self.isAnchorHovered = true
    }

    private func dismissPopover() {
        self.popoverOpenTask?.cancel()
        self.popoverOpenTask = nil
        self.shouldBuildPopoverContent = false
        self.isPopoverRequested = false
        self.suppressAutoOpen = true
        self.isAnchorHovered = false
    }
}

struct AttachedMenuSurface<Content: View>: View {
    var width: CGFloat?
    var maxHeight: CGFloat?
    @ViewBuilder let content: Content

    var body: some View {
        ScrollView(.vertical) {
            VStack(alignment: .leading, spacing: 0) {
                self.content
            }
        }
        .scrollIndicators(.hidden)
        .padding(.horizontal, T.panelInset)
        .padding(.vertical, T.space6)
        .frame(
            minWidth: self.width ?? 168,
            idealWidth: self.width,
            maxWidth: self.width ?? 560,
            maxHeight: self.maxHeight ?? 480)
        .background {
            AppMaterialSurface(
                cornerRadius: T.panelCornerRadius,
                fallbackStyle: .material(.regularMaterial),
                stroke: self.nativeSeparator.opacity(0.46),
                lineWidth: T.stroke)
                .overlay {
                    self.panelTint.clipShape(RoundedRectangle(cornerRadius: T.panelCornerRadius, style: .continuous))
                }
        }
    }
}

struct AttachedPopoverMenuItem<Status: View, Control: View>: View {
    let title: String
    let subtitle: String?
    let leadingSymbol: String?
    let selected: Bool
    let status: Status
    let control: Control
    let action: () -> Void
    @State private var isHovered = false
    @Environment(\.isEnabled) private var isEnabled

    init(
        title: String,
        subtitle: String? = nil,
        leadingSymbol: String? = nil,
        selected: Bool = false,
        @ViewBuilder status: () -> Status = { EmptyView() },
        @ViewBuilder control: () -> Control = { EmptyView() },
        action: @escaping () -> Void)
    {
        self.title = title
        self.subtitle = subtitle
        self.leadingSymbol = leadingSymbol
        self.selected = selected
        self.status = status()
        self.control = control()
        self.action = action
    }

    var body: some View {
        HStack(spacing: T.space4) {
            if self.isEnabled {
                Button(action: self.action) { self.rowLabel }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(self.selected ? .isSelected : [])
            } else {
                self.rowLabel.accessibilityElement(children: .combine)
            }
            self.control.fixedSize()
        }
        .padding(.horizontal, T.space4)
        .background(
            self.nativeRowFill(active: self.selected, hovered: self.isHovered && self.isEnabled),
            in: .rect(cornerRadius: T.cornerRadius))
        .onHover { self.isHovered = $0 }
    }

    private var rowLabel: some View {
        HStack(spacing: T.space6) {
            Image(systemName: self.selected ? "checkmark.circle.fill" : self.leadingSymbol ?? "checkmark")
                .font(.app(size: self.selected ? T.FontSize.body : T.FontSize.callout, weight: .medium))
                .symbolRenderingMode(.monochrome)
                .foregroundStyle(self.selected ? self.nativeAccent : self.nativeSecondaryLabel)
                .opacity(self.selected || self.leadingSymbol != nil ? 1 : 0)
                .frame(width: T.rowIconWidth)
                .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: T.space2) {
                Text(self.title)
                    .font(.app(size: T.FontSize.body, weight: self.selected ? .semibold : .regular))
                    .foregroundStyle(self.isEnabled ? self.nativePrimaryLabel : self.nativeSecondaryLabel)
                    .minimumScaleFactor(T.FontSize.callout / T.FontSize.body)
                if let subtitle {
                    Text(subtitle)
                        .font(.app(size: T.FontSize.caption))
                        .foregroundStyle(self.nativeSecondaryLabel)
                }
            }
            .lineLimit(1)
            .truncationMode(.middle)
            .frame(maxWidth: .infinity, alignment: .leading)
            .help([self.title, self.subtitle].compactMap(\.self).joined(separator: "\n"))

            self.status.layoutPriority(1)
        }
        .padding(.vertical, self.subtitle == nil ? 0 : T.space4)
        .frame(minHeight: T.proxyGroupRowHeight)
        .contentShape(Rectangle())
    }
}

extension View {
    func attachedMenuHeading(_ title: String, symbol: String, count: Int) -> some View {
        self.menuSectionHeader(title, symbol: symbol, tint: self.nativeAccent) {
            self.attachedMenuCount(count)
        }
    }

    func attachedMenuCount(_ count: Int) -> some View {
        Text("\(count)")
            .font(.app(size: T.FontSize.callout, weight: .medium))
            .foregroundStyle(self.nativeSecondaryLabel)
            .fixedSize()
    }
}

struct AttachedPopoverMenuDivider: View {
    var body: some View {
        self.rowSeparator
            .padding(.vertical, T.space4)
    }
}

@MainActor
private protocol SideAttachedPopoverManaging: AnyObject {
    func deactivateAndClose()
}

@MainActor
private enum SideAttachedPopoverRegistry {
    static var activeCoordinator: (any SideAttachedPopoverManaging)?
}

@MainActor
private struct SideAttachedPopoverHost<Content: View>: NSViewRepresentable {
    @Binding var anchorHovered: Bool
    @Binding var popoverRequested: Bool
    @Binding var suppressAutoOpen: Bool
    let width: CGFloat?
    let maxHeight: CGFloat?
    let onVisibilityChanged: ((Bool) -> Void)?
    let content: Content

    func makeCoordinator() -> Coordinator {
        Coordinator(
            anchorHovered: self.$anchorHovered,
            popoverRequested: self.$popoverRequested,
            suppressAutoOpen: self.$suppressAutoOpen,
            onVisibilityChanged: self.onVisibilityChanged,
            content: self.content)
    }

    func makeNSView(context: Context) -> NSView {
        NSView(frame: .zero)
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        context.coordinator.anchorHovered = self.$anchorHovered
        context.coordinator.popoverRequested = self.$popoverRequested
        context.coordinator.suppressAutoOpen = self.$suppressAutoOpen
        context.coordinator.width = self.width
        context.coordinator.maxHeight = self.maxHeight
        context.coordinator.onVisibilityChanged = self.onVisibilityChanged
        context.coordinator.hostingController.rootView = self.content
        context.coordinator.sync(anchorView: nsView)
    }

    static func dismantleNSView(_ nsView: NSView, coordinator: Coordinator) {
        coordinator.closeNow()
    }

    @MainActor
    final class Coordinator: NSObject, SideAttachedPopoverManaging {
        var anchorHovered: Binding<Bool>
        var popoverRequested: Binding<Bool>
        var suppressAutoOpen: Binding<Bool>
        var width: CGFloat?
        var maxHeight: CGFloat?
        var onVisibilityChanged: ((Bool) -> Void)?

        let panel: SideAttachedMenuPanel
        let hostingController: NSHostingController<Content>

        private weak var anchorView: NSView?
        private weak var hostWindow: NSWindow?
        private var panelTrackingArea: NSTrackingArea?
        private var panelHovering = false
        private var localMouseMonitor: Any?
        private var closeWorkItem: DispatchWorkItem?
        private var attachmentSide: PanelAttachmentSide = .right
        private let bridgeVerticalPadding: CGFloat = 14
        private let edgeOverlap: CGFloat = 1
        private let closeDebounce: TimeInterval = 0.10
        private var reportedVisible = false

        init(
            anchorHovered: Binding<Bool>,
            popoverRequested: Binding<Bool>,
            suppressAutoOpen: Binding<Bool>,
            onVisibilityChanged: ((Bool) -> Void)?,
            content: Content)
        {
            self.anchorHovered = anchorHovered
            self.popoverRequested = popoverRequested
            self.suppressAutoOpen = suppressAutoOpen
            self.onVisibilityChanged = onVisibilityChanged
            self.hostingController = NSHostingController(rootView: content)
            self.panel = SideAttachedMenuPanel(
                contentRect: NSRect(x: 0, y: 0, width: 240, height: 160),
                styleMask: [.borderless, .nonactivatingPanel],
                backing: .buffered,
                defer: true)

            super.init()

            self.panel.isReleasedWhenClosed = false
            self.panel.isOpaque = false
            self.panel.backgroundColor = .clear
            self.panel.hasShadow = true
            self.panel.hidesOnDeactivate = true
            self.panel.level = .statusBar
            self.panel.collectionBehavior = [.transient, .moveToActiveSpace, .ignoresCycle]
            self.panel.contentViewController = self.hostingController
            self.panel.acceptsMouseMovedEvents = true

            self.installTrackingAreaIfNeeded()
        }

        func sync(anchorView: NSView) {
            self.anchorView = anchorView
            self.hostWindow = anchorView.window
            self.installTrackingAreaIfNeeded()

            let shouldShow = self.popoverRequested.wrappedValue && !self.suppressAutoOpen.wrappedValue
            if shouldShow {
                self.cancelPendingClose()
                self.showOrUpdate()
                return
            }

            if self.suppressAutoOpen.wrappedValue {
                self.closeNow()
            } else {
                self.evaluateAndCloseIfNeeded()
            }
        }

        private func showOrUpdate() {
            guard
                let anchorView,
                let hostWindow
            else { return }

            self.panel.appearance = hostWindow.effectiveAppearance
            self.hostingController.view.appearance = hostWindow.effectiveAppearance

            let fitting = self.hostingController.view.fittingSize
            guard let anchorContext = PanelAnchorContext.resolve(for: anchorView),
                  let placement = anchorContext.sideAttachedPlacement(
                      contentSize: fitting,
                      preferredWidth: self.width,
                      maximumHeight: self.maxHeight,
                      screenPadding: T.panelInset,
                      edgeOverlap: self.edgeOverlap)
            else {
                return
            }

            if let attachmentSide = placement.attachmentSide {
                self.attachmentSide = attachmentSide
            }

            self.panel.setFrame(placement.frame, display: true)
            self.ensureExclusiveVisibility()

            if !self.panel.isVisible {
                self.panel.orderFront(nil)
            }
            ScrollIndicatorPolicy.suppressRecursively(in: self.panel.contentView)
            self.reportVisibility(true)
            self.startLocalMouseMonitorIfNeeded()
        }

        private func evaluateAndCloseIfNeeded() {
            guard self.panel.isVisible else {
                self.cancelPendingClose()
                self.stopLocalMouseMonitor()
                return
            }
            if self.panelHovering {
                self.cancelPendingClose()
                return
            }
            let mouse = NSEvent.mouseLocation
            if self.isMouseInActiveArea(mouse) {
                self.cancelPendingClose()
                return
            }
            self.scheduleClose()
        }

        func closeNow() {
            self.cancelPendingClose()
            self.stopLocalMouseMonitor()
            if self.panel.isVisible {
                self.panel.orderOut(nil)
            }
            self.panelHovering = false
            self.reportVisibility(false)
            if SideAttachedPopoverRegistry.activeCoordinator === self {
                SideAttachedPopoverRegistry.activeCoordinator = nil
            }
        }

        private func reportVisibility(_ visible: Bool) {
            guard self.reportedVisible != visible else { return }
            self.reportedVisible = visible
            guard let onVisibilityChanged else { return }
            DispatchQueue.main.async {
                onVisibilityChanged(visible)
            }
        }

        private func ensureExclusiveVisibility() {
            if let active = SideAttachedPopoverRegistry.activeCoordinator, active !== self {
                active.deactivateAndClose()
            }
            SideAttachedPopoverRegistry.activeCoordinator = self
        }

        func deactivateAndClose() {
            self.anchorHovered.wrappedValue = false
            self.popoverRequested.wrappedValue = false
            self.closeNow()
        }

        private func scheduleClose() {
            guard self.closeWorkItem == nil else { return }
            let work = DispatchWorkItem { [weak self] in
                guard let self else { return }
                self.closeWorkItem = nil

                guard self.panel.isVisible else { return }
                if self.panelHovering {
                    return
                }

                let mouse = NSEvent.mouseLocation
                if self.isMouseInActiveArea(mouse) {
                    return
                }

                self.closeNow()
            }
            self.closeWorkItem = work
            DispatchQueue.main.asyncAfter(deadline: .now() + self.closeDebounce, execute: work)
        }

        private func cancelPendingClose() {
            self.closeWorkItem?.cancel()
            self.closeWorkItem = nil
        }

        private func startLocalMouseMonitorIfNeeded() {
            guard self.localMouseMonitor == nil else { return }
            self.localMouseMonitor = NSEvent.addLocalMonitorForEvents(
                matching: [.mouseMoved, .leftMouseDragged, .rightMouseDragged])
            { [weak self] event in
                self?.evaluateAndCloseIfNeeded()
                return event
            }
        }

        private func stopLocalMouseMonitor() {
            guard let localMouseMonitor else { return }
            NSEvent.removeMonitor(localMouseMonitor)
            self.localMouseMonitor = nil
        }

        private func isMouseInActiveArea(_ point: NSPoint) -> Bool {
            guard let rects = activityRects() else { return false }
            return rects.trigger.contains(point) || rects.panel.contains(point) || rects.bridge.contains(point)
        }

        private func activityRects() -> (trigger: NSRect, panel: NSRect, bridge: NSRect)? {
            guard self.panel.isVisible, let anchorView, let hostWindow else { return nil }

            let triggerRectInWindow = anchorView.convert(anchorView.bounds, to: nil)
            let triggerRect = hostWindow.convertToScreen(triggerRectInWindow)
            let panelRect = self.panel.frame

            let bridgeMinY = min(triggerRect.minY - self.bridgeVerticalPadding, panelRect.minY)
            let bridgeMaxY = max(triggerRect.maxY + self.bridgeVerticalPadding, panelRect.maxY)
            let bridgeHeight = max(0, bridgeMaxY - bridgeMinY)

            let bridgeRect: NSRect
            switch self.attachmentSide {
            case .right:
                let bridgeX = triggerRect.maxX
                let bridgeWidth = max(0, panelRect.minX - triggerRect.maxX)
                bridgeRect = NSRect(x: bridgeX, y: bridgeMinY, width: bridgeWidth, height: bridgeHeight)
            case .left:
                let bridgeX = panelRect.maxX
                let bridgeWidth = max(0, triggerRect.minX - panelRect.maxX)
                bridgeRect = NSRect(x: bridgeX, y: bridgeMinY, width: bridgeWidth, height: bridgeHeight)
            }

            return (triggerRect, panelRect, bridgeRect)
        }

        private func installTrackingAreaIfNeeded() {
            let view = self.hostingController.view
            if let panelTrackingArea {
                view.removeTrackingArea(panelTrackingArea)
            }
            let options: NSTrackingArea.Options = [.activeAlways, .mouseEnteredAndExited, .inVisibleRect]
            let tracking = NSTrackingArea(rect: .zero, options: options, owner: self, userInfo: nil)
            view.addTrackingArea(tracking)
            panelTrackingArea = tracking
        }

        @objc(mouseEntered:)
        func mouseEntered(_ event: NSEvent) {
            self.panelHovering = true
            self.cancelPendingClose()
        }

        @objc(mouseExited:)
        func mouseExited(_ event: NSEvent) {
            self.panelHovering = false
            self.evaluateAndCloseIfNeeded()
        }
    }
}

@MainActor
private final class SideAttachedMenuPanel: NSPanel {
    override var canBecomeKey: Bool {
        false
    }

    override var canBecomeMain: Bool {
        false
    }
}
