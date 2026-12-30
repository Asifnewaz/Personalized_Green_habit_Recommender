import Foundation

// Wire format of the `/v1` API, see `Software/backend/API_REFERENCE.md`.
// Names are camelCase versions of the JSON keys; `APIClient` converts the case.

struct ProblemDTO: Decodable {
    struct FieldError: Decodable {
        let code: String
    }

    let code: String
    let errors: [FieldError]?

    /// Several invalid fields share the code `validation_failed`; the first field says more.
    var specificCode: String {
        code == "validation_failed" ? errors?.first?.code ?? code : code
    }
}

// MARK: - Account

struct RegisterRequestDTO: Encodable {
    let name: String
    let email: String
    let password: String
    let inviteCode: String?
    let acceptsTerms: Bool
    let termsVersion: String
}

struct LogInRequestDTO: Encodable {
    let email: String
    let password: String
}

struct RefreshRequestDTO: Encodable {
    let refreshToken: String
}

struct AuthResponseDTO: Decodable {
    struct User: Decodable {
        let id: String
        let name: String
        let hasProfile: Bool
    }

    let accessToken: String
    let refreshToken: String
    let user: User
}

/// `PUT /me/settings` accepts any subset, so only changed switches are sent.
struct SettingsDTO: Codable, Equatable {
    var shareProgressWithWg: Bool?
    var improveRecommendations: Bool?
    var reminders: Bool?
}

// MARK: - Questionnaire and plan

struct HomeSlotDTO: Codable, Equatable {
    let part: String
    let days: String
}

struct ProfileRequestDTO: Encodable {
    let householdSize: Int
    let flatSize: String
    let postcode: String
    let yearlyKwh: Int?
    let hotWater: String
    let showerDuration: String
    let heating: String
    let appliances: [String]
    let laundryLoadsPerWeek: Int?
    let dishwasherRunsPerWeek: Int?
    let homeSlots: [HomeSlotDTO]?
    let washerHasDelayTimer: Bool
    let focusAreas: [String]
    let nudgeFrequency: String
    let sharesCheckInsAnonymously: Bool
}

struct ProfileDTO: Decodable {
    let homeSlots: [HomeSlotDTO]?
}

struct ReasonDTO: Decodable {
    let text: String
}

struct UserTypeDTO: Decodable {
    let name: String
    let clusterCount: Int?
    let method: String?
}

struct PlanSummaryDTO: Decodable {
    struct FirstHabit: Decodable {
        let code: String
        let title: String
        let strength: Int
        let reason: ReasonDTO
    }

    let userType: UserTypeDTO?
    let headline: String
    let explanation: String
    let footprintKgPerMonth: Double?
    let similarWgsKgPerMonth: Double?
    let firstHabits: [FirstHabit]
}

struct PlanDTO: Decodable {
    struct Next: Decodable {
        let code: String
        let title: String
        let category: String
        let topic: String?
        let reasons: [ReasonDTO]
        let impact: Int?
        let effort: Int?
        let timing: String?
    }

    struct Alternative: Decodable {
        let code: String
        let title: String
        let detail: String
        let fit: Int
    }

    let next: Next?
    let alternatives: [Alternative]
    /// Habit code → `next`, `active`, `automatic` or `dismissed`.
    let statuses: [String: String]
}

// MARK: - Habits and check-ins

struct HabitListDTO: Decodable {
    struct Item: Decodable {
        let code: String
        let title: String
        let category: String
        let topic: String?
    }

    let habits: [Item]
}

struct HabitDetailDTO: Decodable {
    struct CheckIns: Decodable {
        let grid: [[String]]
    }

    struct Stage: Decodable {
        let frequencyPerWeek: Int
        let period: String
        let isCurrent: Bool
    }

    struct Effect: Decodable {
        let before: Double
        let after: Double
        let metric: String
    }

    let code: String
    let automaticity: Double?
    let day: Int?
    let typicalDays: Int
    let checkIns: CheckIns
    let reminderStages: [Stage]
    let effect: Effect?
}

