import SwiftUI
import CoreLocation
import Observation
import os.log
import TipKit

@MainActor
@Observable
final class TripPlannerViewModel {
    var searchQuery = ""
    var plannedTrip: PlannedTrip?
    var isSearching = false
    var errorMessage: String?
    /// When a search gets snapped to a transit stop, show the resolved name
    var resolvedDestinationName: String?
    var availableRoutes: [TranslocRoute] = []
    var stops: [TranslocStop] = []
    var vehicles: [TranslocVehicle] = []
    /// Transit alternatives loaded async after the primary trip is planned.
    var transitAlternatives: [TransitAlternative] = []
    
    // MARK: - Location Search Integration
    var suggestions: [LocationSuggestion] { searchService.suggestions }
    var isSearchingLocations: Bool { searchService.isSearching }

    /// Known UVA destinations matching the current query (instant, no network).
    var knownDestinationMatches: [UVADestinations.KnownDestination] {
        UVADestinations.search(query: searchQuery)
    }

    var showSuggestions: Bool { !searchQuery.isEmpty && (!suggestions.isEmpty || !knownDestinationMatches.isEmpty) }
    var showNoResults: Bool { searchQuery.count >= 3 && suggestions.isEmpty && knownDestinationMatches.isEmpty && !isSearchingLocations && selectedLocation == nil }
    var selectedLocation: LocationSearchResult?
    
    // MARK: - Location Integration
    var useCurrentLocation = true
    var locationStatus: LocationAuthStatus { locationManager.authorizationStatus }
    var hasUserLocation: Bool { locationManager.hasRealUserLocation }

    /// True when we're authorized and intending to use location.
    /// The button should say "Find Best Route" even before the first
    /// GPS fix arrives, because requestSingleLocation() will resolve it.
    var willUseLocation: Bool {
        useCurrentLocation && locationStatus.isAuthorized
    }
    
    private let locationManager = LocationManager.shared
    let searchService = LocationSearchService.shared
    private let geocoder = GeocodingService()
    private let transloc = TranslocService.shared
    private let mapKitDirections = MapKitDirectionsService.shared
    private let logger = Logger(subsystem: "app.hoosride", category: "TripPlanner")

    // MARK: - ML Integration
    let mlPredictor = MLArrivalPredictor()
    private let arrivalPredictor = ArrivalPredictor.shared
    var mlStatus: String { mlPredictor.isModelAvailable ? "ML Active" : "Heuristic" }

    func loadTransitData() async {
        let masterLoader = MasterDataLoader.shared
        let masterRoutes = await masterLoader.loadRoutes()

        // STEP 1: Fetch routes + stops from the API in one call.
        // The API returns ALL active routes (including Night Pilot, seasonal
        // routes, etc.) plus stop coordinates. Master data enriches but never gates.
        do {
            let result = try await transloc.fetchRoutesAndStops()
            logger.info("API returned \(result.routes.count) routes + \(result.stops.count) stops")

            let merged = TransitDataMerger.mergeRoutes(
                apiRoutes: result.routes,
                masterRoutes: masterRoutes
            )

            if merged.isEmpty {
                logger.warning("API had 0 UVA routes, falling back to master data")
                availableRoutes = masterRoutes.map { $0.toTranslocRoute() }
                stops = (await masterLoader.loadStops()).map { $0.toTranslocStop() }
            } else {
                availableRoutes = merged
                // Merge API stops with master data — API is primary, master fills gaps
                stops = TransitDataMerger.mergeStops(
                    apiStops: result.stops,
                    masterRoutes: masterRoutes
                )
            }
        } catch {
            logger.error("API failed: \(error.localizedDescription), using master data")
            availableRoutes = masterRoutes.map { $0.toTranslocRoute() }
            stops = (await masterLoader.loadStops()).map { $0.toTranslocStop() }
        }

        logger.info("Using \(self.availableRoutes.filter { $0.isActive }.count) active routes, \(self.stops.count) stops")

        // STEP 2: Fetch live vehicles for all active routes (all agencies)
        do {
            let activeRouteIds = availableRoutes.filter { $0.isActive }.map { $0.id }
            if !activeRouteIds.isEmpty {
                // Fetch vehicles for UVA + UVA Health agencies
                async let uvaVehicles = transloc.fetchVehicles(
                    agencyId: TranslocService.uvaAgencyId,
                    routeIds: activeRouteIds
                )
                async let healthVehicles = transloc.fetchVehicles(
                    agencyId: TranslocService.uvaHealthAgencyId,
                    routeIds: activeRouteIds
                )
                let uva = try await uvaVehicles
                let health = (try? await healthVehicles) ?? []
                let allVehicles = uva + health
                vehicles = allVehicles
                logger.info("Loaded \(self.vehicles.count) live vehicles")
                await arrivalPredictor.recordVehiclePositions(self.vehicles, stops: self.stops)
            }
        } catch {
            logger.warning("Could not load live vehicles: \(error.localizedDescription)")
            vehicles = []
        }
    }



