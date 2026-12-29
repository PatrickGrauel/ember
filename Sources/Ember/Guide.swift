import SwiftUI

/// The first-run setup: a few short screens, each of which can be skipped. Choices take
/// effect as they are made, so there is nothing to lose by closing the window.
struct Guide: View {
    enum Step: Int, CaseIterable { case welcome, location, evenings, brightness, done }
    enum Plan { case sun, times, manual }

    @ObservedObject var engine: Engine
    @State var step = Step.welcome
    var finish: () -> Void = {}

    static let size = CGSize(width: 460, height: 500)

    var body: some View {
        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 16) { page }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            footer
        }
        .shadow(color: Theme.halo, radius: 2)
        .padding(28)
        .frame(width: Self.size.width, height: Self.size.height)
        .background {
            ZStack {
                if engine.look == .glass { GlassBackground() }
                Theme.background.opacity(engine.look == .glass ? Theme.glassTint : 1)
            }
            .ignoresSafeArea()
        }
    }

    @ViewBuilder private var page: some View {
        switch step {
        case .welcome: welcome
        case .location: location
        case .evenings: evenings
        case .brightness: brightness
        case .done: done
        }
    }

    private func heading(_ symbol: String, _ title: String, _ text: String) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Image(systemName: symbol)
                .font(.system(size: 26))
                .foregroundStyle(Theme.accent)
                .frame(height: 32)
            Text(title)
                .font(.system(size: 22, weight: .semibold))
                .foregroundStyle(Theme.primary)
            Text(text)
                .font(.system(size: 13))
                .foregroundStyle(Theme.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    // MARK: Pages

    @ViewBuilder private var welcome: some View {
        heading("sun.haze.fill", "Welcome to Ember",
                "Ember makes your screen warmer and dimmer in the evening, and eases it back in the morning.")
        Card {
            VStack(alignment: .leading, spacing: 12) {
                point("sunset", "Follows your sunset, or times you choose")
                point("sun.max", "Works with your brightness keys, not against them")
                point("menubar.arrow.up.rectangle", "Lives in the menu bar, behind the sun icon")
            }
        }
        Text("Setup takes about a minute. You can change everything later.")
            .font(.system(size: 12))
            .foregroundStyle(Theme.secondary)
    }

    @ViewBuilder private var location: some View {
        heading("location.fill", "Where does your sun set?",
                "Sunset depends on where you are. With your approximate location, Ember gets it right to "
                + "about a minute. It stays on this Mac.")
        switch engine.locationAccess {
        case .allowed:
            Card { point("checkmark.circle.fill", "Ember is using your location") }
        case .notAsked:
            wideButton("Use My Location") { engine.useMyLocation() }
            Text("macOS will ask you to confirm. Without it, Ember estimates from your time zone.")
                .font(.system(size: 12))
                .foregroundStyle(Theme.secondary)
        case .refused:
            Card { point("location.slash", "Location is off, so Ember estimates from your time zone") }
            wideButton("Open Location Settings") { engine.useMyLocation() }
        }
        if let sun = engine.localSun {
            Text("Today: sunrise \(TimeStepper.format(sun.rise)), sunset \(TimeStepper.format(sun.set))")
                .font(.system(size: 12, weight: .medium))
                .monospacedDigit()
                .foregroundStyle(Theme.primary)
        }
    }

    @ViewBuilder private var evenings: some View {
        heading("moon.stars.fill", "When should it get warm?", "Warmth and brightness ease in and out gradually.")
        VStack(spacing: 8) {
            if engine.followSunAvailable {
                option(.sun, "Follow the sun", "Warms from sunset, returns from sunrise")
            }
            option(.times, "Set my own times", "The same times every day")
            option(.manual, "I'll do it myself", "Nothing changes unless you change it")
        }
        if plan == .times {
            Card {
                VStack(spacing: 8) {
                    TimeStepper(title: "Start warming", symbol: "sunset", minutes: $engine.eveningStart)
                    TimeStepper(title: "Fully warm by", symbol: "moon", minutes: $engine.nightFull)
                    TimeStepper(title: "Back to day", symbol: "sunrise", minutes: $engine.morning)
                }
            }
        } else if plan == .sun {
            Card { TimeStepper(title: "Fully warm by", symbol: "moon", minutes: $engine.nightFull) }
        }
    }

    @ViewBuilder private var brightness: some View {
        heading("sun.max.fill", "How should it dim?",
                "Many screens flicker faster than you can see when the backlight is low. "
                + "Flicker-Free keeps the backlight high and dims in software instead.")
        Card {
            VStack(spacing: 14) {
                toggle("waveform.path", "Flicker-Free",
                       engine.flickerFreeAvailable
                           ? "Your brightness keys still work. Auto-brightness is off while it's on."
                           : "Needs a built-in display",
                       available: engine.flickerFreeAvailable,
                       isOn: Binding(get: { engine.flickerFree }, set: { engine.setFlickerFree($0) }))
                Rectangle().fill(Theme.stroke).frame(height: 0.5)
                toggle("brain", "Learn My Brightness",
                       engine.learningAvailable
                           ? "After about a week, sets the levels you usually pick. Stays on this Mac."
                           : "Needs Flicker-Free",
                       available: engine.learningAvailable,
                       isOn: Binding(get: { engine.learning }, set: { engine.setLearning($0) }))
            }
        }
        Text("Both rely on parts of macOS that Apple doesn't document, so an update could break them.")
            .font(.system(size: 12))
            .foregroundStyle(Theme.secondary)
            .fixedSize(horizontal: false, vertical: true)
    }

    @ViewBuilder private var done: some View {
        heading("checkmark.circle.fill", "You're all set", summary)
        Card {
            VStack(alignment: .leading, spacing: 14) {
                toggle("power", "Launch at login", "So Ember is there every evening", available: true,
                       isOn: Binding(get: { engine.launchAtLogin }, set: { engine.setLaunchAtLogin($0) }))
                Rectangle().fill(Theme.stroke).frame(height: 0.5)
                point("cursorarrow.click", "Click the sun icon for settings, right-click to pause")
                if engine.shortcutsEnabled {
                    point("keyboard", "⌃⌥⌘E turns Ember on or off, ⌃⌥⌘P pauses warmth")
                }
            }
        }
    }

    private var summary: String {
        switch plan {
        case .sun: return "Your screen starts to warm at sunset, \(TimeStepper.format(engine.warmingStart)) today."
        case .times: return "Your screen starts to warm at \(TimeStepper.format(engine.warmingStart))."
        case .manual: return "Pick a warmth from the menu whenever you like."
        }
    }

    // MARK: Plan

    private var plan: Plan {
        engine.mode == .manual ? .manual : engine.followSun && engine.followSunAvailable ? .sun : .times
    }

    private func choose(_ plan: Plan) {
        engine.followSun = plan == .sun
        engine.mode = plan == .manual ? .manual : .schedule
    }

    // MARK: Footer

    private var footer: some View {
        HStack(spacing: 14) {
            HStack(spacing: 6) {
                ForEach(Step.allCases, id: \.rawValue) { dot in
                    Circle()
                        .fill(dot == step ? Theme.accent : Theme.idle)
                        .frame(width: 6, height: 6)
                }
            }
            .accessibilityElement()
            .accessibilityLabel("Step \(step.rawValue + 1) of \(Step.allCases.count)")
            Spacer()
            if step == .welcome {
                quietButton("Skip Setup", finish)
            } else if step != .done {
                quietButton("Back") { move(-1) }
            }
            Button(step == .welcome ? "Get Started" : step == .done ? "Done" : "Continue") {
                step == .done ? finish() : move(1)
            }
            .buttonStyle(FilledButton())
            .keyboardShortcut(.defaultAction)
        }
    }

    private func move(_ by: Int) {
        guard let next = Step(rawValue: step.rawValue + by) else { return }
        // On a first run, start from the choice that suits most people.
        if next == .evenings, by > 0, engine.guidePending, engine.mode == .manual {
            choose(engine.followSunAvailable ? .sun : .times)
        }
        step = next
    }

    // MARK: Parts

    private func point(_ symbol: String, _ text: String) -> some View {
        HStack(spacing: 10) {
            Image(systemName: symbol).font(.system(size: 13)).foregroundStyle(Theme.accent).frame(width: 20)
            Text(text).font(.system(size: 13)).foregroundStyle(Theme.primary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .accessibilityElement(children: .combine)
    }

    private func option(_ value: Plan, _ title: String, _ detail: String) -> some View {
        let selected = plan == value
        return Button { choose(value) } label: {
            HStack(spacing: 10) {
                Image(systemName: selected ? "largecircle.fill.circle" : "circle")
                    .foregroundStyle(selected ? Theme.accent : Theme.secondary)
                VStack(alignment: .leading, spacing: 1) {
                    Text(title).font(.system(size: 13, weight: .medium)).foregroundStyle(Theme.primary)
                    Text(detail).font(.system(size: 11)).foregroundStyle(Theme.secondary)
                }
                Spacer()
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Theme.card))
            .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(selected ? Theme.accent : Theme.stroke, lineWidth: 1))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private func toggle(
        _ symbol: String, _ title: String, _ detail: String, available: Bool, isOn: Binding<Bool>
    ) -> some View {
        HStack(spacing: 10) {
            Image(systemName: symbol).font(.system(size: 13)).foregroundStyle(Theme.accent).frame(width: 20)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.system(size: 13, weight: .medium)).foregroundStyle(Theme.primary)
                Text(detail).font(.system(size: 11)).foregroundStyle(Theme.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 8)
            Toggle(title, isOn: isOn).toggleStyle(SwitchStyle(label: title)).labelsHidden()
        }
        .disabled(!available)
        .opacity(available ? 1 : 0.45)
    }

    private func wideButton(_ title: String, _ action: @escaping () -> Void) -> some View {
        Button(title, action: action).buttonStyle(FilledButton())
    }

    private func quietButton(_ title: String, _ action: @escaping () -> Void) -> some View {
        Button(title, action: action)
            .buttonStyle(.plain)
            .font(.system(size: 13))
            .foregroundStyle(Theme.secondary)
    }
}

private struct FilledButton: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 13, weight: .semibold))
            .foregroundStyle(Theme.onAccent)
            .padding(.horizontal, 16)
            .frame(height: 30)
            .background(Capsule().fill(Theme.accent.opacity(configuration.isPressed ? 0.75 : 1)))
            .contentShape(Capsule())
    }
}

