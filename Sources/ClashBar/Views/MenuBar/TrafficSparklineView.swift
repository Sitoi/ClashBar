import SwiftUI

// swiftlint:disable:next type_name
private typealias T = MenuBarLayoutTokens

struct TrafficSparklineView: View {
    @Environment(\.accessibilityDifferentiateWithoutColor) private var differentiateWithoutColor
    let upValues: [Int64]
    let downValues: [Int64]
    let capacity: Int

    var body: some View {
        let peak = max(1, self.downValues.max() ?? 0, self.upValues.max() ?? 0)
        Canvas { context, size in
            let inset = T.space4
            let baseline = size.height - inset
            let endX = size.width - inset
            let step = endX / CGFloat(max(1, self.capacity - 1))
            var grid = Path()
            for fraction in [0.25, 0.5, 0.75] {
                let y = baseline - (baseline - inset) * fraction
                grid.move(to: CGPoint(x: 0, y: y))
                grid.addLine(to: CGPoint(x: endX, y: y))
            }
            context.stroke(grid, with: .color(T.primaryLabel.opacity(0.07)), lineWidth: T.stroke)
            let uploadDash: [CGFloat] = self.differentiateWithoutColor ? [4, 3] : []
            for (values, color, dash) in [
                (self.downValues, T.downloadColor, []),
                (self.upValues, T.uploadColor, uploadDash),
            ] {
                guard !values.isEmpty else { continue }
                let start = endX - CGFloat(values.count - 1) * step
                var line = Path()
                for (index, value) in values.enumerated() {
                    let point = CGPoint(
                        x: start + CGFloat(index) * step,
                        y: baseline - CGFloat(value) / CGFloat(peak) * (baseline - inset))
                    if let previous = line.currentPoint {
                        let midX = (previous.x + point.x) / 2
                        line.addCurve(
                            to: point,
                            control1: CGPoint(x: midX, y: previous.y),
                            control2: CGPoint(x: midX, y: point.y))
                    } else {
                        line.move(to: point)
                    }
                }
                guard let last = line.currentPoint else { continue }
                var area = line
                area.addLine(to: CGPoint(x: last.x, y: baseline))
                area.addLine(to: CGPoint(x: start, y: baseline))
                area.closeSubpath()
                context.fill(area, with: .linearGradient(
                    Gradient(colors: [color.opacity(0.16), color.opacity(0.01)]),
                    startPoint: .zero,
                    endPoint: CGPoint(x: 0, y: baseline)))
                context.stroke(
                    line,
                    with: .color(color),
                    style: StrokeStyle(lineWidth: 1.5, lineCap: .round, dash: dash))
                let dot = CGRect(x: last.x - 2.5, y: last.y - 2.5, width: 5, height: 5)
                context.fill(
                    Path(ellipseIn: dot.insetBy(dx: -1, dy: -1)),
                    with: .color(Color(nsColor: .windowBackgroundColor)))
                context.fill(Path(ellipseIn: dot), with: .color(color))
            }
        }
    }
}

struct TrafficOverviewView: TranslatingView {
    @EnvironmentObject var appViewModel: AppViewModel
    @EnvironmentObject var trafficStore: TrafficStore
    @EnvironmentObject var connectionsStore: ConnectionsStore

    var body: some View {
        VStack(spacing: T.space4) {
            HStack(spacing: 2 * T.sectionSpacing) {
                self.metric(
                    title: self.tr("ui.traffic.download"),
                    symbol: "arrow.down",
                    color: T.downloadColor,
                    rate: self.trafficStore.traffic.down,
                    total: self.trafficStore.displayDownTotal)
                self.metric(
                    title: self.tr("ui.traffic.upload"),
                    symbol: "arrow.up",
                    color: T.uploadColor,
                    rate: self.trafficStore.traffic.up,
                    total: self.trafficStore.displayUpTotal)
            }
            TrafficSparklineView(
                upValues: self.trafficStore.trafficHistoryUp,
                downValues: self.trafficStore.trafficHistoryDown,
                capacity: self.appViewModel.historyMaxPoints)
                .frame(height: 50)
                .accessibilityHidden(true)
            HStack(spacing: 2 * T.sectionSpacing) {
                self.stat(
                    symbol: "link",
                    title: self.tr("app.stream.label.connections"),
                    value: "\(self.connectionsStore.connectionsCount)")
                self.stat(
                    symbol: "memorychip",
                    title: self.tr("app.stream.label.memory"),
                    value: ValueFormatter.bytesInteger(self.trafficStore.memory.inuse))
            }
        }
        .menuRowPadding(vertical: T.space4)
    }

    private func stat(symbol: String, title: String, value: String) -> some View {
        HStack(spacing: T.space6) {
            Image(systemName: symbol).frame(width: T.rowIconWidth)
            Text(title)
            Spacer(minLength: 0)
            Text(value).fontWeight(.semibold).monospacedDigit().foregroundStyle(self.nativePrimaryLabel)
        }
        .font(.app(size: T.FontSize.callout, weight: .medium))
        .foregroundStyle(self.nativeSecondaryLabel)
        .lineLimit(1)
        .minimumScaleFactor(T.minimumScale)
        .frame(maxWidth: .infinity)
        .accessibilityElement(children: .combine)
    }

    private func metric(title: String, symbol: String, color: Color, rate: Int64, total: Int64) -> some View {
        let speed = ValueFormatter.speed(rate)
        return VStack(alignment: .leading, spacing: T.space2) {
            HStack(spacing: T.space6) {
                Image(systemName: symbol)
                    .font(.system(size: T.FontSize.caption, weight: .bold))
                    .foregroundStyle(color)
                    .frame(width: 18, height: 18)
                    .background(color.opacity(0.14), in: Circle())
                    .frame(width: T.rowIconWidth)
                    .accessibilityHidden(true)
                Text(title).font(.app(size: T.FontSize.callout, weight: .semibold))
                Spacer(minLength: 0)
                Text(ValueFormatter.bytesCompact(total))
                    .font(.app(size: T.FontSize.caption).monospacedDigit())
                    .foregroundStyle(self.nativeSecondaryLabel)
            }
            HStack(alignment: .firstTextBaseline, spacing: T.space4) {
                Text(speed.value)
                    .font(.system(size: 25, weight: .medium, design: .rounded).monospacedDigit())
                Text(speed.unit)
                    .font(.app(size: T.FontSize.callout, weight: .medium))
                    .foregroundStyle(self.nativeSecondaryLabel)
            }
        }
        .foregroundStyle(self.nativePrimaryLabel)
        .frame(maxWidth: .infinity, alignment: .leading)
        .lineLimit(1)
        .minimumScaleFactor(T.minimumScale)
        .accessibilityElement(children: .combine)
    }
}
