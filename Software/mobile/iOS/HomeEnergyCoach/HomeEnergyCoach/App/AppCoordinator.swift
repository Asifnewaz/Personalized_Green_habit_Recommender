import UIKit

/// Owns the window and routes between the top-level flows:
/// intro → welcome/account → plan setup → main app (tabs).
/// Remembered users skip straight to the main app.
@MainActor
final class AppCoordinator {
    private let window: UIWindow
    private let navigationController = AppNavigationController()
    private var planSetupCoordinator: PlanSetupCoordinator?
    private var mainCoordinator: MainCoordinator?

    private let client: APIClient
    private let account: AccountService
    private let homeHours = HomeHoursStore()

    init(window: UIWindow, client: APIClient? = nil) {
        let client = client ?? APIClient(sessionStore: SessionStore(storage: KeychainStorage()))
        self.window = window
        self.client = client
        account = AccountService(client: client)
        client.onSessionExpired = { [weak self] in self?.showLogInAfterExpiry() }
    }

    func start() {
        #if DEBUG
        if let screen = UserDefaults.standard.string(forKey: "startScreen"), startDebugScreen(screen) { return }
        #endif
        switch account.session?.hasProfile {
        case true?:
            showMainApp(animated: false)
        case false?:
            // Signed up but never finished the questionnaire.
            showOnboardingFlow([makeWelcome()] + makePlanSetup().viewControllers(through: .yourHome))
        case nil:
            showOnboardingFlow([makeOnboarding()])
        }
    }

    // MARK: - Flows

    /// After sign-up or log-in: the questionnaire comes first, unless it was already answered.
    private func continueSignedIn() {
        if account.session?.hasProfile == true {
            showMainApp()
        } else {
            // Replaces the account form: going back must not submit it a second time.
            navigationController.setViewControllers([makeWelcome()] + makePlanSetup().viewControllers(through: .yourHome), animated: true)
        }
    }

    /// Runs an account request with the form's button busy; errors appear as an alert.
    private func submit(on controller: UIViewController, setLoading: @escaping @MainActor (Bool) -> Void,
                        request: @escaping @MainActor () async throws -> Void) {
        setLoading(true)
        Task { [weak self, weak controller] in
            do {
                try await request()
                setLoading(false)
                self?.continueSignedIn()
            } catch {
                setLoading(false)
                controller?.presentError(error)
            }
        }
    }

    private func showOnboardingFlow(_ stack: [UIViewController]) {
        navigationController.setNavigationBarHidden(true, animated: false)
        navigationController.setViewControllers(stack, animated: false)
        window.rootViewController = navigationController
        window.makeKeyAndVisible()
    }

    /// Swaps the whole window to the tabbed app (no way "back" into setup).
    @discardableResult
    private func showMainApp(data: MainAppDataProviding? = nil, animated: Bool = true) -> MainCoordinator {
        let main = MainCoordinator(data: data ?? RemoteMainAppData(client: client, homeHours: homeHours))
        main.onLogOut = { [weak self] in
            guard let self else { return }
            Task { await self.account.logOut() }
            leaveMainApp(to: [makeWelcome()])
        }
        main.onAccountDeleted = { [weak self] in
            guard let self else { return }
            leaveMainApp(to: [makeWelcome()])
        }
        mainCoordinator = main
        planSetupCoordinator = nil
        swapRoot(to: main.tabBarController, animated: animated)
        return main
    }

    /// Returns to the account screens after log-out, account deletion or an expired session.
    private func leaveMainApp(to stack: [UIViewController]) {
        mainCoordinator = nil
        planSetupCoordinator = nil
        navigationController.setNavigationBarHidden(true, animated: false)
        navigationController.setViewControllers(stack, animated: false)
        guard window.rootViewController !== navigationController else { return }
        swapRoot(to: navigationController, animated: true)
    }

