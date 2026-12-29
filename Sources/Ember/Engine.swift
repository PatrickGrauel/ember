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
    case day, warming, night, easing
}

/// How flicker-free mode shares the brightness keys with macOS.
enum BacklightHold {
    static let tolerance: Float = 0.01

    /// Where the backlight is held. One key step below full, so that both brightness keys
    /// still move it and can be noticed. At full brightness there is nothing left to
    /// raise, so the backlight goes all the way up.
    static func rest(for brightness: Double) -> Float { brightness >= 0.999 ? 1 : 15.0 / 16 }

    static func brightness(_ current: Double, afterBacklightMovedFrom held: Float, to level: Float) -> Double {
        let moved = level - held
        guard abs(moved) > tolerance else { return current }
        return min(max(current + Double(moved), 0.1), 1)
    }
}

struct EveningChoice: Equatable {
    let share: Double
    let until: Date
}

/// Holds the settings, works out what the screen should look like right now,
/// and keeps the displays there.
@MainActor
final class Engine: ObservableObject {
    static let shared = Engine()
    /// How long the morning takes to go from night to day, in minutes.
    static let morningEase = 45.0

    @Published var enabled: Bool { didSet { save(); syncHardware(); retarget(animated: !flickerFree) } }
    @Published var mode: Mode { didSet { save(); retarget(animated: true); askForLocationOnce() } }
    /// Manual warmth in Kelvin.
    @Published var warmth: Double { didSet { save(); retarget(animated: animateNextChange) } }
    /// Software brightness by day, 0.1...1. Evening dimming takes a share of this; see `level`.
    @Published var brightness: Double {
        didSet {
            save()
            brightnessChanged()
        }
    }
    /// How bright the night is as a share of the day, 0.1...1. 1 means no evening dimming.
    @Published var nightShare: Double {
        didSet {
            save()
            eveningChoice = nil
            brightnessChanged()
        }
    }
    /// Set brightness from the levels the user tends to pick at each time of day.
    @Published private(set) var learning: Bool
    @Published private(set) var habits = Habits()
    @Published private(set) var habitsReady = false
    /// A brightness the user picked while Ember was in charge of it, as a share of the day
    /// brightness. It holds until the next evening or morning, so neither dimming nor
    /// learning ever pulls against the brightness keys.
    @Published private(set) var eveningChoice: EveningChoice? {
        didSet {
            guard !previewing else { return }
            defaults.set(eveningChoice?.share, forKey: "eveningChoiceShare")
            defaults.set(eveningChoice?.until, forKey: "eveningChoiceUntil")
        }
    }
    @Published var dayKelvin: Double { didSet { save(); retarget(animated: false) } }
    @Published var nightKelvin: Double { didSet { save(); retarget(animated: false) } }
    /// Schedule times, in minutes after midnight.
    @Published var eveningStart: Int { didSet { save(); retarget(animated: true) } }
    @Published var nightFull: Int { didSet { save(); retarget(animated: true) } }
    @Published var morning: Int { didSet { save(); retarget(animated: true) } }
    /// Take the start of warming and the return to day from sunset and sunrise.
    @Published var followSun: Bool { didSet { save(); retarget(animated: true) } }
    /// Warmth is off until this time. Brightness is left alone.
    @Published private(set) var pausedUntil: Date?
    /// Apps that get normal colours while they are in front.
    @Published private(set) var excludedApps: Set<String>
    @Published private(set) var frontApp: NSRunningApplication?
    @Published private(set) var shortcutsEnabled: Bool
    /// Whether the menu shows its settings page.
    @Published var settingsOpen = false
    @Published var look: Look { willSet { Theme.onGlass = newValue == .glass } didSet { save() } }
    /// Where the sun is worked out for: the Mac's location, or its time zone's main city.
    @Published private(set) var place: Sun.Place?
    @Published private(set) var locationAccess = LocationFinder.Access.notAsked
    /// What is on screen right now.
    @Published private(set) var currentKelvin: Double = ColorTemperature.neutral
    /// Brightness on screen right now, to the nearest percent.
    @Published private(set) var currentBrightness = 1.0
    @Published private(set) var launchAtLogin: Bool = false
    /// Hold the backlight near full and do all dimming in software.
    @Published private(set) var flickerFree: Bool
    /// Switch off the display's temporal dithering.
    @Published private(set) var antiDithering: Bool

