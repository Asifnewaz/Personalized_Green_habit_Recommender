import UIKit

/// Hosts a screen whose content comes from the backend.
///
/// Shows a spinner, then the screen built from the loaded content, or an error with
/// "Try again". The content is re-read every time the screen appears; the screen is
/// rebuilt only when it changed, and stays as it is when a re-read fails.
final class RemoteScreenViewController<Content: Equatable>: UIViewController, RemoteReloading {
    private let navigationTitle: String?
    private let load: @MainActor () async throws -> Content
    private let makeScreen: @MainActor (Content) -> UIViewController

    private var content: Content?
    private var current: UIViewController?
    private var loadTask: Task<Void, Never>?

    /// - Parameter navigationTitle: Title for the back header while loading; `nil` on tab roots.
    init(
        navigationTitle: String? = nil,
        load: @escaping @MainActor () async throws -> Content,
        makeScreen: @escaping @MainActor (Content) -> UIViewController
    ) {
        self.navigationTitle = navigationTitle
        self.load = load
        self.makeScreen = makeScreen
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = AppColor.background
        show(LoadStatusViewController(navigationTitle: navigationTitle, status: .loading))
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        reload()
    }

    func reload() {
        loadTask?.cancel()
        loadTask = Task { [weak self, load = self.load] in
            let result: Result<Content, Error>
            do { result = .success(try await load()) } catch { result = .failure(error) }
            guard !Task.isCancelled else { return }
            self?.finish(result)
        }
    }

    private func finish(_ result: Result<Content, Error>) {
        switch result {
        case .success(let new):
            guard new != content else { return }
            content = new
            show(makeScreen(new))
        case .failure(let error):
            // Keep showing what was loaded before.
            guard content == nil else { return }
            let status = LoadStatusViewController.Status.failed(message: error.localizedDescription, retry: { [weak self] in self?.retry() })
            show(LoadStatusViewController(navigationTitle: navigationTitle, status: status))
        }
    }

    private func retry() {
        show(LoadStatusViewController(navigationTitle: navigationTitle, status: .loading))
        reload()
    }

    private func show(_ controller: UIViewController) {
        if let current {
            current.willMove(toParent: nil)
            current.view.removeFromSuperview()
            current.removeFromParent()
        }
        current = controller
        addChild(controller)
        controller.view.frame = view.bounds
        controller.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        view.addSubview(controller.view)
        controller.didMove(toParent: self)
    }
}

/// Spinner or error message shown while a remote screen has no content.
final class LoadStatusViewController: FormScreenViewController {
    enum Status {
        case loading
        case failed(message: String, retry: @MainActor () -> Void)
    }

    private let status: Status

    init(navigationTitle: String?, status: Status) {
        self.status = status
        super.init(navigationTitle: navigationTitle)
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        switch status {
        case .loading:
            let spinner = UIActivityIndicatorView(style: .medium)
            spinner.color = AppColor.ink3
            spinner.accessibilityLabel = String(localized: "Loading", comment: "Loading indicator")
            spinner.startAnimating()
            setContent([spinner])
        case .failed(let message, let retry):
            let button = AppButton(kind: .ghost, title: String(localized: "Try again", comment: "Retry loading a screen"))
            button.addAction(UIAction { _ in retry() }, for: .primaryActionTriggered)
            setContent([
                HeadlineView(title: String(localized: "Couldn't load this", comment: "Load error title"), subtitle: message),
            ], actions: [button])
        }
    }
}

@MainActor
protocol RemoteReloading: AnyObject {
    func reload()
}

extension UIViewController {
    /// Re-reads the content of the remote screen this controller is shown in.
    func reloadRemoteContent() {
        (parent as? RemoteReloading)?.reload()
    }

    /// Shows why an action failed. Cancelled requests and expired sessions (which lead to Log in) stay silent.
    func presentError(_ error: Error) {
        if error is CancellationError || error as? APIError == .sessionExpired { return }
        guard presentedViewController == nil else { return }
        let alert = UIAlertController(title: String(localized: "That didn't work", comment: "Error alert title"),
                                      message: error.localizedDescription, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: String(localized: "OK", comment: "Alert action"), style: .default))
        present(alert, animated: true)
    }
}
