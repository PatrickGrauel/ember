import SwiftUI

/// Today as a world map. Left to right is time of day, which is also longitude: the map
/// slides under a day and night that stay put, so your place is always at "now". Where
/// your latitude meets the edge of the light is your sunrise and sunset. Land takes the
/// warmth and brightness Ember will give the screen at that hour; the bars below show both.
struct SunMap: View {
    @ObservedObject var engine: Engine
    let place: Sun.Place

    private let mapHeight: CGFloat = 114
    private let barHeight: CGFloat = 30

    var body: some View {
        TimelineView(.everyMinute) { context in
            content(now: context.date)
        }
    }

    private func content(now date: Date) -> some View {
        let sun = Sun.geometry(on: date, longitude: place.longitude, in: .current)
        let times = Sun.times(on: date, at: place, in: .current)
        let now = Engine.minutes(of: date)
        let slots = 96
        let plan = (0..<slots).map { slot -> (color: Color, level: Double) in
            let minute = (Double(slot) + 0.5) * 1440 / Double(slots)
            return (Color(kelvin: engine.scheduledKelvin(minutes: minute)), engine.plannedLevel(minute: minute))
        }

        return VStack(spacing: 4) {
            Canvas { context, size in
                let map = CGRect(x: 0, y: 0, width: size.width, height: mapHeight)
                drawSky(in: &context, map: map, sun: sun)
                drawLand(in: &context, map: map, now: now, plan: plan, sun: sun)
                drawEdge(in: &context, map: map, sun: sun)
                drawPlace(in: &context, map: map, now: now, times: times)
                drawPlan(in: &context, size: size, now: now, plan: plan)
            }
            .frame(height: mapHeight + 4 + barHeight)
            .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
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
        .accessibilityElement()
        .accessibilityLabel("Day and night map")
        .accessibilityValue(times.map {
            "Sunrise \(TimeStepper.format($0.rise)), sunset \(TimeStepper.format($0.set))"
        } ?? "The sun doesn't rise or set today")
    }

    // MARK: Geometry

    private func x(_ minute: Double, _ map: CGRect) -> CGFloat { map.width * minute / 1440 }

    private func y(_ latitude: Double, _ map: CGRect) -> CGFloat {
        map.height * (World.north - latitude) / (World.north - World.south)
    }

    /// Latitude where the sun is on the horizon, for each moment across the map.
    private func edge(_ map: CGRect, _ sun: (noon: Double, declination: Double)) -> [CGPoint] {
        (0...240).map { step in
            let minute = Double(step) * 6
            return CGPoint(x: x(minute, map), y: y(Sun.edgeLatitude(minute: minute, sun: sun), map))
        }
    }

    // MARK: Drawing

    private func drawSky(in context: inout GraphicsContext, map: CGRect, sun: (noon: Double, declination: Double)) {
        context.fill(Path(map), with: .color(Color(red: 0.045, green: 0.05, blue: 0.085)))
        // In northern summer the light is on the north side of the edge, in winter the south.
        let far = sun.declination >= 0 ? map.minY - 200 : map.maxY + 200
        var light = Path()
        light.addLines(edge(map, sun))
        light.addLine(to: CGPoint(x: map.maxX, y: far))
        light.addLine(to: CGPoint(x: map.minX, y: far))
        light.closeSubpath()
        var clipped = context
        clipped.clip(to: Path(map))
        clipped.fill(light, with: .linearGradient(
            Gradient(colors: [Color(red: 0.16, green: 0.27, blue: 0.42), Color(red: 0.24, green: 0.36, blue: 0.50)]),
            startPoint: .zero, endPoint: CGPoint(x: 0, y: map.maxY)))
    }

    private func drawLand(
        in context: inout GraphicsContext, map: CGRect, now: Double,
        plan: [(color: Color, level: Double)], sun: (noon: Double, declination: Double)
    ) {
        let size = map.width / (360 / World.step) * 0.74
        for dot in World.dots {
            // Four minutes of time per degree of longitude, counted from where you are.
            let minute = (now + (dot.longitude - place.longitude) * 4 + 2880).truncatingRemainder(dividingBy: 1440)
            let hour = plan[min(Int(minute / 1440 * Double(plan.count)), plan.count - 1)]
            let rect = CGRect(
                x: x(minute, map) - size / 2, y: y(dot.latitude, map) - size / 2, width: size, height: size)
            context.fill(Path(ellipseIn: rect), with: .color(hour.color.opacity(0.3 + 0.7 * hour.level)))
        }
    }

    private func drawEdge(in context: inout GraphicsContext, map: CGRect, sun: (noon: Double, declination: Double)) {
        var line = Path()
        line.addLines(edge(map, sun))
        var clipped = context
        clipped.clip(to: Path(map))
        var glow = clipped
        glow.addFilter(.blur(radius: 4))
        glow.stroke(line, with: .color(Theme.accent.opacity(0.9)), lineWidth: 5)
        clipped.stroke(line, with: .color(Color(red: 1, green: 0.78, blue: 0.5)), lineWidth: 1.5)
    }

    private func drawPlace(
        in context: inout GraphicsContext, map: CGRect, now: Double, times: (rise: Int, set: Int)?
    ) {
        let height = min(max(y(place.latitude, map), 8), map.height - 8)
        var line = Path()
        line.move(to: CGPoint(x: 0, y: height))
        line.addLine(to: CGPoint(x: map.width, y: height))
        context.stroke(line, with: .color(.white.opacity(0.35)), style: StrokeStyle(lineWidth: 0.75, dash: [2, 3]))

        if let times {
            for (symbol, minute) in [("sunrise.fill", times.rise), ("sunset.fill", times.set)] {
                let point = CGPoint(x: x(Double(minute), map), y: height)
                let mark = CGRect(x: point.x - 2.5, y: point.y - 2.5, width: 5, height: 5)
                context.fill(Path(ellipseIn: mark), with: .color(Color(red: 1, green: 0.78, blue: 0.5)))
                let label = context.resolve(
                    Text("\(Image(systemName: symbol)) \(TimeStepper.format(minute))")
                        .font(.system(size: 9.5, weight: .semibold)).foregroundColor(.white))
                let size = label.measure(in: map.size)
                // Under the line, unless that would run off the map.
                let below = height + size.height + 12 < map.height
                let center = CGPoint(
                    x: min(max(point.x, size.width / 2 + 7), map.width - size.width / 2 - 7),
                    y: height + (below ? 1 : -1) * (size.height / 2 + 8))
                let pill = CGRect(
                    x: center.x - size.width / 2 - 5, y: center.y - size.height / 2 - 2,
                    width: size.width + 10, height: size.height + 4)
                context.fill(Path(roundedRect: pill, cornerRadius: pill.height / 2), with: .color(.black.opacity(0.62)))
                context.draw(label, at: center)
            }
        }

        let here = CGPoint(x: x(now, map), y: height)
        var glow = context
        glow.addFilter(.blur(radius: 5))
        glow.fill(Path(ellipseIn: CGRect(x: here.x - 8, y: here.y - 8, width: 16, height: 16)),
                  with: .color(Theme.accent))
        let dot = Path(ellipseIn: CGRect(x: here.x - 4, y: here.y - 4, width: 8, height: 8))
        context.fill(dot, with: .color(.white))
        context.stroke(dot, with: .color(Theme.accent), lineWidth: 2)
    }

    /// Bars for the day ahead: colour is warmth, height is brightness.
    private func drawPlan(
        in context: inout GraphicsContext, size: CGSize, now: Double, plan: [(color: Color, level: Double)]
    ) {
        let top = mapHeight + 4
        context.fill(Path(CGRect(x: 0, y: top, width: size.width, height: barHeight)), with: .color(Color(red: 0.11, green: 0.105, blue: 0.11)))
        let width = size.width / CGFloat(plan.count)
        for (index, slot) in plan.enumerated() {
            let height = barHeight * slot.level
            let bar = CGRect(x: CGFloat(index) * width, y: top + barHeight - height, width: width + 0.5, height: height)
            context.fill(Path(bar), with: .color(slot.color))
        }
        let marker = CGRect(x: size.width * now / 1440 - 1.5, y: top - 1, width: 3, height: barHeight + 1)
        context.fill(Path(marker), with: .color(.black))
        context.fill(Path(marker.insetBy(dx: 0.75, dy: 0)), with: .color(.white))
    }
}