/// The window the guide lives in. Closing it counts as finishing.
@MainActor
final class GuideWindow: NSObject, NSWindowDelegate {
    /// Quitting closes the window too, but leaves the guide for the next launch.
    static var quitting = false

    private var window: NSWindow?
    private let engine: Engine
    private let onFinish: () -> Void

    init(engine: Engine, onFinish: @escaping () -> Void) {
        self.engine = engine
        self.onFinish = onFinish
    }

    func show() {
        if window == nil {
            let guide = Guide(engine: engine, finish: { [weak self] in
                self?.window?.close()
                self?.onFinish()
            })
            let window = NSWindow(contentViewController: NSHostingController(rootView: guide))
            window.styleMask = [.titled, .closable, .fullSizeContentView]
            window.titlebarAppearsTransparent = true
            window.titleVisibility = .hidden
            window.title = "Set Up Ember"
            window.isOpaque = false
            window.backgroundColor = .clear
            window.isMovableByWindowBackground = true
            window.isReleasedWhenClosed = false
            window.setContentSize(Guide.size)
            window.center()
            window.delegate = self
            self.window = window
        }
        engine.guideOpen = true
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
    }

    func windowWillClose(_ notification: Notification) {
        guard !Self.quitting else { return }
        engine.guideClosed()
        window = nil
    }
}
