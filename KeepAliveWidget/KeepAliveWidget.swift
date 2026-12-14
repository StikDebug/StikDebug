import ActivityKit
import SwiftUI
import WidgetKit

@main
struct KeepAliveWidget: Widget {
    private let stikDebugBlue = Color(.displayP3, red: 0.20813, green: 0.42505, blue: 0.94629)

    var body: some WidgetConfiguration {
        ActivityConfiguration(for: KeepAliveActivityAttributes.self) { context in
            VStack(alignment: .leading, spacing: 12) {
                HStack(alignment: .top, spacing: 12) {
                    workIcon(context)
                        .font(.system(size: 18, weight: .semibold))
                        .frame(width: 40, height: 40)
                        .background(stikDebugBlue.opacity(0.14), in: RoundedRectangle(cornerRadius: 12))
                        .accessibilityHidden(true)
                    activitySummary(context, titleFont: .title2)
                }
                activityControls(context)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 16)
            .padding(.vertical, 14)
        } dynamicIsland: { context in
            DynamicIsland {
                DynamicIslandExpandedRegion(.bottom) {
                    VStack(alignment: .leading, spacing: 10) {
                        activitySummary(context, titleFont: .title3, inlineIcon: true)
                        activityControls(context)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 8)
                    .padding(.bottom, 4)
                }
            } compactLeading: {
                if visibleRouteProgress(context) != nil, context.state.isPaused == true {
                    Image(systemName: "pause.fill")
                        .foregroundStyle(stikDebugBlue)
                        .accessibilityLabel("Paused")
                } else {
                    workIcon(context)
                        .font(.body.weight(.semibold))
                }
            } compactTrailing: {
                if let code = visibleCode(context) {
                    Text(code)
                        .font(.caption2.monospacedDigit().weight(.semibold))
                        .privacySensitive()
                } else if let progress = visibleRouteProgress(context) {
                    Text(progress, format: .percent.precision(.fractionLength(0)))
                        .font(.caption2.monospacedDigit().weight(.semibold))
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                        .accessibilityLabel("Route progress")
                        .accessibilityValue(progress.formatted(.percent.precision(.fractionLength(0))))
                } else if context.state.isPaused == true, !context.isStale {
                    Image(systemName: "pause.fill")
                        .foregroundStyle(stikDebugBlue)
                        .accessibilityLabel("Paused")
                }
            } minimal: {
                workIcon(context)
            }
        }
    }

    private func workIcon(_ context: ActivityViewContext<KeepAliveActivityAttributes>) -> some View {
        Image(systemName: context.state.work.systemImage)
            .foregroundStyle(stikDebugBlue)
            .accessibilityLabel(context.state.work.title)
    }

