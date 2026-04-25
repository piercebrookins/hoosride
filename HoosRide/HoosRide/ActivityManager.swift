import ActivityKit
import CoreLocation
import Foundation
import os.log
import UIKit

/// Manages the lifecycle of HoosRide Live Activities and drives automatic
/// phase transitions based on user location and live transit data.
///
/// ## Trip lifecycle
/// ```
/// startTrip(trip) → walking → waiting → riding → alighting → arriving → arrived → endTrip()
/// ```
///
/// The tracker monitors the user's position via `LocationManager` and
/// transit vehicle positions to advance phases automatically. It also fires
/// haptic alerts at key moments (bus arriving, time to get off).
@MainActor
@Observable
final class ActivityManager {
    static let shared = ActivityManager()

    // MARK: - Public state

    /// The currently running Live Activity, if any.
    private(set) var currentActivity: Activity<HoosRideActivityAttributes>?

    /// The trip currently being tracked.
    private(set) var trackedTrip: PlannedTrip?

    /// Current phase of the tracked trip.
    private(set) var currentPhase: HoosRideActivityAttributes.TripPhase = .walking

    /// Whether Live Activities are available on this device.
    var isAvailable: Bool { ActivityAuthorizationInfo().areActivitiesEnabled }

    /// Whether a trip is currently being tracked.
    var isTracking: Bool { currentActivity != nil }

    // MARK: - Private state

    private let logger = Logger(subsystem: "app.hoosride", category: "LiveActivity")
    private var updateTimer: Timer?
    private var tripStartDate: Date?
    private var hasAlertedGetOff = false

    /// Parsed step data for phase tracking.
    private var walkMinutes: Int = 0
    private var waitMinutes: Int = 0
    private var rideMinutes: Int = 0
    private var totalStopsOnRoute: Int = 0
    private var boardStopName: String = ""
    private var exitStopName: String = ""
    private var routeName: String = ""
    private var routeColorHex: String = ""

    // MARK: - Start

    /// Start tracking a planned trip with a Live Activity.
    func startTrip(_ trip: PlannedTrip) {
        guard isAvailable else {
            logger.warning("Live Activities not available on this device")
            return
        }

        // End any existing activity first
        if currentActivity != nil {
            Task { await endTrip() }
        }

        // Parse trip steps
        let walkStep = trip.steps.first { $0.kind == .walk }
        let rideStep = trip.steps.first { $0.kind == .ride }
        let transferStep = trip.steps.first { $0.kind == .transfer }

        routeName = rideStep?.lineName ?? "Bus"
        boardStopName = rideStep?.startStopName ?? ""
        exitStopName = rideStep?.endStopName ?? ""
        walkMinutes = walkStep?.durationMinutes ?? 0
        waitMinutes = transferStep?.durationMinutes ?? 0
        rideMinutes = rideStep?.durationMinutes ?? 0
        routeColorHex = Self.routeColorHex(for: routeName)
        tripStartDate = Date()
        hasAlertedGetOff = false
        trackedTrip = trip

        // Determine initial phase
        if let first = trip.steps.first {
            switch first.kind {
            case .walk:     currentPhase = .walking
            case .transfer: currentPhase = .waiting
            case .ride:     currentPhase = .riding
            case .arrival:  currentPhase = .arriving
            }
        } else {
            currentPhase = .walking
        }

        let attributes = HoosRideActivityAttributes(
            tripID: trip.id.uuidString,
            startedAt: Date(),
            destinationName: trip.destinationName,
            routeName: routeName,
            routeColorHex: routeColorHex,
            boardStopName: boardStopName,
            exitStopName: exitStopName,
            totalMinutes: trip.totalMinutes,
            walkToStopMinutes: walkMinutes,
            rideMinutes: rideMinutes
        )

        let initialState = makeContentState()

        do {
            let content = ActivityContent(
                state: initialState,
                staleDate: Date().addingTimeInterval(90)
            )
            let activity = try Activity.request(
                attributes: attributes,
                content: content,
                pushType: nil
            )
            currentActivity = activity
            logger.info("▶️ Started Live Activity: \(activity.id) → \(trip.destinationName)")

            // Start periodic updates
            startUpdateTimer()

            // Haptic confirmation
            UINotificationFeedbackGenerator().notificationOccurred(.success)
        } catch {
            logger.error("Failed to start Live Activity: \(error.localizedDescription)")
        }
    }

    // MARK: - Phase Advancement