    /// True from the very first launch until the setup guide has been finished or closed.
    private(set) var guidePending: Bool
    var guideOpen = false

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
    private var originalDitheringState: [Dithering.State]?
    private let shortcuts = Shortcuts()
    private let finder = LocationFinder()
    private var habitDayCache: (day: Date, times: (rise: Int, set: Int))?
    private var sunCache: (day: Date, times: (rise: Int, set: Int)?)?
    private var pendingBacklight: DispatchWorkItem?
    private var pendingChoice: (level: Double, date: Date, timer: DispatchWorkItem)?
    /// Learned brightness on its way to the curve, moved a little on every keep-alive tick.
    private var glide: Double?
    /// Where we last put the backlight. Movement is measured from here.
    private var heldAt: Float?
    /// Backlight changes before this are macOS settling after wake, not the user.
    private var ignoreBacklightUntil = Date.distantPast

    /// Backlight level when flicker-free took hold. Present only while holding, including
    /// after a crash, so the next launch knows it still has to let go.
    private var heldBacklight: Float? {
        get { defaults.object(forKey: "heldBacklight") as? Float }
        set {
            if let newValue { defaults.set(newValue, forKey: "heldBacklight") }
            else { defaults.removeObject(forKey: "heldBacklight") }
        }
    }

    private init() {
        let d = UserDefaults.standard
        // Settings are only written once something changes, so none at all means a first run.
        guidePending = d.bool(forKey: "guidePending") || d.object(forKey: "enabled") == nil
        d.register(defaults: [
            "enabled": true,
            "mode": Mode.manual.rawValue,
            "warmth": ColorTemperature.neutral,
            "brightness": 1.0,
            "nightShare": 0.6,
            "dayKelvin": ColorTemperature.neutral,
            "nightKelvin": 1900.0,
            "eveningStart": 19 * 60,
            "nightFull": 22 * 60,
            "morning": 7 * 60,
            "flickerFree": false,
            "antiDithering": false,
            "followSun": false,
            "shortcutsEnabled": true,
            "learning": true,
        ])
        flickerFreeAvailable = Backlight.isAvailable
        antiDitheringAvailable = Dithering.isSupported
        enabled = d.bool(forKey: "enabled")
        mode = Mode(rawValue: d.string(forKey: "mode") ?? "") ?? .manual
        warmth = Self.clampKelvin(d.double(forKey: "warmth"))
        brightness = min(max(d.double(forKey: "brightness"), 0.1), 1)
        nightShare = min(max(d.double(forKey: "nightShare"), 0.1), 1)
        if let share = d.object(forKey: "eveningChoiceShare") as? Double,
           let until = d.object(forKey: "eveningChoiceUntil") as? Date,
           until.addingTimeInterval(Self.morningEase * 60) > Date() {
            eveningChoice = EveningChoice(share: share, until: until)
        }
        dayKelvin = Self.clampKelvin(d.double(forKey: "dayKelvin"))
        nightKelvin = Self.clampKelvin(d.double(forKey: "nightKelvin"))
        eveningStart = d.integer(forKey: "eveningStart")
        nightFull = d.integer(forKey: "nightFull")
        morning = d.integer(forKey: "morning")
        flickerFree = d.bool(forKey: "flickerFree") && flickerFreeAvailable
        antiDithering = d.bool(forKey: "antiDithering") && antiDitheringAvailable
        followSun = d.bool(forKey: "followSun")
        let savedLook = Look(rawValue: d.string(forKey: "look") ?? "") ?? .dark
        look = savedLook
        Theme.onGlass = savedLook == .glass
        place = Self.savedPlace() ?? Sun.place(for: .current)
        excludedApps = Set(d.stringArray(forKey: "excludedApps") ?? [])
        shortcutsEnabled = d.bool(forKey: "shortcutsEnabled")
        learning = d.bool(forKey: "learning")
        if let data = d.data(forKey: "habits"), let saved = try? JSONDecoder().decode(Habits.self, from: data) {
            habits = saved
            habitsReady = saved.isReady(at: Date())
        }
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
        if antiDitheringAvailable { originalDitheringState = Dithering.snapshot() }
        frontApp = NSWorkspace.shared.frontmostApplication
        Backlight.observeChanges()
        syncHardware()
        retarget(animated: false)
        if guidePending { defaults.set(true, forKey: "guidePending") }
        if shortcutsEnabled { shortcuts.enable() }
        finder.onPlace = { [weak self] in self?.moved(to: $0) }
        finder.onAccess = { [weak self] in self?.accessChanged($0) }
        locationAccess = finder.access
        finder.refresh()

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
        NotificationCenter.default.addObserver(
            forName: .NSSystemTimeZoneDidChange, object: nil, queue: .main
        ) { _ in
            MainActor.assumeIsolated { Engine.shared.timeZoneChanged() }
        }
        let workspace = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.didWakeNotification, NSWorkspace.screensDidWakeNotification] {
            workspace.addObserver(forName: name, object: nil, queue: .main) { _ in
                MainActor.assumeIsolated { Engine.shared.woke() }
            }
        }
        workspace.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main
        ) { note in
            let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
            MainActor.assumeIsolated { Engine.shared.appActivated(app) }
        }
    }

    /// Hands the display back exactly as it was found.
    func stop() {
        guard started else { return }
        saveChoice()
        started = false
        animationTimer?.invalidate()
        keepAliveTimer?.invalidate()
        shortcuts.disable()
        releaseBacklight()
        if let originalDitheringState {
            Dithering.restore(originalDitheringState)
            self.originalDitheringState = nil
        }
        displays.restore()
    }

    private func woke() {
        glide = nil
        ignoreBacklightUntil = Date().addingTimeInterval(3)
        keepAlive()
        finder.refresh()
    }

    /// The Mac moved to another time zone: sunrise, sunset and the learned curve go with it.
    private func timeZoneChanged() {
        NSTimeZone.resetSystemTimeZone()
        setPlace(Self.savedPlace() ?? Sun.place(for: .current))
        finder.refresh()
    }

    // MARK: Location

    /// The last known location, as long as the Mac is still in the time zone it was found in.
    private static func savedPlace() -> Sun.Place? {
        let d = UserDefaults.standard
        guard d.string(forKey: "placeZone") == TimeZone.current.identifier,
              let latitude = d.object(forKey: "placeLatitude") as? Double,
              let longitude = d.object(forKey: "placeLongitude") as? Double else { return nil }
        return Sun.Place(latitude: latitude, longitude: longitude)
    }

    private func setPlace(_ new: Sun.Place?) {
        place = new
        sunCache = nil
        habitDayCache = nil
        keepAlive()
    }

    private func moved(to new: Sun.Place) {
        defaults.set(TimeZone.current.identifier, forKey: "placeZone")
        defaults.set(new.latitude, forKey: "placeLatitude")
        defaults.set(new.longitude, forKey: "placeLongitude")
        if new != place { setPlace(new) }
    }

    private func accessChanged(_ access: LocationFinder.Access) {
        locationAccess = access
        // Permission withdrawn: forget the location too.
        guard access == .refused, defaults.object(forKey: "placeZone") != nil else { return }
        for key in ["placeZone", "placeLatitude", "placeLongitude"] { defaults.removeObject(forKey: key) }
        setPlace(Sun.place(for: .current))
    }

    /// Called when the map is on show, so the question comes with its reason in view.
    func askForLocationOnce() {
        guard started, mode == .schedule, locationAccess == .notAsked, !guideOpen,
              !defaults.bool(forKey: "locationSkipped") else { return }
        finder.ask()
    }

    func guideClosed() {
        guideOpen = false
        guidePending = false
        defaults.set(false, forKey: "guidePending")
        // Passing over the question is an answer; "Use my location" stays in the menu.
        if locationAccess == .notAsked { defaults.set(true, forKey: "locationSkipped") }
        save()
    }

    func useMyLocation() {
        if locationAccess == .refused { LocationFinder.openSettings() } else { finder.ask() }
    }

    private func displaysChanged() {
        ignoreBacklightUntil = Date().addingTimeInterval(3)
        Backlight.observeChanges()
        displays.captureBaselines()
        displays.apply(kelvin: appliedKelvin, brightness: appliedBrightness)
        syncHardware()
    }

    private func keepAlive() {
        if let until = pausedUntil, until <= Date() { pausedUntil = nil }
        // Kept through the morning, which eases out of the level that was held overnight.
        if let choice = eveningChoice, choice.until.addingTimeInterval(Self.morningEase * 60) <= Date() {
            eveningChoice = nil
        }
        followHabits()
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
            holdBacklight()
        } else {
            releaseBacklight()
        }

        if antiDitheringAvailable {
            if enabled && antiDithering {
                if Dithering.isDithering() { Dithering.setDithering(false) }
            } else if let originalDitheringState {
                Dithering.restore(originalDitheringState)
            }
        }
    }

    private func holdBacklight() {
        guard let level = Backlight.level() else { return }
        if heldBacklight == nil {
            heldBacklight = level
            // Carry on at the brightness the backlight was giving, now produced in software.
            // Settings saved by version 1.0 already hold the software brightness the user chose.
            // If nothing moved since we let go, or auto-brightness did the moving, the day
            // brightness is still right as it is.
            let released = defaults.object(forKey: "releasedBacklight") as? Double
            defaults.removeObject(forKey: "releasedBacklight")
            let untouched = released.map {
                abs($0 - Double(level)) <= 0.03 || Backlight.autoBrightness() == true
            } ?? false
            if defaults.bool(forKey: "nativeBrightnessLinked"), !untouched, !learningActive {
                brightness = Self.clampLevel(Double(level) / share(at: Date()))
            }
        }
        defaults.set(true, forKey: "nativeBrightnessLinked")
        // Auto-brightness would keep pulling at the backlight, so it rests while we hold.
        if Backlight.autoBrightness() == true, Backlight.setAutoBrightness(false) {
            defaults.set(true, forKey: "autoBrightnessSuspended")
        }
        guard pendingBacklight == nil else { return }
        let rest = BacklightHold.rest(for: self.level)
        if abs(level - rest) > BacklightHold.tolerance { Backlight.set(rest) }
        heldAt = rest
    }

    /// Hands brightness back to the backlight: by default what is on screen now, as software
    /// dimming is about to stop.
    private func releaseBacklight(to handover: Double? = nil) {
        pendingBacklight?.cancel()
        pendingBacklight = nil
        guard heldBacklight != nil else { return }
        heldBacklight = nil
        heldAt = nil
        // Auto-brightness first: it then takes our level as its new starting point.
        if defaults.bool(forKey: "autoBrightnessSuspended") {
            Backlight.setAutoBrightness(true)
            defaults.removeObject(forKey: "autoBrightnessSuspended")
        }
        Backlight.set(Float(min(handover ?? level, 1)))
        if handover == nil { defaults.set(level, forKey: "releasedBacklight") }
    }

    /// Software brightness from before flicker-free took over.
    private var dimBeforeHold: Double {
        min(max(defaults.object(forKey: "brightnessBeforeFlickerFree") as? Double ?? 1, 0.1), 1)
    }

    /// The backlight moved. While holding, that is the user on the brightness keys or in
    /// Control Center: wait for the movement to settle, then apply it to Ember's brightness.
    func backlightChanged() {
        guard started, let heldAt, Date() > ignoreBacklightUntil,
              let level = Backlight.level(),
              abs(level - heldAt) > BacklightHold.tolerance else { return }
        // macOS also dims an idle screen. Leave that alone; it is not a choice the user made.
        let anyInput = CGEventType(rawValue: ~0)!
        guard CGEventSource.secondsSinceLastEventType(.hidSystemState, eventType: anyInput) < 30 else { return }
        pendingBacklight?.cancel()
        let work = DispatchWorkItem {
            MainActor.assumeIsolated { Engine.shared.absorbBacklight() }
        }
        pendingBacklight = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15, execute: work)
    }

    private func absorbBacklight() {
        pendingBacklight = nil
        guard started, let heldAt, let moved = Backlight.level() else { return }
        chooseLevel(BacklightHold.brightness(level, afterBacklightMovedFrom: heldAt, to: moved))
        syncHardware()
    }

    func setFlickerFree(_ on: Bool) {
        guard flickerFreeAvailable, on != flickerFree else { return }
        animateNextChange = false
        if on {
            defaults.set(true, forKey: "nativeBrightnessLinked")
            defaults.set(brightness, forKey: "brightnessBeforeFlickerFree")
            flickerFree = true
            defaults.set(true, forKey: "flickerFree")
            if enabled, let level = Backlight.level() {
                // Fold the backlight into the day brightness; evening dimming stays on top.
                heldBacklight = level
                brightness = Self.clampLevel(brightness * Double(level))
            }
        } else {
            keepLevelWithoutLearning { flickerFree = false }
            defaults.set(false, forKey: "flickerFree")
            releaseBacklight(to: brightness / dimBeforeHold)
            brightness = dimBeforeHold
        }
        syncHardware()
    }

    func setAntiDithering(_ on: Bool) {
        guard antiDitheringAvailable, on != antiDithering else { return }
        antiDithering = on
        defaults.set(on, forKey: "antiDithering")
        syncHardware()
    }

    // MARK: Pausing warmth

    var frontAppExcluded: Bool {
        guard let id = frontApp?.bundleIdentifier else { return false }
        return excludedApps.contains(id)
    }

    var warmthPaused: Bool { (pausedUntil ?? .distantPast) > Date() || frontAppExcluded }

    func pause(until date: Date?) {
        pausedUntil = date
        retarget(animated: true)
    }

    func togglePause() {
        pause(until: pausedUntil == nil ? Date().addingTimeInterval(3600) : nil)
    }

    private var nextMorning: Date { next(dayStart) }

    private func next(_ minute: Int) -> Date {
        Calendar.current.nextDate(
            after: Date(), matching: DateComponents(hour: minute / 60, minute: minute % 60),
            matchingPolicy: .nextTime) ?? Date().addingTimeInterval(12 * 3600)
    }

    /// Until day has fully returned, so warmth doesn't come back just to fade out.
    func pauseUntilMorning() { pause(until: nextMorning.addingTimeInterval(Self.morningEase * 60)) }

    func toggleFrontAppExcluded() {
        guard let id = frontApp?.bundleIdentifier else { return }
        if excludedApps.remove(id) == nil { excludedApps.insert(id) }
        defaults.set(excludedApps.sorted(), forKey: "excludedApps")
        retarget(animated: true)
    }

    private func appActivated(_ app: NSRunningApplication?) {
        // Opening Ember's own menu shouldn't count as leaving the app behind it.
        guard let app, app.processIdentifier != ProcessInfo.processInfo.processIdentifier else { return }
        frontApp = app
        retarget(animated: true)
    }

    func setShortcutsEnabled(_ on: Bool) {
        shortcutsEnabled = on
        defaults.set(on, forKey: "shortcutsEnabled")
        if on { shortcuts.enable() } else { shortcuts.disable() }
    }

    // MARK: Brightness

    private static func clampLevel(_ value: Double) -> Double { min(max(value, 0.1), 1) }

    /// The brightness wanted right now, evening dimming and learning included.
    var level: Double {
        let now = Date()
        if let glide, learningActive, heldChoice(at: now) == nil { return glide }
        return level(at: now)
    }

    func level(at date: Date) -> Double { Self.clampLevel(brightness * share(at: date)) }

    /// The brightness Ember will give at this time of day, the next time it comes round.
    func plannedLevel(minute: Double) -> Double {
        let now = Date()
        let ahead = (minute - Self.minutes(of: now) + 1440).truncatingRemainder(dividingBy: 1440)
        return level(at: now.addingTimeInterval(ahead * 60))
    }

    /// Whether evening dimming is in charge of the brightness at this time.
    private func isDimming(at date: Date) -> Bool {
        mode == .schedule && nightShare < 1 && schedulePhase(at: date) != .day
    }

    private func heldChoice(at date: Date) -> EveningChoice? {
        guard let eveningChoice, eveningChoice.until > date else { return nil }
        return learningActive || (mode == .schedule && nightShare < 1) ? eveningChoice : nil
    }

    /// The choice that is overriding dimming or learning right now, if there is one.
    var activeChoice: EveningChoice? { heldChoice(at: Date()) }

    private func share(at date: Date) -> Double {
        if let choice = heldChoice(at: date) { return choice.share }
        if learningActive { return learnedLevel(minute: Self.minutes(of: date)) / brightness }
        return scheduledShare(minute: Self.minutes(of: date))
    }

    private func scheduledShare(minute: Double) -> Double {
        guard mode == .schedule else { return 1 }
        let (phase, progress) = schedulePosition(minute)
        // A brightness held overnight is where the morning starts from.
        let night = phase == .easing && nightShare < 1 ? eveningChoice?.share ?? nightShare : nightShare
        return 1 + (night - 1) * progress
    }

    /// The user picked a brightness, with the slider or the keys. With nothing else steering
    /// that sets the day brightness; during evening dimming or learning it holds for a while.
    func chooseLevel(_ value: Double) {
        let value = Self.clampLevel(value)
        let now = Date()
        noteChoice(value, at: now)
        if learningActive || isDimming(at: now) {
            eveningChoice = EveningChoice(
                share: value / brightness, until: isDaytime(at: now) ? next(warmingStart) : nextMorning)
            glide = value
            brightnessChanged()
        } else {
            // A brightness picked while the morning was easing in gives way to this one.
            eveningChoice = nil
            brightness = value
        }
    }

    /// From sunrise, or the set morning time, until warming starts.
    func isDaytime(at date: Date) -> Bool {
        let phase = schedulePhase(at: date)
        return phase == .day || phase == .easing
    }

    func resumeAutomaticBrightness() {
        eveningChoice = nil
        glide = nil
        retarget(animated: true)
        syncHardware()
    }

    // MARK: Learning

    /// Ember only sees the brightness keys while flicker-free holds the backlight.
    var learningAvailable: Bool { flickerFree }
    var learningActive: Bool { learning && habitsReady && learningAvailable }

    /// The learned curve, leaning on the schedule where there is little to go on.
    func learnedLevel(minute: Double) -> Double {
        Self.clampLevel(habits.level(minute: sunPosition(minute), fallback: brightness * scheduledShare(minute: minute)))
    }

    private func sunPosition(_ minute: Double) -> Double {
        guard let place else { return minute }
        let day = Calendar.current.startOfDay(for: Date())
        let sun: (rise: Int, set: Int)
        if let habitDayCache, habitDayCache.day == day {
            sun = habitDayCache.times
        } else {
            sun = Sun.habitDay(on: Date(), at: place, in: .current)
            habitDayCache = (day, sun)
        }
        return Sun.position(of: minute, rise: sun.rise, set: sun.set)
    }

    func setLearning(_ on: Bool) {
        guard on != learning else { return }
        if on { glide = level; learning = true } else { keepLevelWithoutLearning { learning = false } }
        defaults.set(on, forKey: "learning")
        retarget(animated: true)
        syncHardware()
    }

    func forgetHabits() {
        pendingChoice?.timer.cancel()
        pendingChoice = nil
        keepLevelWithoutLearning {
            habits = Habits()
            habitsReady = false
        }
        defaults.removeObject(forKey: "habits")
        retarget(animated: true)
        syncHardware()
    }

    /// Runs a change that ends learning without the screen jumping: the level it had
    /// arrived at becomes the level that dimming works from.
    private func keepLevelWithoutLearning(_ change: () -> Void) {
        guard learningActive else { return change() }
        let current = level
        change()
        glide = nil
        eveningChoice = nil
        brightness = Self.clampLevel(current / scheduledShare(minute: Self.minutes(of: Date())))
    }

    /// Remembers a choice once it has stood for a while, so trying out levels doesn't count.
    private func noteChoice(_ level: Double, at date: Date) {
        pendingChoice?.timer.cancel()
        pendingChoice = nil
        // Normal colours for one app or a pause are exceptions, not habits.
        guard started, !previewing, learning, learningAvailable, enabled, !warmthPaused else { return }
        let timer = DispatchWorkItem { MainActor.assumeIsolated { Engine.shared.saveChoice() } }
        pendingChoice = (level, date, timer)
        DispatchQueue.main.asyncAfter(deadline: .now() + 20, execute: timer)
    }

    private func saveChoice() {
        guard let choice = pendingChoice else { return }
        choice.timer.cancel()
        pendingChoice = nil
        habits.record(choice.level, at: choice.date, minute: sunPosition(Self.minutes(of: choice.date)))
        if let data = try? JSONEncoder().encode(habits) { defaults.set(data, forKey: "habits") }
    }

    /// Moves learned brightness towards the curve by at most a percent per tick.
    private func followHabits() {
        let ready = habits.isReady(at: Date())
        if ready != habitsReady {
            glide = level
            habitsReady = ready
        }
        guard learningActive else { return }
        if activeChoice != nil {
            glide = level
        } else {
            let goal = learnedLevel(minute: Self.minutes(of: Date()))
            let from = glide ?? goal
            glide = from + min(max(goal - from, -0.01), 0.01)
        }
    }

    private func brightnessChanged() {
        retarget(animated: animateNextChange)
        if let heldAt, heldAt != BacklightHold.rest(for: level) { syncHardware() }
    }

    // MARK: Targets

    var followSunAvailable: Bool { place != nil }

    /// Nil where the sun doesn't rise or set today; the set times apply then.
    var sunTimes: (rise: Int, set: Int)? { followSun ? localSun : nil }

    var localSun: (rise: Int, set: Int)? {
        guard let place else { return nil }
        let day = Calendar.current.startOfDay(for: Date())
        if let sunCache, sunCache.day == day { return sunCache.times }
        let times = Sun.times(on: Date(), at: place, in: .current)
        sunCache = (day, times)
        return times
    }

    /// When warming starts and when day returns, following the sun if asked to.
    var warmingStart: Int { sunTimes?.set ?? eveningStart }
    var dayStart: Int { sunTimes?.rise ?? morning }

    /// Sets manual warmth with a smooth fade (used by presets).
    func selectPreset(_ preset: Preset) {
        animateNextChange = true
        warmth = preset.kelvin
        animateNextChange = false
    }

    private func target() -> (kelvin: Double, brightness: Double) {
        guard enabled else { return (ColorTemperature.neutral, 1) }
        guard !warmthPaused else { return (ColorTemperature.neutral, level) }
        switch mode {
        case .manual: return (warmth, level)
        case .schedule: return (scheduledKelvin(at: Date()), level)
        }
    }

    static func minutes(of date: Date) -> Double {
        let c = Calendar.current.dateComponents([.hour, .minute, .second], from: date)
        return Double((c.hour ?? 0) * 60 + (c.minute ?? 0)) + Double(c.second ?? 0) / 60
    }

    private func schedulePosition(_ minutes: Double) -> (phase: SchedulePhase, progress: Double) {
        func since(_ m: Double) -> Double {
            (m - Double(warmingStart) + 1440).truncatingRemainder(dividingBy: 1440)
        }
        let nightEnd = since(Double(dayStart))
        var rampEnd = since(Double(nightFull))
        // A late sunset can fall after the "fully warm" time; warm up over an hour instead.
        if sunTimes != nil, rampEnd >= nightEnd { rampEnd = min(60, nightEnd) }
        let position = since(minutes)
        if position < rampEnd, rampEnd > 0 { return (.warming, position / rampEnd) }
        if position < nightEnd { return (.night, 1) }
        let ease = min(Self.morningEase, 1440 - nightEnd)
        if position < nightEnd + ease { return (.easing, 1 - (position - nightEnd) / ease) }
        return (.day, 0)
    }

    func schedulePhase(at date: Date) -> SchedulePhase {
        schedulePosition(Self.minutes(of: date)).phase
    }

    /// Day warmth until evening start, a gradual ramp to night warmth, held until morning,
    /// then a shorter ramp back.
    func scheduledKelvin(minutes: Double) -> Double {
        let (phase, t) = schedulePosition(minutes)
        switch phase {
        case .day: return dayKelvin
        case .night: return nightKelvin
        case .warming, .easing:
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
        let percent = (brightness * 100).rounded() / 100
        if percent != currentBrightness { currentBrightness = percent }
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
        defaults.set(nightShare, forKey: "nightShare")
        defaults.set(dayKelvin, forKey: "dayKelvin")
        defaults.set(nightKelvin, forKey: "nightKelvin")
        defaults.set(eveningStart, forKey: "eveningStart")
        defaults.set(nightFull, forKey: "nightFull")
        defaults.set(morning, forKey: "morning")
        defaults.set(followSun, forKey: "followSun")
        defaults.set(look.rawValue, forKey: "look")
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
    func loadPreview(mode: Mode, habits: Habits = Habits()) {
        previewing = true
        learning = true
        self.habits = habits
        habitsReady = habits.isReady(at: Date())
        self.mode = mode
        enabled = true
        warmth = 2700
        brightness = 0.8
        nightShare = 0.6
        dayKelvin = 6500
        nightKelvin = 1900
        flickerFree = true
        antiDithering = false
        currentKelvin = mode == .manual ? 2700 : (scheduledKelvin(at: Date()) / 10).rounded() * 10
    }
}
