import Foundation

// MARK: - 03 Habit

@MainActor
final class HabitDetailViewModel {
    private(set) var detail: HabitDetail
    private let todayIndex: Int
    private(set) var hasCheckedInToday = false

    /// - Parameter todayIndex: Monday = 0 … Sunday = 6.
    init(detail: HabitDetail, todayIndex: Int) {
        self.detail = detail
        self.todayIndex = min(max(todayIndex, 0), 6)
        let today: CheckInState = detail.checkIns.last?[self.todayIndex] ?? CheckInState.none
        hasCheckedInToday = today != CheckInState.none
    }

    /// e.g. "35%", or "–" before the first analysis.
    var automaticityText: String { detail.automaticity.map(Self.percent) ?? "–" }

    var progressNote: String {
        guard let day = detail.day else {
            return String(localized: "Habits take about \(detail.typicalDays) days on average.", comment: "Habit strength explanation, not started")
        }
        return String(
            localized: "Day \(day). Habits take about \(detail.typicalDays) days on average, and one missed day doesn't reset your progress.",
            comment: "Habit strength explanation"
        )
    }

    var beforeText: String? { detail.before.map(Self.percent) }
    var afterText: String? { detail.after.map(Self.percent) }

    private nonisolated static func percent(_ share: Double) -> String { "\(Int((share * 100).rounded()))%" }

    /// Records today's check-in in the current week.
    func checkInToday(as state: CheckInState = .done) {
        guard !hasCheckedInToday, !detail.checkIns.isEmpty else { return }
        detail.checkIns[detail.checkIns.count - 1][todayIndex] = state
        hasCheckedInToday = true
    }

    func undoCheckInToday() {
        guard hasCheckedInToday, !detail.checkIns.isEmpty else { return }
        detail.checkIns[detail.checkIns.count - 1][todayIndex] = CheckInState.none
        hasCheckedInToday = false
    }
}

// MARK: - 04 Green Hours

enum GridIntensity: Equatable {
    case window, clean, medium, high
    /// No forecast for this hour.
    case unknown
}

@MainActor
final class GreenHoursViewModel {
    /// At or below: "clean" (Figma `green-soft`). At or above `highThreshold`: "high CO₂" (`orange`).
    static let cleanThreshold = 260
    static let highThreshold = 345

    let forecast: GreenHoursForecast

    init(forecast: GreenHoursForecast) {
        self.forecast = forecast
    }

    func intensity(at hour: Int) -> GridIntensity {
        if forecast.window.contains(hour) { return .window }
        guard let grams = forecast.gramsPerKWh[hour] else { return .unknown }
        if grams <= Self.cleanThreshold { return .clean }
        if grams >= Self.highThreshold { return .high }
        return .medium
    }

    /// e.g. "12:00–15:00".
    var windowText: String {
        String(format: "%02d:00–%02d:00", forecast.window.lowerBound, forecast.window.upperBound)
    }

    /// Mean intensity inside the window, rounded down to 10 g ("about 180 g").
    var windowGrams: Int {
        let values: [Int] = forecast.window.compactMap { forecast.gramsPerKWh[$0] }
        guard !values.isEmpty else { return 0 }
        let mean = Double(values.reduce(0, +)) / Double(values.count)
        let tens = (mean / 10).rounded(.down)
        return Int(tens) * 10
    }

    var peak: (hour: Int, grams: Int) {
        var best = (hour: 0, grams: Int.min)
        for (hour, value) in forecast.gramsPerKWh.enumerated() {
            if let grams = value, grams > best.grams { best = (hour, grams) }
        }
        return best
    }

    /// e.g. "About 180 g CO₂/kWh, less than half of the 07:00 peak (400 g)."
    var summary: String {
        let peak = peak
        let comparison = windowGrams * 2 < peak.grams
            ? String(localized: "less than half of", comment: "Intensity comparison")
            : String(localized: "lower than", comment: "Intensity comparison")
        return String(
            localized: "About \(windowGrams) g CO₂/kWh, \(comparison) the \(String(format: "%02d:00", peak.hour)) peak (\(peak.grams) g).",
            comment: "Green window summary"
        )
    }
}

// MARK: - 05 Habit catalogue

@MainActor
final class HabitCatalogueViewModel {
    enum Status { case inPlan, next }

