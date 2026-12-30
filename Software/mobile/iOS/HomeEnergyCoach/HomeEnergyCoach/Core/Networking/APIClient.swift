import Foundation

/// Sends a request and returns the raw answer. Replaced by a fake in tests.
protocol HTTPTransport: Sendable {
    func send(_ request: URLRequest) async throws -> (Data, URLResponse)
}

struct URLSessionTransport: HTTPTransport {
    private let session: URLSession

    init() {
        // Ephemeral: personal answers are cached in memory only, never on disk.
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 15
        session = URLSession(configuration: configuration)
    }

    func send(_ request: URLRequest) async throws -> (Data, URLResponse) {
        try await session.data(for: request)
    }
}

/// JSON client for the `/v1` API: adds the access token, refreshes it once when it has
/// expired, and turns every failure into an `APIError`.
@MainActor
final class APIClient {
    enum Method: String {
        case get = "GET", post = "POST", put = "PUT", delete = "DELETE"
    }

    /// Called once when the session can't be renewed, so the app can return to Log in.
    var onSessionExpired: (() -> Void)?

    let sessionStore: SessionStore
    private let baseURL: URL
    private let transport: HTTPTransport
    private var refreshTask: Task<Void, Error>?

    init(baseURL: URL = APIConfiguration.baseURL, transport: HTTPTransport = URLSessionTransport(), sessionStore: SessionStore) {
        self.baseURL = baseURL
        self.transport = transport
        self.sessionStore = sessionStore
    }

    // MARK: - Requests

    func get<Response: Decodable>(_ path: String, query: [String: String] = [:], authorized: Bool = true) async throws -> Response {
        try decode(await data(.get, path, query: query, authorized: authorized))
    }

    func send<Response: Decodable>(_ method: Method, _ path: String, body: (any Encodable)? = nil,
                                   authorized: Bool = true) async throws -> Response {
        try decode(await data(method, path, body: body, authorized: authorized))
    }

    /// The undecoded body; also used for answers without content (`204`).
    @discardableResult
    func data(_ method: Method, _ path: String, query: [String: String] = [:], body: (any Encodable)? = nil,
              authorized: Bool = true) async throws -> Data {
        var request = try makeRequest(method, path, query: query, body: body)
        guard authorized else { return try await perform(request) }

        if sessionStore.accessToken == nil { try await refreshTokens() }
        let usedToken = sessionStore.accessToken
        request.setValue("Bearer \(usedToken ?? "")", forHTTPHeaderField: "Authorization")
        do {
            return try await perform(request)
        } catch APIError.problem(status: 401, code: _) {
            // Another request may have renewed the token in the meantime.
            if sessionStore.accessToken == usedToken { try await refreshTokens() }
            request.setValue("Bearer \(sessionStore.accessToken ?? "")", forHTTPHeaderField: "Authorization")
            do {
                return try await perform(request)
            } catch APIError.problem(status: 401, code: _) {
                expireSession()
                throw APIError.sessionExpired
            }
        }
    }

    // MARK: - Token refresh

    /// Refresh tokens rotate, so parallel requests must share a single refresh.
    private func refreshTokens() async throws {
        if let refreshTask { return try await refreshTask.value }
        let task = Task { try await self.performRefresh() }
        refreshTask = task
        defer { refreshTask = nil }
        try await task.value
    }

    private func performRefresh() async throws {
        guard let token = sessionStore.session?.refreshToken else {
            expireSession()
            throw APIError.sessionExpired
        }
        do {
            let response: AuthResponseDTO = try await send(.post, "auth/refresh", body: RefreshRequestDTO(refreshToken: token),
                                                           authorized: false)
            // The user may have logged out while the request was running.
            guard sessionStore.session?.refreshToken == token else { throw APIError.sessionExpired }
            sessionStore.update(with: response)
        } catch APIError.problem(status: 401, code: _) {
            expireSession()
            throw APIError.sessionExpired
        }
    }

    private func expireSession() {
        guard sessionStore.session != nil else { return }
        sessionStore.clear()
        onSessionExpired?()
    }

    // MARK: - Plumbing

    private func makeRequest(_ method: Method, _ path: String, query: [String: String], body: (any Encodable)?) throws -> URLRequest {
        var url = baseURL.appending(path: "v1").appending(path: path)
        if !query.isEmpty {
            url.append(queryItems: query.sorted { $0.key < $1.key }.map { URLQueryItem(name: $0.key, value: $0.value) })
        }
        var request = URLRequest(url: url)
        request.httpMethod = method.rawValue
        // Always ask the server; unchanged answers come back as an empty 304 thanks to the ETag.
        request.cachePolicy = .reloadRevalidatingCacheData
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        if let body {
            request.httpBody = try Self.encoder.encode(body)
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        return request
    }

    private func perform(_ request: URLRequest) async throws -> Data {
        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await transport.send(request)
        } catch let error as URLError where error.code == .cancelled {
            throw CancellationError()
        } catch is URLError {
            throw APIError.unreachable
        }
        guard let status = (response as? HTTPURLResponse)?.statusCode else { throw APIError.invalidResponse }
        guard (200..<300).contains(status) else {
            let problem = try? Self.decoder.decode(ProblemDTO.self, from: data)
            throw APIError.problem(status: status, code: problem?.specificCode ?? "http_\(status)")
        }
        return data
    }

    private func decode<Response: Decodable>(_ data: Data) throws -> Response {
        do {
            return try Self.decoder.decode(Response.self, from: data)
        } catch {
            #if DEBUG
            print("Unexpected API response for \(Response.self): \(error)")
            #endif
            throw APIError.invalidResponse
        }
    }

    static let decoder: JSONDecoder = {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        return decoder
    }()

    static let encoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.keyEncodingStrategy = .convertToSnakeCase
        return encoder
    }()
}
