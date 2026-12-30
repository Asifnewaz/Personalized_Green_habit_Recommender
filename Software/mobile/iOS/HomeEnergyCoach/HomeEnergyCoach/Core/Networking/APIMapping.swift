import Foundation

// Translates between the wire format (`APIModels`) and the models the screens use.

// MARK: - Questionnaire answers → API

extension ProfileRequestDTO {
    /// `nil` if a required question is unanswered; the setup screens prevent that.
    init?(draft: PlanSetupDraft) {
        guard let flatSize = draft.flatSize, let hotWater = draft.hotWater,
              let showerDuration = draft.showerDuration, let heating = draft.heating else { return nil }
        self.init(
            householdSize: draft.householdSize,
            flatSize: flatSize.apiValue,
            postcode: draft.postcode,
            yearlyKwh: draft.yearlyKWh,
            hotWater: hotWater.apiValue,
            showerDuration: showerDuration.apiValue,
            heating: heating.apiValue,
            appliances: Appliance.allCases.filter(draft.appliances.contains).map(\.apiValue),
            laundryLoadsPerWeek: draft.appliances.contains(.washer) ? draft.laundryLoadsPerWeek : nil,
            dishwasherRunsPerWeek: draft.appliances.contains(.dishwasher) ? draft.dishwasherRunsPerWeek : nil,
            // Home hours leave the phone only with consent.
            homeSlots: draft.sharesCheckInsAnonymously ? draft.homeSlots.map(HomeSlotDTO.init(slot:)) : nil,
            washerHasDelayTimer: draft.appliances.contains(.washer) && draft.washerHasDelayTimer,
            focusAreas: CoachFocus.allCases.filter(draft.focusAreas.contains).map(\.apiValue),
            nudgeFrequency: draft.nudgeFrequency.apiValue,
            sharesCheckInsAnonymously: draft.sharesCheckInsAnonymously
        )
    }
}

extension FlatSize {
    var apiValue: String {
        switch self {
        case .under50: "under_50"
        case .from50To80: "50_to_80"
        case .from80To110: "80_to_110"
        case .over110: "over_110"
        }
    }
}

extension HotWaterSystem {
    var apiValue: String {
        switch self {
        case .centralBoiler: "central_boiler"
        case .electricInstant: "electric_instant"
        case .electricTank: "electric_tank"
        case .notSure: "not_sure"
        }
    }
}

extension ShowerDuration {
    var apiValue: String {
        switch self {
        case .under5: "under_5"
        case .from5To10: "5_to_10"
        case .over10: "over_10"
        }
    }
}

extension HeatingSystem {
    var apiValue: String {
        switch self {
        case .gasCentral: "gas_central"
        case .district: "district"
        case .electricHeaters: "electric_heaters"
        case .heatPump: "heat_pump"
        }
    }
}

extension Appliance {
    var apiValue: String {
        switch self {
        case .washer: "washer"
        case .dishwasher: "dishwasher"
        case .dryer: "dryer"
        case .oven: "oven"
        case .gamingPC: "gaming_pc"
        case .eScooter: "e_scooter"
        case .fanHeater: "fan_heater"
        case .freezer: "freezer"
        }
    }
}

extension DayPart {
    var apiValue: String {
        switch self {
        case .morning: "morning"
        case .midday: "midday"
        case .afternoon: "afternoon"
        case .evening: "evening"
        case .night: "night"
        }
    }
}

extension DayType {
    var apiValue: String {
        switch self {
        case .weekdays: "weekdays"
        case .weekend: "weekend"
        }
    }
}

extension CoachFocus {
    var apiValue: String {
        switch self {
        case .cuttingCO2: "cutting_co2"
        case .savingMoney: "saving_money"
        case .withMyWG: "with_my_wg"
        case .seeingProgress: "seeing_progress"
        }
    }
}

extension NudgeFrequency {
    var apiValue: String {
        switch self {
        case .weekly: "weekly"
        case .fewTimesAWeek: "few_times_a_week"
        case .daily: "daily"
        }
    }
}

extension HomeSlotDTO {
    init(slot: HomeSlot) {
        self.init(part: slot.part.apiValue, days: slot.days.apiValue)
    }
}

extension HomeSlot {
    init?(dto: HomeSlotDTO) {
        guard let part = DayPart.allCases.first(where: { $0.apiValue == dto.part }),
              let days = DayType.allCases.first(where: { $0.apiValue == dto.days }) else { return nil }
        self.init(part: part, days: days)
    }
}

// MARK: - Settings

extension PrivacySettings {
    init(dto: SettingsDTO) {
        self.init()
        shareProgressWithWG = dto.shareProgressWithWg ?? shareProgressWithWG
        improveRecommendations = dto.improveRecommendations ?? improveRecommendations
        reminders = dto.reminders ?? reminders
    }
}