    // MARK: - Search Handling
    
    func updateSearchQuery(_ newQuery: String) {
        searchQuery = newQuery
        searchService.updateQuery(newQuery)
    }
    
    func selectSuggestion(_ suggestion: LocationSuggestion) {
        searchQuery = suggestion.title
        searchService.clearSuggestions()
        
        Task {
            await planTripWithSuggestion(suggestion)
        }
    }

    /// Select a known UVA destination (no geocoding needed).
    func selectKnownDestination(_ dest: UVADestinations.KnownDestination) {
        searchQuery = dest.name
        searchService.clearSuggestions()

        Task {
            isSearching = true
            errorMessage = nil
            plannedTrip = nil

            let routePreference = extractPreferredRouteName(from: searchQuery)

            let destination = PlaceResult(
                name: dest.name,
                subtitle: dest.subtitle,
                coordinate: dest.coordinate,
                matchedStopID: dest.nearestStopID
            )

            await executeTripPlanning(to: destination, preferredRouteName: routePreference)
            isSearching = false
        }
    }
    
    private func planTripWithSuggestion(_ suggestion: LocationSuggestion) async {
        isSearching = true
        errorMessage = nil
        plannedTrip = nil

        let routePreference = extractPreferredRouteName(from: searchQuery)
        
        do {
            let location = try await searchService.selectSuggestion(suggestion)
            selectedLocation = location
            
            let rawDestination = PlaceResult(
                name: location.name,
                subtitle: location.subtitle,
                coordinate: location.coordinate
            )
            let destination = DestinationResolver.snappedDestination(for: rawDestination, originalQuery: searchQuery, stops: stops)
            
            await executeTripPlanning(to: destination, preferredRouteName: routePreference)
        } catch {
            logger.error("Failed to get location for suggestion: \(error.localizedDescription)")
            // Fallback to geocoding
            await planTripWithGeocoding()
        }
        
        isSearching = false
    }
    
    func planTrip() async {
        guard !searchQuery.trimmingCharacters(in: .whitespaces).isEmpty else {
            errorMessage = "Please enter a destination"
            return
        }

        let requestID = String(UUID().uuidString.prefix(8))
        logger.info("[\(requestID)] Trip plan started — query='\(self.searchQuery)'")

        // Clear suggestions when planning
        searchService.clearSuggestions()
        
        // If we have a selected location matching the query, use it
        let routePreference = extractPreferredRouteName(from: searchQuery)

        if let selected = selectedLocation, selected.name == searchQuery {
            let rawDestination = PlaceResult(
                name: selected.name,
                subtitle: selected.subtitle,
                coordinate: selected.coordinate
            )
            let destination = DestinationResolver.snappedDestination(for: rawDestination, originalQuery: searchQuery, stops: stops)
            await executeTripPlanning(to: destination, preferredRouteName: routePreference)
        } else {
            // Try geocoding as fallback
            await planTripWithGeocoding()
        }
    }
    
