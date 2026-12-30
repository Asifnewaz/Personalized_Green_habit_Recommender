import UIKit

/// Builds the tabbed main app (Figma `v4 · 2 · Main app`) and routes between its screens.
@MainActor
final class MainCoordinator {
    /// Screens that can be opened directly (debug deep links, future push notifications).
    enum Route: String {
        case home, plan, habit, greenHours, catalogue, quickWins, wg, impact, privacy, greenSoftware
    }

    let tabBarController = MainTabBarController()
    /// Called when the user logs out.
    var onLogOut: (() -> Void)?
    /// Called after the account is deleted, to return to the welcome flow.
    var onAccountDeleted: (() -> Void)?

    private let homeNavigation = AppNavigationController()
    private let planNavigation = AppNavigationController()
    private let greenHoursNavigation = AppNavigationController()
    private let wgNavigation = AppNavigationController()
    private let impactNavigation = AppNavigationController()

    private let data: MainAppDataProviding

    init(data: MainAppDataProviding) {
        self.data = data

        homeNavigation.setViewControllers([makeHome()], animated: false)
        planNavigation.setViewControllers([makePlan()], animated: false)
        greenHoursNavigation.setViewControllers([makeGreenHours()], animated: false)
        wgNavigation.setViewControllers([makeWG()], animated: false)
        impactNavigation.setViewControllers([makeImpact()], animated: false)

        tabBarController.viewControllers = [homeNavigation, planNavigation, greenHoursNavigation, wgNavigation, impactNavigation]
    }

    /// Opens a screen inside its tab.
    func open(_ route: Route) {
        switch route {
        case .home: tabBarController.select(.home)
        case .plan: tabBarController.select(.plan)
        case .greenHours: tabBarController.select(.greenHours)
        case .wg: tabBarController.select(.wg)
        case .impact: tabBarController.select(.impact)
        case .habit:
            tabBarController.select(.plan)
            planNavigation.pushViewController(makeHabitDetail("H01"), animated: false)
        case .catalogue:
            tabBarController.select(.plan)
            planNavigation.pushViewController(makeCatalogue(), animated: false)
        case .quickWins:
            tabBarController.select(.impact)
            impactNavigation.pushViewController(makeQuickWins(), animated: false)
        case .privacy:
            tabBarController.select(.impact)
            impactNavigation.pushViewController(makeDataPrivacy(), animated: false)
        case .greenSoftware:
            tabBarController.select(.impact)
            impactNavigation.pushViewController(makeGreenSoftware(), animated: false)
        }
    }

    // MARK: - Factories

    // Every screen is wrapped in a `RemoteScreenViewController`, which loads its content from `data`.

    private func makeHome() -> UIViewController {
        RemoteScreenViewController(load: { [data] in try await data.home() }, makeScreen: { [weak self] dashboard in
            let home = HomeViewController(viewModel: HomeViewModel(dashboard: dashboard))
            home.delegate = self
            return home
        })
    }

    private func makePlan() -> UIViewController {
        RemoteScreenViewController(load: { [data] in try await data.plan() }, makeScreen: { [weak self, data] content in
            let plan = PlanViewController(content: content)
            plan.onShowCatalogue = { [weak self] in
                guard let self else { return }
                planNavigation.pushViewController(makeCatalogue(), animated: true)
            }
            plan.onStartHabit = { code in try await data.startHabit(code) }
            plan.onDismissHabit = { [weak plan] code in
                try await data.dismissHabit(code)
                plan?.reloadRemoteContent()
            }
            return plan
        })
    }

    private func makeGreenHours() -> UIViewController {
        RemoteScreenViewController(load: { [data] in try await data.greenHours() }, makeScreen: { forecast in
            GreenHoursViewController(viewModel: GreenHoursViewModel(forecast: forecast))
        })
    }

    private func makeWG() -> UIViewController {
        RemoteScreenViewController(load: { [data] in try await data.wg() }, makeScreen: { [data] content -> UIViewController in
            switch content {
            case .overview(let overview):
                let wg = WGViewController(viewModel: WGViewModel(overview: overview))
                wg.onAction = { [weak wg] action in
                    try await data.perform(action)
                    wg?.reloadRemoteContent()
                }
                return wg
            case .noWG:
                let join = JoinWGViewController()
                join.onJoin = { [weak join] code in
                    try await data.joinWG(inviteCode: code)
                    join?.reloadRemoteContent()
                }
                join.onCreate = { [weak join] name in
                    try await data.createWG(name: name)
                    join?.reloadRemoteContent()
                }
                return join
            }
        })
    }

