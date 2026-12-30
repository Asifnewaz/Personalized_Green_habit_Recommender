import Foundation

struct LogInForm: Equatable, Sendable {
    var email = ""
    var password = ""
    var rememberMe = false
}

/// State and validation for `v4 A3 Log in`.
@MainActor
final class LogInViewModel {
    var form = LogInForm()

    var canSubmit: Bool {
        EmailValidator.isValid(form.email) && !form.password.isEmpty
    }
}