    private func planTripWithGeocoding() async {
        isSearching = true
        errorMessage = nil
        plannedTrip = nil

        let routePreference = extractPreferredRouteName(from: searchQuery)

        if let stopDestination = DestinationResolver.matchedStopDestination(for: searchQuery, stops: stops) {
            await executeTripPlanning(to: stopDestination, preferredRouteName: routePreference)
            isSearching = false
            return
        }

        do {
            // Try the new search service first (with better region bias)
            let location = try await searchService.geocodeQuery(searchQuery)
            let rawDestination = PlaceResult(
                name: location.name,
                subtitle: location.subtitle,
                coordinate: location.coordinate
            )
            let destination = DestinationResolver.snappedDestination(for: rawDestination, originalQuery: searchQuery, stops: stops)
            await executeTripPlanning(to: destination, preferredRouteName: routePreference)
        } catch {
            // Fallback to old geocoder
            do {
                let rawDestination = try await geocoder.geocodeDestination(searchQuery)
                let destination = DestinationResolver.snappedDestination(for: rawDestination, originalQuery: searchQuery, stops: stops)
                await executeTripPlanning(to: destination, preferredRouteName: routePreference)
            } catch {
                errorMessage = error.localizedDescription
            }
        }

        isSearching = false
    }
    
    private func executeTripPlanning(to destination: PlaceResult, preferredRouteName: String? = nil) async {
        // Get origin based on user preference
        let origin: CLLocationCoordinate2D
        if useCurrentLocation {
            do {
                let location = try await locationManager.requestSingleLocation()
                origin = location.coordinate
                logger.info("Using user location: \(origin.latitude), \(origin.longitude)")
            } catch {
                logger.warning("Failed to get user location: \(error.localizedDescription). Using default.")
                origin = LocationManager.defaultLocation.coordinate
            }
        } else {
            origin = LocationManager.defaultLocation.coordinate
        }

        // Build snapshot with live vehicle data
        let snapshot = buildTransitSnapshot()
        
        // Use optimized routing with real-time vehicle positions
        let request = RoutingRequest(
            origin: origin,
            destination: destination,
            snapshot: snapshot,
            preferredRouteName: preferredRouteName
        )
        let trip = engine.planTrip(request: request)
        plannedTrip = trip
        transitAlternatives = []
        
        // Record as recent destination
        UserPreferences.shared.addRecentDestination(
            name: destination.name,
            subtitle: destination.subtitle,
            latitude: destination.coordinate.latitude,
            longitude: destination.coordinate.longitude
        )
        
        // Show resolved destination name if different from search query
        if destination.isTransitStopDestination && destination.name.lowercased() != searchQuery.lowercased() {
            resolvedDestinationName = destination.name
        } else {
            resolvedDestinationName = nil
        }
        
        // Haptic feedback on successful trip plan
        let generator = UINotificationFeedbackGenerator()
        generator.notificationOccurred(.success)

        // Fetch MapKit transit alternatives in the background.
        // Runs AFTER primary trip is shown so UVA bus results are instant.
        await fetchTransitAlternatives(
            origin: origin,
            destination: destination,
            uvaBusMinutes: trip.totalMinutes
        )
    }

    /// Fetch alternative transit routes (CAT, JAUNT, walking) from Apple MapKit.
    ///
    /// If a non-UVA transit option is faster, updates the planned trip's
    /// choice reason and fallback summary to nudge the user.
    private func fetchTransitAlternatives(
        origin: CLLocationCoordinate2D,
        destination: PlaceResult,
        uvaBusMinutes: Int
    ) async {
        let alternatives = await mapKitDirections.fetchAlternatives(
            origin: origin,
            destination: destination.coordinate,
            uvaBusMinutes: uvaBusMinutes
        )

        transitAlternatives = alternatives

        // If an external transit option beats the UVA bus, re-wrap the trip
        // with an updated choice reason so the badge highlights it.
        guard let fastest = alternatives.first(where: { $0.provider != .walking && $0.provider != .uvaBus }),
              fastest.isFasterThanUVABus,
              let current = plannedTrip else { return }

        let providerLabel = fastest.lineName.map { "\(fastest.provider.displayName) \($0)" } ?? fastest.provider.displayName
        plannedTrip = PlannedTrip(
            id: current.id,
            steps: current.steps,
            totalMinutes: current.totalMinutes,
            departureSummary: current.departureSummary,
            arrivalSummary: current.arrivalSummary,
            fallbackSummary: "\(providerLabel) may be faster (\(fastest.totalMinutes) min). Tap below to open in Apple Maps.",
            destinationName: current.destinationName,
            destinationCoordinate: current.destinationCoordinate,
            choiceReason: .externalTransitFaster,
            activeBusCount: current.activeBusCount,
            etaConfidence: current.etaConfidence,
            transitAlternatives: alternatives
        )
        logger.info("\(providerLabel) is faster: \(fastest.totalMinutes) min vs UVA bus \(uvaBusMinutes) min")
    }

