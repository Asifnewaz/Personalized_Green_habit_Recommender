import UIKit

/// Figma `v4 07 WG` — flatmates, the monthly challenge and the WG agreement.
final class WGViewController: FormScreenViewController {
    /// Saves a change; the screen is rebuilt with the new state afterwards.
    var onAction: (@MainActor (WGAction) async throws -> Void)?

    private let viewModel: WGViewModel
    private var isSaving = false
    private let contributionBar: ContributionBarView

    init(viewModel: WGViewModel) {
        self.viewModel = viewModel
        contributionBar = ContributionBarView(
            fractions: viewModel.contributionFractions,
            colors: viewModel.overview.members.map { Self.accentColor($0.avatarColor) }
        )
        super.init(navigationTitle: nil)
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        setContent([makeHeader(), makeChallengeCard(), makeAgreementCard(), makeInviteCard(), makeLeaveButton()])
    }

    // MARK: - Sections

    private func makeHeader() -> UIView {
        let head = UIView.stack([
            StyledLabel.section(viewModel.header),
            HeadlineView(title: String(localized: "Your WG", comment: "WG title")),
        ], spacing: 8)

        let avatars = UIView.stack([], axis: .horizontal, spacing: -8)
        for member in viewModel.overview.members {
            avatars.addArrangedSubview(AvatarView(initial: member.initial, size: 36,
                                                  fill: Self.avatarColor(member.avatarColor), ringColor: AppColor.background))
        }
        avatars.isAccessibilityElement = true
        avatars.accessibilityLabel = viewModel.overview.members.map(\.name).formatted(.list(type: .and))

        return UIView.stack([head, avatars], axis: .horizontal, spacing: 12, alignment: .bottom)
    }

    private func makeChallengeCard() -> UIView {
        let overview = viewModel.overview
        let progress = UIView.stack([
            StyledLabel.make("\(overview.total)", style: .stat, color: AppColor.onInk, lines: 1),
            StyledLabel.make("/ \(overview.goal)", style: .headline, color: AppColor.onInk2, lines: 1),
            UIView(),
        ], axis: .horizontal, spacing: 6, alignment: .firstBaseline)

        func countText(_ name: String, _ count: Int?) -> String {
            // `nil`: this flatmate doesn't share their progress.
            count.map { "\(name) \($0)" } ?? name
        }

        let legend = UIView.stack(zip(overview.members, overview.contributions).map { member, count in
            let dot = UIView()
            dot.backgroundColor = Self.accentColor(member.avatarColor)
            dot.layer.cornerRadius = 4
            NSLayoutConstraint.activate([dot.widthAnchor.constraint(equalToConstant: 8), dot.heightAnchor.constraint(equalToConstant: 8)])
            return UIView.stack([dot, StyledLabel.make(countText(member.name, count), style: .caption, color: AppColor.onInk2, lines: 1)],
                                axis: .horizontal, spacing: 6, alignment: .center)
        } + [UIView()], axis: .horizontal, spacing: 14, alignment: .center)

        let card = CardView(content: UIView.stack([
            StyledLabel.section(viewModel.challengeHeader, color: AppColor.onInk2),
            StyledLabel.make(overview.challengeTitle, style: .h2, color: AppColor.onInk),
            progress, contributionBar, legend,
        ], spacing: 12), backgroundColor: AppColor.brand)
        card.isAccessibilityElement = true
        let breakdown = zip(overview.members, overview.contributions).map { countText($0.name, $1) }.joined(separator: ", ")
        card.accessibilityLabel = "\(viewModel.challengeHeader). \(overview.challengeTitle): \(overview.total) of \(overview.goal). \(breakdown)"
        return card
    }

    /// Not in Figma: without the code nobody else can join.
    private func makeInviteCard() -> UIView {
        let code = viewModel.overview.inviteCode
        let share = PillButton(title: String(localized: "Share", comment: "Share the WG invite code"))
        share.setContentHuggingPriority(.required, for: .horizontal)
        share.accessibilityHint = String(localized: "Shares your WG invite code", comment: "Share button hint")
        share.addAction(UIAction { [weak self] _ in
            guard let self else { return }
            let sheet = UIActivityViewController(activityItems: [code], applicationActivities: nil)
            sheet.popoverPresentationController?.sourceView = view
            present(sheet, animated: true)
        }, for: .primaryActionTriggered)
        let text = UIView.stack([
            StyledLabel.section(String(localized: "Invite code", comment: "WG invite code title")),
            StyledLabel.make(code, style: .headline, lines: 1),
        ], spacing: 4)
        let row = UIView.stack([text, share], axis: .horizontal, spacing: 12, alignment: .center)
        let rotate = AppButton(kind: .ghost, title: String(localized: "Create new code", comment: "Replace the WG invite code"))
        rotate.addAction(UIAction { [weak self, weak rotate] _ in
            guard let self, let rotate else { return }
            perform(.rotateInviteCode, on: rotate)
        }, for: .primaryActionTriggered)
        return CardView(content: UIView.stack([row, rotate], spacing: 12))
    }