extension SettingsDTO {
    /// Only the switches that differ, so two quick changes can't overwrite each other.
    init(changesFrom old: PrivacySettings, to new: PrivacySettings) {
        self.init(
            shareProgressWithWg: old.shareProgressWithWG == new.shareProgressWithWG ? nil : new.shareProgressWithWG,
            improveRecommendations: old.improveRecommendations == new.improveRecommendations ? nil : new.improveRecommendations,
            reminders: old.reminders == new.reminders ? nil : new.reminders
        )
    }
}

// MARK: - API → plan

extension PlanSummary {
    static let habitsShown = 3

    init(dto: PlanSummaryDTO) {
        self.init(
            userTypeName: dto.userType?.name,
            userTypeSource: dto.userType.flatMap { type in
                guard let count = type.clusterCount, let method = type.method else { return nil }
                return String(localized: "1 of \(count) user types · R \(method)", comment: "User type source")
            },
            headline: dto.headline,
            explanation: dto.explanation,
            footprintKgPerMonth: dto.footprintKgPerMonth.map { Int($0.rounded()) },
            similarWGsKgPerMonth: dto.similarWgsKgPerMonth.map { Int($0.rounded()) },
            firstHabits: dto.firstHabits.prefix(Self.habitsShown).map {
                RecommendedHabit(code: $0.code, title: $0.title, reason: $0.reason.text, strength: $0.strength)
            }
        )
    }
}

extension PlanTabContent {
    init(dto: PlanDTO) {
        self.init(
            next: dto.next.map { next in
                let habit = Habit(code: next.code, title: next.title,
                                  category: HabitCategory(apiValue: next.category) ?? .reduction, topic: next.topic)
                return PlanRecommendation(
                    code: next.code,
                    categoryLine: habit.categoryLine,
                    title: next.title,
                    reasons: next.reasons.map(\.text),
                    impact: next.impact.flatMap(Self.levelText),
                    impactLevel: next.impact,
                    effort: next.effort.flatMap(Self.levelText),
                    timing: next.timing
                )
            },
            alternatives: dto.alternatives.map {
                HabitSuggestion(code: $0.code, title: $0.title, detail: $0.detail, fit: $0.fit)
            }
        )
    }

    /// Impact and effort come as 1…3.
    private static func levelText(_ level: Int) -> String? {
        switch level {
        case 1: String(localized: "Low", comment: "Effort level")
        case 2: String(localized: "Medium", comment: "Impact or effort level")
        case 3: String(localized: "High", comment: "Impact level")
        default: nil
        }
    }
}

// MARK: - API → habits

extension HabitCategory {
    init?(apiValue: String) {
        switch apiValue {
        case "timing": self = .timing
        case "reduction": self = .reduction
        case "one_time": self = .oneTime
        default: return nil
        }
    }
}

extension Habit {
    /// Prefers the app's localized text; habits the app doesn't know yet use the server's.
    init?(dto: HabitListDTO.Item) {
        if let known = HabitCatalog.habit(dto.code) {
            self = known
        } else if let category = HabitCategory(apiValue: dto.category) {
            self.init(code: dto.code, title: dto.title, category: category, topic: dto.topic)
        } else {
            return nil
        }
    }
}

extension CheckInState {
    init(apiValue: String) {
        switch apiValue {
        case "done": self = .done
        case "partial": self = .partial
        default: self = .none
        }
    }
}

extension HabitDetail {
    init(dto: HabitDetailDTO) {
        let habit = HabitCatalog.habit(dto.code)
        self.init(
            code: dto.code,
            categoryLine: habit?.categoryLine ?? "",
            title: habit?.title ?? dto.code,
            automaticity: dto.automaticity,
            day: dto.day,
            typicalDays: dto.typicalDays,
            checkIns: dto.checkIns.grid.map { week in week.map(CheckInState.init(apiValue:)) },
            reminderStages: dto.reminderStages.map(ReminderStage.init(dto:)),
            before: dto.effect?.before,
            after: dto.effect?.after,
            metric: dto.effect?.metric ?? ""
        )
    }
}

extension ReminderStage {
    init(dto: HabitDetailDTO.Stage) {
        let frequency = dto.frequencyPerWeek == 0
            ? String(localized: "none", comment: "Reminder frequency")
            : String(localized: "\(dto.frequencyPerWeek) / week", comment: "Reminder frequency")
        let period = switch dto.period {
        case "weeks_1_2": String(localized: "Weeks 1–2", comment: "Reminder period")
        case "now": String(localized: "Now", comment: "Reminder period")
        case "soon": String(localized: "Soon", comment: "Reminder period")
        default: dto.period
        }
        self.init(frequency: frequency, period: period, level: min(dto.frequencyPerWeek, 3), isCurrent: dto.isCurrent)
    }
}

// MARK: - API → Home

