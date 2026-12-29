import Foundation

/// Sunrise and sunset. Without a real location, the place is the reference city of the
/// Mac's time zone, which can be far off in a wide zone.
enum Sun {
    struct Place: Equatable {
        let latitude: Double
        let longitude: Double
    }

    static func place(for zone: TimeZone) -> Place? {
        guard let table = try? String(contentsOfFile: "/usr/share/zoneinfo/zone.tab", encoding: .utf8) else { return nil }
        for line in table.split(separator: "\n") where !line.hasPrefix("#") {
            let fields = line.split(separator: "\t")
            if fields.count >= 3, fields[2] == zone.identifier { return parse(String(fields[1])) }
        }
        return nil
    }

    /// Parses ISO 6709 coordinates: ±DDMM±DDDMM or ±DDMMSS±DDDMMSS.
    static func parse(_ text: String) -> Place? {
        guard let split = text.dropFirst().firstIndex(where: { $0 == "+" || $0 == "-" }) else { return nil }
        func degrees(_ part: Substring, width: Int) -> Double? {
            let digits = part.dropFirst()
            guard digits.count >= width + 2, let whole = Double(digits.prefix(width)),
                  let minutes = Double(digits.dropFirst(width).prefix(2)) else { return nil }
            let seconds = Double(digits.dropFirst(width + 2)) ?? 0
            return (part.first == "-" ? -1 : 1) * (whole + minutes / 60 + seconds / 3600)
        }
        guard let latitude = degrees(text[..<split], width: 2),
              let longitude = degrees(text[split...], width: 3) else { return nil }
        return Place(latitude: latitude, longitude: longitude)
    }

    /// Clock time as a position in the sun's day: sunrise is always 360 and sunset always
    /// 1080, with day and night stretched to fit. The same light lands on the same number
    /// in any season or place.
    static func position(of minute: Double, rise: Int, set: Int) -> Double {
        func since(_ start: Double, _ m: Double) -> Double { (m - start + 2880).truncatingRemainder(dividingBy: 1440) }
        let daylight = since(Double(rise), Double(set))
        guard daylight > 0 else { return minute }
        let afterRise = since(Double(rise), minute)
        let position = afterRise < daylight
            ? 360 + afterRise / daylight * 720
            : 1080 + (afterRise - daylight) / (1440 - daylight) * 720
        return position.truncatingRemainder(dividingBy: 1440)
    }

    /// Local sunrise and sunset in minutes after midnight, or nil when the sun
    /// doesn't rise or set that day.
    static func times(on date: Date, at place: Place, in zone: TimeZone) -> (rise: Int, set: Int)? {
        let (noon, declination) = geometry(on: date, longitude: place.longitude, in: zone)
        let latitude = place.latitude * .pi / 180
        let cosine = cos(90.833 * .pi / 180) / (cos(latitude) * cos(declination)) - tan(latitude) * tan(declination)
        guard abs(cosine) <= 1 else { return nil }
        let half = acos(cosine) * 180 / .pi * 4
        func wrap(_ m: Double) -> Int { ((Int(m.rounded()) % 1440) + 1440) % 1440 }
        return (wrap(noon - half), wrap(noon + half))
    }

    /// Sunrise and sunset for reading habits against. Near the poles the real ones crowd
    /// together or vanish, so the day is kept between 6 and 18 hours, centred on solar noon.
    static func habitDay(on date: Date, at place: Place, in zone: TimeZone) -> (rise: Int, set: Int) {
        let (noon, declination) = geometry(on: date, longitude: place.longitude, in: zone)
        let latitude = place.latitude * .pi / 180
        let cosine = cos(90.833 * .pi / 180) / (cos(latitude) * cos(declination)) - tan(latitude) * tan(declination)
        let half = min(max(acos(min(max(cosine, -1), 1)) * 180 / .pi * 4, 180), 540)
        func wrap(_ m: Double) -> Int { ((Int(m.rounded()) % 1440) + 1440) % 1440 }
        return (wrap(noon - half), wrap(noon + half))
    }

    /// Latitude, in degrees, that has the sun on its horizon at this local minute.
    static func edgeLatitude(minute: Double, sun: (noon: Double, declination: Double)) -> Double {
        // At an equinox the edge runs pole to pole; a sliver of tilt keeps it a drawable curve.
        let tilt = abs(sun.declination) < 0.01 ? (sun.declination < 0 ? -0.01 : 0.01) : sun.declination
        return atan(-cos((minute - sun.noon) / 4 * .pi / 180) / tan(tilt)) * 180 / .pi
    }

    /// Solar noon in local minutes after midnight, and the sun's declination in radians.
    static func geometry(on date: Date, longitude: Double, in zone: TimeZone) -> (noon: Double, declination: Double) {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = zone
        let day = Double(calendar.ordinality(of: .day, in: .year, for: date) ?? 1)
        // NOAA's low-accuracy equations, good to a couple of minutes.
        let g = 2 * Double.pi / 365 * (day - 0.5)
        let equation = 229.18 * (0.000075 + 0.001868 * cos(g) - 0.032077 * sin(g)
            - 0.014615 * cos(2 * g) - 0.040849 * sin(2 * g))
        let declination = 0.006918 - 0.399912 * cos(g) + 0.070257 * sin(g) - 0.006758 * cos(2 * g)
            + 0.000907 * sin(2 * g) - 0.002697 * cos(3 * g) + 0.00148 * sin(3 * g)
        let noon = 720 - 4 * longitude - equation + Double(zone.secondsFromGMT(for: date)) / 60
        return (noon, declination)
    }
}
