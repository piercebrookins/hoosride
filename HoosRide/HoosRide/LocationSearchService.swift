import Foundation
import MapKit
import Observation
import os.log

// MARK: - Search Result

struct LocationSuggestion: Identifiable, Equatable {
    let id = UUID()
    let title: String
    let subtitle: String
    let completion: MKLocalSearchCompletion
    
    static func == (lhs: LocationSuggestion, rhs: LocationSuggestion) -> Bool {
        lhs.id == rhs.id
    }
}

struct LocationSearchResult: Sendable {
    let name: String
    let subtitle: String
    let coordinate: CLLocationCoordinate2D
    let mapItem: MKMapItem
}

// MARK: - Search Service

@MainActor
@Observable
final class LocationSearchService: NSObject {
    static let shared = LocationSearchService()
    
    // MARK: - Published State
    
    private(set) var suggestions: [LocationSuggestion] = []
    private(set) var isSearching = false
    private(set) var query: String = ""
    
    // Charlottesville region - tight bounds to keep results local
    private let charlottesvilleCenter = CLLocationCoordinate2D(latitude: 38.0356, longitude: -78.5034)
    private let maxDistanceMeters: CLLocationDistance = 15000 // 15km radius
    
    // MARK: - Private Properties
    
    private let completer = MKLocalSearchCompleter()
    private let logger = Logger(subsystem: "app.hoosride", category: "LocationSearch")
    private var searchTask: Task<Void, Never>?
    
    // MARK: - Initialization
    
    private override init() {
        super.init()
        completer.delegate = self
        // Tight region around Charlottesville/UVA
        let region = MKCoordinateRegion(
            center: charlottesvilleCenter,
            span: MKCoordinateSpan(latitudeDelta: 0.08, longitudeDelta: 0.08)
        )
        completer.region = region
        // Prioritize addresses and points of interest
        completer.resultTypes = [.address, .pointOfInterest]
    }
    
    // MARK: - Public Methods
    
    /// Update the search query and fetch suggestions
    func updateQuery(_ newQuery: String) {
        // Debounce the search
        searchTask?.cancel()
        
        query = newQuery
        
        guard !newQuery.isEmpty else {
            suggestions = []
            isSearching = false
            return
        }
        
        isSearching = true
        
        searchTask = Task {
            // Small delay to avoid too many requests while typing
            try? await Task.sleep(nanoseconds: 200_000_000) // 200ms
            
            guard !Task.isCancelled else { return }
            
            completer.queryFragment = newQuery
        }
    }
    
    /// Clear all suggestions
    func clearSuggestions() {
        suggestions = []
        query = ""
        completer.queryFragment = ""
        searchTask?.cancel()
    }
    
    /// Select a suggestion and get the full location details
    func selectSuggestion(_ suggestion: LocationSuggestion) async throws -> LocationSearchResult {
        let searchRequest = MKLocalSearch.Request(completion: suggestion.completion)
        // Use tight region around Charlottesville
        searchRequest.region = MKCoordinateRegion(
            center: charlottesvilleCenter,
            span: MKCoordinateSpan(latitudeDelta: 0.08, longitudeDelta: 0.08)
        )
        
        let search = MKLocalSearch(request: searchRequest)
        let response = try await search.start()
        
        guard let mapItem = response.mapItems.first else {
            throw GeocodingError.noMatch
        }
        
        let placemark = mapItem.placemark
        let name = placemark.name ?? suggestion.title
        let subtitle = [
            placemark.subLocality,
            placemark.locality,
            placemark.administrativeArea
        ].compactMap { $0 }.joined(separator: ", ")
        
        logger.info("Selected location: \(name) at \(placemark.coordinate.latitude), \(placemark.coordinate.longitude)")
        
        return LocationSearchResult(
            name: name,
            subtitle: subtitle.isEmpty ? suggestion.subtitle : subtitle,
            coordinate: placemark.coordinate,
            mapItem: mapItem
        )
    }
    
    /// Fallback geocoding when completer doesn't find results
    func geocodeQuery(_ query: String) async throws -> LocationSearchResult {
        let geocoder = CLGeocoder()
        let searchString = "\(query), Charlottesville, VA"
        
        let placemarks = try await geocoder.geocodeAddressString(searchString)
        
        guard let placemark = placemarks.first,
              let location = placemark.location else {
            throw GeocodingError.noMatch
        }
        
        let name = placemark.name ?? query
        let subtitle = [
            placemark.locality,
            placemark.administrativeArea
        ].compactMap { $0 }.joined(separator: ", ")
        
        // Create a dummy MKMapItem for consistency
        let mkPlacemark = MKPlacemark(placemark: placemark)
        let mapItem = MKMapItem(placemark: mkPlacemark)
        
        return LocationSearchResult(
            name: name,
            subtitle: subtitle,
            coordinate: location.coordinate,
            mapItem: mapItem
        )
    }
}

// MARK: - MKLocalSearchCompleterDelegate

extension LocationSearchService: MKLocalSearchCompleterDelegate {
    nonisolated func completerDidUpdateResults(_ completer: MKLocalSearchCompleter) {
        Task { @MainActor in
            // Filter results to local Charlottesville area
            // Heuristic: Keep results that mention VA, Virginia, Charlottesville, or Albemarle
            // OR don't mention obvious far-away places
            let localKeywords = ["charlottesville", "uva", "university of virginia", "albemarle", "crozet", "cville"]
            let virginiaIndicators = [", va", ",va", "virginia", "charlottesville", "albemarle"]
            
            var filteredResults: [LocationSuggestion] = []
            
            for completion in completer.results {
                let fullText = (completion.title + " " + completion.subtitle).lowercased()
                
                // Check if it's explicitly local
                let isLocal = localKeywords.contains { fullText.contains($0) }
                let isVirginia = virginiaIndicators.contains { fullText.contains($0) }
                
                // Filter out obvious far-away locations
                let farAwayIndicators = ["england", "uk", ", united kingdom", "sheffield", 
                                        "london,", "manchester,", "liverpool,", "birmingham,",
                                        "california", "new york, ny", "texas", "florida"]
                let isFarAway = farAwayIndicators.contains { fullText.contains($0) }
                
                // Keep if local/Virginia, or if no clear far-away indicator
                if isLocal || isVirginia || !isFarAway {
                    filteredResults.append(LocationSuggestion(
                        title: completion.title,
                        subtitle: completion.subtitle,
                        completion: completion
                    ))
                }
            }
            
            // Limit to top 8 results
            self.suggestions = Array(filteredResults.prefix(8))
            self.isSearching = false
            self.logger.debug("Found \(completer.results.count) raw suggestions, filtered to \(self.suggestions.count) for '\(self.query)'")
        }
    }
    
    nonisolated func completer(_ completer: MKLocalSearchCompleter, didFailWithError error: Error) {
        Task { @MainActor in
            self.logger.error("Search completer error: \(error.localizedDescription)")
            self.suggestions = []
            self.isSearching = false
        }
    }
}

// MARK: - Extensions


