import UIKit

/// Drives plan setup (Figma `v4 O1–O7`), carrying answers from step to step.
@MainActor
final class PlanSetupCoordinator {
    enum Step: CaseIterable {
        case yourHome, hotWater, heating, appliances, yourWeek, yourFocus, plan
    }

    /// Called when the user taps "Start my plan" on the summary.
    var onFinish: ((PlanSetupDraft, PlanSummary) -> Void)?

    private let navigationController: UINavigationController
    private let recommender: PlanRecommending
    private(set) var draft = PlanSetupDraft()
    private var plan: PlanSummary?

    init(navigationController: UINavigationController, recommender: PlanRecommending) {
        self.navigationController = navigationController
        self.recommender = recommender
    }

    /// Screens for every step up to and including `step`: just the first one normally, more for debug deep links.
    func viewControllers(through step: Step) -> [UIViewController] {
        let steps = Step.allCases
        guard let last = steps.firstIndex(of: step) else { return [] }
        return steps[...last].map(makeViewController(for:))
    }

    func makeViewController(for step: Step) -> UIViewController {
        let controller: UIViewController
        switch step {
        case .yourHome: controller = YourHomeViewController(viewModel: YourHomeViewModel(draft: draft))
        case .hotWater: controller = HotWaterViewController(viewModel: HotWaterViewModel(draft: draft))
        case .heating: controller = HeatingViewController(viewModel: HeatingViewModel(draft: draft))
        case .appliances: controller = AppliancesViewController(viewModel: AppliancesViewModel(draft: draft))
        case .yourWeek: controller = YourWeekViewController(viewModel: YourWeekViewModel(draft: draft))
        case .yourFocus: controller = YourFocusViewController(viewModel: YourFocusViewModel(draft: draft))
        case .plan:
            // `advance` loads the plan first; only debug deep links get here without one.
            let plan = self.plan ?? StubPlanRecommender().makePlan(from: draft)
            let summary = YourPlanViewController(plan: plan)
            summary.onStart = { [weak self] in
                guard let self else { return }
                onFinish?(draft, plan)
            }
            return summary
        }

        if let stepController = controller as? PlanSetupStepViewController {
            stepController.onContinue = { [weak self, weak stepController] draft in
                guard let self, let stepController else { return }
                advance(from: step, with: draft, on: stepController)
            }
        }
        return controller
    }

    private func advance(from step: Step, with draft: PlanSetupDraft, on controller: PlanSetupStepViewController) {
        self.draft = draft
        let steps = Step.allCases
        guard let index = steps.firstIndex(of: step), index + 1 < steps.count else { return }
        let next = steps[index + 1]
        guard next == .plan else {
            navigationController.pushViewController(makeViewController(for: next), animated: true)
            return
        }
        loadPlan(from: controller)
    }

    /// Sends the answers and opens the summary once the backend has ranked the habits.
    private func loadPlan(from controller: PlanSetupStepViewController) {
        controller.continueButton.isLoading = true
        Task { [weak self, weak controller, draft = self.draft, recommender = self.recommender] in
            do {
                let plan = try await recommender.makePlan(from: draft)
                controller?.continueButton.isLoading = false
                // The user may have gone back in the meantime.
                guard let self, let controller, navigationController.topViewController === controller else { return }
                self.plan = plan
                navigationController.pushViewController(makeViewController(for: .plan), animated: true)
            } catch {
                controller?.continueButton.isLoading = false
                controller?.presentError(error)
            }
        }
    }
}
