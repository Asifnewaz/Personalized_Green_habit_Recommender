import Foundation

/// What the habit catalogue shows.
struct CatalogueContent: Equatable {
    let habits: [Habit]
    let inPlan: Set<String>
    let nextCode: String?
}

/// The WG tab: either the shared flat or the way into one.
enum WGContent: Equatable {
    case noWG
    case overview(WGOverview)
}

/// Changes to the WG the user is in.
enum WGAction: Equatable {
    /// Replaces the agreement. Everyone has to sign again.
    case setRules([WGOverview.Rule])
    case sign
    case rotateInviteCode
    case leave
}

/// Everything the tabbed app reads and writes.
/// `RemoteMainAppData` talks to the backend; `SampleMainAppData` serves tests and debug deep links.
@MainActor
protocol MainAppDataProviding: AnyObject {
    func home() async throws -> HomeDashboard
    func plan() async throws -> PlanTabContent
    func startHabit(_ code: String) async throws
    func dismissHabit(_ code: String) async throws
    func habitDetail(_ code: String) async throws -> HabitDetail
    /// Checks in for today and returns how the server rated it.
    func checkIn(_ code: String) async throws -> CheckInState
    /// Removes today's check-in.
    func undoCheckIn(_ code: String) async throws
    func greenHours() async throws -> GreenHoursForecast
    func catalogue() async throws -> CatalogueContent
    func quickWins() async throws -> [QuickWin]
    func setQuickWin(_ code: String, isDone: Bool) async throws -> [QuickWin]
    func wg() async throws -> WGContent
    func createWG(name: String) async throws
    func joinWG(inviteCode: String) async throws
    func perform(_ action: WGAction) async throws
    func impact() async throws -> ImpactSummary
    func greenSoftware() async throws -> GreenSoftwareReport
    func privacySettings() async throws -> PrivacySettings
    func updatePrivacySettings(from old: PrivacySettings, to new: PrivacySettings) async throws
    /// Everything stored about the user, as JSON.
    func exportData() async throws -> Data
    func deleteAccount() async throws
}

// MARK: - Backend

@MainActor
final class RemoteMainAppData: MainAppDataProviding {
    private let client: APIClient
    private let homeHours: HomeHoursStore
    private let now: () -> Date

    init(client: APIClient, homeHours: HomeHoursStore, now: @escaping () -> Date = { .now }) {
        self.client = client
        self.homeHours = homeHours
        self.now = now
    }

    func home() async throws -> HomeDashboard {
        HomeDashboard(dto: try await client.get("me/dashboard"))
    }

    func plan() async throws -> PlanTabContent {
        PlanTabContent(dto: try await client.get("me/plan"))
    }

    func startHabit(_ code: String) async throws {
        try await client.data(.post, "me/plan/habits/\(code)/start")
    }

    func dismissHabit(_ code: String) async throws {
        try await client.data(.post, "me/plan/habits/\(code)/dismiss")
    }

    func habitDetail(_ code: String) async throws -> HabitDetail {
        HabitDetail(dto: try await client.get("me/habits/\(code)"))
    }

    func checkIn(_ code: String) async throws -> CheckInState {
        let date = now()
        let response: CheckInResponseDTO = try await client.send(
            .put, "me/habits/\(code)/check-ins/\(BerlinDate.dayString(date))",
            body: CheckInRequestDTO(occurredAt: date.ISO8601Format())
        )
        return CheckInState(apiValue: response.state)
    }

    func undoCheckIn(_ code: String) async throws {
        try await client.data(.delete, "me/habits/\(code)/check-ins/\(BerlinDate.dayString(now()))")
    }

    // MARK: Green Hours

    /// Tomorrow's forecast once it's published (early evening), today's before that.
    func greenHours() async throws -> GreenHoursForecast {
        let today = now()
        for (day, isTomorrow) in [(BerlinDate.tomorrow(after: today), true), (today, false)] {
            do {
                if let forecast = try await greenHours(on: day, isTomorrow: isTomorrow) { return forecast }
            } catch let error as APIError where error.code == "grid_data_not_ready" {
                continue
            }
        }
        throw APIError.problem(status: 503, code: "grid_data_not_ready")
    }

