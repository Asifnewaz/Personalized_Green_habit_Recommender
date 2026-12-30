import Foundation
import Testing
@testable import HomeEnergyCoach

// MARK: - Test doubles

/// Answers requests from a script: "METHOD /path" → answers in order (the last one repeats).
private actor FakeServer: HTTPTransport {
    struct Answer {
        var status = 200
        var body: String
    }

    private var answers: [String: [Answer]]
    private let isOffline: Bool
    private(set) var requests: [URLRequest] = []

    init(_ answers: [String: [Answer]] = [:], isOffline: Bool = false) {
        self.answers = answers
        self.isOffline = isOffline
    }

    func send(_ request: URLRequest) async throws -> (Data, URLResponse) {
        requests.append(request)
        if isOffline { throw URLError(.cannotConnectToHost) }
        let url = request.url!
        var key = "\(request.httpMethod ?? "") \(url.path())"
        if let query = url.query() { key += "?\(query)" }
        guard var queue = answers[key], let answer = queue.first else { throw URLError(.badURL) }
        if queue.count > 1 {
            queue.removeFirst()
            answers[key] = queue
        }
        // Let other requests start, as on a real network.
        await Task.yield()
        return (Data(answer.body.utf8), HTTPURLResponse(url: url, statusCode: answer.status, httpVersion: nil, headerFields: nil)!)
    }

    func count(of path: String) -> Int {
        requests.filter { $0.url?.path() == path }.count
    }
}

@MainActor
private final class MemoryStorage: SecureStoring {
    var data: Data?
    func read() -> Data? { data }
    func write(_ data: Data) { self.data = data }
    func delete() { data = nil }
}

@MainActor
private func decode<Value: Decodable>(_ json: String) throws -> Value {
    try APIClient.decoder.decode(Value.self, from: Data(json.utf8))
}

@MainActor
private func signedInStore(remember: Bool = true, storage: MemoryStorage? = nil) throws -> SessionStore {
    let store = SessionStore(storage: storage ?? MemoryStorage())
    store.signIn(try decode(APIFixtures.auth), remember: remember)
    return store
}

@MainActor
private func makeClient(_ server: FakeServer, store: SessionStore) -> APIClient {
    APIClient(baseURL: URL(string: "http://api.test")!, transport: server, sessionStore: store)
}

// MARK: - Contract

/// The recorded backend answers decode and map to what the screens expect.
@MainActor
struct APIContractTests {
    @Test func planSummaryHidesWhatRDoesNotProvideYet() throws {
        let plan = PlanSummary(dto: try decode(APIFixtures.planSummary))
        #expect(plan.firstHabits.map(\.code) == ["H05", "H01", "H07"])
        #expect(plan.firstHabits.map(\.strength) == [3, 2, 1])
        #expect(plan.userTypeName == nil)
        #expect(plan.footprintKgPerMonth == nil)
        #expect(plan.footprintRatio == 0)
    }

    @Test func planTab() throws {
        let plan = PlanTabContent(dto: try decode(APIFixtures.planActive))
        #expect(plan.next?.code == "H07")
        #expect(plan.next?.categoryLine == "Reduction · heating")
        #expect(plan.next?.effort == "Medium")
        #expect(plan.next?.impact == nil)
        #expect(plan.next?.reasons.count == 2)
        #expect(plan.alternatives.count == 3)
    }

    @Test func habitDetailBeforeTheFirstAnalysis() throws {
        let detail = HabitDetail(dto: try decode(APIFixtures.habitDetail))
        #expect(detail.checkIns.count == 4)
        #expect(detail.reminderStages.map(\.level) == [3, 1, 0])

        let viewModel = HabitDetailViewModel(detail: detail, todayIndex: 1) // Tuesday
        #expect(viewModel.hasCheckedInToday)
        #expect(viewModel.automaticityText == "–")
        #expect(viewModel.beforeText == nil)
        #expect(viewModel.progressNote.hasPrefix("Day 1."))
    }

    @Test func dashboard() throws {
        let viewModel = HomeViewModel(dashboard: HomeDashboard(dto: try decode(APIFixtures.dashboard)),
                                      locale: Locale(identifier: "en_GB"))
        #expect(viewModel.greeting == "Hi Lena")
        #expect(viewModel.weekTitle == "This week")
        #expect(viewModel.trendText == nil)
        #expect(viewModel.barFractions == [0, 1, 0, 0, 0, 0, 0])
        #expect(viewModel.greenWindowSubtitle == "Good time for H01 · laundry")
        #expect(viewModel.habitStatusText == "Day 1")
    }