    private func extractPreferredRouteName(from query: String) -> String? {
        let normalized = DestinationResolver.normalizedSearchText(query)
        let routeNames = ["orange", "gold", "green", "silver", "purple", "health", "fontaine", "night pilot", "night", "pilot"]
        return routeNames.first { routeName in
            normalized.contains(routeName)
        }
    }








    
    /// Request location permission from user
    func requestLocationPermission() async {
        _ = await locationManager.requestAuthorization()
    }
    
    /// Clear the selected location when user edits search
    func clearSelection() {
        selectedLocation = nil
    }

    private func buildTransitSnapshot() -> TransitSnapshot {
        TransitSnapshotBuilder.build(stops: stops, routes: availableRoutes, vehicles: vehicles)
    }

    /// Cached routing engine — rebuilt only when preferences change.
    private var _engine: RoutingEngine?
    private var _lastWalkingSpeed: WalkingSpeed?
    private var _lastMaxWalkingMinutes: Int?

    private var engine: RoutingEngine {
        get {
            let prefs = UserPreferences.shared
            if _engine == nil
                || _lastWalkingSpeed != prefs.walkingSpeed
                || _lastMaxWalkingMinutes != prefs.maxWalkingMinutes {
                _engine = RoutingEngine(
                    mlPredictor: mlPredictor,
                    walkingSpeed: prefs.walkingSpeed,
                    maxWalkingMinutes: prefs.maxWalkingMinutes
                )
                _lastWalkingSpeed = prefs.walkingSpeed
                _lastMaxWalkingMinutes = prefs.maxWalkingMinutes
            }
            return _engine!
        }
    }


}

struct TripPlannerView: View {
    @State private var viewModel = TripPlannerViewModel()
    @FocusState private var isSearchFocused: Bool