    /// `nil` if the forecast for `day` is too patchy to contain a window.
    private func greenHours(on day: Date, isTomorrow: Bool) async throws -> GreenHoursForecast? {
        let query = ["date": BerlinDate.dayString(day)]
        let grid: GridIntensityDTO = try await client.get("grid/intensity", query: query, authorized: false)
        guard grid.gramsPerKwh.count == 24 else { throw APIError.invalidResponse }
        let personal: GreenHoursDTO = try await client.get("me/green-hours", query: query)

        // The server knows the window only if the user shares home hours; otherwise it's found here.
        let homeHours = GreenWindow.homeHours(try await homeSlots(), on: day)
        let window: Range<Int>
        if let shared = personal.window, (0..<shared.endHour).contains(shared.startHour), shared.endHour <= 24 {
            window = shared.startHour..<shared.endHour
        } else if let local = GreenWindow.best(in: grid.gramsPerKwh, homeHours: homeHours) {
            window = local
        } else {
            return nil
        }

        var suggestions = personal.suggestions.map {
            TimingSuggestion(code: $0.code, title: $0.title, detail: $0.detail, time: $0.time)
        }
        if suggestions.isEmpty { suggestions = try await timingSuggestions(in: window) }
        return GreenHoursForecast(gramsPerKWh: grid.gramsPerKwh, homeHours: homeHours, window: window,
                                  dayLabel: Self.dayLabel(day, isTomorrow: isTomorrow, source: grid.source),
                                  suggestions: suggestions)
    }

    private func homeSlots() async throws -> Set<HomeSlot> {
        guard let userID = client.sessionStore.session?.userID else { return [] }
        let local = homeHours.slots(for: userID)
        guard local.isEmpty else { return local }
        // New phone: the answers come back only if the user chose to share them.
        let profile: ProfileDTO = try await client.get("me/profile")
        let shared = Set((profile.homeSlots ?? []).compactMap(HomeSlot.init(dto:)))
        if !shared.isEmpty { homeHours.save(shared, for: userID) }
        return shared
    }

    /// The active timing habits, starting with the window.
    private func timingSuggestions(in window: Range<Int>) async throws -> [TimingSuggestion] {
        let plan: PlanDTO = try await client.get("me/plan")
        let time = String(format: "%02d:00", window.lowerBound)
        return HabitCatalog.all
            .filter { $0.category == .timing && Self.isActive(plan.statuses[$0.code]) }
            .map { TimingSuggestion(code: $0.code, title: $0.title, detail: $0.categoryLine, time: time) }
    }

    /// e.g. "Tomorrow · Tue 24 Nov · SMARD forecast".
    private static func dayLabel(_ day: Date, isTomorrow: Bool, source: String) -> String {
        let formatter = DateFormatter()
        formatter.timeZone = BerlinDate.calendar.timeZone
        formatter.setLocalizedDateFormatFromTemplate("EEEdMMM")
        let date = formatter.string(from: day)
        return isTomorrow
            ? String(localized: "Tomorrow · \(date) · \(source) forecast", comment: "Forecast day label")
            : String(localized: "Today · \(date) · \(source) forecast", comment: "Forecast day label")
    }

    // MARK: Catalogue and quick wins

    func catalogue() async throws -> CatalogueContent {
        let list: HabitListDTO = try await client.get("habits", authorized: false)
        let plan: PlanDTO = try await client.get("me/plan")
        return CatalogueContent(
            habits: list.habits.compactMap(Habit.init(dto:)),
            inPlan: Set(plan.statuses.filter { Self.isActive($0.value) }.keys),
            nextCode: plan.next?.code
        )
    }

    private static func isActive(_ status: String?) -> Bool {
        status == "active" || status == "automatic"
    }

    func quickWins() async throws -> [QuickWin] {
        let list: QuickWinsDTO = try await client.get("me/quick-wins")
        return Self.sorted(list)
    }

    func setQuickWin(_ code: String, isDone: Bool) async throws -> [QuickWin] {
        let list: QuickWinsDTO = try await client.send(.put, "me/quick-wins/\(code)", body: QuickWinRequestDTO(done: isDone))
        return Self.sorted(list)
    }