    @Test func dashboardOfANewUser() throws {
        let viewModel = HomeViewModel(dashboard: HomeDashboard(dto: try decode(APIFixtures.dashboardEmpty)),
                                      locale: Locale(identifier: "en_GB"))
        #expect(viewModel.weeklyChangeText == "0.0") // not "−0.0"
        #expect(viewModel.habitStatusText == nil)
        #expect(viewModel.nextHabitTitle == nil)
    }

    @Test func quickWins() throws {
        let list: QuickWinsDTO = try decode(APIFixtures.quickWins)
        let viewModel = QuickWinsViewModel(items: list.items.map(QuickWin.init(dto:)))
        #expect(viewModel.items.count == 6)
        #expect(viewModel.doneCount == 1)
        #expect(viewModel.subtitle(for: viewModel.items[0]) == "H17 · Done in week 1")
        #expect(viewModel.items.first { $0.code == "H22" }?.opensWG == true)
    }

    @Test func wgKeepsPrivateProgressPrivate() throws {
        let viewModel = WGViewModel(overview: WGOverview(dto: try decode(APIFixtures.wg)))
        #expect(viewModel.overview.members.map(\.name) == ["Lena", "Jonas"])
        #expect(viewModel.overview.contributions == [1, nil]) // Jonas doesn't share his progress
        #expect(viewModel.overview.total == 1)
        #expect(viewModel.signatureStatus == "Jonas hasn't signed yet")
        #expect(!viewModel.needsMySignature) // Lena is signed in and has signed
    }

    @Test func remainingScreens() throws {
        let impact = ImpactSummary(dto: try decode(APIFixtures.impact))
        #expect(impact.co2SavedKg == 0.2)
        #expect(impact.quickWinsDone == 1 && impact.quickWinsTotal == 6)
        #expect(impact.userType == nil && impact.comparisons.isEmpty)

        let report = GreenSoftwareReport(dto: try decode(APIFixtures.greenSoftware))
        #expect(report.sprints.isEmpty)
        #expect(report.metrics.count == 3)
        #expect(report.metrics.allSatisfy { $0.change == nil })

        #expect(PrivacySettings(dto: try decode(APIFixtures.settings)) == PrivacySettings())

        let habits: HabitListDTO = try decode(APIFixtures.habits)
        #expect(habits.habits.compactMap(Habit.init(dto:)) == HabitCatalog.all)
    }

    @Test func onlyChangedSwitchesAreSent() throws {
        var new = PrivacySettings()
        new.reminders = false
        let body = try APIClient.encoder.encode(SettingsDTO(changesFrom: PrivacySettings(), to: new))
        #expect(String(decoding: body, as: UTF8.self) == #"{"reminders":false}"#)
    }

    @Test func problemsUseTheMostSpecificCode() throws {
        let invalid: ProblemDTO = try decode(APIFixtures.validation)
        #expect(invalid.specificCode == "email_invalid")
        let taken: ProblemDTO = try decode(APIFixtures.emailTaken)
        #expect(taken.specificCode == "email_taken")
    }
}

// MARK: - Questionnaire

@MainActor
struct ProfileRequestTests {
    private var draft: PlanSetupDraft {
        var draft = PlanSetupDraft()
        draft.flatSize = .from50To80
        draft.postcode = "60311"
        draft.hotWater = .centralBoiler
        draft.showerDuration = .from5To10
        draft.heating = .gasCentral
        draft.appliances = [.washer, .gamingPC]
        draft.homeSlots = [HomeSlot(part: .midday, days: .weekdays)]
        draft.focusAreas = [.cuttingCO2]
        return draft
    }

    private func json(_ draft: PlanSetupDraft) throws -> [String: Any] {
        let request = try #require(ProfileRequestDTO(draft: draft))
        let object = try JSONSerialization.jsonObject(with: APIClient.encoder.encode(request))
        return try #require(object as? [String: Any])
    }

    @Test func usesTheKeysAndValuesOfTheAPI() throws {
        let body = try json(draft)
        #expect(body["household_size"] as? Int == 3)
        #expect(body["flat_size"] as? String == "50_to_80")
        #expect(body["shower_duration"] as? String == "5_to_10")
        #expect(body["appliances"] as? [String] == ["washer", "gaming_pc"])
        #expect(body["laundry_loads_per_week"] as? Int == 2)
        #expect(body["dishwasher_runs_per_week"] == nil) // no dishwasher
        #expect(body["focus_areas"] as? [String] == ["cutting_co2"])
        #expect(body["nudge_frequency"] as? String == "few_times_a_week")
        #expect(body["shares_check_ins_anonymously"] as? Bool == false)
    }

    @Test func homeHoursLeaveThePhoneOnlyWithConsent() throws {
        #expect(try json(draft)["home_slots"] == nil)
        var consenting = draft
        consenting.sharesCheckInsAnonymously = true
        #expect(try json(consenting)["home_slots"] as? [[String: String]] == [["part": "midday", "days": "weekdays"]])
    }

