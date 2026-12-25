import AppKit
import Combine
import ServiceManagement

enum Mode: String, CaseIterable, Identifiable {
    case manual, schedule
    var id: String { rawValue }
    var title: String { self == .manual ? "Manual" : "Schedule" }
}

struct Preset: Identifiable {
    let name: String
    let kelvin: Double
    var id: String { name }

    static let all: [Preset] = [
        Preset(name: "Daylight", kelvin: 6500),
        Preset(name: "Halogen", kelvin: 3400),
        Preset(name: "Lamp", kelvin: 2700),
        Preset(name: "Candle", kelvin: 1900),
        Preset(name: "Ember", kelvin: 1200),
        Preset(name: "Deep Red", kelvin: 800),
        Preset(name: "Crimson", kelvin: 500),
    ]
}

enum SchedulePhase {
    case day, warming, night
}

/// Holds the settings, works out what the screen should look like right now,
/// and keeps the displays there.
@MainActor
final class Engine: ObservableObject {
    static let shared = Engine()

    @Published var enabled: Bool { didSet { save(); syncHardware(); retarget(animated: true) } }
    @Published var mode: Mode { didSet { save(); retarget(animated: true) } }
    /// Manual warmth in Kelvin.
    @Published var warmth: Double { didSet { save(); retarget(animated: animateNextChange) } }
    /// Software brightness, 0.1...1.
    @Published var brightness: Double { didSet { save(); retarget(animated: animateNextChange) } }
    @Published var dayKelvin: Double { didSet { save(); retarget(animated: false) } }
    @Published var nightKelvin: Double { didSet { save(); retarget(animated: false) } }
    /// Schedule times, in minutes after midnight.
    @Published var eveningStart: Int { didSet { save(); retarget(animated: true) } }
    @Published var nightFull: Int { didSet { save(); retarget(animated: true) } }
    @Published var morning: Int { didSet { save(); retarget(animated: true) } }
    /// What is on screen right now.
    @Published private(set) var currentKelvin: Double = ColorTemperature.neutral
    @Published private(set) var launchAtLogin: Bool = false
    /// Hold the backlight at full and do all dimming in software.
    @Published private(set) var flickerFree: Bool
    /// Switch off the display's temporal dithering.
    @Published private(set) var antiDithering: Bool

    let flickerFreeAvailable: Bool
    let antiDitheringAvailable: Bool

    private let displays = DisplayController()
    private let defaults = UserDefaults.standard
    private var appliedKelvin = ColorTemperature.neutral
    private var appliedBrightness = 1.0
    private var animationTimer: Timer?
    private var keepAliveTimer: Timer?
    private var animateNextChange = false
    private var started = false
    private var previewing = false

    /// Backlight level to hand back when flicker-free releases its hold. Present only while holding.
    private var heldBacklight: Float? {
        get { defaults.object(forKey: "heldBacklight") as? Float }
        set {
            if let newValue { defaults.set(newValue, forKey: "heldBacklight") }
            else { defaults.removeObject(forKey: "heldBacklight") }
        }
    }

    private init() {
        let d = UserDefaults.standard
        d.register(defaults: [
            "enabled": true,
            "mode": Mode.manual.rawValue,
            "warmth": ColorTemperature.neutral,
            "brightness": 1.0,
            "dayKelvin": ColorTemperature.neutral,
            "nightKelvin": 1900.0,
            "eveningStart": 19 * 60,
            "nightFull": 22 * 60,
            "morning": 7 * 60,
            "flickerFree": false,
            "antiDithering": false,
        ])
        flickerFreeAvailable = Backlight.isAvailable
        antiDitheringAvailable = Dithering.isSupported
        enabled = d.bool(forKey: "enabled")
        mode = Mode(rawValue: d.string(forKey: "mode") ?? "") ?? .manual
        warmth = Self.clampKelvin(d.double(forKey: "warmth"))
        brightness = min(max(d.double(forKey: "brightness"), 0.1), 1)
        dayKelvin = Self.clampKelvin(d.double(forKey: "dayKelvin"))
        nightKelvin = Self.clampKelvin(d.double(forKey: "nightKelvin"))
        eveningStart = d.integer(forKey: "eveningStart")
        nightFull = d.integer(forKey: "nightFull")
        morning = d.integer(forKey: "morning")
        flickerFree = d.bool(forKey: "flickerFree") && flickerFreeAvailable
        antiDithering = d.bool(forKey: "antiDithering") && antiDitheringAvailable
        launchAtLogin = SMAppService.mainApp.status == .enabled
    }