    /// Keeps the order of the design; actions it doesn't know go last.
    private static func sorted(_ list: QuickWinsDTO) -> [QuickWin] {
        let order = QuickWin.sample.map(\.code)
        func rank(_ code: String) -> Int { order.firstIndex(of: code) ?? order.count }
        return list.items.map(QuickWin.init(dto:)).sorted { (rank($0.code), $0.code) < (rank($1.code), $1.code) }
    }

    // MARK: WG

    func wg() async throws -> WGContent {
        do {
            return .overview(WGOverview(dto: try await client.get("wgs/current")))
        } catch let error as APIError where error.code == "no_wg" {
            return .noWG
        }
    }

    func createWG(name: String) async throws {
        try await client.data(.post, "wgs", body: CreateWGRequestDTO(name: name))
    }

    func joinWG(inviteCode: String) async throws {
        try await client.data(.post, "wgs/join", body: JoinWGRequestDTO(inviteCode: inviteCode))
    }

    func perform(_ action: WGAction) async throws {
        switch action {
        case .setRules(let rules):
            let body = AgreementRequestDTO(rules: rules.map { .init(text: $0.text, habitCode: $0.code) })
            try await client.data(.put, "wgs/current/agreement", body: body)
        case .sign: try await client.data(.post, "wgs/current/agreement/sign")
        case .rotateInviteCode: try await client.data(.post, "wgs/current/invite-code/rotate")
        case .leave: try await client.data(.post, "wgs/current/leave")
        }
    }

    // MARK: Impact, privacy, footprint

    func impact() async throws -> ImpactSummary {
        ImpactSummary(dto: try await client.get("me/impact"))
    }

    func greenSoftware() async throws -> GreenSoftwareReport {
        GreenSoftwareReport(dto: try await client.get("meta/green-software", authorized: false))
    }

    func privacySettings() async throws -> PrivacySettings {
        PrivacySettings(dto: try await client.get("me/settings"))
    }

    func updatePrivacySettings(from old: PrivacySettings, to new: PrivacySettings) async throws {
        try await client.data(.put, "me/settings", body: SettingsDTO(changesFrom: old, to: new))
    }

    func exportData() async throws -> Data {
        try await client.data(.get, "me/export")
    }

    func deleteAccount() async throws {
        let userID = client.sessionStore.session?.userID
        try await client.data(.delete, "me")
        if let userID { homeHours.remove(for: userID) }
        client.sessionStore.clear()
    }
}

// MARK: - Sample data

/// Figma sample content without a server. Changes are accepted but not kept.
@MainActor
final class SampleMainAppData: MainAppDataProviding {
    func home() async throws -> HomeDashboard { StubHomeDashboardProvider().dashboard(userName: nil) }
    func plan() async throws -> PlanTabContent { .sample }
    func startHabit(_ code: String) async throws {}
    func dismissHabit(_ code: String) async throws {}
    func habitDetail(_ code: String) async throws -> HabitDetail { .sample }
    func checkIn(_ code: String) async throws -> CheckInState { .done }
    func undoCheckIn(_ code: String) async throws {}
    func greenHours() async throws -> GreenHoursForecast { .sample }
    func catalogue() async throws -> CatalogueContent {
        CatalogueContent(habits: HabitCatalog.all, inPlan: ["H01", "H05"], nextCode: "H07")
    }
    func quickWins() async throws -> [QuickWin] { QuickWin.sample }
    func setQuickWin(_ code: String, isDone: Bool) async throws -> [QuickWin] {
        let viewModel = QuickWinsViewModel()
        if viewModel.items.first(where: { $0.code == code })?.isDone != isDone { viewModel.toggle(code) }
        return viewModel.items
    }
    func wg() async throws -> WGContent { .overview(.sample) }
    func createWG(name: String) async throws {}
    func joinWG(inviteCode: String) async throws {}
    func perform(_ action: WGAction) async throws {}
    func impact() async throws -> ImpactSummary { .sample }
    func greenSoftware() async throws -> GreenSoftwareReport { .sample }
    func privacySettings() async throws -> PrivacySettings { PrivacySettings() }
    func updatePrivacySettings(from old: PrivacySettings, to new: PrivacySettings) async throws {}
    func exportData() async throws -> Data { Data("{}".utf8) }
    func deleteAccount() async throws {}
}
