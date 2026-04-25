import SwiftUI
import WidgetKit

@main
struct HoosRideWidgetBundle: WidgetBundle {
    var body: some Widget {
        // Home screen widgets
        NextBusWidget()
        RouteStatusWidget()
        NearbyBusesWidget()

        // Live Activity (Dynamic Island + Lock Screen)
        HoosRideLiveActivity()
    }
}