    // Tips
    private let searchTip = SearchDestinationTip()
    private let trackTripTip = TrackTripTip()
    private let pullToRefreshTip = PullToRefreshTip()

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 20) {
                    // Show active routes info
                    if !viewModel.availableRoutes.isEmpty {
                        routesInfoSection
                    }

                    searchSection

                    TipView(pullToRefreshTip)

                    if let error = viewModel.errorMessage {
                        errorView(error)
                    }

                    if let trip = viewModel.plannedTrip {
                        tripResultView(trip)
                    } else if !viewModel.isSearching && viewModel.searchQuery.isEmpty {
                        emptyStateView
                    }
                }
                .padding()
            }
            .navigationTitle("Plan Trip")
            .navigationBarTitleDisplayMode(.inline)
            .refreshable {
                await viewModel.loadTransitData()
            }
            .onChange(of: viewModel.plannedTrip?.id) {
                // Donate tip events when a trip is planned
                if viewModel.plannedTrip != nil {
                    TrackTripTip.tripPlanned.sendDonation()
                    WalkingSpeedTip.firstTripCompleted.sendDonation()
                }
            }
        }
        .task {
            await viewModel.loadTransitData()
        }
    }

    private var routesInfoSection: some View {
        let activeRoutes = viewModel.availableRoutes.filter { $0.isActive }
        let activeVehicles = viewModel.vehicles.count

        return VStack(alignment: .leading, spacing: 8) {
            HStack {
                Label("\(activeRoutes.count) Active Routes", systemImage: "bus")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)

                Spacer()

                Label("\(activeVehicles) Buses", systemImage: "bolt.car")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }

            HStack {
                Label(viewModel.mlStatus, systemImage: viewModel.mlPredictor.isModelAvailable ? "brain" : "gearshape")
                    .font(.caption2)
                    .foregroundStyle(viewModel.mlPredictor.isModelAvailable ? .green : .orange)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(viewModel.mlPredictor.isModelAvailable ? Color.green.opacity(0.1) : Color.orange.opacity(0.1))
                    .clipShape(Capsule())
                Spacer()
            }

            FlowLayout(spacing: 8) {
                ForEach(activeRoutes.prefix(5)) { route in
                    RouteBadge(route: route)
                }
            }
        }
        .padding()
        .background(Color(.secondarySystemBackground))
        .clipShape(RoundedRectangle(cornerRadius: 12))
    }

    private var searchSection: some View {
        VStack(spacing: 0) {
            // Location status bar
            locationStatusBar
            
            // Search field — suggestions float as an overlay so the
            // button never shifts position (fixing tap-miss on layout
            // changes when the suggestion list appears / disappears).
            HStack(spacing: 12) {
                Image(systemName: "magnifyingglass")
                    .foregroundStyle(.secondary)

                TextField("Where to?", text: .init(
                    get: { viewModel.searchQuery },
                    set: { newValue in
                        viewModel.updateSearchQuery(newValue)
                        viewModel.clearSelection()
                        // Dismiss search tip once user starts typing
                        if !newValue.isEmpty {
                            searchTip.invalidate(reason: .actionPerformed)
                        }
                    }
                ))
                    .focused($isSearchFocused)
                    .submitLabel(.search)
                    .popoverTip(searchTip, arrowEdge: .top)
                    .onSubmit {
                        viewModel.searchService.clearSuggestions()
                        Task { await viewModel.planTrip() }
                    }

                if !viewModel.searchQuery.isEmpty {
                    Button(action: {
                        viewModel.searchQuery = ""
                        viewModel.searchService.clearSuggestions()
                    }) {
                        Image(systemName: "xmark.circle.fill")
                            .foregroundStyle(.secondary)
                    }
                }

                if viewModel.isSearching || viewModel.isSearchingLocations {
                    ProgressView()
                        .scaleEffect(0.8)
                }
            }
            .padding()
            .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 16))
            .overlay(alignment: .bottom) {
                // Suggestions float below the search bar via an
                // alignment-guide trick: the dropdown's top edge
                // anchors to the search bar's bottom edge.
                if viewModel.showSuggestions && isSearchFocused {
                    suggestionsList
                        .alignmentGuide(.bottom) { d in d[.top] }
                        .transition(.opacity.combined(with: .move(edge: .top)))
                } else if viewModel.showNoResults && isSearchFocused {
                    noResultsView
                        .alignmentGuide(.bottom) { d in d[.top] }
                        .transition(.opacity)
                } else if viewModel.searchQuery.isEmpty && isSearchFocused && !UserPreferences.shared.recentDestinations.isEmpty {
                    recentDestinationsList
                        .alignmentGuide(.bottom) { d in d[.top] }
                        .transition(.opacity.combined(with: .move(edge: .top)))
                }
            }
            .zIndex(1)

            Button {
                isSearchFocused = false
                viewModel.searchService.clearSuggestions()
                UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                Task { await viewModel.planTrip() }
            } label: {
                HStack {
                    Image(systemName: viewModel.willUseLocation ? "bus.fill" : "location.slash.fill")
                    Text(viewModel.willUseLocation ? "Find Best Route" : "Find Route (No Location)")
                }
                .font(.headline)
                .foregroundStyle(.white)
                .frame(maxWidth: .infinity)
                .padding()
                .background(viewModel.willUseLocation ? Color.orange : Color.orange.opacity(0.7), in: RoundedRectangle(cornerRadius: 16))
            }
            .disabled(viewModel.isSearching)
            .accessibilityLabel(viewModel.willUseLocation ? "Find best bus route" : "Find route without location")
            .accessibilityHint("Plans a trip to your entered destination")
            .padding(.top, 12)

            // Show resolved destination when search was snapped to a transit stop
            if let resolved = viewModel.resolvedDestinationName {
                HStack(spacing: 6) {
                    Image(systemName: "mappin.circle.fill")
                        .foregroundStyle(.orange)
                    Text("Resolved as:")
                        .foregroundStyle(.secondary)
                    Text(resolved)
                        .fontWeight(.medium)
                }
                .font(.caption)
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
                .background(.orange.opacity(0.1), in: RoundedRectangle(cornerRadius: 8))
                .transition(.opacity.combined(with: .move(edge: .top)))
            }
        }
    }
    
    private var suggestionsList: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                // Known UVA destinations first (instant, no network)
                if !viewModel.knownDestinationMatches.isEmpty {
                    ForEach(viewModel.knownDestinationMatches.prefix(3)) { dest in
                        KnownDestinationRow(destination: dest)
                            .contentShape(Rectangle())
                            .onTapGesture {
                                viewModel.selectKnownDestination(dest)
                                isSearchFocused = false
                            }

                        Divider().padding(.leading, 44)
                    }
                }

                // Then Apple Maps suggestions
                ForEach(viewModel.suggestions) { suggestion in
                    SuggestionRow(suggestion: suggestion)
                        .contentShape(Rectangle())
                        .onTapGesture {
                            viewModel.selectSuggestion(suggestion)
                            isSearchFocused = false
                        }
                    
                    if suggestion.id != viewModel.suggestions.last?.id {
                        Divider()
                            .padding(.leading, 44)
                    }
                }
            }
        }
        .frame(maxHeight: 300)
        .background(Color(.systemBackground))
        .clipShape(RoundedRectangle(cornerRadius: 12))
        .shadow(color: .black.opacity(0.1), radius: 8, y: 4)
        .padding(.top, 4)
    }
    
    private var recentDestinationsList: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text("Recent")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer()
                Button("Clear") {
                    UserPreferences.shared.clearRecentDestinations()
                }
                .font(.caption)
                .foregroundStyle(.orange)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 8)

            ForEach(UserPreferences.shared.recentDestinations.prefix(5)) { recent in
                Button {
                    viewModel.searchQuery = recent.name
                    isSearchFocused = false
                    Task { await viewModel.planTrip() }
                } label: {
                    HStack(spacing: 12) {
                        Image(systemName: "clock.arrow.circlepath")
                            .foregroundStyle(.secondary)
                            .frame(width: 24)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(recent.name)
                                .font(.subheadline)
                                .foregroundStyle(.primary)
                            if !recent.subtitle.isEmpty {
                                Text(recent.subtitle)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }
                        Spacer()
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 10)
                }
            }
        }
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 12))
        .shadow(color: .black.opacity(0.1), radius: 8, y: 4)
        .padding(.top, 4)
    }

    private var noResultsView: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass")
                .foregroundStyle(.secondary)
            Text("No results found. Try a different search.")
                .font(.subheadline)
                .foregroundStyle(.secondary)
        }
        .padding()
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(.systemBackground))
        .clipShape(RoundedRectangle(cornerRadius: 12))
        .shadow(color: .black.opacity(0.1), radius: 8, y: 4)
        .padding(.top, 4)
    }

    private var locationStatusBar: some View {
        HStack(spacing: 8) {
            Image(systemName: locationIcon)
                .foregroundStyle(locationColor)
            
            Text(viewModel.locationStatus.displayText)
                .font(.caption)
                .foregroundStyle(.secondary)
            
            Spacer()
            
            if case .notDetermined = viewModel.locationStatus {
                Button("Enable") {
                    Task { await viewModel.requestLocationPermission() }
                }
                .font(.caption.bold())
                .foregroundStyle(.orange)
            }
            
            Toggle("", isOn: $viewModel.useCurrentLocation)
                .toggleStyle(.switch)
                .disabled(!viewModel.hasUserLocation)
                .scaleEffect(0.8)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(locationColor.opacity(0.1), in: RoundedRectangle(cornerRadius: 8))
    }
    
    private var locationIcon: String {
        switch viewModel.locationStatus {
        case .authorized:
            return "location.fill"
        case .denied, .restricted:
            return "location.slash.fill"
        case .notDetermined:
            return "location.circle"
        }
    }
    
    private var locationColor: Color {
        switch viewModel.locationStatus {
        case .authorized:
            return .green
        case .denied, .restricted:
            return .orange
        case .notDetermined:
            return .secondary
        }
    }

    private func errorView(_ message: String) -> some View {
        Label(message, systemImage: "exclamationmark.triangle")
            .font(.subheadline)
            .foregroundStyle(.orange)
            .padding()
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color.orange.opacity(0.1), in: RoundedRectangle(cornerRadius: 12))
    }

    private func tripResultView(_ trip: PlannedTrip) -> some View {
        VStack(spacing: 16) {
            HStack {
                VStack(alignment: .leading, spacing: 4) {
                    Text(trip.destinationName)
                        .font(.title3.bold())
                    HStack(spacing: 4) {
                        Text("\(trip.totalMinutes) min total")
                        if viewModel.willUseLocation {
                            Image(systemName: "location.fill")
                                .font(.caption2)
                                .foregroundStyle(.green)
                        }
                    }
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                }
                Spacer()
                Image(systemName: "mappin.circle.fill")
                    .font(.title2)
                    .foregroundStyle(.orange)
            }

            // Route explanation badge
            RouteExplanationBadge(trip: trip)

            Divider()

            VStack(spacing: 12) {
                ForEach(trip.steps) { step in
                    TripStepRow(step: step)
                }
            }

            if !trip.fallbackSummary.isEmpty {
                Label(trip.fallbackSummary, systemImage: "info.circle")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .padding(.top, 8)
            }

            // Transit alternatives (CAT, JAUNT, etc.) from Apple MapKit
            if !viewModel.transitAlternatives.isEmpty {
                TransitAlternativesCard(
                    alternatives: viewModel.transitAlternatives,
                    uvaBusMinutes: trip.totalMinutes,
                    destination: trip.destinationCoordinate,
                    origin: trip.steps.first?.path.first ?? trip.destinationCoordinate
                )
                .transition(.opacity.combined(with: .move(edge: .bottom)))
                .animation(.easeInOut(duration: 0.3), value: viewModel.transitAlternatives.count)
            }

            // Live Activity tracking button
            if trip.steps.contains(where: { $0.kind == .ride }) {
                Divider()
                trackTripButton(trip)
                    .popoverTip(trackTripTip, arrowEdge: .top)
            }
        }
        .padding()
        .background(Color(.systemBackground))
        .clipShape(RoundedRectangle(cornerRadius: 20))
        .shadow(color: .black.opacity(0.1), radius: 8)
    }

    @ViewBuilder
    private func trackTripButton(_ trip: PlannedTrip) -> some View {
        let activityManager = ActivityManager.shared
        if activityManager.isTracking {
            VStack(spacing: 8) {
                // Phase indicator
                HStack(spacing: 8) {
                    Image(systemName: activityManager.currentPhase.sfSymbol)
                        .foregroundStyle(.orange)
                    Text(activityManager.currentPhase.label)
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                    Spacer()
                }

                HStack(spacing: 8) {
                    // Advance phase (demo / debug)
                    Button {
                        Task { await activityManager.advancePhase() }
                    } label: {
                        Label("Next Phase", systemImage: "forward.fill")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.white)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 10)
                            .background(.orange.gradient, in: RoundedRectangle(cornerRadius: 12))
                    }

                    // Stop tracking
                    Button {
                        Task { await activityManager.endTrip() }
                    } label: {
                        Label("Stop", systemImage: "stop.circle.fill")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.white)
                            .padding(.vertical, 10)
                            .padding(.horizontal, 16)
                            .background(.red.gradient, in: RoundedRectangle(cornerRadius: 12))
                    }
                }
            }
        } else if activityManager.isAvailable {
            Button {
                activityManager.startTrip(trip)
            } label: {
                HStack(spacing: 8) {
                    Image(systemName: "location.circle.fill")
                    Text("Track Trip")
                    Text("\u{2022} Live Activity")
                        .font(.caption)
                        .foregroundStyle(.white.opacity(0.7))
                }
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.white)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 10)
                .background(.orange.gradient, in: RoundedRectangle(cornerRadius: 12))
            }
        }
    }

    private var emptyStateView: some View {
        VStack(spacing: 16) {
            Image(systemName: viewModel.hasUserLocation ? "location.fill" : "bus.fill")
                .font(.system(size: 60))
                .foregroundStyle(viewModel.hasUserLocation ? .green.opacity(0.6) : .orange.opacity(0.6))

            Text("Plan Your Trip")
                .font(.title2.bold())

            Group {
                if viewModel.stops.isEmpty {
                    Text("Loading UVA transit data...")
                } else if viewModel.hasUserLocation {
                    Text("Using your current location to find the best bus route.")
                } else {
                    Text("Enter a destination to find the best bus route around UVA.\nEnable location access for personalized results.")
                }
            }
            .font(.subheadline)
            .foregroundStyle(.secondary)
            .multilineTextAlignment(.center)

            if viewModel.stops.isEmpty {
                ProgressView()
                    .padding(.top, 8)
            } else {
                VStack(alignment: .leading, spacing: 8) {
                    Text("Try destinations like:")
                        .font(.caption)
                        .foregroundStyle(.secondary)

                    ForEach(["Downtown Mall", "Barracks Road", "Scott Stadium", "University Hospital"], id: \.self) { suggestion in
                        Button {
                            viewModel.searchQuery = suggestion
                            Task { await viewModel.planTrip() }
                        } label: {
                            Label(suggestion, systemImage: "arrow.right.circle")
                                .font(.subheadline)
                        }
                        .foregroundStyle(.orange)
                    }
                }
                .padding(.top, 8)
            }
        }
        .padding(40)
    }
}

