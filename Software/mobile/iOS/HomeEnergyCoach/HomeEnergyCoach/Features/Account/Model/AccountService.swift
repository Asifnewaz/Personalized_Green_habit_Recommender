import Foundation

/// Sign-up, log-in and log-out against the `/auth` endpoints.
@MainActor
final class AccountService {
    private let client: APIClient

    init(client: APIClient) {
        self.client = client
    }

    /// The remembered or current user, if any.
    var session: UserSession? { client.sessionStore.session }

    func register(_ form: CreateAccountForm, inviteCode: String?) async throws {
        let request = RegisterRequestDTO(
            name: form.name.trimmingCharacters(in: .whitespaces),
            email: form.email.trimmingCharacters(in: .whitespaces),
            password: form.password,
            inviteCode: inviteCode,
            acceptsTerms: form.acceptsTerms,
            termsVersion: APIConfiguration.termsVersion
        )
        let response: AuthResponseDTO = try await client.send(.post, "auth/register", body: request, authorized: false)
        client.sessionStore.signIn(response, remember: true)
    }

    func logIn(_ form: LogInForm) async throws {
        let request = LogInRequestDTO(email: form.email.trimmingCharacters(in: .whitespaces), password: form.password)
        let response: AuthResponseDTO = try await client.send(.post, "auth/login", body: request, authorized: false)
        client.sessionStore.signIn(response, remember: form.rememberMe)
    }

    /// Always signs out on this phone; revoking the token on the server is best effort.
    func logOut() async {
        guard let token = session?.refreshToken else { return }
        client.sessionStore.clear()
        _ = try? await client.data(.post, "auth/logout", body: RefreshRequestDTO(refreshToken: token), authorized: false)
    }
}