    /// Manually advance to the next phase (for demo / testing).
    func advancePhase() async {
        let phases = HoosRideActivityAttributes.TripPhase.allCases
        guard let idx = phases.firstIndex(of: currentPhase),
              idx + 1 < phases.count else {
            await endTrip()
            return
        }
        let next = phases[idx + 1]
        await transitionTo(next)
    }

    /// Transition to a specific phase with appropriate haptics and alerts.
    func transitionTo(_ phase: HoosRideActivityAttributes.TripPhase) async {
        let previous = currentPhase
        currentPhase = phase

        logger.info("📍 Phase: \(previous.rawValue) → \(phase.rawValue)")

        // Phase-specific haptics
        switch phase {
        case .waiting:
            // Arrived at stop
            UIImpactFeedbackGenerator(style: .medium).impactOccurred()

        case .riding:
            // Boarded the bus
            UINotificationFeedbackGenerator().notificationOccurred(.success)

        case .alighting:
            // Get off alert!
            if !hasAlertedGetOff {
                hasAlertedGetOff = true
                triggerGetOffAlert()
            }

        case .arrived:
            UINotificationFeedbackGenerator().notificationOccurred(.success)
            // Auto-end after a short display
            Task {
                try? await Task.sleep(for: .seconds(5))
                await endTrip()
            }

        default:
            break
        }

        await pushUpdate()
    }

    // MARK: - Update

    /// Push the current state to the Live Activity.
    func pushUpdate() async {
        guard let activity = currentActivity else { return }

        let state = makeContentState()
        let content = ActivityContent(
            state: state,
            staleDate: Date().addingTimeInterval(90)
        )

        await activity.update(content)
        logger.debug("🔄 Updated: phase=\(self.currentPhase.rawValue) eta=\(state.etaMinutes)m progress=\(String(format: "%.0f", state.progressFraction * 100))%")
    }

    /// Force refresh with external transit data (called by map/trip planner refresh loops).
    func refreshWithTransitData(
        busArrivesInMinutes: Int? = nil,
        stopsRemaining: Int? = nil,
        nextStopName: String? = nil,
        activeBusCount: Int? = nil,
        confidence: Double? = nil,
        isDataStale: Bool = false
    ) async {
        guard isTracking else { return }

        // Auto-advance phases based on external data
        if let busArrival = busArrivesInMinutes {
            if currentPhase == .walking && busArrival <= 1 {
                await transitionTo(.waiting)
            }
            if currentPhase == .waiting && busArrival <= 0 {
                await transitionTo(.riding)
            }
        }

        if let remaining = stopsRemaining {
            if currentPhase == .riding && remaining <= 1 {
                await transitionTo(.alighting)
            }
            if currentPhase == .alighting && remaining == 0 {
                await transitionTo(.arriving)
            }
        }

        await pushUpdate()
    }

    // MARK: - End

    /// End the Live Activity (trip complete or cancelled).
    func endTrip() async {
        guard let activity = currentActivity else { return }

        let finalState = HoosRideActivityAttributes.ContentState(
            phase: .arrived,
            etaMinutes: 0,
            busArrivesInMinutes: 0,
            stopsRemaining: 0,
            nextStopName: "",
            progressFraction: 1.0,
            activeBusCount: 0,
            confidence: 1.0,
            isDataStale: false
        )

        let content = ActivityContent(state: finalState, staleDate: nil)
        await activity.end(content, dismissalPolicy: .after(.now + 300))

        currentActivity = nil
        trackedTrip = nil
        stopUpdateTimer()
        logger.info("⏹ Ended Live Activity")
    }

    // MARK: - Build Content State

