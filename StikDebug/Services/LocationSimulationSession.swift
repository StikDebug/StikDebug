import Foundation
import CoreLocation
import Combine

final class LocationSimulationSession: ObservableObject {
    static let shared = LocationSimulationSession()

    @Published private(set) var isActive = false
    @Published private(set) var coordinate: CLLocationCoordinate2D?
    @Published private(set) var routeCoordinates: [CLLocationCoordinate2D]?
    private var resendTimer: Timer?
    private var routeID: UUID?
    private var resumeRoute: CheckedContinuation<Bool, Never>?
    private var isPaused = false
    private var activity: KeepAliveLiveActivity.Session?
    private var lastRouteActivityUpdate = ContinuousClock.now

    private init() {}

    private func start(at coordinate: CLLocationCoordinate2D, work: KeepAliveLiveActivity.Work) {
        self.coordinate = coordinate
        isPaused = false
        let detail = coordinateLabel(coordinate)
        let destination = routeCoordinates?.last.map(coordinateLabel)
        if isActive {
            KeepAliveLiveActivity.update(activity, work: work, detail: detail, destination: destination, isPaused: false)
        } else {
            isActive = true
            activity = KeepAliveLiveActivity.start(work, detail: detail, destination: destination)
            BackgroundAudioManager.shared.requestStart()
            BackgroundLocationManager.shared.requestStart()
        }
    }

    func startResending(at coordinate: CLLocationCoordinate2D, _ operation: @escaping () -> Void) {
        start(at: coordinate, work: .location)
        resendTimer?.invalidate()
        let timer = Timer(timeInterval: 4, repeats: true) { _ in operation() }
        RunLoop.main.add(timer, forMode: .common)
        resendTimer = timer
    }

    func startRoute(at coordinate: CLLocationCoordinate2D, coordinates: [CLLocationCoordinate2D]) -> UUID {
        let routeID = UUID()
        self.routeID = routeID
        routeCoordinates = coordinates
        lastRouteActivityUpdate = .now
        start(at: coordinate, work: .route)
        return routeID
    }

    func isCurrentRoute(_ routeID: UUID) -> Bool {
        self.routeID == routeID
    }

    func clearRoute() {
        routeID = nil
        routeCoordinates = nil
        resumeRoute?.resume(returning: false)
        resumeRoute = nil
    }

    func pauseResending() {
        resendTimer?.invalidate()
        resendTimer = nil
    }

    @MainActor
    func waitUntilPlaying(_ routeID: UUID) async -> Bool {
        guard isCurrentRoute(routeID) else { return false }
        guard isPaused else { return true }
        return await withCheckedContinuation { resumeRoute = $0 }
    }

    @MainActor
    func setPaused(_ paused: Bool, activityID: String) {
        guard routeID != nil, activity?.id == activityID, isPaused != paused,
              let coordinate else { return }
        isPaused = paused
        if !paused {
            resumeRoute?.resume(returning: true)
            resumeRoute = nil
        }
        let destination = routeCoordinates?.last.map(coordinateLabel)
        KeepAliveLiveActivity.update(activity, work: .route,
                                     detail: coordinateLabel(coordinate), destination: destination, isPaused: paused)
    }

    @MainActor
    func clear(activityID: String) async throws {
        guard isActive, activity?.id == activityID else { return }
        stop()
        let code = await withCheckedContinuation { continuation in
            LocationSimulationCommandQueue.shared.async {
                continuation.resume(returning: clear_simulated_location())
            }
        }
        guard code == 0 else {
            throw NSError(domain: "StikDebug", code: Int(code), userInfo: [
                NSLocalizedDescriptionKey: String(localized: "Could not clear simulated location.")
            ])
        }
    }

    func updateCoordinate(_ coordinate: CLLocationCoordinate2D) {
        self.coordinate = coordinate
        let now = ContinuousClock.now
        guard activity != nil, let destination = routeCoordinates?.last,
              lastRouteActivityUpdate.duration(to: now) >= .seconds(5) else { return }
        lastRouteActivityUpdate = now
        KeepAliveLiveActivity.update(activity, work: .route, detail: coordinateLabel(coordinate),
                                     destination: coordinateLabel(destination), isPaused: isPaused)
    }

    private func coordinateLabel(_ coordinate: CLLocationCoordinate2D) -> String {
        String(format: "%.4f, %.4f", coordinate.latitude, coordinate.longitude)
    }

    func stop() {
        pauseResending()
        clearRoute()
        guard isActive else { return }
        isActive = false
        coordinate = nil
        KeepAliveLiveActivity.end(activity)
        activity = nil
        BackgroundAudioManager.shared.requestStop()
        BackgroundLocationManager.shared.requestStop()
    }
}
