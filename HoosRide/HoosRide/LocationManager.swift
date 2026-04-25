import Foundation
import CoreLocation
import Observation
import os.log

/// Location authorization status for UI feedback
enum LocationAuthStatus: Equatable {
    case notDetermined
    case authorized(CLAuthorizationStatus)
    case denied
    case restricted
    
    var isAuthorized: Bool {
        if case .authorized(let status) = self {
            return status == .authorizedWhenInUse || status == .authorizedAlways
        }
        return false
    }
    
    var displayText: String {
        switch self {
        case .notDetermined:
            return "Location access needed for best route planning"
        case .authorized:
            return "Using your current location"
        case .denied:
            return "Location access denied - using default location"
        case .restricted:
            return "Location access restricted - using default location"
        }
    }
}

/// Errors that can occur during location operations
enum LocationError: LocalizedError {
    case authorizationDenied
    case authorizationRestricted
    case locationUnavailable
    case invalidLocation
    
    var errorDescription: String? {
        switch self {
        case .authorizationDenied:
            return "Location access denied. Please enable in Settings."
        case .authorizationRestricted:
            return "Location access is restricted on this device."
        case .locationUnavailable:
            return "Unable to determine your location."
        case .invalidLocation:
            return "Invalid location coordinates received."
        }
    }
}

// MARK: - Location Manager

@MainActor
@Observable
final class LocationManager: NSObject {
    static let shared = LocationManager()
    
    // MARK: - Published State
    
    private(set) var currentLocation: CLLocation?
    private(set) var authorizationStatus: LocationAuthStatus = .notDetermined
    private(set) var isUpdating = false
    private(set) var lastError: LocationError?
    
    /// The default location (UVA Rotunda) used when location is unavailable
    static let defaultLocation = CLLocation(
        latitude: 38.0356,
        longitude: -78.5034
    )
    
    /// Returns current location or falls back to default
    var effectiveLocation: CLLocation {
        currentLocation ?? Self.defaultLocation
    }
    
    /// Convenience accessor for coordinate
    var coordinate: CLLocationCoordinate2D {
        effectiveLocation.coordinate
    }
    
    /// Check if we have a real user location (not the default)
    var hasRealUserLocation: Bool {
        currentLocation != nil
    }
    
    // MARK: - Private Properties
    
    private let locationManager = CLLocationManager()
    private let logger = Logger(subsystem: "app.hoosride", category: "LocationManager")
    private var locationContinuation: CheckedContinuation<CLLocation, Error>?
    private var authorizationContinuation: CheckedContinuation<Bool, Never>?

    /// How many times we have retried requestLocation() for the current
    /// single-location request.  Reset each time requestSingleLocation()
    /// is called.
    private var locationRetryCount: Int = 0
    private let maxLocationRetries: Int = 3
    
    // MARK: - Initialization
    
    private override init() {
        super.init()
        locationManager.delegate = self
        locationManager.desiredAccuracy = kCLLocationAccuracyHundredMeters
        locationManager.distanceFilter = 50 // Update every 50 meters
        
        // Check current status without requesting
        let status = locationManager.authorizationStatus
        updateAuthorizationStatus(status)
    }
    
    // MARK: - Public Methods
    
    /// Request location permission from user
    func requestAuthorization() async -> Bool {
        let status = locationManager.authorizationStatus
        
        // Already determined
        if status != .notDetermined {
            return status == .authorizedWhenInUse || status == .authorizedAlways
        }
        
        return await withCheckedContinuation { continuation in
            self.authorizationContinuation = continuation
            locationManager.requestWhenInUseAuthorization()
        }
    }
    
    /// Start continuous location updates
    func startUpdating() {
        guard !isUpdating else { return }
        
        let status = locationManager.authorizationStatus
        guard status == .authorizedWhenInUse || status == .authorizedAlways else {
            logger.warning("Cannot start updates: not authorized")
            return
        }
        
        isUpdating = true
        locationManager.startUpdatingLocation()
        logger.info("Started location updates")
    }
    
    /// Stop continuous location updates
    func stopUpdating() {
        guard isUpdating else { return }
        
        isUpdating = false
        locationManager.stopUpdatingLocation()
        logger.info("Stopped location updates")
    }
    
