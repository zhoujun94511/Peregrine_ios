import UIKit

final class DynamicFeedBenchViewController: UIViewController, UITableViewDataSource, UITableViewDelegate {
    private let timerLabel = UILabel()
    private let tableView = UITableView(frame: .zero, style: .insetGrouped)
    private var tickCount = 0
    private var itemCount = 12
    private var timer: Timer?

    override func viewDidLoad() {
        super.viewDidLoad()
        title = "Dynamic Feed"
        view.backgroundColor = .systemGroupedBackground
        BenchOracle.shared.markVisited("feed_root")

        timerLabel.font = .monospacedDigitSystemFont(ofSize: 15, weight: .semibold)
        timerLabel.textAlignment = .center
        timerLabel.text = "Live 00:00 · 100 online"
        timerLabel.accessibilityIdentifier = "feed_live_clock"

        let pingBtn = UIButton(type: .system)
        var pingCfg = UIButton.Configuration.tinted()
        pingCfg.title = "Open Mirror Card"
        pingBtn.configuration = pingCfg
        pingBtn.accessibilityIdentifier = "feed_ping_mirror"
        pingBtn.addAction(UIAction { [weak self] _ in
            self?.navigationController?.pushViewController(FeedMirrorViewController(), animated: true)
        }, for: .touchUpInside)

        let topicBtn = UIButton(type: .system)
        var topicCfg = UIButton.Configuration.filled()
        topicCfg.title = "Explore Topic"
        topicBtn.configuration = topicCfg
        topicBtn.accessibilityIdentifier = "feed_escape_topic"
        topicBtn.addAction(UIAction { [weak self] _ in
            let vc = UIViewController()
            vc.title = "Topic Detail"
            vc.view.backgroundColor = .systemBackground
            BenchOracle.shared.markVisited("feed_topic_detail")
            self?.navigationController?.pushViewController(vc, animated: true)
        }, for: .touchUpInside)

        let header = UIStackView(arrangedSubviews: [timerLabel, pingBtn, topicBtn])
        header.axis = .vertical
        header.spacing = 8
        header.translatesAutoresizingMaskIntoConstraints = false

        tableView.translatesAutoresizingMaskIntoConstraints = false
        tableView.dataSource = self
        tableView.delegate = self
        tableView.register(UITableViewCell.self, forCellReuseIdentifier: "feed")

        view.addSubview(header)
        view.addSubview(tableView)
        NSLayoutConstraint.activate([
            header.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 10),
            header.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 16),
            header.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -16),

            tableView.topAnchor.constraint(equalTo: header.bottomAnchor, constant: 8),
            tableView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            tableView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            tableView.bottomAnchor.constraint(equalTo: view.bottomAnchor)
        ])

        timer = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { [weak self] _ in
            guard let self else { return }
            self.tickCount += 1
            self.timerLabel.text = String(format: "Live %02d:%02d · %d online", self.tickCount / 60, self.tickCount % 60, 100 + self.tickCount)
        }
    }

    deinit {
        timer?.invalidate()
    }

    func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        itemCount + 1
    }

    func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = tableView.dequeueReusableCell(withIdentifier: "feed", for: indexPath)
        if indexPath.row == itemCount {
            cell.textLabel?.text = "Load More Stories"
            cell.textLabel?.textColor = .systemBlue
            cell.accessibilityIdentifier = "feed_load_more"
        } else {
            cell.textLabel?.text = "Story #\(indexPath.row + 1) · \(10 + indexPath.row)m ago"
            cell.textLabel?.textColor = .label
            cell.accessibilityIdentifier = "feed_story_\(indexPath.row)"
        }
        return cell
    }

    func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        if indexPath.row == itemCount {
            itemCount = min(itemCount + 8, 36)
            BenchOracle.shared.markVisited("feed_loaded_more")
            tableView.reloadData()
        } else {
            BenchOracle.shared.markVisited("feed_story_tapped")
        }
    }
}

private final class FeedMirrorViewController: UIViewController {
    override func viewDidLoad() {
        super.viewDidLoad()
        title = "Mirror Card"
        view.backgroundColor = .systemBackground
        BenchOracle.shared.markVisited("feed_mirror")

        let backBtn = UIButton(type: .system)
        var cfg = UIButton.Configuration.filled()
        cfg.title = "Return to Feed"
        backBtn.configuration = cfg
        backBtn.accessibilityIdentifier = "feed_mirror_return"
        backBtn.translatesAutoresizingMaskIntoConstraints = false
        backBtn.addAction(UIAction { [weak self] _ in
            self?.navigationController?.popViewController(animated: true)
        }, for: .touchUpInside)
        view.addSubview(backBtn)
        NSLayoutConstraint.activate([
            backBtn.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            backBtn.centerYAnchor.constraint(equalTo: view.centerYAnchor)
        ])
    }
}
