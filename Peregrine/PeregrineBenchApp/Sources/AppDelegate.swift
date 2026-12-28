import UIKit
import SwiftUI

@main
final class AppDelegate: UIResponder, UIApplicationDelegate {
    var window: UIWindow?

    func application(
        _ application: UIApplication,
        didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil
    ) -> Bool {
        let win = UIWindow(frame: UIScreen.main.bounds)
        let root = BenchHomeViewController()
        let nav = UINavigationController(rootViewController: root)
        nav.navigationBar.prefersLargeTitles = false
        win.rootViewController = nav
        win.makeKeyAndVisible()
        self.window = win

        if let start = ProcessInfo.processInfo.environment["BENCH_START"]?.lowercased() {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
                root.openStack(named: start)
            }
        }
        return true
    }
}

final class BenchHomeViewController: UIViewController {
    private let statusLabel = UILabel()

    override func viewDidLoad() {
        super.viewDidLoad()
        title = "Peregrine Bench"
        view.backgroundColor = .systemBackground
        BenchOracle.shared.markVisited("home")
        buildLayout()
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        statusLabel.text = "Visited Pages: \(BenchOracle.shared.visitedCount())"
    }

    private func buildLayout() {
        statusLabel.font = .monospacedSystemFont(ofSize: 13, weight: .medium)
        statusLabel.textColor = .secondaryLabel
        statusLabel.textAlignment = .center
        statusLabel.accessibilityIdentifier = "bench_status_label"

        let stack = UIStackView()
        stack.axis = .vertical
        stack.spacing = 12
        stack.translatesAutoresizingMaskIntoConstraints = false
        stack.addArrangedSubview(statusLabel)

        let entries: [(String, String, String)] = [
            ("uikit", "1. UIKit Navigation & List", "bench_entry_uikit"),
            ("swiftui", "2. SwiftUI Capsule & Sheet", "bench_entry_swiftui"),
            ("webview", "3. WKWebView Low-AX DOM", "bench_entry_webview"),
            ("canvas", "4. Custom Canvas & Game", "bench_entry_canvas"),
            ("feed", "5. Dynamic Feed & Loop", "bench_entry_feed"),
            ("form", "6. Modal Form & Sensitive", "bench_entry_form")
        ]

        for (key, label, ident) in entries {
            let btn = UIButton(type: .system)
            var cfg = UIButton.Configuration.filled()
            cfg.title = label
            cfg.cornerStyle = .medium
            cfg.contentInsets = NSDirectionalEdgeInsets(top: 14, leading: 16, bottom: 14, trailing: 16)
            btn.configuration = cfg
            btn.accessibilityIdentifier = ident
            btn.addAction(UIAction { [weak self] _ in
                self?.openStack(named: key)
            }, for: .touchUpInside)
            stack.addArrangedSubview(btn)
        }

        let scroll = UIScrollView()
        scroll.translatesAutoresizingMaskIntoConstraints = false
        scroll.addSubview(stack)
        view.addSubview(scroll)

        NSLayoutConstraint.activate([
            scroll.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
            scroll.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            scroll.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor),

            stack.topAnchor.constraint(equalTo: scroll.topAnchor, constant: 16),
            stack.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 20),
            stack.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -20),
            stack.bottomAnchor.constraint(equalTo: scroll.bottomAnchor, constant: -24)
        ])
    }

    func openStack(named name: String) {
        switch name {
        case "uikit":
            navigationController?.pushViewController(UIKitBenchViewController(), animated: true)
        case "swiftui":
            let host = UIHostingController(rootView: SwiftUIBenchView())
            host.title = "SwiftUI Bench"
            navigationController?.pushViewController(host, animated: true)
        case "webview":
            navigationController?.pushViewController(WebViewBenchViewController(), animated: true)
        case "canvas":
            navigationController?.pushViewController(CustomCanvasBenchViewController(), animated: true)
        case "feed":
            navigationController?.pushViewController(DynamicFeedBenchViewController(), animated: true)
        case "form":
            let modal = UINavigationController(rootViewController: ModalFormBenchViewController())
            present(modal, animated: true)
        default:
            break
        }
    }
}
