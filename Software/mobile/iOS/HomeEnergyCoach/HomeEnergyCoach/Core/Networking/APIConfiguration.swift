import Foundation

/// Where the backend API (`Software/backend`) lives.
///
/// Resolution order:
/// 1. Launch argument `-apiBaseURL http://192.168.0.10:8000` (DEBUG only)
/// 2. `HECAPIBaseURL` in `Info.plist`
/// 3. A backend running on this Mac (Simulator)
enum APIConfiguration {
    static let termsVersion = "2026-11"

    static var baseURL: URL {
        #if DEBUG
        if let override = url(from: UserDefaults.standard.string(forKey: "apiBaseURL")) { return override }
        #endif
        return url(from: Bundle.main.object(forInfoDictionaryKey: "HECAPIBaseURL") as? String)
            ?? URL(string: "http://127.0.0.1:8000")!
    }

    /// Accepts absolute http(s) URLs only, so a typo falls through to the next source.
    static func url(from text: String?) -> URL? {
        guard let text, let url = URL(string: text.trimmingCharacters(in: .whitespaces)),
              let scheme = url.scheme, ["http", "https"].contains(scheme), url.host() != nil else { return nil }
        return url
    }
}
