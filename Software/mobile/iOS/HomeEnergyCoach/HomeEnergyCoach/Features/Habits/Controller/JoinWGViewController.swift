import UIKit

/// WG tab for users without a WG: join one with an invite code or start a new one.
///
/// Not in Figma. Built from existing components because the API reports `no_wg`
/// for everyone who signed up without a code.
final class JoinWGViewController: FormScreenViewController {
    var onJoin: (@MainActor (_ inviteCode: String) async throws -> Void)?
    var onCreate: (@MainActor (_ name: String) async throws -> Void)?

    private let codeField = FormTextField(
        title: String(localized: "Invite code", comment: "WG invite code title"),
        placeholder: String(localized: "e.g. SONNE-12", comment: "Invite code placeholder")
    )
    private let joinButton = AppButton(kind: .primary, title: String(localized: "Join WG", comment: "Join a WG action"))
    private let nameField = FormTextField(title: String(localized: "WG name", comment: "New WG field"))
    private let createButton = AppButton(kind: .ghost, title: String(localized: "Create WG", comment: "Create a WG action"))

    init() {
        super.init(navigationTitle: nil)
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        codeField.textField.autocapitalizationType = .allCharacters
        codeField.textField.autocorrectionType = .no
        nameField.textField.autocapitalizationType = .words

        setContent([
            HeadlineView(
                title: String(localized: "Your WG", comment: "WG title"),
                subtitle: String(localized: "Join your flatmates with their invite code, or start a new WG and share yours.",
                                 comment: "Join or create a WG")
            ),
            codeField,
            joinButton,
            nameField,
            createButton,
        ])

        for field in [codeField, nameField] {
            field.textField.addAction(UIAction { [weak self] _ in self?.render() }, for: .editingChanged)
        }
        joinButton.addAction(UIAction { [weak self] _ in
            guard let self else { return }
            submit(codeField.text, on: joinButton, with: onJoin)
        }, for: .primaryActionTriggered)
        createButton.addAction(UIAction { [weak self] _ in
            guard let self else { return }
            submit(nameField.text, on: createButton, with: onCreate)
        }, for: .primaryActionTriggered)
        render()
    }

    private func render() {
        joinButton.isEnabled = !Self.trimmed(codeField.text).isEmpty
        createButton.isEnabled = !Self.trimmed(nameField.text).isEmpty
    }

    private static func trimmed(_ text: String) -> String {
        text.trimmingCharacters(in: .whitespaces)
    }

    private func submit(_ text: String, on button: AppButton, with action: (@MainActor (String) async throws -> Void)?) {
        guard let action, !joinButton.isLoading, !createButton.isLoading else { return }
        view.endEditing(true)
        button.isLoading = true
        Task { [weak self] in
            do {
                try await action(Self.trimmed(text))
            } catch {
                self?.presentError(error)
            }
            button.isLoading = false
        }
    }
}
