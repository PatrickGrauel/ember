import Foundation

/// The brightness levels the user picked and when, and the daily curve they add up to.
struct Habits: Codable, Equatable {
    struct Choice: Codable, Equatable {
        let date: Date
        /// Where the sun was, as `Sun.position`, so the curve moves with place and season.
        let minute: Double
        let level: Double
    }

    private(set) var choices: [Choice] = []

    static let daysNeeded = 7
    static let choicesNeeded = 10
    private static let distinctDaysNeeded = 4
    private static let limit = 500
    /// How far a choice reaches to either side of its time of day, in minutes.
    private static let reach = 75.0
    private static let halfLife = 14.0 * 86400
    /// Pull of the fallback level, so that a time of day without choices stays sensible.
    private static let fallbackWeight = 0.5

    mutating func record(_ level: Double, at date: Date, minute: Double) {
        // A second change soon after the first corrects it rather than adding to it.
        if let last = choices.last, date.timeIntervalSince(last.date) < 15 * 60 { choices.removeLast() }
        choices.append(Choice(date: date, minute: minute, level: level))
        if choices.count > Self.limit { choices.removeFirst(choices.count - Self.limit) }
    }

    /// Day of learning, starting at 1. 0 before the first choice.
    func day(at now: Date) -> Int {
        guard let first = choices.first else { return 0 }
        return max(Int(now.timeIntervalSince(first.date) / 86400), 0) + 1
    }

    func isReady(at now: Date) -> Bool {
        guard day(at: now) > Self.daysNeeded, choices.count >= Self.choicesNeeded else { return false }
        return Set(choices.map { Calendar.current.startOfDay(for: $0.date) }).count >= Self.distinctDaysNeeded
    }

    /// Average of the choices made around this time of day, recent ones counting more.
    func level(minute: Double, fallback: Double) -> Double {
        guard let newest = choices.last?.date else { return fallback }
        var total = Self.fallbackWeight
        var sum = Self.fallbackWeight * fallback
        for choice in choices {
            let apart = abs(choice.minute - minute)
            let distance = min(apart, 1440 - apart) / Self.reach
            // Age is measured from the newest choice: going weeks without a correction means
            // the curve is right, not that it is out of date.
            let age = max(newest.timeIntervalSince(choice.date), 0) / Self.halfLife
            let weight = exp(-distance * distance / 2) * pow(0.5, age)
            total += weight
            sum += weight * choice.level
        }
        return sum / total
    }
}
