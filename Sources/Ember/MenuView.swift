import SwiftUI

struct MenuView: View {
    @ObservedObject var engine: Engine
    var showOptions: () -> Void = {}
    /// In Schedule the display switches fold away, to leave room for the map.
    @State var showDisplay = false

    private var glow: Color {
        engine.enabled ? Color(kelvin: engine.currentKelvin) : Theme.secondary
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            header
            hero

            Group {
                SegmentedPicker(selection: $engine.mode)
                if engine.mode == .manual { manual } else { schedule }
                brightness
                if engine.mode == .schedule { displayDisclosure }
                if engine.mode == .manual || showDisplay { displayCard }
            }
            .disabled(!engine.enabled)
            .opacity(engine.enabled ? 1 : 0.38)

            footer
        }
        .padding(16)
        .frame(width: Theme.width)
        .background(background)
    }

    private var background: some View {
        ZStack(alignment: .top) {
            // For glass, the popover's own material and a light tint are already behind this.
            if engine.look == .glass { Color.clear } else { Theme.background }
            // Ambient light in the colour that is on screen right now.
            Ellipse()
                .fill(glow)
                .frame(width: 420, height: 230)
                .blur(radius: 70)
                .opacity(engine.enabled ? 0.30 : 0.06)
                .offset(y: -120)
        }
        .clipped()
    }

    // MARK: Header

    private var header: some View {
        HStack(spacing: 10) {
            Circle()
                .fill(glow)
                .overlay(Circle().strokeBorder(Theme.stroke, lineWidth: 1))
                .frame(width: 12, height: 12)
                .shadow(color: glow.opacity(0.9), radius: 6)
            Text("Ember")
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(Theme.primary)
            Spacer()
            Text(engine.enabled ? "On" : "Paused")
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(Theme.secondary)
            Toggle("Enabled", isOn: $engine.enabled)
                .toggleStyle(SwitchStyle(label: "Enabled"))
                .labelsHidden()
        }
    }

    private var hero: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(alignment: .firstTextBaseline, spacing: 3) {
                Text(verbatim: engine.enabled ? String(Int(engine.currentKelvin)) : "6500")
                    .font(.system(size: 46, weight: .light, design: .rounded))
                    .monospacedDigit()
                    .foregroundStyle(Theme.primary)
                Text("K")
                    .font(.system(size: 20, weight: .regular, design: .rounded))
                    .foregroundStyle(Theme.secondary)
            }
            Text(statusLine)
                .font(.system(size: 12))
                .foregroundStyle(Theme.secondary)
        }
    }

    private var statusLine: String {
        guard engine.enabled else { return "Screen is back to normal" }
        if let until = engine.pausedUntil, until > Date() {
            return "Warmth paused until \(until.formatted(date: .omitted, time: .shortened))"
        }
        if engine.frontAppExcluded { return "Normal colours in \(engine.frontApp?.localizedName ?? "this app")" }
        switch engine.mode {
        case .manual:
            if let preset = Preset.all.first(where: { $0.kelvin == engine.warmth }) {
                return preset.kelvin >= ColorTemperature.neutral ? "No filter" : "\(preset.name) warmth"
            }
            return "Custom warmth"
        case .schedule:
            switch engine.schedulePhase(at: Date()) {
            case .day: return "Day · warming starts at \(TimeStepper.format(engine.warmingStart))"
            case .warming: return "Warming · fully warm by \(TimeStepper.format(engine.nightFull))"
            case .easing:
                return "Easing into day until \(TimeStepper.format((engine.dayStart + Int(Engine.morningEase)) % 1440))"
            case .night: return "Night · day returns from \(TimeStepper.format(engine.dayStart))"
            }
        }
    }

    // MARK: Manual

    private var manual: some View {
        VStack(alignment: .leading, spacing: 12) {
            VStack(spacing: 6) {
                SectionLabel(title: "Warmth", value: "\(Int(engine.warmth))K")
                TrackSlider(
                    value: warmthBinding(\.warmth), track: WarmthScale.gradient,
                    accessibilityLabel: "Warmth", accessibilityValue: "\(Int(engine.warmth)) kelvin"
                )
            }
            HStack(alignment: .top, spacing: 0) {
                ForEach(Preset.all) { preset in
                    presetButton(preset)
                }
            }
        }
    }

    private func presetButton(_ preset: Preset) -> some View {
        let selected = engine.warmth == preset.kelvin
        return Button {
            engine.selectPreset(preset)
        } label: {
            VStack(spacing: 5) {
                Circle()
                    .fill(Color(kelvin: preset.kelvin))
                    .frame(width: 24, height: 24)
                    .overlay(Circle().strokeBorder(Color.black.opacity(0.15), lineWidth: 0.5))
                    .padding(3)
                    .overlay(Circle().strokeBorder(selected ? Theme.primary : Color.clear, lineWidth: 1.5))
                Text(preset.name)
                    .font(.system(size: 9, weight: selected ? .semibold : .regular))
                    .foregroundStyle(selected ? Theme.primary : Theme.secondary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
            }
            .frame(maxWidth: .infinity)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help("\(Int(preset.kelvin))K")
    }

    // MARK: Schedule

    private var schedule: some View {
        VStack(alignment: .leading, spacing: 12) {
            if let place = engine.place { SunMap(engine: engine, place: place) } else { timeline }
            if engine.place != nil, engine.locationAccess != .allowed { locationNote }
            if !showDisplay { scheduleDetails }
        }
    }

    private var locationNote: some View {
        HStack(spacing: 4) {
            Text("Estimated from your time zone.")
                .foregroundStyle(Theme.secondary)
            Button("Use my location") { engine.useMyLocation() }
                .buttonStyle(.plain)
                .foregroundStyle(Theme.accent)
        }
        .font(.system(size: 10.5))
    }

    private var displayDisclosure: some View {
        Button { showDisplay.toggle() } label: {
            HStack(spacing: 6) {
                Text("Display and learning")
                    .font(.system(size: 12, weight: .medium))
                Spacer()
                Image(systemName: showDisplay ? "chevron.up" : "chevron.down")
                    .font(.system(size: 10, weight: .semibold))
            }
            .foregroundStyle(Theme.secondary)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityValue(showDisplay ? "Expanded" : "Collapsed")
    }

    private var scheduleDetails: some View {
        VStack(alignment: .leading, spacing: 12) {
            Card {
                VStack(spacing: 10) {
                    if engine.followSunAvailable {
                        HStack(spacing: 8) {
                            Image(systemName: "sun.horizon")
                                .font(.system(size: 11))
                                .foregroundStyle(Theme.secondary)
                                .frame(width: 16)
                            Text("Follow sunset and sunrise")
                                .font(.system(size: 12))
                                .foregroundStyle(Theme.primary)
                            Spacer()
                            Toggle("Follow sunset and sunrise", isOn: $engine.followSun)
                                .toggleStyle(SwitchStyle(label: "Follow sunset and sunrise"))
                                .labelsHidden()
                        }
                    }
                    // While following the sun, the map shows these two.
                    if !sunSetsTimes {
                        TimeStepper(title: "Start warming", symbol: "sunset", minutes: $engine.eveningStart)
                    }
                    TimeStepper(title: "Fully warm by", symbol: "moon", minutes: $engine.nightFull)
                    if !sunSetsTimes {
                        TimeStepper(title: "Back to day", symbol: "sunrise", minutes: $engine.morning)
                    }
                }
            }
            VStack(spacing: 6) {
                SectionLabel(title: "Day", value: "\(Int(engine.dayKelvin))K")
                TrackSlider(
                    value: warmthBinding(\.dayKelvin), track: WarmthScale.gradient,
                    accessibilityLabel: "Day warmth", accessibilityValue: "\(Int(engine.dayKelvin)) kelvin"
                )
            }
            VStack(spacing: 6) {
                SectionLabel(title: "Night", value: "\(Int(engine.nightKelvin))K")
                TrackSlider(
                    value: warmthBinding(\.nightKelvin), track: WarmthScale.gradient,
                    accessibilityLabel: "Night warmth", accessibilityValue: "\(Int(engine.nightKelvin)) kelvin"
                )
            }
            if !engine.learningActive { nightBrightness }
        }
    }

    private var sunSetsTimes: Bool { engine.sunTimes != nil }

    private var nightBrightness: some View {
            VStack(spacing: 6) {
                SectionLabel(title: "Night brightness", value: nightShareText)
                TrackSlider(
                    value: Binding(
                        get: { (engine.nightShare - 0.1) / 0.9 },
                        set: { engine.nightShare = ((0.1 + $0 * 0.9) * 100).rounded() / 100 }
                    ),
                    track: Theme.track,
                    accessibilityLabel: "Night brightness", accessibilityValue: nightShareText,
                    showsProgress: true
                )
            }
    }

    private var learningText: String {
        guard engine.learningAvailable else { return "Needs Flicker-Free" }
        guard engine.learning else { return "Sets brightness from your habits" }
        if engine.habitsReady { return "Setting brightness from \(engine.habits.choices.count) choices" }
        let count = engine.habits.choices.count
        guard count > 0 else { return "Adjust brightness as usual to start" }
        let day = engine.habits.day(at: Date())
        return day <= Habits.daysNeeded
            ? "Learning · day \(day) of \(Habits.daysNeeded), \(count) noted"
            : "Learning · \(count) noted, needs a few more"
    }

    /// The next 24 hours of the schedule as a strip of colour, with a marker for now.
    private var timeline: some View {
        let segments = 96
        let now = Engine.minutes(of: Date()) / 1440
        return VStack(spacing: 4) {
            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    HStack(spacing: 0) {
                        ForEach(0..<segments, id: \.self) { index in
                            Color(kelvin: engine.scheduledKelvin(minutes: (Double(index) + 0.5) * 1440 / Double(segments)))
                        }
                    }
                    .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 6, style: .continuous).strokeBorder(Theme.stroke, lineWidth: 0.5))
                    RoundedRectangle(cornerRadius: 1.5)
                        .fill(Color.black)
                        .frame(width: 3, height: geo.size.height + 6)
                        .overlay(RoundedRectangle(cornerRadius: 1.5).strokeBorder(Color.white, lineWidth: 1))
                        .offset(x: now * geo.size.width - 1.5)
                }
            }
            .frame(height: 22)
            HStack {
                ForEach(["00", "06", "12", "18", "24"], id: \.self) { hour in
                    Text(hour)
                    if hour != "24" { Spacer() }
                }
            }
            .font(.system(size: 9))
            .monospacedDigit()
            .foregroundStyle(Theme.tertiary)
        }
    }

    // MARK: Brightness and display

    private var nightShareText: String {
        engine.nightShare >= 1 ? "Same as day" : "\(Int((engine.nightShare * 100).rounded()))% of day"
    }

    private var brightnessText: String {
        let percent = "\(Int((engine.level * 100).rounded()))%"
        if engine.activeChoice != nil {
            return percent + (engine.isDaytime(at: Date()) ? " until evening" : " until morning")
        }
        if engine.learningActive { return percent + " learned" }
        return percent + (engine.flickerFree ? "" : " of macOS level")
    }

    private var brightness: some View {
        VStack(spacing: 6) {
            SectionLabel(title: "Brightness", value: brightnessText)
            HStack(spacing: 8) {
                Image(systemName: "sun.min.fill")
                    .font(.system(size: 11))
                    .foregroundStyle(Theme.secondary)
                TrackSlider(
                    value: Binding(
                        get: { (engine.level - 0.1) / 0.9 },
                        set: { engine.chooseLevel(0.1 + $0 * 0.9) }
                    ),
                    track: Theme.track,
                    accessibilityLabel: "Brightness",
                    accessibilityValue: "\(Int((engine.level * 100).rounded())) percent",
                    showsProgress: true
                )
                Image(systemName: "sun.max.fill")
                    .font(.system(size: 14))
                    .foregroundStyle(Theme.secondary)
            }
        }
    }

    private var displayCard: some View {
        Card {
            VStack(spacing: 12) {
                featureRow(
                    symbol: "waveform.path",
                    title: "Flicker-Free",
                    detail: engine.flickerFreeAvailable
                        ? "Dims in software, keys still work"
                        : "Needs a built-in display",
                    available: engine.flickerFreeAvailable,
                    isOn: Binding(get: { engine.flickerFree }, set: { engine.setFlickerFree($0) })
                )
                Rectangle().fill(Theme.stroke).frame(height: 0.5)
                featureRow(
                    symbol: "brain",
                    title: "Learn My Brightness",
                    detail: learningText,
                    available: engine.learningAvailable,
                    isOn: Binding(get: { engine.learning }, set: { engine.setLearning($0) })
                )
                Rectangle().fill(Theme.stroke).frame(height: 0.5)
                featureRow(
                    symbol: "square.grid.3x3.fill",
                    title: "Anti-Dithering",
                    detail: engine.antiDitheringAvailable
                        ? "Stops rapid pixel shimmer"
                        : "Not supported on this Mac",
                    available: engine.antiDitheringAvailable,
                    isOn: Binding(get: { engine.antiDithering }, set: { engine.setAntiDithering($0) })
                )
            }
        }
    }

    private func featureRow(
        symbol: String, title: String, detail: String, available: Bool, isOn: Binding<Bool>
    ) -> some View {
        HStack(spacing: 10) {
            Image(systemName: symbol)
                .font(.system(size: 12))
                .foregroundStyle(isOn.wrappedValue ? Theme.accent : Theme.secondary)
                .frame(width: 18)
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(Theme.primary)
                Text(detail)
                    .font(.system(size: 10.5))
                    .foregroundStyle(Theme.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 4)
            Toggle(title, isOn: isOn)
                .toggleStyle(SwitchStyle(label: title))
                .labelsHidden()
        }
        .disabled(!available)
        .opacity(available ? 1 : 0.45)
    }

    // MARK: Footer

    private var footer: some View {
        HStack {
            Button {
                engine.setLaunchAtLogin(!engine.launchAtLogin)
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: engine.launchAtLogin ? "checkmark.square.fill" : "square")
                        .font(.system(size: 12))
                        .foregroundStyle(engine.launchAtLogin ? Theme.accent : Theme.secondary)
                    Text("Launch at login")
                        .font(.system(size: 11.5))
                        .foregroundStyle(Theme.secondary)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            Spacer()
            Button(action: showOptions) {
                Image(systemName: "ellipsis")
                    .font(.system(size: 11, weight: .bold))
                    .foregroundStyle(Theme.secondary)
                    .frame(width: 30, height: 22)
                    .background(Capsule().fill(Theme.fill))
                    .contentShape(Capsule())
            }
            .buttonStyle(.plain)
            .help("Pause warmth, app exceptions and shortcuts")
            .accessibilityLabel("More options")
            Button {
                NSApplication.shared.terminate(nil)
            } label: {
                Text("Quit")
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(Theme.secondary)
                    .padding(.horizontal, 10)
                    .frame(height: 22)
                    .background(Capsule().fill(Theme.fill))
                    .contentShape(Capsule())
            }
            .buttonStyle(.plain)
            .keyboardShortcut("q")
        }
    }

    // MARK: Helpers

    private func warmthBinding(_ keyPath: ReferenceWritableKeyPath<Engine, Double>) -> Binding<Double> {
        Binding(
            get: { WarmthScale.unit(engine[keyPath: keyPath]) },
            set: { engine[keyPath: keyPath] = WarmthScale.kelvin($0) }
        )
    }
}