    /// Get a single location update.
    ///
    /// Returns a recent cached fix when possible, otherwise tries the
    /// CLLocationManager last-known fix before falling back to a one-shot
    /// `requestLocation()` with a timeout.
    func requestSingleLocation() async throws -> CLLocation {
        // Fast path: return a recent cached fix.
        if let current = currentLocation,
           Date().timeIntervalSince(current.timestamp) < 60 {
            return current
        }

        // Check authorization
        let isAuthorized = await requestAuthorization()
        guard isAuthorized else {
            throw LocationError.authorizationDenied
        }

        // CLLocationManager often has a usable last-known fix even when
        // requestLocation() transiently fails with CLError 0.
        if let lastKnown = locationManager.location,
           CLLocationCoordinate2DIsValid(lastKnown.coordinate),
           Date().timeIntervalSince(lastKnown.timestamp) < 180 {
            currentLocation = lastKnown
            lastError = nil
            logger.info("Using CLLocationManager last-known location")
            return lastKnown
        }

        // Kick off continuous updates too so a normal didUpdateLocations
        // callback can satisfy the request while requestLocation() is being flaky.
        startUpdating()

        // If a previous request is still pending, cancel it so we don't
        // leak its continuation ("SWIFT TASK CONTINUATION MISUSE").
        if let stale = locationContinuation {
            stale.resume(throwing: LocationError.locationUnavailable)
            locationContinuation = nil
        }

        locationRetryCount = 0

        return try await withCheckedThrowingContinuation { continuation in
            self.locationContinuation = continuation
            self.locationManager.requestLocation()

            // Safety timeout -- the simulator sometimes never delivers
            // a location callback at all. Before failing, try one last
            // time to use any fix continuous updates may have produced.
            Task { @MainActor [weak self] in
                try? await Task.sleep(for: .seconds(10))
                guard let self, let pending = self.locationContinuation else { return }

                if let current = self.currentLocation,
                   CLLocationCoordinate2DIsValid(current.coordinate),
                   Date().timeIntervalSince(current.timestamp) < 180 {
                    self.logger.info("Location request timed out; using fresh continuous-update fix")
                    pending.resume(returning: current)
                    self.locationContinuation = nil
                    return
                }

                if let lastKnown = self.locationManager.location,
                   CLLocationCoordinate2DIsValid(lastKnown.coordinate),
                   Date().timeIntervalSince(lastKnown.timestamp) < 300 {
                    self.logger.info("Location request timed out; using last-known CLLocationManager fix")
                    self.currentLocation = lastKnown
                    self.lastError = nil
                    pending.resume(returning: lastKnown)
                    self.locationContinuation = nil
                    return
                }

                self.logger.warning("Location request timed out after 10 s")
                pending.resume(throwing: LocationError.locationUnavailable)
                self.locationContinuation = nil
            }
        }
    }
    
    /// Calculate distance from current location to a coordinate
    func distanceTo(_ coordinate: CLLocationCoordinate2D) -> CLLocationDistance {
        let targetLocation = CLLocation(latitude: coordinate.latitude, longitude: coordinate.longitude)
        return effectiveLocation.distance(from: targetLocation)
    }
    
    /// Calculate walking time to a coordinate (assuming 5 km/h walking speed)
    func walkingTimeTo(_ coordinate: CLLocationCoordinate2D) -> TimeInterval {
        let distance = distanceTo(coordinate)
        // Walking speed: ~1.4 m/s = 5 km/h
        return distance / 1.4
    }
    
    /// Find the closest stop from an array of stops to the current location
    func closestStop<T: StopConvertible>(from stops: [T]) -> T? {
        guard !stops.isEmpty else { return nil }
        
        return stops.min { stop1, stop2 in
            let distance1 = distanceTo(stop1.coordinate)
            let distance2 = distanceTo(stop2.coordinate)
            return distance1 < distance2
        }
    }
    
    // MARK: - Private Methods
    
    private func updateAuthorizationStatus(_ status: CLAuthorizationStatus) {
        switch status {
        case .notDetermined:
            authorizationStatus = .notDetermined
        case .authorizedWhenInUse, .authorizedAlways:
            authorizationStatus = .authorized(status)
            startUpdating()
        case .denied:
            authorizationStatus = .denied
            lastError = .authorizationDenied
        case .restricted:
            authorizationStatus = .restricted
            lastError = .authorizationRestricted
        @unknown default:
            authorizationStatus = .notDetermined
        }
        
        logger.info("Authorization status: \(String(describing: self.authorizationStatus))")
    }
}

