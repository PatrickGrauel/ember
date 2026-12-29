import SwiftUI

/// How Ember's own windows look.
enum Look: String, CaseIterable {
    case system, light, dark, glass

    var title: String {
        switch self {
        case .system: return "Match Mac"
        case .light: return "Light"
        case .dark: return "Dark"
        case .glass: return "Glass"
        }
    }

    var symbol: String {
        switch self {
        case .system: return "circle.lefthalf.filled"
        case .light: return "sun.max.fill"
        case .dark: return "moon.fill"
        case .glass: return "square.on.square"
        }
    }

    /// Nil follows the Mac, which glass does as well.
    var appearance: NSAppearance? {
        switch self {
        case .light: return NSAppearance(named: .aqua)
        case .dark: return NSAppearance(named: .darkAqua)
        case .system, .glass: return nil
        }
    }
}

/// Colours that settle on a light or dark version wherever they are drawn.
enum Theme {
    static let backdrop = pick(dark: NSColor(red: 0.075, green: 0.066, blue: 0.062, alpha: 1),
                               light: NSColor(red: 0.98, green: 0.965, blue: 0.945, alpha: 1))
    static let background = Color(nsColor: backdrop)
    /// How much of the background glass keeps: enough to read the menu over a busy window,
    /// little enough to see through.
    static let glassTint: CGFloat = 0.35
    /// Set along with the look. Quiet text is stronger on glass.
    static var onGlass = false
    static let card = ink(dark: 0.055, light: 0.045)
    static let stroke = ink(dark: 0.08, light: 0.10)
    /// Quiet buttons.
    static let fill = ink(dark: 0.09, light: 0.07)
    /// Switches that are off, dots that aren't current.
    static let idle = ink(dark: 0.17, light: 0.18)
    static let primary = ink(dark: 0.95, light: 0.88)
    static var secondary: Color { onGlass ? ink(dark: 0.86, light: 0.78) : ink(dark: 0.55, light: 0.62) }
    static var tertiary: Color { onGlass ? ink(dark: 0.74, light: 0.68) : ink(dark: 0.32, light: 0.50) }
    /// Lifts text off a busy desktop.
    static var halo: Color { onGlass ? Color(nsColor: pick(dark: NSColor(white: 0, alpha: 0.45), light: NSColor(white: 1, alpha: 0.6))) : .clear }
    static let accent = Color(nsColor: pick(dark: NSColor(red: 1.0, green: 0.54, blue: 0.24, alpha: 1),
                                            light: NSColor(red: 0.78, green: 0.34, blue: 0.04, alpha: 1)))
    static let onAccent = Color(nsColor: pick(dark: NSColor(white: 0, alpha: 0.85), light: .white))
    /// Brightness sliders: the filled part, and what covers the rest.
    static let track = ink(dark: 0.85, light: 0.62)
    static let trackCover = Color(nsColor: pick(dark: NSColor(white: 0, alpha: 0.62), light: NSColor(white: 1, alpha: 0.74)))
    static let well = Color(nsColor: pick(dark: NSColor(white: 0, alpha: 0.35), light: NSColor(white: 0, alpha: 0.07)))
    static let raised = Color(nsColor: pick(dark: NSColor(white: 1, alpha: 0.14), light: NSColor(white: 1, alpha: 0.95)))
    static let width: CGFloat = 340

    private static func pick(dark: NSColor, light: NSColor) -> NSColor {
        NSColor(name: nil) { $0.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? dark : light }
    }

    /// White on dark, black on light.
    private static func ink(dark: CGFloat, light: CGFloat) -> Color {
        Color(nsColor: pick(dark: NSColor(white: 1, alpha: dark), light: NSColor(white: 0, alpha: light)))
    }
}

/// The desktop behind a window, for the glass look. Clear glass where macOS has it
/// (26 and later), a blur before that.
struct GlassBackground: NSViewRepresentable {
    func makeNSView(context: Context) -> NSView {
        // The check keeps this building with older developer tools, which lack the class.
        #if compiler(>=6.2)
        if #available(macOS 26.0, *) {
            let glass = NSGlassEffectView()
            glass.style = .clear
            glass.cornerRadius = 0
            return glass
        }
        #endif
        let blur = NSVisualEffectView()
        blur.material = .popover
        blur.blendingMode = .behindWindow
        blur.state = .active
        return blur
    }

    func updateNSView(_ view: NSView, context: Context) {}

    /// Switches a glass view that macOS made, such as a popover's, between clear and regular.
    static func clear(_ view: NSView, _ on: Bool) {
        #if compiler(>=6.2)
        if #available(macOS 26.0, *), let glass = view as? NSGlassEffectView {
            glass.style = on ? .clear : .regular
        }
        #endif
    }
}

extension Color {
    /// The colour a white pixel becomes at this temperature.
    init(kelvin: Double) {
        let m = ColorTemperature.multipliers(kelvin: kelvin)
        self.init(red: m.r, green: m.g, blue: m.b)
    }
}

/// Warmth is laid out on a log scale so the deep reds get as much room as the whites.
enum WarmthScale {
    private static let low = ColorTemperature.minimum
    private static let ratio = log(ColorTemperature.neutral / ColorTemperature.minimum)

    static func unit(_ kelvin: Double) -> Double {
        log(max(kelvin, low) / low) / ratio
    }

    static func kelvin(_ unit: Double) -> Double {
        let k = low * exp(min(max(unit, 0), 1) * ratio)
        return min(max((k / 50).rounded() * 50, low), ColorTemperature.neutral)
    }

