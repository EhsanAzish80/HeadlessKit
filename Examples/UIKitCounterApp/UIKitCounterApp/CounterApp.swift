//
//  CounterApp.swift
//  UIKitCounterApp
//
//  The app: a counter and its settings, in UIKit and in code. Launched with `-interface headless`,
//  a Debug build shows the same controllers and also serves them over HeadlessKit.
//

import UIKit
#if DEBUG
import HeadlessKitUIKit
#endif

final class Counter {
	/// The steps the settings allow.
	static let steps = 1...10

	private(set) var count = 0
	/// How much `increment` adds.
	var step = 1

	func increment() { count += step }
	func reset() { count = 0 }
}

final class CounterViewController: UIViewController {
	let counter: Counter
	let countLabel = UILabel()
	let addButton = UIButton(type: .system)
	let resetButton = UIButton(type: .system)

	init(counter: Counter) {
		self.counter = counter
		super.init(nibName: nil, bundle: nil)
	}

	@available(*, unavailable)
	required init?(coder: NSCoder) { fatalError("made in code") }

	override func viewDidLoad() {
		super.viewDidLoad()
		title = "Counter"
		view.backgroundColor = .systemBackground
		countLabel.font = .preferredFont(forTextStyle: .largeTitle)
		addButton.addTarget(self, action: #selector(add), for: .touchUpInside)
		resetButton.setTitle("Reset", for: .normal)
		resetButton.addTarget(self, action: #selector(askToReset), for: .touchUpInside)
		navigationItem.rightBarButtonItem = UIBarButtonItem(title: "Settings", style: .plain, target: self, action: #selector(openSettings))

		let stack = UIStackView(arrangedSubviews: [countLabel, addButton, resetButton])
		stack.axis = .vertical
		stack.alignment = .center
		stack.spacing = 16
		stack.translatesAutoresizingMaskIntoConstraints = false
		view.addSubview(stack)
		NSLayoutConstraint.activate([
			stack.centerXAnchor.constraint(equalTo: view.centerXAnchor),
			stack.centerYAnchor.constraint(equalTo: view.centerYAnchor)
		])
	}

	override func viewWillAppear(_ animated: Bool) {
		super.viewWillAppear(animated)
		render()
	}

	private func render() {
		countLabel.text = "\(counter.count)"
		addButton.setTitle("Add \(counter.step)", for: .normal)
	}

	/// How many adds have finished their whole animation: the second link's completion counts it.
	private(set) var finishedAdds = 0

	/// Adds on the next turn of the main queue, as an app does when its work comes back from
	/// somewhere else: the tap has returned before the count changes. The label fades out, shows
	/// the new count only once it is gone, and fades back in: a chain of two animations, the second
	/// started in the first one's completion, and counted done in the second one's.
	@objc private func add() {
		DispatchQueue.main.async { [self] in
			counter.increment()
			CountedView.animate(withDuration: 0.15, animations: { self.countLabel.alpha = 0 }) { _ in
				self.render()
				CountedView.animate(withDuration: 0.15, delay: 0, options: [.curveEaseOut], animations: { self.countLabel.alpha = 1 }) { _ in
					self.finishedAdds += 1
				}
			}
		}
	}

	@objc private func askToReset() {
		let alert = UIAlertController(title: "Reset the count?", message: nil, preferredStyle: .alert)
		alert.addAction(UIAlertAction(title: "Cancel", style: .cancel))
		alert.addAction(UIAlertAction(title: "Reset", style: .destructive) { [self] _ in confirmReset() })
		present(alert, animated: true)
	}

	/// What the alert's Reset button does.
	func confirmReset() {
		counter.reset()
		// Zero duration, counted like any other: its completion lowers the count.
		CountedView.animate(withDuration: 0, animations: { self.countLabel.alpha = 1 }) { _ in self.render() }
	}

	@objc private func openSettings() {
		navigationController?.pushViewController(SettingsViewController(counter: counter), animated: true)
	}
}

final class SettingsViewController: UIViewController {
	let counter: Counter
	let stepper = UIStepper()
	private let stepLabel = UILabel()

	init(counter: Counter) {
		self.counter = counter
		super.init(nibName: nil, bundle: nil)
	}

	@available(*, unavailable)
	required init?(coder: NSCoder) { fatalError("made in code") }

	override func viewDidLoad() {
		super.viewDidLoad()
		title = "Settings"
		view.backgroundColor = .systemBackground
		stepper.minimumValue = Double(Counter.steps.lowerBound)
		stepper.maximumValue = Double(Counter.steps.upperBound)
		stepper.value = Double(counter.step)
		stepper.addTarget(self, action: #selector(stepChanged), for: .valueChanged)

		let stack = UIStackView(arrangedSubviews: [stepLabel, stepper])
		stack.axis = .vertical
		stack.alignment = .center
		stack.spacing = 16
		stack.translatesAutoresizingMaskIntoConstraints = false
		view.addSubview(stack)
		NSLayoutConstraint.activate([
			stack.centerXAnchor.constraint(equalTo: view.centerXAnchor),
			stack.centerYAnchor.constraint(equalTo: view.centerYAnchor)
		])
		stepChanged()
	}

	@objc private func stepChanged() {
		counter.step = Int(stepper.value)
		stepLabel.text = "Add \(counter.step) each time"
	}
}

final class SceneDelegate: UIResponder, UIWindowSceneDelegate {
	var window: UIWindow?

	func scene(_ scene: UIScene, willConnectTo session: UISceneSession, options connectionOptions: UIScene.ConnectionOptions) {
		guard let scene = scene as? UIWindowScene else { return }
		let window = UIWindow(windowScene: scene)
		window.rootViewController = UINavigationController(rootViewController: CounterViewController(counter: Counter()))
		window.makeKeyAndVisible()
		self.window = window
		#if DEBUG
		HeadlessUIKit.serve { try CounterHeadless(window: window) }
		#endif
	}
}

@main
final class AppDelegate: UIResponder, UIApplicationDelegate {

	/// The scene's delegate, named in code: the app has no storyboard and no scene in its Info.plist.
	func application(_ application: UIApplication, configurationForConnecting connectingSceneSession: UISceneSession, options: UIScene.ConnectionOptions) -> UISceneConfiguration {
		let configuration = UISceneConfiguration(name: nil, sessionRole: connectingSceneSession.role)
		configuration.delegateClass = SceneDelegate.self
		return configuration
	}
}
