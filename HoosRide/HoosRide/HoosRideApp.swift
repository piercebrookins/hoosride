import SwiftUI
import TipKit

@main
struct HoosRideApp: App {
    @UIApplicationDelegateAdaptor(AppDelegate.self) var appDelegate
    
    var body: some Scene {
        WindowGroup {
            ContentView()
                .task {
                    // Configure TipKit — tips display based on rules + events
                    try? Tips.configure([
                        .displayFrequency(.hourly)
                    ])
                }
        }
    }
}

// MARK: - App Delegate

class AppDelegate: NSObject, UIApplicationDelegate {
    func application(
        _ application: UIApplication,
        didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil
    ) -> Bool {
        // Initialize location manager early so it can check authorization status
        _ = LocationManager.shared
        return true
    }
}
