import UIKit

/// Figma `v4 02 Plan` — the next recommended habit and alternatives.
final class PlanViewController: FormScreenViewController {
    /// Save the choice; the buttons reset if it throws.
    var onStartHabit: (@MainActor (String) async throws -> Void)?
    var onDismissHabit: (@MainActor (String) async throws -> Void)?
    var onShowCatalogue: (() -> Void)?

    private let content: PlanTabContent
    private let startButton = AppButton(kind: .primary, title: String(localized: "Start habit", comment: "Plan primary action"))
    private let notNowButton = AppButton(kind: .ghost, title: String(localized: "Not now", comment: "Plan secondary action"))

    init(content: PlanTabContent) {
        self.content = content
        super.init(navigationTitle: nil)
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        let head = UIView.stack([
            StyledLabel.section(String(localized: "Ranked for your WG", comment: "Plan eyebrow")),
            HeadlineView(title: String(localized: "Next habit for you", comment: "Plan title")),
        ], spacing: 8)

        let card: UIView
        if let next = content.next {
            card = makeRecommendationCard(for: next)
        } else {
            card = CardView(content: StyledLabel.make(
                String(localized: "You've picked every habit that fits your home for now.", comment: "Plan without a next habit"),
                style: .body, color: AppColor.ink2
            ))
        }

        let alternatives = DividedListCard(rows: content.alternatives.map { suggestion in
            ListRow(content: HabitRowContentView(
                code: suggestion.code, title: suggestion.title, subtitle: suggestion.detail,
                trailing: StrengthDotsView(level: suggestion.fit)
            ))
        })

        let seeAll = TextLinkButton(title: String(localized: "See all \(HabitCatalog.all.count) habits →", comment: "Plan link to catalogue"))
        seeAll.contentHorizontalAlignment = .leading
        seeAll.addAction(UIAction { [weak self] _ in self?.onShowCatalogue?() }, for: .primaryActionTriggered)

        var blocks: [UIView] = [head, card]
        if !content.alternatives.isEmpty {
            blocks += [StyledLabel.section(String(localized: "Also good for you", comment: "Plan section")), alternatives]
        }
        setContent(blocks + [UIView.stack([seeAll, UIView()], axis: .horizontal)])

        startButton.addAction(UIAction { [weak self] _ in self?.startHabit() }, for: .primaryActionTriggered)
        notNowButton.addAction(UIAction { [weak self] _ in self?.dismissRecommendation() }, for: .primaryActionTriggered)
    }

    private func makeRecommendationCard(for next: PlanRecommendation) -> UIView {
        let tags = UIView.stack([
            TagView.code(next.code),
            TagView(text: next.categoryLine, textColor: AppColor.ink2, backgroundColor: AppColor.background),
            UIView(),
        ], axis: .horizontal, spacing: 8, alignment: .center)

        let title = StyledLabel.make(next.title, style: .h2)
        title.accessibilityTraits = .header

        let reasons = next.reasons.map { CheckBulletRow(text: $0) as UIView }

        // Only the facts the backend knows.
        var facts: [UIView] = []
        if let impact = next.impact {
            let value = UIView.stack([
                StyledLabel.make(impact, style: .bodyStrong, lines: 1),
                StrengthDotsView(level: next.impactLevel ?? 0),
                UIView(),
            ], axis: .horizontal, spacing: 6, alignment: .center)
            facts.append(Self.fact(String(localized: "Impact", comment: "Habit fact"), value: value, spoken: impact))
        }
        if let effort = next.effort {
            facts.append(Self.fact(String(localized: "Effort", comment: "Habit fact"),
                                   value: StyledLabel.make(effort, style: .bodyStrong, lines: 1), spoken: effort))
        }
        if let timing = next.timing {
            facts.append(Self.fact(String(localized: "When", comment: "Habit fact"),
                                   value: StyledLabel.make(timing, style: .bodyStrong, lines: 1), spoken: timing))
        }

        let actions = UIView.stack([startButton, notNowButton], axis: .horizontal, spacing: 8, distribution: .fillEqually)

        var views: [UIView] = [tags, title]
        if !reasons.isEmpty {
            views.append(StyledLabel.section(String(localized: "Why this is for you", comment: "Recommendation reasons header")))
            views += reasons
        }
        if !facts.isEmpty { views.append(UIView.stack(facts, axis: .horizontal, spacing: 12, distribution: .fillEqually)) }
        views.append(actions)
        return CardView(content: UIView.stack(views, spacing: 14))
    }

    private static func fact(_ title: String, value: UIView, spoken: String) -> UIView {
        let stack = UIView.stack([StyledLabel.section(title), value], spacing: 4)
        stack.isAccessibilityElement = true
        stack.accessibilityLabel = "\(title): \(spoken)"
        return stack
    }

    private func startHabit() {
        save(on: startButton, with: onStartHabit) { [weak self] in
            guard let self else { return }
            startButton.title = String(localized: "Started", comment: "Plan habit started state")
            startButton.isEnabled = false
            notNowButton.isHidden = true
            UINotificationFeedbackGenerator().notificationOccurred(.success)
        }
    }

    /// The next recommendation replaces this screen's content once the dismissal is saved.
    private func dismissRecommendation() {
        save(on: notNowButton, with: onDismissHabit) {}
    }

    private func save(on button: AppButton, with action: (@MainActor (String) async throws -> Void)?, onSuccess: @escaping @MainActor () -> Void) {
        guard let code = content.next?.code, let action, !startButton.isLoading, !notNowButton.isLoading else { return }
        button.isLoading = true
        Task { [weak self] in
            do {
                try await action(code)
                button.isLoading = false
                onSuccess()
            } catch {
                button.isLoading = false
                self?.presentError(error)
            }
        }
    }
}
