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
                DynamicIslandExpandedRegion(.leading) {
                    workIcon(context)
                        .font(.callout.weight(.semibold))
                        .padding(.leading, 8)
                        .accessibilityHidden(true)
                }
                DynamicIslandExpandedRegion(.bottom) {
                    VStack(alignment: .leading, spacing: 10) {
                        activitySummary(context, titleFont: .title3)
                        activityControls(context)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 8)
                    .padding(.bottom, 4)
                }
            } compactLeading: {
                workIcon(context)
                    .font(.body.weight(.semibold))
            } compactTrailing: {
                if let code = visibleCode(context) {
                    Text(code)
                        .font(.caption2.monospacedDigit().weight(.semibold))
                        .privacySensitive()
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

    private func activitySummary(_ context: ActivityViewContext<KeepAliveActivityAttributes>, titleFont: Font) -> some View {
        let isPausedRoute = !context.isStale && context.state.work == .route && context.state.isPaused == true
        let title = isPausedRoute ? Text("Simulating route (paused)") : Text(context.state.work.title)
        return VStack(alignment: .leading, spacing: 4) {
            title
                .font(visibleCode(context) == nil ? titleFont.weight(.semibold) : .caption)
                .lineLimit(isPausedRoute ? 1 : 2)
                .minimumScaleFactor(0.8)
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
        } else if let detail = context.state.detail {
            Text(detail)
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .lineLimit(context.state.work == .pairingSetup ? 3 : 1)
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
        if !context.isStale, let destination = context.state.destination {
            Text("Heading to \(destination)")
                .font(.caption)
                .foregroundStyle(.secondary)
                .privacySensitive()
        }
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
            if context.state.work == .route {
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
}
