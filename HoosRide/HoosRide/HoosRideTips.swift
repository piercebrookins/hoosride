import Foundation
import TipKit

// ━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━
// MARK: - Tip Definitions
// ━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━

/// Tip: Try typing a UVA building name or alias.
struct SearchDestinationTip: Tip {
    static let searchCount = Event(id: "searchCount")

    var title: Text {
        Text("Try a UVA Building Name")
    }

    var message: Text? {
        Text("Type \"Rice\", \"AFC\", or \"Rotunda\" — HoosRide knows 25+ campus shortcuts.")
    }

    var image: Image? {
        Image(systemName: "building.columns")
    }

    var rules: [Rule] {
        // Show after the user has been on the plan tab but hasn't searched yet
        #Rule(Self.searchCount) { event in
            event.donations.count == 0
        }
    }
}

/// Tip: Track your trip with a Live Activity on your Lock Screen.
struct TrackTripTip: Tip {
    static let tripPlanned = Event(id: "tripPlanned")

    var title: Text {
        Text("Track This Trip")
    }

    var message: Text? {
        Text("Tap to start a Live Activity — see bus countdowns, get-off alerts, and arrival progress right on your Lock Screen and Dynamic Island.")
    }

    var image: Image? {
        Image(systemName: "location.circle.fill")
    }

    var rules: [Rule] {
        // Show only after the user plans their first trip
        #Rule(Self.tripPlanned) { event in
            event.donations.count >= 1
        }
    }

    var options: [TipOption] {
        MaxDisplayCount(2)
    }
}

/// Tip: Use the Live Map to see every bus in real time.
struct LiveMapTip: Tip {
    var title: Text {
        Text("Buses Move in Real Time")
    }

    var message: Text? {
        Text("Tap any bus to see its route, speed, and heading. Tap a stop to see which routes serve it.")
    }

    var image: Image? {
        Image(systemName: "map.fill")
    }

    var options: [TipOption] {
        MaxDisplayCount(1)
    }
}

/// Tip: Filter map routes to focus on the ones you care about.
struct MapFilterTip: Tip {
    static let mapViewed = Event(id: "mapViewed")

    var title: Text {
        Text("Filter Routes")
    }

    var message: Text? {
        Text("Tap to show only the routes you ride. Your favorites from Settings are highlighted.")
    }

    var image: Image? {
        Image(systemName: "line.3.horizontal.decrease.circle")
    }

    var rules: [Rule] {
        // Show after the user has viewed the map a couple of times
        #Rule(Self.mapViewed) { event in
            event.donations.count >= 2
        }
    }

    var options: [TipOption] {
        MaxDisplayCount(1)
    }
}

/// Tip: Adjust walking speed for better time estimates.
struct WalkingSpeedTip: Tip {
    static let firstTripCompleted = Event(id: "firstTripCompleted")

    var title: Text {
        Text("Adjust Your Walking Speed")
    }

    var message: Text? {
        Text("HoosRide estimates walk time to bus stops. Set your pace here so ETAs match your real speed.")
    }

    var image: Image? {
        Image(systemName: "figure.walk")
    }

    var rules: [Rule] {
        #Rule(Self.firstTripCompleted) { event in
            event.donations.count >= 1
        }
    }

    var options: [TipOption] {
        MaxDisplayCount(1)
    }
}

/// Tip: Pull down to refresh transit data.
struct PullToRefreshTip: Tip {
    var title: Text {
        Text("Pull to Refresh")
    }

    var message: Text? {
        Text("Pull down to get the latest bus positions and route status.")
    }

    var image: Image? {
        Image(systemName: "arrow.clockwise")
    }

    var options: [TipOption] {
        MaxDisplayCount(1)
    }
}
