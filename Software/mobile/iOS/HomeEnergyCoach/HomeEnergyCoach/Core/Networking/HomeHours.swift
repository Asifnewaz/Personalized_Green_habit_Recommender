import Foundation

/// Keeps the "When are you usually home?" answers on this phone, one entry per account.
/// The server only gets them if the user shares check-ins.
@MainActor
final class HomeHoursStore {
    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    func slots(for userID: String) -> Set<HomeSlot> {
        guard let data = defaults.data(forKey: key(userID)),
              let slots = try? JSONDecoder().decode([HomeSlotDTO].self, from: data) else { return [] }
        return Set(slots.compactMap(HomeSlot.init(dto:)))
    }

    func save(_ slots: Set<HomeSlot>, for userID: String) {
        defaults.set(try? JSONEncoder().encode(slots.map(HomeSlotDTO.init(slot:))), forKey: key(userID))
    }

    func remove(for userID: String) {
        defaults.removeObject(forKey: key(userID))
    }

    private func key(_ userID: String) -> String { "homeSlots.\(userID)" }
}

/// Finds the greenest time of a day on the phone, with the same rules as the backend.
enum GreenWindow {
    static let length = 3

    /// Hours (0…23) covered by the slots that apply to `date`.
    static func homeHours(_ slots: Set<HomeSlot>, on date: Date) -> Set<Int> {
        let days: DayType = BerlinDate.weekdayIndex(date) >= 5 ? .weekend : .weekdays
        return slots.filter { $0.days == days }.reduce(into: Set<Int>()) { hours, slot in
            hours.formUnion(slot.part.hourRange.map { $0 % 24 })
        }
    }

    /// The three-hour window with the lowest mean intensity that overlaps the home hours.
    /// Any window counts when no home hours are known.
    static func best(in grams: [Int?], homeHours: Set<Int>) -> Range<Int>? {
        guard grams.count >= length else { return nil }
        var best: (window: Range<Int>, total: Int)?
        for start in 0...(grams.count - length) {
            let window = start..<(start + length)
            let values = window.compactMap { grams[$0] }
            guard values.count == length,
                  homeHours.isEmpty || window.contains(where: homeHours.contains) else { continue }
            let total = values.reduce(0, +)
            if best == nil || total < best!.total { best = (window, total) }
        }
        return best?.window
    }
}

extension DayPart {
    /// Same hours as `hours`; "night" runs past midnight (22…29).
    var hourRange: Range<Int> {
        switch self {
        case .morning: 6..<10
        case .midday: 10..<14
        case .afternoon: 14..<18
        case .evening: 18..<22
        case .night: 22..<30
        }
    }
}