    @Test func unansweredQuestionsAreRejected() {
        #expect(ProfileRequestDTO(draft: PlanSetupDraft()) == nil)
    }
}

// MARK: - Green window

struct GreenWindowTests {
    @Test func picksTheCleanestWindowThatOverlapsHomeHours() {
        var grams: [Int?] = Array(repeating: 380, count: 24)
        for hour in 12..<15 { grams[hour] = 180 }
        for hour in 19..<22 { grams[hour] = 250 }
        #expect(GreenWindow.best(in: grams, homeHours: []) == 12..<15)
        #expect(GreenWindow.best(in: grams, homeHours: [13]) == 12..<15)
        #expect(GreenWindow.best(in: grams, homeHours: Set(18..<22)) == 19..<22)
    }

    @Test func skipsHoursWithoutForecast() {
        var grams: [Int?] = Array(repeating: nil, count: 24)
        #expect(GreenWindow.best(in: grams, homeHours: []) == nil)
        for hour in 4..<7 { grams[hour] = 300 }
        #expect(GreenWindow.best(in: grams, homeHours: []) == 4..<7)
    }

    @Test func nightRunsPastMidnight() {
        let tuesday = ISO8601DateFormatter().date(from: "2026-11-24T11:00:00Z")!
        let slots: Set = [HomeSlot(part: .night, days: .weekdays), HomeSlot(part: .midday, days: .weekend)]
        #expect(GreenWindow.homeHours(slots, on: tuesday) == [22, 23, 0, 1, 2, 3, 4, 5])
    }
}

// MARK: - Session and client

@MainActor
struct SessionStoreTests {
    @Test func remembersOnlyWhenAsked() throws {
        let storage = MemoryStorage()
        _ = try signedInStore(remember: false, storage: storage)
        #expect(storage.data == nil)

        let store = try signedInStore(remember: true, storage: storage)
        store.markProfileSaved()
        let restored = SessionStore(storage: storage)
        #expect(restored.session?.userName == "Lena")
        #expect(restored.session?.hasProfile == true)
        #expect(restored.accessToken == nil) // the access token is never saved

        restored.clear()
        #expect(storage.data == nil)
    }
}

@MainActor
struct APIClientTests {
    private typealias Answer = FakeServer.Answer

    @Test func renewsAnExpiredTokenAndRepeatsTheRequest() async throws {
        let server = FakeServer([
            "GET /v1/me/plan": [Answer(status: 401, body: APIFixtures.unauthorized), Answer(body: APIFixtures.plan)],
            "POST /v1/auth/refresh": [Answer(body: APIFixtures.refresh)],
        ])
        let plan: PlanDTO = try await makeClient(server, store: try signedInStore()).get("me/plan")
        #expect(plan.next?.code == "H05")
        #expect(await server.requests.map { $0.url?.path() } == ["/v1/me/plan", "/v1/auth/refresh", "/v1/me/plan"])
        #expect(await server.requests.last?.value(forHTTPHeaderField: "Authorization") == "Bearer test-access-token")
    }

    /// Refresh tokens rotate: a second refresh with the same token would sign the user out.
    @Test func parallelRequestsShareOneRefresh() async throws {
        let storage = MemoryStorage()
        _ = try signedInStore(storage: storage)
        let server = FakeServer([
            "GET /v1/me/plan": [Answer(body: APIFixtures.plan)],
            "GET /v1/me/dashboard": [Answer(body: APIFixtures.dashboard)],
            "POST /v1/auth/refresh": [Answer(body: APIFixtures.refresh)],
        ])
        // As after a relaunch: a remembered session without an access token.
        let client = makeClient(server, store: SessionStore(storage: storage))
        async let plan: PlanDTO = client.get("me/plan")
        async let dashboard: DashboardDTO = client.get("me/dashboard")
        _ = try await (plan, dashboard)
        #expect(await server.count(of: "/v1/auth/refresh") == 1)
    }

    @Test func rejectedRefreshSignsOutOnce() async throws {
        let server = FakeServer([
            "GET /v1/me/plan": [Answer(status: 401, body: APIFixtures.unauthorized)],
            "POST /v1/auth/refresh": [Answer(status: 401, body: APIFixtures.refreshReused)],
        ])
        let store = try signedInStore()
        let client = makeClient(server, store: store)
        var expirations = 0
        client.onSessionExpired = { expirations += 1 }
        for _ in 0..<2 {
            await #expect(throws: APIError.sessionExpired) { try await client.data(.get, "me/plan") }
        }
        #expect(expirations == 1)
        #expect(store.session == nil)
    }