// MARK: - Suggestion Row

/// Row for a known UVA destination (shown with a mortarboard icon).
struct KnownDestinationRow: View {
    let destination: UVADestinations.KnownDestination

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: "graduationcap.fill")
                .font(.body)
                .foregroundStyle(.orange)
                .frame(width: 32)

            VStack(alignment: .leading, spacing: 2) {
                Text(destination.name)
                    .font(.subheadline.weight(.medium))
                Text(destination.subtitle)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Spacer()

            if destination.nearestStopID != nil {
                Image(systemName: "bus.fill")
                    .font(.caption)
                    .foregroundStyle(.green)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
    }
}

struct SuggestionRow: View {
    let suggestion: LocationSuggestion
    
    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: "mappin.circle.fill")
                .font(.title2)
                .foregroundStyle(.orange.opacity(0.7))
            
            VStack(alignment: .leading, spacing: 2) {
                Text(suggestion.title)
                    .font(.subheadline)
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                
                Text(suggestion.subtitle)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            
            Spacer()
            
            Image(systemName: "chevron.right")
                .font(.caption)
                .foregroundStyle(.tertiary)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .background(Color(.systemBackground))
    }
}

// MARK: - Route Badge

struct RouteBadge: View {
    let route: TranslocRoute

    var body: some View {
        Text(route.shortName)
            .font(.caption.bold())
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(Color(hex: route.color)?.opacity(0.2) ?? Color.orange.opacity(0.2))
            .foregroundStyle(Color(hex: route.color) ?? .orange)
            .clipShape(Capsule())
    }
}