extension HomeDashboard {
    init(dto: DashboardDTO) {
        self.init(
            userName: dto.userName,
            wgName: dto.wgName,
            // The server may send -0.0, which would show as "−0.0".
            weeklyChangeKg: dto.weeklyChangeKg == 0 ? 0 : dto.weeklyChangeKg,
            improvementVsLastWeek: dto.improvementVsLastWeek,
            dailyKg: dto.dailyKg.map { $0 ?? 0 },
            greenWindow: dto.greenWindow.map {
                GreenWindow(startsAt: $0.startsAt, endsAt: $0.endsAt, habitCode: $0.habitCode, habitShortName: $0.habitShortName)
            },
            habitInProgress: dto.habitInProgress.map {
                HabitProgress(code: $0.code, title: HabitCatalog.habit($0.code)?.title ?? $0.title, day: $0.day ?? 1,
                              automaticity: $0.automaticity, typicalDays: $0.typicalDays)
            },
            nextHabit: dto.nextHabit.map {
                NextHabit(code: $0.code, shortName: $0.shortName,
                          reason: $0.reason?.text ?? HabitCatalog.habit($0.code)?.categoryLine ?? "")
            }
        )
    }
}

// MARK: - API → quick wins

extension QuickWin {
    init(dto: QuickWinsDTO.Item) {
        self.init(
            code: dto.code,
            title: HabitCatalog.habit(dto.code)?.title ?? dto.title,
            detail: dto.detail,
            isDone: dto.done,
            doneDetail: dto.doneWeek.map { String(localized: "Done in week \($0)", comment: "Quick win done detail") },
            badge: dto.badge == "biggest_impact" ? String(localized: "Biggest impact", comment: "Quick win badge") : nil,
            opensWG: dto.opensWg ?? false
        )
    }
}

// MARK: - API → WG

extension WGOverview {
    init(dto: WGDTO) {
        let counts = Dictionary(dto.challenge.contributions.map { ($0.memberId, $0.count) }, uniquingKeysWith: { first, _ in first })
        self.init(
            name: dto.name,
            inviteCode: dto.inviteCode,
            members: dto.members.map {
                Flatmate(id: $0.id, name: $0.name, avatarColor: MemberColor(apiValue: $0.avatarColor), isMe: $0.isMe)
            },
            challengeMonth: BerlinDate.monthName(dto.challenge.month),
            daysLeft: dto.challenge.daysLeft,
            challengeTitle: dto.challenge.title,
            goal: dto.challenge.goal,
            total: dto.challenge.total,
            contributions: dto.members.map { counts[$0.id] },
            agreementCode: dto.agreement.code,
            rules: dto.agreement.rules.map { Rule(text: $0.text, code: $0.habitCode) },
            signedBy: Set(dto.agreement.signedBy)
        )
    }
}

extension MemberColor {
    init(apiValue: String) {
        switch apiValue {
        case "green_soft": self = .greenSoft
        case "lime": self = .lime
        default: self = .card
        }
    }
}

// MARK: - API → impact

extension ImpactSummary {
    init(dto: ImpactDTO) {
        self.init(
            weeks: dto.weeks,
            co2SavedKg: dto.co2SavedKg,
            automaticHabits: dto.automaticHabits,
            habitsInProgress: dto.habitsInProgress,
            quickWinsDone: dto.quickWins.done,
            quickWinsTotal: dto.quickWins.total,
            comparisons: dto.comparisons.map(ImpactComparison.init(dto:)),
            userType: dto.userType?.name,
            userTypeDetail: dto.userType.flatMap { type in
                guard let count = type.clusterCount, let method = type.method else { return nil }
                return String(localized: "Your WG's user type, 1 of \(count) found by R \(method)", comment: "User type explanation")
            }
        )
    }
}

extension ImpactComparison {
    init(dto: ImpactDTO.Comparison) {
        if dto.unit == "share" {
            let before = Int((dto.before * 100).rounded()), after = Int((dto.after * 100).rounded())
            self.init(title: dto.title, change: "\(before)% → \(after)%", bars: (dto.before, dto.after))
        } else {
            let format = FloatingPointFormatStyle<Double>().precision(.fractionLength(1))
            let unit = dto.unit == "celsius" ? "°C" : dto.unit
            self.init(title: dto.title, change: "\(dto.before.formatted(format)) → \(dto.after.formatted(format)) \(unit)")
        }
    }
}

// MARK: - API → green software

extension GreenSoftwareReport {
    init(dto: GreenSoftwareDTO) {
        self.init(
            sprints: dto.sprints.map { ($0.name, $0.whPerUserDay) },
            metrics: dto.metrics.map { metric in
                let icon: Metric.Icon = switch metric.icon {
                case "cpu": .cpu
                case "cloud": .cloud
                default: .zap
                }
                // "15 requests" would repeat the title "Requests measured".
                let number = metric.value.formatted(.number.precision(.fractionLength(0...2)))
                return Metric(
                    icon: icon,
                    title: metric.title,
                    value: metric.unit == "requests" ? number : "\(number) \(metric.unit)",
                    change: metric.change.map { "\($0 > 0 ? "+" : "−")\(Int((abs($0) * 100).rounded()))%" }
                )
            },
            changes: dto.changes
        )
    }
}