    private func makeContentState() -> HoosRideActivityAttributes.ContentState {
        let elapsed = -(tripStartDate ?? Date()).timeIntervalSinceNow / 60.0
        let totalMin = Double(trackedTrip?.totalMinutes ?? 1)
        let rawProgress = min(1.0, elapsed / totalMin)

        // Phase-aware progress
        let progress: Double
        switch currentPhase {
        case .walking:
            let walkFrac = walkMinutes > 0 ? min(1, elapsed / Double(walkMinutes)) : 0
            progress = walkFrac * 0.2  // Walking = 0-20%
        case .waiting:
            progress = 0.2 + min(0.15, rawProgress * 0.15)  // Waiting = 20-35%
        case .riding:
            let rideStart = Double(walkMinutes + waitMinutes)
            let rideFrac = rideMinutes > 0 ? min(1, max(0, elapsed - rideStart) / Double(rideMinutes)) : 0
            progress = 0.35 + rideFrac * 0.5  // Riding = 35-85%
        case .alighting:
            progress = 0.85
        case .arriving:
            progress = 0.9 + min(0.1, rawProgress * 0.1)  // Arriving = 90-100%
        case .arrived:
            progress = 1.0
        }

        let etaMinutes = max(0, Int(totalMin - elapsed))

        // Bus arrival countdown
        let busArrives: Int
        if currentPhase == .walking || currentPhase == .waiting {
            busArrives = max(0, walkMinutes + waitMinutes - Int(elapsed))
        } else {
            busArrives = 0
        }

        // Stops remaining estimate
        let stopsRemaining: Int
        if currentPhase == .riding || currentPhase == .alighting {
            let rideStart = Double(walkMinutes + waitMinutes)
            let rideElapsed = max(0, elapsed - rideStart)
            let rideFrac = rideMinutes > 0 ? min(1, rideElapsed / Double(rideMinutes)) : 1
            stopsRemaining = max(0, Int(Double(totalStopsOnRoute) * (1 - rideFrac)))
        } else if currentPhase.index < HoosRideActivityAttributes.TripPhase.riding.index {
            stopsRemaining = totalStopsOnRoute
        } else {
            stopsRemaining = 0
        }

        return HoosRideActivityAttributes.ContentState(
            phase: currentPhase,
            etaMinutes: etaMinutes,
            busArrivesInMinutes: busArrives,
            stopsRemaining: stopsRemaining,
            nextStopName: exitStopName,
            progressFraction: progress,
            activeBusCount: trackedTrip?.activeBusCount ?? 0,
            confidence: trackedTrip?.etaConfidence ?? 0.7,
            isDataStale: false
        )
    }

    // MARK: - Timer

    private func startUpdateTimer() {
        stopUpdateTimer()
        updateTimer = Timer.scheduledTimer(withTimeInterval: 15, repeats: true) { [weak self] _ in
            guard let self else { return }
            Task { @MainActor in
                await self.autoAdvancePhase()
                await self.pushUpdate()
            }
        }
    }

    private func stopUpdateTimer() {
        updateTimer?.invalidate()
        updateTimer = nil
    }

    /// Time-based automatic phase advancement.
    private func autoAdvancePhase() async {
        guard let start = tripStartDate else { return }
        let elapsed = -start.timeIntervalSinceNow / 60.0

        switch currentPhase {
        case .walking:
            if elapsed >= Double(walkMinutes) {
                await transitionTo(.waiting)
            }
        case .waiting:
            if elapsed >= Double(walkMinutes + waitMinutes) {
                await transitionTo(.riding)
            }
        case .riding:
            let rideEnd = Double(walkMinutes + waitMinutes + rideMinutes)
            if elapsed >= rideEnd - 1.0 {
                // 1 minute before ride ends → alighting alert
                await transitionTo(.alighting)
            }
        case .alighting:
            let rideEnd = Double(walkMinutes + waitMinutes + rideMinutes)
            if elapsed >= rideEnd {
                await transitionTo(.arriving)
            }
        case .arriving:
            if elapsed >= Double(trackedTrip?.totalMinutes ?? 999) {
                await transitionTo(.arrived)
            }
        case .arrived:
            break
        }
    }

    // MARK: - Get-Off Alert

    private func triggerGetOffAlert() {
        logger.info("🔔 GET OFF ALERT — exit at \(self.exitStopName)")

        // Triple haptic burst
        let generator = UINotificationFeedbackGenerator()
        generator.notificationOccurred(.warning)
        Task {
            try? await Task.sleep(for: .milliseconds(400))
            generator.notificationOccurred(.warning)
            try? await Task.sleep(for: .milliseconds(400))
            generator.notificationOccurred(.warning)
        }
    }

    // MARK: - Helpers

    /// Map a route short name to its hex color.
    static func routeColorHex(for routeName: String) -> String {
        let name = routeName.lowercased()
        if name.contains("orange")   { return "ff7300" }
        if name.contains("gold")     { return "ffc107" }
        if name.contains("green")    { return "0c8103" }
        if name.contains("purple")   { return "662c90" }
        if name.contains("silver")   { return "78909c" }
        if name.contains("fontaine") || name.contains("health") { return "DB0000" }
        return "ff7300"
    }
}
