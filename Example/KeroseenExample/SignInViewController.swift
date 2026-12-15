import Keroseen
import SwiftUI
import UIKit

/// A UIKit screen: a sign-in form with a secure password field, and a
/// member card view marked private.
final class SignInViewController: UIViewController {
    private let username = UITextField()
    private let password = UITextField()
    private let status = UILabel()

    override func viewDidLoad() {
        super.viewDidLoad()
        title = "Sign in"
        view.backgroundColor = .systemGroupedBackground

        username.placeholder = "Email"
        username.text = "ana@example.com"
        username.textContentType = .username
        username.borderStyle = .roundedRect
        username.autocapitalizationType = .none

        password.placeholder = "Password"
        password.text = "correct horse battery staple"
        password.isSecureTextEntry = true
        password.textContentType = .password
        password.borderStyle = .roundedRect

        let card = UIView()
        card.backgroundColor = .systemIndigo
        card.layer.cornerRadius = 12
        card.keroseenPrivate = true // masked in every screenshot and recording
        let cardLabel = UILabel()
        cardLabel.text = "Member 4471 0029 · Ana Lim"
        cardLabel.textColor = .white
        cardLabel.font = .preferredFont(forTextStyle: .headline)
        cardLabel.translatesAutoresizingMaskIntoConstraints = false
        card.addSubview(cardLabel)

        var config = UIButton.Configuration.filled()
        config.title = "Sign in"
        let signIn = UIButton(configuration: config, primaryAction: UIAction { [weak self] _ in self?.signIn() })

        status.font = .preferredFont(forTextStyle: .footnote)
        status.textColor = .secondaryLabel
        status.numberOfLines = 0

        let stack = UIStackView(arrangedSubviews: [username, password, signIn, card, status])
        stack.axis = .vertical
        stack.spacing = 14
        stack.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 24),
            stack.leadingAnchor.constraint(equalTo: view.layoutMarginsGuide.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: view.layoutMarginsGuide.trailingAnchor),
            card.heightAnchor.constraint(equalToConstant: 80),
            cardLabel.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: 16),
            cardLabel.centerYAnchor.constraint(equalTo: card.centerYAnchor),
        ])
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        Keroseen.trackScreen("Account › Sign in", title: "Sign in")
    }

    private func signIn() {
        status.text = "Signing in…"
        Keroseen.log("Sign in tapped", level: .info)
        Task {
            let result = await ExampleAPI.signIn(email: username.text ?? "", password: password.text ?? "")
            status.text = result
        }
    }
}

struct SignInScreen: UIViewControllerRepresentable {
    func makeUIViewController(context: Context) -> SignInViewController { SignInViewController() }
    func updateUIViewController(_ controller: SignInViewController, context: Context) {}
}
