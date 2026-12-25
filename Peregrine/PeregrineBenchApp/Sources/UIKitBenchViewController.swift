import UIKit

final class UIKitBenchViewController: UITableViewController {
    private let rows = (1...24).map { "Catalog Row \($0)" } + ["Bottom Treasure"]

    override func viewDidLoad() {
        super.viewDidLoad()
        title = "UIKit Bench"
        BenchOracle.shared.markVisited("uikit_list")
        tableView.register(UITableViewCell.self, forCellReuseIdentifier: "cell")
        navigationItem.rightBarButtonItem = UIBarButtonItem(
            title: "Actions",
            style: .plain,
            target: self,
            action: #selector(showActionSheet)
        )
        navigationItem.rightBarButtonItem?.accessibilityIdentifier = "uikit_actions_btn"
    }

    @objc private func showActionSheet() {
        BenchOracle.shared.markVisited("uikit_action_sheet")
        let sheet = UIAlertController(title: "UIKit Options", message: "Choose an action", preferredStyle: .actionSheet)
        sheet.addAction(UIAlertAction(title: "Open Summary", style: .default) { [weak self] _ in
            self?.openDetail(title: "Action Summary", id: "uikit_sheet_summary")
        })
        sheet.addAction(UIAlertAction(title: "Show Alert", style: .default) { [weak self] _ in
            let alert = UIAlertController(title: "Notice", message: "UIKit modal alert reached.", preferredStyle: .alert)
            alert.addAction(UIAlertAction(title: "OK", style: .default) { _ in
                BenchOracle.shared.markVisited("uikit_alert_ok")
            })
            self?.present(alert, animated: true)
        })
        sheet.addAction(UIAlertAction(title: "Cancel", style: .cancel))
        present(sheet, animated: true)
    }

    private func openDetail(title: String, id: String) {
        let vc = UIViewController()
        vc.title = title
        vc.view.backgroundColor = .systemBackground
        BenchOracle.shared.markVisited(id)
        let label = UILabel()
        label.text = "Reached: \(title)"
        label.font = .preferredFont(forTextStyle: .title2)
        label.translatesAutoresizingMaskIntoConstraints = false
        vc.view.addSubview(label)
        NSLayoutConstraint.activate([
            label.centerXAnchor.constraint(equalTo: vc.view.centerXAnchor),
            label.centerYAnchor.constraint(equalTo: vc.view.centerYAnchor)
        ])
        navigationController?.pushViewController(vc, animated: true)
    }

    override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        rows.count
    }

    override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = tableView.dequeueReusableCell(withIdentifier: "cell", for: indexPath)
        cell.textLabel?.text = rows[indexPath.row]
        cell.accessoryType = .disclosureIndicator
        cell.accessibilityIdentifier = indexPath.row == rows.count - 1 ? "uikit_bottom_treasure" : "uikit_row_\(indexPath.row)"
        return cell
    }

    override func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        if indexPath.row == rows.count - 1 {
            openDetail(title: "Bottom Treasure", id: "uikit_bottom_treasure")
        } else {
            openDetail(title: rows[indexPath.row], id: "uikit_row_detail")
        }
    }
}