    private func makeLeaveButton() -> UIView {
        let button = AppButton(kind: .destructiveGhost, title: String(localized: "Leave WG", comment: "Leave the WG action"))
        button.addAction(UIAction { [weak self, weak button] _ in
            guard let self, let button else { return }
            let alert = UIAlertController(
                title: String(localized: "Leave this WG?", comment: "Leave WG confirmation title"),
                message: String(localized: "You can join again with an invite code. If you're the last member, the WG is deleted.", comment: "Leave WG confirmation message"),
                preferredStyle: .alert
            )
            alert.addAction(UIAlertAction(title: String(localized: "Cancel", comment: "Alert action"), style: .cancel))
            alert.addAction(UIAlertAction(title: String(localized: "Leave", comment: "Alert action"), style: .destructive) { [weak self, weak button] _ in
                guard let self, let button else { return }
                perform(.leave, on: button)
            })
            present(alert, animated: true)
        }, for: .primaryActionTriggered)
        return button
    }

    /// Runs one change at a time with `button` busy.
    private func perform(_ action: WGAction, on button: AppButton) {
        guard let onAction, !isSaving else { return }
        isSaving = true
        button.isLoading = true
        Task { [weak self] in
            do {
                try await onAction(action)
            } catch {
                self?.presentError(error)
            }
            button.isLoading = false
            self?.isSaving = false
        }
    }

    // MARK: - Agreement rules

    /// Offers adding a rule or removing an existing one.
    private func showRuleOptions(from button: AppButton) {
        let sheet = UIAlertController(
            title: String(localized: "Edit rules", comment: "WG agreement action"),
            message: String(localized: "After a change, everyone has to sign again.", comment: "WG agreement edit note"),
            preferredStyle: .actionSheet
        )
        if viewModel.canAddRule {
            sheet.addAction(UIAlertAction(title: String(localized: "Add a rule", comment: "WG agreement action"), style: .default) { [weak self, weak button] _ in
                guard let self, let button else { return }
                askForRule(from: button)
            })
        }
        for (index, rule) in viewModel.overview.rules.enumerated() {
            sheet.addAction(UIAlertAction(title: String(localized: "Remove “\(rule.text)”", comment: "Remove a WG rule"), style: .destructive) { [weak self, weak button] _ in
                guard let self, let button else { return }
                perform(.setRules(viewModel.rules(removingAt: index)), on: button)
            })
        }
        sheet.addAction(UIAlertAction(title: String(localized: "Cancel", comment: "Alert action"), style: .cancel))
        sheet.popoverPresentationController?.sourceView = button
        present(sheet, animated: true)
    }

    private func askForRule(from button: AppButton) {
        let alert = UIAlertController(title: String(localized: "Add a rule", comment: "WG agreement action"), message: nil, preferredStyle: .alert)
        alert.addTextField { $0.autocapitalizationType = .sentences }
        alert.addAction(UIAlertAction(title: String(localized: "Cancel", comment: "Alert action"), style: .cancel))
        alert.addAction(UIAlertAction(title: String(localized: "Add", comment: "Alert action"), style: .default) { [weak self, weak button, weak alert] _ in
            guard let self, let button else { return }
            // The API accepts up to 200 characters.
            let text = String((alert?.textFields?.first?.text ?? "").trimmingCharacters(in: .whitespaces).prefix(200))
            guard !text.isEmpty else { return }
            perform(.setRules(viewModel.rules(adding: text)), on: button)
        })
        present(alert, animated: true)
    }

    private func makeEditRulesButton() -> AppButton {
        let button = AppButton(kind: .ghost, title: String(localized: "Edit rules", comment: "WG agreement action"))
        button.addAction(UIAction { [weak self, weak button] _ in
            guard let self, let button else { return }
            showRuleOptions(from: button)
        }, for: .primaryActionTriggered)
        return button
    }