// MARK: - Flow Layout

struct FlowLayout: Layout {
    var spacing: CGFloat = 8

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let result = FlowResult(in: proposal.width ?? 0, subviews: subviews, spacing: spacing)
        return result.size
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let result = FlowResult(in: bounds.width, subviews: subviews, spacing: spacing)
        for (index, subview) in subviews.enumerated() {
            subview.place(at: CGPoint(x: bounds.minX + result.positions[index].x,
                                      y: bounds.minY + result.positions[index].y),
                         proposal: .unspecified)
        }
    }

    struct FlowResult {
        var size: CGSize = .zero
        var positions: [CGPoint] = []

        init(in maxWidth: CGFloat, subviews: Subviews, spacing: CGFloat) {
            var x: CGFloat = 0
            var y: CGFloat = 0
            var rowHeight: CGFloat = 0

            for subview in subviews {
                let size = subview.sizeThatFits(.unspecified)

                if x + size.width > maxWidth && x > 0 {
                    x = 0
                    y += rowHeight + spacing
                    rowHeight = 0
                }

                positions.append(CGPoint(x: x, y: y))
                rowHeight = max(rowHeight, size.height)
                x += size.width + spacing

                self.size.width = max(self.size.width, x)
            }

            self.size.height = y + rowHeight
        }
    }
}

// MARK: - Main Tab View

struct ContentView: View {
    var body: some View {
        TabView {
            TripPlannerView()
                .tabItem {
                    Label("Plan", systemImage: "mappin.and.ellipse")
                }

            AskView()
                .tabItem {
                    Label("Ask", systemImage: "apple.intelligence")
                }

            TransitMapView()
                .tabItem {
                    Label("Live Map", systemImage: "map.fill")
                }

            SettingsView()
                .tabItem {
                    Label("Settings", systemImage: "gearshape.fill")
                }
        }
        .tint(.orange)
    }
}

#Preview {
    ContentView()
}
