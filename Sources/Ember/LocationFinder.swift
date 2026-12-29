import AppKit
import CoreLocation

/// Asks macOS roughly where the Mac is. Used only to work out sunrise and sunset, on this Mac.
@MainActor
final class LocationFinder: NSObject, CLLocationManagerDelegate {
    enum Access { case notAsked, allowed, refused }

    private let manager = CLLocationManager()
    var onPlace: ((Sun.Place) -> Void)?
    var onAccess: ((Access) -> Void)?

    override init() {
        super.init()
        manager.desiredAccuracy = kCLLocationAccuracyThreeKilometers
        manager.delegate = self
    }

    var access: Access {
        switch manager.authorizationStatus {
        case .notDetermined: return .notAsked
        case .denied, .restricted: return .refused
        default: return .allowed
        }
    }

    /// Shows the macOS permission prompt if it hasn't been answered yet.
    func ask() {
        if access == .notAsked { manager.requestWhenInUseAuthorization() } else { refresh() }
    }

    func refresh() {
        if access == .allowed { manager.requestLocation() }
    }

    static func openSettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_LocationServices") {
            NSWorkspace.shared.open(url)
        }
    }

    // Core Location calls back on the thread the manager was made on, which is the main one.
    nonisolated func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        MainActor.assumeIsolated {
            onAccess?(access)
            refresh()
        }
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        guard let coordinate = locations.last?.coordinate else { return }
        MainActor.assumeIsolated {
            // A tenth of a degree is under a minute of sun time; there is no need to keep more.
            onPlace?(Sun.Place(
                latitude: (coordinate.latitude * 10).rounded() / 10,
                longitude: (coordinate.longitude * 10).rounded() / 10))
        }
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
        NSLog("Ember: location unavailable: \(error.localizedDescription)")
    }
}