    private func makeAgreementCard() -> UIView {
        let overview = viewModel.overview
        let header = UIView.stack([
            StyledLabel.make(String(localized: "WG agreement", comment: "WG agreement title"), style: .h2, lines: 1),
            UIView(),
            TagView.code(overview.agreementCode),
        ], axis: .horizontal, alignment: .center)

        guard !overview.rules.isEmpty else {
            // The three rules come from Figma.
            let suggested = AppButton(kind: .primary, title: String(localized: "Use suggested rules", comment: "WG agreement action"))
            suggested.addAction(UIAction { [weak self, weak suggested] _ in
                guard let self, let suggested else { return }
                perform(.setRules(WGOverview.sample.rules), on: suggested)
            }, for: .primaryActionTriggered)
            return CardView(content: UIView.stack([
                header,
                StyledLabel.make(String(localized: "Your WG hasn't agreed on any rules yet.", comment: "WG agreement empty state"),
                                 style: .body, color: AppColor.ink2),
                suggested,
                makeEditRulesButton(),
            ], spacing: 12))
        }

        let rules = overview.rules.map { CheckBulletRow(text: $0.text, trailingCode: $0.code) as UIView }

        var signatures: [UIView] = [StyledLabel.section(String(localized: "Signed", comment: "WG agreement signatures"))]
        for member in overview.members {
            let signed = overview.signedBy.contains(member.id)
            signatures.append(AvatarView(initial: member.initial, size: 28,
                                         fill: signed ? Self.avatarColor(member.avatarColor) : AppColor.background,
                                         dashedBorder: signed ? nil : AppColor.ink3))
        }
        signatures.append(StyledLabel.make(viewModel.signatureStatus, style: .caption, color: AppColor.ink2))
        let signatureRow = UIView.stack(signatures, axis: .horizontal, spacing: 8, alignment: .center)
        signatureRow.isAccessibilityElement = true
        signatureRow.accessibilityLabel = viewModel.signatureStatus

        var actions: [UIView] = []
        if viewModel.needsMySignature {
            let sign = AppButton(kind: .primary, title: String(localized: "Sign agreement", comment: "WG agreement action"))
            sign.addAction(UIAction { [weak self, weak sign] _ in
                guard let self, let sign else { return }
                perform(.sign, on: sign)
            }, for: .primaryActionTriggered)
            actions.append(sign)
        }
        actions.append(makeEditRulesButton())
        return CardView(content: UIView.stack([header] + rules + [signatureRow] + actions, spacing: 12))
    }

    // MARK: - Colors

    private static func avatarColor(_ color: MemberColor) -> UIColor {
        switch color {
        case .greenSoft: AppColor.greenSoft
        case .lime: AppColor.lime
        case .card: AppColor.card
        }
    }

    /// Figma uses `green`, `lime` and `on-ink` for each member's share of the challenge.
    private static func accentColor(_ color: MemberColor) -> UIColor {
        switch color {
        case .greenSoft: AppColor.green
        case .lime: AppColor.lime
        case .card: AppColor.onInk
        }
    }
}

/// Circular initial avatar with an optional ring (overlap stacks) or dashed outline (pending).
final class AvatarView: UIView {
    private let dashedBorder: UIColor?
    private let dashLayer = CAShapeLayer()

    init(initial: String, size: CGFloat, fill: UIColor, ringColor: UIColor? = nil, dashedBorder: UIColor? = nil) {
        self.dashedBorder = dashedBorder
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        backgroundColor = fill
        layer.cornerRadius = size / 2
        if let ringColor {
            layer.borderColor = ringColor.cgColor
            layer.borderWidth = 2
        }
        if let dashedBorder {
            dashLayer.strokeColor = dashedBorder.cgColor
            dashLayer.fillColor = nil
            dashLayer.lineWidth = 1
            dashLayer.lineDashPattern = [3, 2]
            layer.addSublayer(dashLayer)
        }
        let label = StyledLabel.make(initial, style: .label, lines: 1)
        label.translatesAutoresizingMaskIntoConstraints = false
        addSubview(label)
        NSLayoutConstraint.activate([
            widthAnchor.constraint(equalToConstant: size),
            heightAnchor.constraint(equalToConstant: size),
            label.centerXAnchor.constraint(equalTo: centerXAnchor),
            label.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
        isAccessibilityElement = false
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func layoutSubviews() {
        super.layoutSubviews()
        if dashedBorder != nil {
            dashLayer.frame = bounds
            dashLayer.path = UIBezierPath(ovalIn: bounds.insetBy(dx: 0.5, dy: 0.5)).cgPath
        }
    }
}

/// Stacked progress bar: one segment per flatmate on a translucent track (10pt, 3pt gaps).
final class ContributionBarView: UIView {
    private let fractions: [Double]
    private let segments: [UIView]

    init(fractions: [Double], colors: [UIColor]) {
        self.fractions = fractions
        self.segments = colors.map { color in
            let view = UIView()
            view.backgroundColor = color
            return view
        }
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        backgroundColor = UIColor.white.withAlphaComponent(0.14)
        layer.cornerRadius = 5
        clipsToBounds = true
        segments.forEach(addSubview)
        heightAnchor.constraint(equalToConstant: 10).isActive = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func layoutSubviews() {
        super.layoutSubviews()
        var x: CGFloat = 0
        for (segment, fraction) in zip(segments, fractions) {
            let width = (bounds.width * fraction).rounded()
            segment.frame = CGRect(x: x, y: 0, width: width, height: bounds.height)
            x += width + (width > 0 ? 3 : 0)
        }
    }
}