    private func activitySummary(_ context: ActivityViewContext<KeepAliveActivityAttributes>, titleFont: Font,
                                 inlineIcon: Bool = false) -> some View {
        let isPausedRoute = !context.isStale && context.state.work == .route && context.state.isPaused == true
        let title = if !context.isStale, context.state.routeProgress == 1 {
            Text("Destination reached")
        } else if isPausedRoute {
            Text("Simulating route (paused)")
        } else {
            Text(context.state.work.title)
        }
        return VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                if inlineIcon {
                    workIcon(context)
                        .font(.callout.weight(.semibold))
                        .accessibilityHidden(true)
                }
                title
                    .font(visibleCode(context) == nil ? titleFont.weight(.semibold) : .caption)
                    .lineLimit(isPausedRoute ? 1 : 2)
                    .minimumScaleFactor(0.8)
            }
            activityDetail(context)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder
    private func activityDetail(_ context: ActivityViewContext<KeepAliveActivityAttributes>) -> some View {
        if let code = visibleCode(context) {
            Text(code)
                .font(.title2.monospacedDigit().weight(.semibold))
                .privacySensitive()
        } else if context.isStale {
            if !context.state.work.isDebugging {
                Text("Return to StikDebug")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
        } else if let progress = visibleRouteProgress(context) {
            VStack(alignment: .leading, spacing: 4) {
                if let metrics = context.state.routeMetrics {
                    routeMetricsLabel(metrics, progress: progress)
                }
                routeProgressLine(progress)
            }
        } else if let detail = context.state.detail {
            Text(detail)
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .lineLimit(context.state.work == .pairingSetup || context.state.work == .vpnConnect ? 3 : 1)
                .privacySensitive(context.state.work.isDebugging)
        } else if let detail = context.state.work.detail,
                  !context.state.work.hasFailed, context.state.work != .scriptStopped {
            Text(detail)
                .font(.subheadline)
                .foregroundStyle(.secondary)
        } else if context.state.work == .pairing {
            Text("Waiting for pairing code…")
                .font(.subheadline)
                .foregroundStyle(.secondary)
        }
    }

    private func routeMetricsLabel(_ metrics: KeepAliveActivityAttributes.RouteMetrics, progress: Double) -> some View {
        let distance = formattedRouteDistance(metrics.distance)
        let units: Set<Duration.UnitsFormatStyle.Unit> = metrics.duration < 60 ? [.seconds] : [.hours, .minutes]
        let duration = Duration.seconds(metrics.duration).formatted(.units(allowed: units, width: .abbreviated))
        let label: Text
        if progress < 1 {
            let remaining = formattedRouteDistance(metrics.distance * (1 - progress))
            label = Text("\(remaining) left · \(distance) total · ~\(duration)")
        } else {
            label = Text("\(distance) total · ~\(duration)")
        }
        return label
            .font(.caption.monospacedDigit())
            .foregroundStyle(.secondary)
            .lineLimit(1)
            .minimumScaleFactor(0.75)
    }

    private func formattedRouteDistance(_ distance: Double) -> String {
        Measurement(value: distance / 1000, unit: UnitLength.kilometers)
            .formatted(.measurement(width: .abbreviated, usage: .road))
    }

    private func routeProgressLine(_ progress: Double) -> some View {
        let percentage = progress.formatted(.percent.precision(.fractionLength(0)))
        return HStack(spacing: 8) {
            GeometryReader { geometry in
                let distance = max(0, geometry.size.width - 10) * progress
                ZStack(alignment: .leading) {
                    Capsule()
                        .fill(.secondary.opacity(0.3))
                        .frame(height: 3)
                    HStack {
                        Circle().fill(stikDebugBlue).frame(width: 5, height: 5)
                        Spacer(minLength: 0)
                        Circle().fill(.secondary).frame(width: 5, height: 5)
                    }
                    Capsule()
                        .fill(stikDebugBlue)
                        .frame(width: distance + 5, height: 3)
                    HStack(spacing: 0) {
                        Color.clear.frame(width: distance)
                        Circle().fill(stikDebugBlue).frame(width: 10, height: 10)
                    }
                }
                .frame(maxHeight: .infinity)
            }
            .frame(height: 14)
            Text(percentage)
                .font(.caption.monospacedDigit())
                .foregroundStyle(.secondary)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Route progress")
        .accessibilityValue(percentage)
    }

    @ViewBuilder
    private func activityControls(_ context: ActivityViewContext<KeepAliveActivityAttributes>) -> some View {
        if (!context.isStale && (context.state.work == .location || context.state.work == .route)) ||
            context.state.work.isDebugging {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 8) {
                    activityActions(context)
                }
                .fixedSize(horizontal: true, vertical: false)
                VStack(alignment: .leading, spacing: 6) {
                    activityActions(context)
                }
            }
            .buttonBorderShape(.capsule)
            .controlSize(.small)
        }
    }

    @ViewBuilder
    private func activityActions(_ context: ActivityViewContext<KeepAliveActivityAttributes>) -> some View {
        if !context.isStale, context.state.work == .location || context.state.work == .route {
            if context.state.work == .route, context.state.routeProgress != 1 {
                let paused = context.state.isPaused == true
                Button(intent: KeepAliveControlIntent(paused ? .resume : .pause, activityID: context.activityID)) {
                    Label(paused ? "Resume" : "Pause", systemImage: paused ? "play.fill" : "pause.fill")
                }
                .buttonStyle(.borderedProminent)
                .tint(stikDebugBlue)
            }
            Button(intent: KeepAliveControlIntent(.clear, activityID: context.activityID)) {
                Label("Stop", systemImage: "stop.fill")
            }
            .buttonStyle(.bordered)
            .tint(.secondary)
        } else {
            if !context.isStale, context.state.work == .script {
                Button(intent: KeepAliveControlIntent(.detach, activityID: context.activityID)) {
                    Label("Stop & Detach", systemImage: "stop.fill")
                }
                .buttonStyle(.bordered)
                .tint(.secondary)
            }
            if let url = URL(string: "stikdebug://return") {
                Link(destination: url) {
                    Label("Return to StikDebug", systemImage: "arrow.up.forward.app")
                }
                .buttonStyle(.borderedProminent)
                .tint(stikDebugBlue)
            }
        }
    }

    private func visibleCode(_ context: ActivityViewContext<KeepAliveActivityAttributes>) -> String? {
        context.isStale ? nil : context.state.code
    }

    private func visibleRouteProgress(_ context: ActivityViewContext<KeepAliveActivityAttributes>) -> Double? {
        !context.isStale && context.state.work == .route ? context.state.routeProgress : nil
    }
}