    let habits: [Habit]
    private let inPlan: Set<String>
    private let nextCode: String?

    var query = ""
    var category: HabitCategory?

    init(habits: [Habit], inPlan: Set<String>, nextCode: String?) {
        self.habits = habits
        self.inPlan = inPlan
        self.nextCode = nextCode
    }

    var title: String { String(localized: "\(habits.count) habits", comment: "Habit catalogue title") }

    func count(of category: HabitCategory) -> Int {
        habits.filter { $0.category == category }.count
    }

    var visibleHabits: [Habit] {
        let trimmed = query.trimmingCharacters(in: .whitespaces)
        return habits.filter { habit in
            (category == nil || habit.category == category)
                && (trimmed.isEmpty || [habit.code, habit.title, habit.topic ?? ""].contains {
                    $0.range(of: trimmed, options: [.caseInsensitive, .diacriticInsensitive]) != nil
                })
        }
    }

    func status(of habit: Habit) -> Status? {
        if inPlan.contains(habit.code) { return .inPlan }
        if habit.code == nextCode { return .next }
        return nil
    }
}

// MARK: - 06 Quick wins

@MainActor
final class QuickWinsViewModel {
    private(set) var items: [QuickWin]

    init(items: [QuickWin] = QuickWin.sample) {
        self.items = items
    }

    var doneCount: Int { items.filter(\.isDone).count }

    /// Takes over the list as saved by the server.
    func replaceItems(_ items: [QuickWin]) {
        self.items = items
    }

    func toggle(_ code: String) {
        guard let index = items.firstIndex(where: { $0.code == code }) else { return }
        items[index].isDone.toggle()
        if items[index].isDone, items[index].doneDetail == nil {
            items[index].doneDetail = String(localized: "Done today", comment: "Quick win done detail")
        }
    }

    /// e.g. "H21 · One decision, big impact" / "H17 · Done in week 1".
    func subtitle(for item: QuickWin) -> String {
        let detail = item.isDone ? item.doneDetail : item.detail
        return [item.code, detail].compactMap { $0 }.joined(separator: " · ")
    }
}

// MARK: - 07 WG

@MainActor
final class WGViewModel {
    let overview: WGOverview

    init(overview: WGOverview) {
        self.overview = overview
    }

    var header: String {
        String(localized: "WG \(overview.name) · \(overview.members.count) flatmates", comment: "WG header")
    }

    var challengeHeader: String {
        String(localized: "\(overview.challengeMonth) challenge · \(overview.daysLeft) days left", comment: "WG challenge header")
    }

    /// Each member's share of the goal, for the stacked bar.
    var contributionFractions: [Double] {
        guard overview.goal > 0 else { return overview.contributions.map { _ in 0 } }
        return overview.contributions.map { Double($0 ?? 0) / Double(overview.goal) }
    }

    var unsignedMembers: [Flatmate] {
        overview.members.filter { !overview.signedBy.contains($0.id) }
    }

    /// Whether the signed-in user still has to sign.
    var needsMySignature: Bool {
        !overview.rules.isEmpty && unsignedMembers.contains(where: \.isMe)
    }

    /// The API accepts at most 10 rules.
    var canAddRule: Bool { overview.rules.count < 10 }

    func rules(adding text: String) -> [WGOverview.Rule] {
        overview.rules + [WGOverview.Rule(text: text, code: nil)]
    }

    func rules(removingAt index: Int) -> [WGOverview.Rule] {
        var rules = overview.rules
        rules.remove(at: index)
        return rules
    }

    var signatureStatus: String {
        let unsigned = unsignedMembers
        switch unsigned.count {
        case 0: return String(localized: "Everyone has signed", comment: "WG agreement status")
        case 1: return String(localized: "\(unsigned[0].name) hasn't signed yet", comment: "WG agreement status")
        default: return String(localized: "\(unsigned.count) flatmates haven't signed yet", comment: "WG agreement status")
        }
    }
}

// MARK: - 09 Data & privacy

/// User-controlled privacy switches, stored with the account.
struct PrivacySettings: Equatable, Sendable {
    var shareProgressWithWG = true
    /// Anonymous model training is opt-in (GDPR).
    var improveRecommendations = false
    var reminders = true
}