// MARK: - CLLocationManagerDelegate

extension LocationManager: CLLocationManagerDelegate {
    nonisolated func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        let status = manager.authorizationStatus
        
        Task { @MainActor in
            self.updateAuthorizationStatus(status)
            
            // Resume any waiting authorization continuation
            if let continuation = self.authorizationContinuation {
                let isAuthorized = status == .authorizedWhenInUse || status == .authorizedAlways
                continuation.resume(returning: isAuthorized)
                self.authorizationContinuation = nil
            }
        }
    }
    
    nonisolated func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        guard let location = locations.last else { return }

        // Validate coordinate
        guard CLLocationCoordinate2DIsValid(location.coordinate) else {
            Task { @MainActor in
                self.lastError = .invalidLocation
                // Don't leave a pending continuation hanging.
                if let continuation = self.locationContinuation {
                    continuation.resume(throwing: LocationError.invalidLocation)
                    self.locationContinuation = nil
                }
            }
            return
        }

        let age = Date().timeIntervalSince(location.timestamp)
        let isHighQuality = age < 60 && location.horizontalAccuracy < 100

        Task { @MainActor in
            // For continuous updates, only accept high-quality fixes.
            // But if we have a pending single-location request, accept
            // whatever requestLocation() gave us -- it's the only shot.
            let hasPendingRequest = self.locationContinuation != nil

            if isHighQuality || hasPendingRequest {
                self.currentLocation = location
                self.lastError = nil
            } else {
                self.logger.debug(
                    "Skipping stale/inaccurate update (age: \(age)s, accuracy: \(location.horizontalAccuracy)m)"
                )
            }

            // Resume any waiting continuation.
            if let continuation = self.locationContinuation {
                continuation.resume(returning: location)
                self.locationContinuation = nil
            }
        }
    }
    
    nonisolated func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
        Task { @MainActor in
            self.logger.error("Location error: \(error.localizedDescription)")

            if let clError = error as? CLError {
                switch clError.code {
                case .denied:
                    self.lastError = .authorizationDenied
                    // Authorization denied is fatal -- stop waiting.
                    if let continuation = self.locationContinuation {
                        continuation.resume(throwing: LocationError.authorizationDenied)
                        self.locationContinuation = nil
                    }
                    return

                case .locationUnknown, .network:
                    // Transient errors -- Apple says the location manager
                    // may still deliver a fix.  Retry requestLocation()
                    // up to maxLocationRetries times; the 10-s timeout
                    // is the final safety net.
                    if self.locationContinuation != nil,
                       self.locationRetryCount < self.maxLocationRetries {
                        self.locationRetryCount += 1
                        self.logger.info(
                            "Transient location error (\(clError.code.rawValue)), retry \(self.locationRetryCount)/\(self.maxLocationRetries)"
                        )
                        self.locationManager.requestLocation()
                        return
                    }
                    self.lastError = .locationUnavailable

                default:
                    break
                }
            }

            // Non-transient or retries exhausted -- fail the pending request.
            if let continuation = self.locationContinuation {
                continuation.resume(throwing: error)
                self.locationContinuation = nil
            }
        }
    }
}

// MARK: - Stop Convertible Protocol

/// Protocol for types that can be used as stops with location calculations
protocol StopConvertible {
    var coordinate: CLLocationCoordinate2D { get }
    var name: String { get }
}

// MARK: - Extensions

extension MasterStop: StopConvertible {}
extension TransitStop: StopConvertible {}
extension TranslocStop: StopConvertible {}

// MARK: - Location + Distance Helpers

extension CLLocationCoordinate2D {
    /// UVA campus region
    static var uvaRegion: MKCoordinateRegion {
        MKCoordinateRegion(
            center: CLLocationCoordinate2D(latitude: 38.0356, longitude: -78.5034),
            span: MKCoordinateSpan(latitudeDelta: 0.08, longitudeDelta: 0.08)
        )
    }
}

import MapKit