struct CheckInRequestDTO: Encodable {
    /// ISO 8601 with an offset; the server decides whether it was a green hour.
    let occurredAt: String
}

struct CheckInResponseDTO: Decodable {
    let state: String
}

// MARK: - Green hours

struct GridIntensityDTO: Decodable {
    let source: String
    /// 24 values, one per Berlin hour; `null` where the forecast has no value.
    let gramsPerKwh: [Int?]
}

struct GreenHoursDTO: Decodable {
    struct Window: Decodable {
        let startHour: Int
        let endHour: Int
    }

    struct Suggestion: Decodable {
        let code: String
        let title: String
        let detail: String
        let time: String
    }

    let window: Window?
    let suggestions: [Suggestion]
}

// MARK: - Dashboard

struct DashboardDTO: Decodable {
    struct GreenWindow: Decodable {
        let startsAt: String
        let endsAt: String
        let habitCode: String?
        let habitShortName: String?
    }

    struct HabitInProgress: Decodable {
        let code: String
        let title: String
        let day: Int?
        let automaticity: Double?
        let typicalDays: Int
    }

    struct NextHabit: Decodable {
        let code: String
        let shortName: String
        let reason: ReasonDTO?
    }

    let userName: String
    let wgName: String?
    let weeklyChangeKg: Double
    let improvementVsLastWeek: Double?
    let dailyKg: [Double?]
    let greenWindow: GreenWindow?
    let habitInProgress: HabitInProgress?
    let nextHabit: NextHabit?
}

// MARK: - Quick wins

struct QuickWinRequestDTO: Encodable {
    let done: Bool
}

struct QuickWinsDTO: Decodable {
    struct Item: Decodable {
        let code: String
        let title: String
        let detail: String?
        let done: Bool
        let doneWeek: Int?
        let badge: String?
        let opensWg: Bool?
    }

    let items: [Item]
}

// MARK: - WG

struct CreateWGRequestDTO: Encodable {
    let name: String
}

struct JoinWGRequestDTO: Encodable {
    let inviteCode: String
}

struct AgreementRequestDTO: Encodable {
    struct Rule: Encodable {
        let text: String
        let habitCode: String?
    }

    let rules: [Rule]
}

struct WGDTO: Decodable {
    struct Member: Decodable {
        let id: String
        let name: String
        let avatarColor: String
        let isMe: Bool
    }

    struct Contribution: Decodable {
        let memberId: String
        let count: Int
    }

    struct Challenge: Decodable {
        let month: String
        let daysLeft: Int
        let title: String
        let goal: Int
        let total: Int
        let contributions: [Contribution]
    }

    struct Rule: Decodable {
        let text: String
        let habitCode: String?
    }

    struct Agreement: Decodable {
        let code: String
        let rules: [Rule]
        let signedBy: [String]
    }

    let name: String
    let inviteCode: String
    let members: [Member]
    let challenge: Challenge
    let agreement: Agreement
}

// MARK: - Impact

struct ImpactDTO: Decodable {
    struct QuickWins: Decodable {
        let done: Int
        let total: Int
    }

    struct Comparison: Decodable {
        let title: String
        let before: Double
        let after: Double
        /// `share` (0…1) or `celsius`.
        let unit: String
    }

    let weeks: Int
    let co2SavedKg: Double
    let automaticHabits: Int
    let habitsInProgress: Int
    let quickWins: QuickWins
    let comparisons: [Comparison]
    let userType: UserTypeDTO?
}

// MARK: - Green software

struct GreenSoftwareDTO: Decodable {
    struct Sprint: Decodable {
        let name: String
        let whPerUserDay: Double
    }

    struct Metric: Decodable {
        let icon: String
        let title: String
        let unit: String
        let value: Double
        /// Relative change, e.g. -0.38.
        let change: Double?
    }

    let sprints: [Sprint]
    let metrics: [Metric]
    let changes: [String]
}
