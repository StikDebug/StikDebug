import ActivityKit
import Foundation
import UIKit

enum KeepAliveLiveActivity {
    typealias Work = KeepAliveActivityAttributes.Work
    fileprivate typealias SystemActivity = Activity<KeepAliveActivityAttributes>

    @MainActor private static var vpnHandoff: Session?

    final class Session: NSObject {
        fileprivate var content: ActivityContent<KeepAliveActivityAttributes.ContentState>
        fileprivate var activity: SystemActivity?
        private var handoffAlertPending = false
        fileprivate var firstBackgroundAlertPending = false
        private var isInBackground = false
        var id: String? { activity?.id }

        fileprivate init(content: ActivityContent<KeepAliveActivityAttributes.ContentState>) {
            self.content = content
            super.init()
            let notifications = NotificationCenter.default
            notifications.addObserver(self, selector: #selector(present(_:)),
                                      name: UIApplication.willResignActiveNotification, object: nil)
            notifications.addObserver(self, selector: #selector(didEnterBackground(_:)),
                                      name: UIApplication.didEnterBackgroundNotification, object: nil)
            notifications.addObserver(self, selector: #selector(dismiss(_:)),
                                      name: UIApplication.willEnterForegroundNotification, object: nil)
            notifications.addObserver(self, selector: #selector(dismiss(_:)),
                                      name: UIApplication.didBecomeActiveNotification, object: nil)
        }

        @objc private func present(_ notification: Notification) {
            guard activity == nil, KeepAliveLiveActivity.isEnabled else { return }
            // ActivityKit requires the app to request the activity before entering the background.
            do {
                activity = try Activity.request(attributes: KeepAliveActivityAttributes(), content: content, pushType: nil)
            } catch {
                LogManager.shared.addWarningLog("Live Activity could not start: \(error.localizedDescription)")
            }
        }

        @objc private func dismiss(_ notification: Notification) {
            isInBackground = false
            handoffAlertPending = false
            guard let activity else { return }
            self.activity = nil
            Task { await activity.end(nil, dismissalPolicy: .immediate) }
        }

        @objc private func didEnterBackground(_ notification: Notification) {
            isInBackground = true
            presentHandoffAlertIfReady()
        }

        fileprivate func requestHandoffAlert() {
            handoffAlertPending = true
            presentHandoffAlertIfReady()
        }

        private func presentHandoffAlertIfReady() {
            guard handoffAlertPending || firstBackgroundAlertPending, isInBackground, let activity else { return }
            handoffAlertPending = false
            firstBackgroundAlertPending = false
            let content = self.content
            let work = content.state.work
            guard let detail = content.state.detail ?? work.detail else { return }
            let alert = AlertConfiguration(title: "\(work.title)", body: "\(detail)", sound: .default)
            let timestamp = Date.now
            Task { await activity.update(content, alertConfiguration: alert, timestamp: timestamp) }
        }

        fileprivate func finish() -> SystemActivity? {
            NotificationCenter.default.removeObserver(self)
            defer { activity = nil }
            return activity
        }
    }

    static var isStandalone: Bool {
        ProcessInfo.processInfo.environment["LC_HOME_PATH"] == nil
    }

    static var isAvailable: Bool {
        guard isStandalone,
              ActivityAuthorizationInfo().areActivitiesEnabled,
              let extensionURL = Bundle.main.builtInPlugInsURL?.appendingPathComponent("KeepAliveWidget.appex") else { return false }
        return FileManager.default.fileExists(atPath: extensionURL.path)
    }

    static var isEnabled: Bool {
        KeepAliveMethod.current == .liveActivities && isAvailable
    }

    @MainActor
    static func openVPN(_ url: URL, work: Work, detail: String? = nil, onFailure: @escaping () -> Void) {
        endVPNHandoff()
        let session = start(work, detail: detail)
        vpnHandoff = session
        UIApplication.shared.open(url) { accepted in
            if accepted {
                requestHandoffAlert(session)
                return
            }
            if vpnHandoff === session { endVPNHandoff() }
            onFailure()
        }
    }

    @MainActor
    static func endVPNHandoff() {
        end(vpnHandoff)
        vpnHandoff = nil
    }

    static func requestHandoffAlert(_ session: Session?) {
        session?.requestHandoffAlert()
    }

    static func requestFirstBackgroundAlert(_ session: Session?) {
        session?.firstBackgroundAlertPending = true
    }

    static func start(_ work: Work, detail: String? = nil, routeProgress: Double? = nil,
                      routeMetrics: KeepAliveActivityAttributes.RouteMetrics? = nil) -> Session? {
        guard isEnabled else { return nil }

        return Session(content: content(for: work, detail: detail, routeProgress: routeProgress, routeMetrics: routeMetrics))
    }

    static func update(_ activity: Session?, work: Work, detail: String? = nil, isPaused: Bool? = nil,
                       routeProgress: Double? = nil, routeMetrics: KeepAliveActivityAttributes.RouteMetrics? = nil) {
        guard let session = activity else { return }
        let content = content(for: work, detail: detail, isPaused: isPaused,
                              routeProgress: routeProgress, routeMetrics: routeMetrics)
        session.content = content
        guard let activity = session.activity else { return }
        let timestamp = Date.now
        Task { await activity.update(content, timestamp: timestamp) }
    }

    @discardableResult
    static func end(_ activity: Session?, completion: Work? = nil, detail: String? = nil) -> Task<Void, Never>? {
        guard let activity = activity?.finish() else { return nil }
        if let completion, completion.isComplete, let alertBody = completion.detail, isEnabled {
            let finalContent = content(for: completion, detail: detail)
            let alert = AlertConfiguration(title: "\(completion.title)", body: "\(alertBody)", sound: .default)
            let timestamp = Date.now
            return Task {
                await activity.update(finalContent, alertConfiguration: alert, timestamp: timestamp)
                try? await Task.sleep(for: .seconds(4))
                await activity.end(finalContent, dismissalPolicy: .after(.now.addingTimeInterval(20)))
            }
        }
        let finalContent = content(for: activity.content.state.work)
        return Task {
            await activity.end(finalContent, dismissalPolicy: .immediate)
        }
    }

    static func endActiveSessions() {
        guard isStandalone else { return }
        for activity in SystemActivity.activities {
            Task { await activity.end(nil, dismissalPolicy: .immediate) }
        }
    }

    private static func content(for work: Work, detail: String? = nil, isPaused: Bool? = nil,
                                routeProgress: Double? = nil,
                                routeMetrics: KeepAliveActivityAttributes.RouteMetrics? = nil) -> ActivityContent<KeepAliveActivityAttributes.ContentState> {
        ActivityContent(
            state: .init(work: work, code: nil, detail: detail, isPaused: isPaused,
                         routeProgress: routeProgress, routeMetrics: routeMetrics),
            staleDate: work == .pairing ? .now.addingTimeInterval(300) : nil,
            relevanceScore: work.isDebugging ? 1 : 0
        )
    }
}
