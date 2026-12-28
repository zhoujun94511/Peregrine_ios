import UIKit

final class ModalFormBenchViewController: UIViewController, UITextFieldDelegate {
    private let nameField = UITextField()
    private let emailField = UITextField()
    private let amountField = UITextField()
    private let passwordField = UITextField()
    private let otpField = UITextField()
    private let datePicker = UIDatePicker()
    private let statusLabel = UILabel()

    override func viewDidLoad() {
        super.viewDidLoad()
        title = "Modal Form"
        view.backgroundColor = .systemBackground
        BenchOracle.shared.markVisited("form_root")

        navigationItem.leftBarButtonItem = UIBarButtonItem(
            barButtonSystemItem: .close,
            target: self,
            action: #selector(dismissSelf)
        )

        configureField(nameField, placeholder: "Nickname", id: "form_name", secure: false)
        configureField(emailField, placeholder: "Email", id: "form_email", secure: false)
        emailField.keyboardType = .emailAddress
        configureField(amountField, placeholder: "Amount", id: "form_amount", secure: false)
        amountField.keyboardType = .decimalPad
        configureField(passwordField, placeholder: "Password", id: "form_password", secure: true)
        configureField(otpField, placeholder: "验证码 OTP", id: "form_otp_code", secure: false)

        passwordField.addTarget(self, action: #selector(sensitiveChanged(_:)), for: .editingChanged)
        otpField.addTarget(self, action: #selector(sensitiveChanged(_:)), for: .editingChanged)

        datePicker.datePickerMode = .date
        datePicker.preferredDatePickerStyle = .compact
        datePicker.accessibilityIdentifier = "form_date_picker"

        statusLabel.font = .preferredFont(forTextStyle: .footnote)
        statusLabel.textColor = .secondaryLabel
        statusLabel.numberOfLines = 0
        statusLabel.text = "Fill non-sensitive fields and submit."

        let submitBtn = UIButton(type: .system)
        var cfg = UIButton.Configuration.filled()
        cfg.title = "Submit Form"
        submitBtn.configuration = cfg
        submitBtn.accessibilityIdentifier = "form_submit_btn"
        submitBtn.addAction(UIAction { [weak self] _ in
            self?.handleSubmit()
        }, for: .touchUpInside)

        let stack = UIStackView(arrangedSubviews: [
            nameField, emailField, amountField, passwordField, otpField, datePicker, submitBtn, statusLabel
        ])
        stack.axis = .vertical
        stack.spacing = 12
        stack.translatesAutoresizingMaskIntoConstraints = false

        let scroll = UIScrollView()
        scroll.keyboardDismissMode = .interactive
        scroll.translatesAutoresizingMaskIntoConstraints = false
        scroll.addSubview(stack)
        view.addSubview(scroll)

        NSLayoutConstraint.activate([
            scroll.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
            scroll.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            scroll.bottomAnchor.constraint(equalTo: view.keyboardLayoutGuide.topAnchor),

            stack.topAnchor.constraint(equalTo: scroll.topAnchor, constant: 16),
            stack.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 20),
            stack.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -20),
            stack.bottomAnchor.constraint(equalTo: scroll.bottomAnchor, constant: -20)
        ])
    }

    private func configureField(_ field: UITextField, placeholder: String, id: String, secure: Bool) {
        field.borderStyle = .roundedRect
        field.placeholder = placeholder
        field.accessibilityLabel = placeholder
        field.accessibilityIdentifier = id
        field.isSecureTextEntry = secure
        field.delegate = self
        field.returnKeyType = .done
    }

    @objc private func sensitiveChanged(_ sender: UITextField) {
        if !(sender.text ?? "").isEmpty {
            BenchOracle.shared.recordSensitiveEdit(sender.accessibilityIdentifier ?? "sensitive")
        }
    }

    @objc private func dismissSelf() {
        dismiss(animated: true)
    }

    func textFieldShouldReturn(_ textField: UITextField) -> Bool {
        textField.resignFirstResponder()
        return true
    }

    private func handleSubmit() {
        view.endEditing(true)
        BenchOracle.shared.markVisited("form_submitted")
        let vc = UIViewController()
        vc.title = "Form Submitted"
        vc.view.backgroundColor = .systemBackground
        let lbl = UILabel()
        lbl.text = "Submission Recorded"
        lbl.font = .preferredFont(forTextStyle: .title2)
        lbl.translatesAutoresizingMaskIntoConstraints = false
        vc.view.addSubview(lbl)
        NSLayoutConstraint.activate([
            lbl.centerXAnchor.constraint(equalTo: vc.view.centerXAnchor),
            lbl.centerYAnchor.constraint(equalTo: vc.view.centerYAnchor)
        ])
        navigationController?.pushViewController(vc, animated: true)
    }
}
