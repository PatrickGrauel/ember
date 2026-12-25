import CoreGraphics
import Foundation

/// Converts a colour temperature into per-channel multipliers.
enum ColorTemperature {
    static let neutral = 6500.0
    static let minimum = 500.0

    /// Blackbody approximation (Tanner Helland's curve fit), 0...1 per channel.
    private static func raw(_ kelvin: Double) -> (r: Double, g: Double, b: Double) {
        let t = kelvin / 100
        let r = t <= 66 ? 255 : 329.698727446 * pow(t - 60, -0.1332047592)
        let g = t <= 66
            ? 99.4708025861 * log(t) - 161.1195681661
            : 288.1221695283 * pow(t - 60, -0.0755148492)
        let b: Double
        if t >= 66 {
            b = 255
        } else if t <= 19 {
            b = 0
        } else {
            b = 138.5177312231 * log(t - 10) - 305.0447927307
        }
        func unit(_ v: Double) -> Double { min(max(v, 0), 255) / 255 }
        return (unit(r), unit(g), unit(b))
    }

    /// Multipliers relative to 6500K, so 6500K leaves the screen untouched.
    static func multipliers(kelvin: Double) -> (r: Double, g: Double, b: Double) {
        guard kelvin < neutral else { return (1, 1, 1) }
        let k = max(kelvin, minimum)
        let x = raw(k)
        let n = raw(neutral)
        return (min(1, x.r / n.r), min(1, x.g / n.g), min(1, x.b / n.b))
    }
}

/// Applies warmth and brightness by scaling each display's gamma table.
/// macOS restores the original tables automatically when the process exits.
final class DisplayController {
    private struct Baseline {
        var r: [CGGammaValue]
        var g: [CGGammaValue]
        var b: [CGGammaValue]
    }

    private var baselines: [CGDirectDisplayID: Baseline] = [:]

    private func activeDisplays() -> [CGDirectDisplayID] {
        var count: UInt32 = 0
        guard CGGetActiveDisplayList(0, nil, &count) == .success, count > 0 else { return [] }
        var ids = [CGDirectDisplayID](repeating: 0, count: Int(count))
        guard CGGetActiveDisplayList(count, &ids, &count) == .success else { return [] }
        return Array(ids.prefix(Int(count)))
    }

    /// Resets every display to its calibrated profile and records that as the baseline.
    func captureBaselines() {
        CGDisplayRestoreColorSyncSettings()
        baselines.removeAll()
        for id in activeDisplays() {
            let capacity = CGDisplayGammaTableCapacity(id)
            guard capacity > 0 else { continue }
            var r = [CGGammaValue](repeating: 0, count: Int(capacity))
            var g = r
            var b = r
            var count: UInt32 = 0
            guard CGGetDisplayTransferByTable(id, capacity, &r, &g, &b, &count) == .success,
                  count > 0 else { continue }
            let n = Int(count)
            baselines[id] = Baseline(r: Array(r.prefix(n)), g: Array(g.prefix(n)), b: Array(b.prefix(n)))
        }
    }

    func apply(kelvin: Double, brightness: Double) {
        let displays = activeDisplays()
        if displays.contains(where: { baselines[$0] == nil }) {
            captureBaselines()
        }
        let m = ColorTemperature.multipliers(kelvin: kelvin)
        let level = min(max(brightness, 0.05), 1)
        let rs = CGGammaValue(m.r * level)
        let gs = CGGammaValue(m.g * level)
        let bs = CGGammaValue(m.b * level)
        for id in displays {
            guard let base = baselines[id] else { continue }
            let r = base.r.map { $0 * rs }
            let g = base.g.map { $0 * gs }
            let b = base.b.map { $0 * bs }
            CGSetDisplayTransferByTable(id, UInt32(r.count), r, g, b)
        }
    }

    func restore() {
        CGDisplayRestoreColorSyncSettings()
    }
}