    private func makeCatalogue() -> UIViewController {
        RemoteScreenViewController(
            navigationTitle: String(localized: "Habit catalogue", comment: "Catalogue nav title"),
            load: { [data] in try await data.catalogue() },
            makeScreen: { [weak self] content in
                let catalogue = HabitCatalogueViewController(viewModel: HabitCatalogueViewModel(
                    habits: content.habits, inPlan: content.inPlan, nextCode: content.nextCode
                ))
                catalogue.habitsWithDetail = content.inPlan
                catalogue.onSelectHabit = { [weak self] habit in
                    guard let self else { return }
                    planNavigation.pushViewController(makeHabitDetail(habit.code), animated: true)
                }
                return catalogue
            }
        )
    }

    private func makeHabitDetail(_ code: String) -> UIViewController {
        RemoteScreenViewController(
            navigationTitle: String(localized: "Habit", comment: "Habit detail nav title"),
            load: { [data] in try await data.habitDetail(code) },
            makeScreen: { [weak self, data] content in
                let today = BerlinDate.weekdayIndex(.now)
                let detail = HabitDetailViewController(viewModel: HabitDetailViewModel(detail: content, todayIndex: today))
                detail.onCheckIn = { try await data.checkIn(code) }
                detail.onUndoCheckIn = { try await data.undoCheckIn(code) }
                // Figma: checking in returns to Home.
                detail.onDidCheckIn = { [weak self] in self?.tabBarController.select(.home) }
                return detail
            }
        )
    }

    private func makeQuickWins() -> UIViewController {
        RemoteScreenViewController(
            navigationTitle: String(localized: "Quick wins", comment: "Quick wins nav title"),
            load: { [data] in try await data.quickWins() },
            makeScreen: { [weak self, data] items in
                let controller = QuickWinsViewController(viewModel: QuickWinsViewModel(items: items))
                controller.onOpenWG = { [weak self] in self?.tabBarController.select(.wg) }
                controller.onSetDone = { code, isDone in try await data.setQuickWin(code, isDone: isDone) }
                return controller
            }
        )
    }

    private func makeImpact() -> UIViewController {
        RemoteScreenViewController(load: { [data] in try await data.impact() }, makeScreen: { [weak self] summary in
            let impact = ImpactViewController(summary: summary)
            impact.onShowQuickWins = { [weak self] in
                guard let self else { return }
                impactNavigation.pushViewController(makeQuickWins(), animated: true)
            }
            impact.onShowDataPrivacy = { [weak self] in
                guard let self else { return }
                impactNavigation.pushViewController(makeDataPrivacy(), animated: true)
            }
            impact.onShowGreenSoftware = { [weak self] in
                guard let self else { return }
                impactNavigation.pushViewController(makeGreenSoftware(), animated: true)
            }
            return impact
        })
    }

    private func makeGreenSoftware() -> UIViewController {
        RemoteScreenViewController(
            navigationTitle: String(localized: "Green software", comment: "Green software nav title"),
            load: { [data] in try await data.greenSoftware() },
            makeScreen: { GreenSoftwareViewController(report: $0) }
        )
    }

    private func makeDataPrivacy() -> UIViewController {
        RemoteScreenViewController(
            navigationTitle: String(localized: "Data & privacy", comment: "Privacy nav title"),
            load: { [data] in try await data.privacySettings() },
            makeScreen: { [weak self, data] settings in
                let privacy = DataPrivacyViewController(settings: settings)
                privacy.onChange = { old, new in try await data.updatePrivacySettings(from: old, to: new) }
                privacy.onExport = {
                    let url = FileManager.default.temporaryDirectory.appendingPathComponent("home-energy-coach-data.json")
                    try await data.exportData().write(to: url, options: [.atomic, .completeFileProtection])
                    return url
                }
                privacy.onLogOut = { [weak self] in self?.onLogOut?() }
                privacy.onDeleteAccount = { [weak self] in
                    try await data.deleteAccount()
                    self?.onAccountDeleted?()
                }
                return privacy
            }
        )
    }
}

extension MainCoordinator: HomeViewControllerDelegate {
    func homeViewControllerDidSelectGreenWindow(_ controller: HomeViewController) {
        tabBarController.select(.greenHours)
    }

    func homeViewController(_ controller: HomeViewController, didSelectHabitInProgress code: String) {
        homeNavigation.pushViewController(makeHabitDetail(code), animated: true)
    }

    func homeViewControllerDidSelectNextHabit(_ controller: HomeViewController) {
        tabBarController.select(.plan)
    }
}