    @Test func beingOfflineKeepsTheSession() async throws {
        let store = try signedInStore()
        let client = makeClient(FakeServer(isOffline: true), store: store)
        await #expect(throws: APIError.unreachable) { try await client.data(.get, "me/plan") }
        #expect(store.session != nil)
    }
}

@MainActor
struct RemoteMainAppDataTests {
    private typealias Answer = FakeServer.Answer

    /// Tuesday, 24 Nov 2026, 12:20 in Berlin.
    private let now = ISO8601DateFormatter().date(from: "2026-11-24T11:20:00Z")!

    private func makeData(_ server: FakeServer, slots: Set<HomeSlot> = []) throws -> RemoteMainAppData {
        let defaults = try #require(UserDefaults(suiteName: "RemoteMainAppDataTests-\(UUID().uuidString)"))
        let homeHours = HomeHoursStore(defaults: defaults)
        let store = try signedInStore()
        homeHours.save(slots, for: try #require(store.session?.userID))
        return RemoteMainAppData(client: makeClient(server, store: store), homeHours: homeHours, now: { [now] in now })
    }

    @Test func showsTodayUntilTomorrowsForecastIsOut() async throws {
        let server = FakeServer([
            "GET /v1/grid/intensity?date=2026-11-25": [Answer(status: 503, body: APIFixtures.gridNotReady)],
            "GET /v1/grid/intensity?date=2026-11-24": [Answer(body: APIFixtures.grid)],
            "GET /v1/me/green-hours?date=2026-11-24": [Answer(body: APIFixtures.greenHours)],
            "GET /v1/me/plan": [Answer(body: APIFixtures.planActive)],
        ])
        // The server doesn't know the home hours, so the window is found on the phone.
        let forecast = try await makeData(server, slots: [HomeSlot(part: .midday, days: .weekdays)]).greenHours()
        #expect(forecast.window == 12..<15)
        #expect(forecast.homeHours == Set(10..<14))
        #expect(forecast.dayLabel.hasPrefix("Today"))
        #expect(forecast.suggestions.map(\.code) == ["H01"])
        #expect(GreenHoursViewModel(forecast: forecast).windowGrams == 180)
    }

    @Test func noForecastAtAllIsReported() async throws {
        let server = FakeServer([
            "GET /v1/grid/intensity?date=2026-11-25": [Answer(status: 503, body: APIFixtures.gridNotReady)],
            "GET /v1/grid/intensity?date=2026-11-24": [Answer(status: 503, body: APIFixtures.gridNotReady)],
        ])
        let data = try makeData(server)
        await #expect(throws: APIError.problem(status: 503, code: "grid_data_not_ready")) { try await data.greenHours() }
    }

    @Test func missingWGIsAStateNotAnError() async throws {
        let server = FakeServer(["GET /v1/wgs/current": [Answer(status: 404, body: APIFixtures.noWG)]])
        #expect(try await makeData(server).wg() == .noWG)
    }

    @Test func wgActionsUseTheirEndpoints() async throws {
        let answer = [Answer(body: APIFixtures.wg)]
        let server = FakeServer([
            "PUT /v1/wgs/current/agreement": answer,
            "POST /v1/wgs/current/agreement/sign": answer,
            "POST /v1/wgs/current/invite-code/rotate": answer,
            "POST /v1/wgs/current/leave": [Answer(status: 204, body: "")],
        ])
        let data = try makeData(server)
        try await data.perform(.setRules([WGOverview.Rule(text: "Lights off", code: nil)]))
        try await data.perform(.sign)
        try await data.perform(.rotateInviteCode)
        try await data.perform(.leave)
        let body = try #require(await server.requests.first?.httpBody)
        #expect(String(decoding: body, as: UTF8.self) == #"{"rules":[{"text":"Lights off"}]}"#)
        #expect(await server.requests.count == 4)
    }

    @Test func undoRemovesTodaysCheckIn() async throws {
        let server = FakeServer(["DELETE /v1/me/habits/H01/check-ins/2026-11-24": [Answer(status: 204, body: "")]])
        try await makeData(server).undoCheckIn("H01")

        let viewModel = HabitDetailViewModel(detail: .sample, todayIndex: 5)
        viewModel.undoCheckInToday()
        #expect(!viewModel.hasCheckedInToday)
        #expect(viewModel.detail.checkIns.last?[5] == CheckInState.none)
    }

    @Test func checkInUsesTheBerlinDay() async throws {
        let server = FakeServer(["PUT /v1/me/habits/H01/check-ins/2026-11-24": [Answer(body: APIFixtures.checkIn)]])
        #expect(try await makeData(server).checkIn("H01") == .done)
        let body = try #require(await server.requests.first?.httpBody)
        #expect(String(decoding: body, as: UTF8.self) == #"{"occurred_at":"2026-11-24T11:20:00Z"}"#)
    }
}