    private func showLogInAfterExpiry() {
        let logIn = makeLogIn()
        leaveMainApp(to: [makeWelcome(), logIn])
        let alert = UIAlertController(title: String(localized: "Please log in again", comment: "Session expired title"),
                                      message: String(localized: "Your session has ended.", comment: "Session expired message"),
                                      preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: String(localized: "OK", comment: "Alert action"), style: .default))
        // Wait for the screen change, otherwise the alert has no window to appear in.
        Task {
            try? await Task.sleep(for: .milliseconds(400))
            logIn.present(alert, animated: true)
        }
    }

    private func swapRoot(to controller: UIViewController, animated: Bool) {
        guard animated, window.rootViewController != nil else {
            window.rootViewController = controller
            window.makeKeyAndVisible()
            return
        }
        UIView.transition(with: window, duration: 0.35, options: [.transitionCrossDissolve, .allowAnimatedContent]) {
            self.window.rootViewController = controller
        }
    }

    // MARK: - Factories

    private func makeOnboarding() -> UIViewController {
        let controller = OnboardingViewController(viewModel: OnboardingViewModel())
        controller.delegate = self
        return controller
    }

    private func makeWelcome() -> WelcomeViewController {
        let controller = WelcomeViewController()
        controller.delegate = self
        return controller
    }

    private func makeCreateAccount() -> CreateAccountViewController {
        let controller = CreateAccountViewController()
        controller.delegate = self
        return controller
    }

    private func makeLogIn() -> LogInViewController {
        let controller = LogInViewController()
        controller.delegate = self
        return controller
    }

    private func makePlanSetup(recommender: PlanRecommending? = nil) -> PlanSetupCoordinator {
        let coordinator = PlanSetupCoordinator(
            navigationController: navigationController,
            recommender: recommender ?? RemotePlanRecommender(client: client, homeHours: homeHours)
        )
        coordinator.onFinish = { [weak self] _, _ in
            guard let self else { return }
            // Debug deep links run the questionnaire without an account.
            showMainApp(data: account.session == nil ? SampleMainAppData() : nil)
        }
        planSetupCoordinator = coordinator
        return coordinator
    }

    // TODO: Replace with a password-reset flow once designed (the API answers 501 until then).
    private func makeResetPasswordPlaceholder() -> UIViewController {
        ComingSoonViewController(title: String(localized: "Reset password", comment: "Placeholder title for password reset"))
    }

    /// Swaps the top screen for `controller` (e.g. Create account ⇄ Log in) so the stack doesn't grow.
    private func replaceTop(with controller: UIViewController) {
        var stack = navigationController.viewControllers
        stack.removeLast()
        stack.append(controller)
        navigationController.setViewControllers(stack, animated: true)
    }

    // MARK: - Debug deep links

    #if DEBUG
    /// Launch with `-startScreen <name>` to open a screen directly, with sample data and without a server.
    /// Onboarding: welcome, signup, login, setup, hotwater, heating, appliances, week, focus, plan.
    /// Main app: home, planTab, habit, greenHours, catalogue, quickWins, wg, impact, privacy, greenSoftware.
    private func startDebugScreen(_ name: String) -> Bool {
        let setupSteps: [String: PlanSetupCoordinator.Step] = [
            "setup": .yourHome, "hotwater": .hotWater, "heating": .heating, "appliances": .appliances,
            "week": .yourWeek, "focus": .yourFocus, "plan": .plan,
        ]
        switch name {
        case "welcome": showOnboardingFlow([makeWelcome()])
        case "signup": showOnboardingFlow([makeWelcome(), makeCreateAccount()])
        case "login": showOnboardingFlow([makeWelcome(), makeLogIn()])
        case "home": showMainApp(data: SampleMainAppData(), animated: false)
        case "planTab": showMainApp(data: SampleMainAppData(), animated: false).open(.plan)
        default:
            if let route = MainCoordinator.Route(rawValue: name) {
                showMainApp(data: SampleMainAppData(), animated: false).open(route)
                return true
            }
            guard let step = setupSteps[name] else { return false }
            showOnboardingFlow([makeWelcome()] + makePlanSetup(recommender: StubPlanRecommender()).viewControllers(through: step))
        }
        return true
    }
    #endif
}

// MARK: - OnboardingViewControllerDelegate

extension AppCoordinator: OnboardingViewControllerDelegate {
    func onboardingViewController(_ controller: OnboardingViewController,
                                  didFinishWith route: OnboardingViewModel.Route) {
        // The intro is one-way: replace it so "Back" never returns to the carousel.
        let stack: [UIViewController] = switch route {
        case .welcome: [makeWelcome()]
        case .login: [makeWelcome(), makeLogIn()]
        }
        navigationController.setViewControllers(stack, animated: true)
    }
}

// MARK: - WelcomeViewControllerDelegate

extension AppCoordinator: WelcomeViewControllerDelegate {
    func welcomeViewControllerDidSelectGetStarted(_ controller: WelcomeViewController) {
        navigationController.pushViewController(makeCreateAccount(), animated: true)
    }

    func welcomeViewControllerDidSelectLogIn(_ controller: WelcomeViewController) {
        navigationController.pushViewController(makeLogIn(), animated: true)
    }
}

// MARK: - CreateAccountViewControllerDelegate

extension AppCoordinator: CreateAccountViewControllerDelegate {
    func createAccountViewController(_ controller: CreateAccountViewController, didSubmit form: CreateAccountForm,
                                     inviteCode: String?) {
        submit(on: controller, setLoading: { [weak controller] in controller?.setLoading($0) },
               request: { [account] in try await account.register(form, inviteCode: inviteCode) })
    }

    func createAccountViewControllerDidSelectLogIn(_ controller: CreateAccountViewController) {
        replaceTop(with: makeLogIn())
    }
}

// MARK: - LogInViewControllerDelegate

extension AppCoordinator: LogInViewControllerDelegate {
    func logInViewController(_ controller: LogInViewController, didSubmit form: LogInForm) {
        submit(on: controller, setLoading: { [weak controller] in controller?.setLoading($0) },
               request: { [account] in try await account.logIn(form) })
    }

    func logInViewControllerDidSelectForgotPassword(_ controller: LogInViewController) {
        navigationController.pushViewController(makeResetPasswordPlaceholder(), animated: true)
    }

    func logInViewControllerDidSelectCreateAccount(_ controller: LogInViewController) {
        replaceTop(with: makeCreateAccount())
    }
}
