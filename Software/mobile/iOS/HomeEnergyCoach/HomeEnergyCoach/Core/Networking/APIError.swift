import Foundation

/// Everything that can go wrong when talking to the backend.
enum APIError: Error, Equatable {
    /// The server answered with a problem document (RFC 9457). Switch on `code`, never on the text.
    case problem(status: Int, code: String)
    /// The refresh token is gone or was rejected; the user must log in again.
    case sessionExpired
    /// The server could not be reached.
    case unreachable
    /// The server answered with something the app doesn't understand.
    case invalidResponse

    var code: String? {
        if case .problem(_, let code) = self { return code }
        return nil
    }
}

extension APIError: LocalizedError {
    var errorDescription: String? {
        switch self {
        case .sessionExpired:
            String(localized: "Please log in again.", comment: "API error")
        case .unreachable:
            String(localized: "We couldn't reach the server. Check your connection and try again.", comment: "API error")
        case .invalidResponse:
            String(localized: "The server sent an unexpected answer. Please try again later.", comment: "API error")
        case .problem(_, let code):
            Self.message(for: code)
        }
    }

    private static func message(for code: String) -> String {
        switch code {
        case "email_taken": String(localized: "An account with this email already exists.", comment: "API error")
        case "email_invalid": String(localized: "Enter a valid email address.", comment: "API error")
        case "name_invalid": String(localized: "Names must have 1 to 50 characters.", comment: "API error")
        case "password_too_short": String(localized: "Your password needs at least 8 characters.", comment: "API error")
        case "invalid_credentials": String(localized: "Email or password is wrong.", comment: "API error")
        case "too_many_attempts": String(localized: "Too many failed attempts. Try again in a few minutes.", comment: "API error")
        case "invalid_invite_code": String(localized: "This invite code is not valid.", comment: "API error")
        case "wg_full": String(localized: "This WG is already full.", comment: "API error")
        case "already_in_wg": String(localized: "You're already in a WG.", comment: "API error")
        case "too_many_active_habits": String(localized: "You can build up to 3 habits at once. Keep going with those first.", comment: "API error")
        case "habit_not_active": String(localized: "Start this habit before checking in.", comment: "API error")
        case "grid_data_not_ready": String(localized: "The Green Hours forecast isn't ready yet. Please try again later.", comment: "API error")
        case "postcode_invalid": String(localized: "Enter a 5-digit postcode.", comment: "API error")
        case "yearly_kwh_invalid": String(localized: "Yearly electricity use must be more than 0 kWh.", comment: "API error")
        default: String(localized: "Something went wrong. Please try again.", comment: "API error")
        }
    }
}