    static let gradient = LinearGradient(
        colors: stride(from: 0.0, through: 1.0, by: 0.1).map { Color(kelvin: low * exp($0 * ratio)) },
        startPoint: .leading, endPoint: .trailing)
}

/// A slider with a custom track. `value` is in 0...1.
struct TrackSlider<Track: ShapeStyle>: View {
    @Binding var value: Double
    var track: Track
    var accessibilityLabel: String
    var accessibilityValue: String
    var step: Double = 0.01
    /// Dims the part of the track to the right of the thumb.
    var showsProgress = false

    private let thumb: CGFloat = 20
    private let trackHeight: CGFloat = 8

    var body: some View {
        GeometryReader { geo in
            let travel = max(geo.size.width - thumb, 1)
            let x = min(max(value, 0), 1) * travel
            ZStack(alignment: .leading) {
                Capsule()
                    .fill(track)
                    .frame(height: trackHeight)
                    .overlay(alignment: .trailing) {
                        if showsProgress {
                            Capsule()
                                .fill(Theme.trackCover)
                                .frame(width: max(geo.size.width - x - thumb / 2, 0), height: trackHeight)
                        }
                    }
                    .clipShape(Capsule())
                    .overlay(Capsule().strokeBorder(Theme.stroke, lineWidth: 0.5))
                Circle()
                    .fill(Color.white)
                    .frame(width: thumb, height: thumb)
                    .shadow(color: .black.opacity(0.45), radius: 3, y: 1)
                    .offset(x: x)
            }
            .frame(height: geo.size.height)
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0).onChanged { gesture in
                    value = min(max((gesture.location.x - thumb / 2) / travel, 0), 1)
                }
            )
        }
        .frame(height: 24)
        .accessibilityElement()
        .accessibilityLabel(accessibilityLabel)
        .accessibilityValue(accessibilityValue)
        .accessibilityAdjustableAction { direction in
            switch direction {
            case .increment: value = min(value + step, 1)
            case .decrement: value = max(value - step, 0)
            @unknown default: break
            }
        }
    }
}

struct SwitchStyle: ToggleStyle {
    var tint: Color = Theme.accent
    var label: String

    func makeBody(configuration: Configuration) -> some View {
        Button {
            configuration.isOn.toggle()
        } label: {
            Capsule()
                .fill(configuration.isOn ? tint : Theme.idle)
                .frame(width: 38, height: 22)
                .overlay(alignment: configuration.isOn ? .trailing : .leading) {
                    Circle()
                        .fill(Color.white)
                        .padding(2)
                        .shadow(color: .black.opacity(0.3), radius: 1.5, y: 0.5)
                }
                .animation(.easeOut(duration: 0.16), value: configuration.isOn)
                .contentShape(Capsule())
            }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
        .accessibilityValue(configuration.isOn ? "On" : "Off")
    }
}

struct SegmentedPicker: View {
    @Binding var selection: Mode
    @Namespace private var namespace

    var body: some View {
        HStack(spacing: 0) {
            ForEach(Mode.allCases) { mode in
                Button {
                    withAnimation(.easeOut(duration: 0.18)) { selection = mode }
                } label: {
                    Text(mode.title)
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(selection == mode ? Theme.primary : Theme.secondary)
                        .frame(maxWidth: .infinity)
                        .frame(height: 30)
                        .background {
                            if selection == mode {
                                RoundedRectangle(cornerRadius: 7, style: .continuous)
                                    .fill(Theme.raised)
                                    .matchedGeometryEffect(id: "selection", in: namespace)
                            }
                        }
                }
                .buttonStyle(.plain)
                .accessibilityValue(selection == mode ? "Selected" : "")
            }
        }
        .padding(3)
        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Theme.well))
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Theme.stroke, lineWidth: 0.5))
    }
}

struct Card<Content: View>: View {
    @ViewBuilder var content: Content

    var body: some View {
        content
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Theme.card))
            .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Theme.stroke, lineWidth: 0.5))
    }
}

struct SectionLabel: View {
    let title: String
    var value: String?

    var body: some View {
        HStack {
            Text(title)
                .font(.system(size: 11, weight: .semibold))
                .kerning(0.6)
                .textCase(.uppercase)
                .foregroundStyle(Theme.tertiary)
            Spacer()
            if let value {
                Text(value)
                    .font(.system(size: 12, weight: .medium))
                    .monospacedDigit()
                    .foregroundStyle(Theme.secondary)
            }
        }
    }
}

/// A time of day with fifteen-minute steppers. `minutes` is minutes after midnight.
struct TimeStepper: View {
    let title: String
    let symbol: String
    @Binding var minutes: Int

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: symbol)
                .font(.system(size: 11))
                .foregroundStyle(Theme.secondary)
                .frame(width: 16)
            Text(title)
                .font(.system(size: 12))
                .foregroundStyle(Theme.primary)
            Spacer()
            stepButton("minus", by: -15)
            Text(Self.format(minutes))
                .font(.system(size: 12, weight: .medium))
                .monospacedDigit()
                .foregroundStyle(Theme.primary)
                .frame(width: 42)
            stepButton("plus", by: 15)
        }
        .frame(height: 20)
    }

    private func stepButton(_ symbol: String, by delta: Int) -> some View {
        Button {
            minutes = ((minutes + delta) % 1440 + 1440) % 1440
        } label: {
            Image(systemName: symbol)
                .font(.system(size: 9, weight: .bold))
                .foregroundStyle(Theme.secondary)
                .frame(width: 20, height: 20)
                .background(Circle().fill(Theme.fill))
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
    }

    static func format(_ minutes: Int) -> String {
        String(format: "%02d:%02d", minutes / 60, minutes % 60)
    }
}