    private static func clampKelvin(_ k: Double) -> Double {
        min(max(k, ColorTemperature.minimum), ColorTemperature.neutral)
    }

    // MARK: Lifecycle

    func start() {
        guard !started, !previewing else { return }
        started = true
        displays.captureBaselines()
        syncHardware()
        retarget(animated: false)

        // macOS drops gamma tables on wake and display changes, so re-apply.
        let timer = Timer(timeInterval: 5, repeats: true) { _ in
            MainActor.assumeIsolated { Engine.shared.keepAlive() }
        }
        RunLoop.main.add(timer, forMode: .common)
        keepAliveTimer = timer

        NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main
        ) { _ in
            MainActor.assumeIsolated { Engine.shared.displaysChanged() }
        }
        let workspace = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.didWakeNotification, NSWorkspace.screensDidWakeNotification] {
            workspace.addObserver(forName: name, object: nil, queue: .main) { _ in
                MainActor.assumeIsolated { Engine.shared.keepAlive() }
            }
        }
    }

    /// Hands the display back exactly as it was found.
    func stop() {
        guard started else { return }
        started = false
        animationTimer?.invalidate()
        keepAliveTimer?.invalidate()
        if let held = heldBacklight {
            Backlight.set(held)
            heldBacklight = nil
        }
        if antiDithering { Dithering.setDithering(true) }
        displays.restore()
    }

    private func displaysChanged() {
        displays.captureBaselines()
        displays.apply(kelvin: appliedKelvin, brightness: appliedBrightness)
        syncHardware()
    }

    private func keepAlive() {
        retarget(animated: true)
        displays.apply(kelvin: appliedKelvin, brightness: appliedBrightness)
        syncHardware()
    }

    // MARK: Hardware features

    /// Brings the backlight hold and the dithering switch in line with the settings.
    /// Cheap enough to call on every keep-alive tick; it only writes when something drifted.
    private func syncHardware() {
        guard started else { return }

        if enabled && flickerFree && flickerFreeAvailable {
            if let level = Backlight.level() {
                if heldBacklight == nil { heldBacklight = level }
                if level < 0.995 { Backlight.set(1) }
            }
        } else if let held = heldBacklight {
            Backlight.set(held)
            heldBacklight = nil
        }

        if antiDitheringAvailable {
            let wantDithering = !(enabled && antiDithering)
            if Dithering.isDithering() != wantDithering {
                Dithering.setDithering(wantDithering)
            }
        }
    }

    func setFlickerFree(_ on: Bool) {
        guard flickerFreeAvailable, on != flickerFree else { return }
        animateNextChange = false
        if on {
            // Start at roughly the brightness the backlight was giving, now produced in software.
            let level = Double(Backlight.level() ?? 1)
            defaults.set(brightness, forKey: "brightnessBeforeFlickerFree")
            flickerFree = true
            defaults.set(true, forKey: "flickerFree")
            brightness = min(max(brightness * level, 0.1), 1)
        } else {
            flickerFree = false
            defaults.set(false, forKey: "flickerFree")
            let before = defaults.object(forKey: "brightnessBeforeFlickerFree") as? Double
            brightness = min(max(before ?? 1, 0.1), 1)
        }
        syncHardware()
    }

    func setAntiDithering(_ on: Bool) {
        guard antiDitheringAvailable, on != antiDithering else { return }
        antiDithering = on
        defaults.set(on, forKey: "antiDithering")
        syncHardware()
    }

    // MARK: Targets

    /// Sets manual warmth with a smooth fade (used by presets).
    func selectPreset(_ preset: Preset) {
        animateNextChange = true
        warmth = preset.kelvin
        animateNextChange = false
    }

    private func target() -> (kelvin: Double, brightness: Double) {
        guard enabled else { return (ColorTemperature.neutral, 1) }
        switch mode {
        case .manual: return (warmth, brightness)
        case .schedule: return (scheduledKelvin(at: Date()), brightness)
        }
    }

    static func minutes(of date: Date) -> Double {
        let c = Calendar.current.dateComponents([.hour, .minute, .second], from: date)
        return Double((c.hour ?? 0) * 60 + (c.minute ?? 0)) + Double(c.second ?? 0) / 60
    }

    private func schedulePosition(_ minutes: Double) -> (phase: SchedulePhase, progress: Double) {
        func since(_ m: Double) -> Double {
            (m - Double(eveningStart) + 1440).truncatingRemainder(dividingBy: 1440)
        }
        let rampEnd = since(Double(nightFull))
        let nightEnd = since(Double(morning))
        let position = since(minutes)
        if position < rampEnd, rampEnd > 0 { return (.warming, position / rampEnd) }
        if position < nightEnd { return (.night, 1) }
        return (.day, 0)
    }

    func schedulePhase(at date: Date) -> SchedulePhase {
        schedulePosition(Self.minutes(of: date)).phase
    }

    /// Day warmth until evening start, a gradual ramp to night warmth, then held until morning.
    func scheduledKelvin(minutes: Double) -> Double {
        let (phase, t) = schedulePosition(minutes)
        switch phase {
        case .day: return dayKelvin
        case .night: return nightKelvin
        case .warming:
            // Interpolate in mireds (1/K), which is closer to how the change is perceived.
            let mired = (1 / dayKelvin) + ((1 / nightKelvin) - (1 / dayKelvin)) * t
            return 1 / mired
        }
    }

    func scheduledKelvin(at date: Date) -> Double {
        scheduledKelvin(minutes: Self.minutes(of: date))
    }

    private func retarget(animated: Bool) {
        guard started else { return }
        let goal = target()
        if !animated {
            animationTimer?.invalidate()
            animationTimer = nil
            set(kelvin: goal.kelvin, brightness: goal.brightness)
            return
        }
        guard animationTimer == nil else { return }
        guard abs(goal.kelvin - appliedKelvin) > 1 || abs(goal.brightness - appliedBrightness) > 0.002 else {
            return
        }
        let timer = Timer(timeInterval: 1.0 / 30, repeats: true) { _ in
            MainActor.assumeIsolated { Engine.shared.animationStep() }
        }
        RunLoop.main.add(timer, forMode: .common)
        animationTimer = timer
    }

    private func animationStep() {
        let goal = target()
        let ease = 0.12
        let mired = (1 / appliedKelvin) + ((1 / goal.kelvin) - (1 / appliedKelvin)) * ease
        var kelvin = 1 / mired
        var level = appliedBrightness + (goal.brightness - appliedBrightness) * ease
        let closeKelvin = abs(kelvin - goal.kelvin) < max(2, goal.kelvin * 0.004)
        let closeLevel = abs(level - goal.brightness) < 0.004
        if closeKelvin { kelvin = goal.kelvin }
        if closeLevel { level = goal.brightness }
        set(kelvin: kelvin, brightness: level)
        if closeKelvin && closeLevel {
            animationTimer?.invalidate()
            animationTimer = nil
        }
    }

    private func set(kelvin: Double, brightness: Double) {
        appliedKelvin = kelvin
        appliedBrightness = brightness
        displays.apply(kelvin: kelvin, brightness: brightness)
        let rounded = (kelvin / 10).rounded() * 10
        if rounded != currentKelvin { currentKelvin = rounded }
    }

    // MARK: Persistence

    private func save() {
        guard !previewing else { return }
        defaults.set(enabled, forKey: "enabled")
        defaults.set(mode.rawValue, forKey: "mode")
        defaults.set(warmth, forKey: "warmth")
        defaults.set(brightness, forKey: "brightness")
        defaults.set(dayKelvin, forKey: "dayKelvin")
        defaults.set(nightKelvin, forKey: "nightKelvin")
        defaults.set(eveningStart, forKey: "eveningStart")
        defaults.set(nightFull, forKey: "nightFull")
        defaults.set(morning, forKey: "morning")
    }

    func setLaunchAtLogin(_ on: Bool) {
        do {
            if on {
                try SMAppService.mainApp.register()
            } else {
                try SMAppService.mainApp.unregister()
            }
        } catch {
            NSLog("Ember: launch at login failed: \(error.localizedDescription)")
        }
        launchAtLogin = SMAppService.mainApp.status == .enabled
    }

    // MARK: Preview

    /// Fills in sample values for rendering the menu to an image. Touches neither
    /// the display nor the saved settings.
    func loadPreview(mode: Mode) {
        previewing = true
        self.mode = mode
        enabled = true
        warmth = 2700
        brightness = 0.8
        dayKelvin = 6500
        nightKelvin = 1900
        flickerFree = true
        antiDithering = false
        currentKelvin = mode == .manual ? 2700 : (scheduledKelvin(at: Date()) / 10).rounded() * 10
    }
}
