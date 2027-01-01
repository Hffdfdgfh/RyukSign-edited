//
//  SharedImportPromptView.swift
//  RyukSign
//

import UIKit
import NimbleExtensions

/// Asks about an incoming IPA with a native system alert.
@MainActor
final class SharedImportPromptPresenter {
	private static var _current: SharedImportPromptPresenter?
	private static var _queue: [(fileName: String, onFinish: @MainActor (Bool, Bool) -> Void)] = []

	private var _alert: UIAlertController?
	private var _onFinish: (@MainActor (Bool, Bool) -> Void)?
	private var _finished = false
	private var _attempts = 0

	/// Asks about an incoming IPA. `onFinish` runs after the alert is gone with
	/// `confirmed == true` when the user chose to continue and `customize` when they
	/// picked "Customize signing".
	static func present(
		fileName: String,
		onFinish: @escaping @MainActor (_ confirmed: Bool, _ customize: Bool) -> Void
	) {
		guard _current == nil else {
			_queue.append((fileName: fileName, onFinish: onFinish))
			return
		}
		let coordinator = SharedImportPromptPresenter()
		coordinator._onFinish = onFinish
		_current = coordinator
		coordinator._present(fileName: fileName, onFinish: onFinish)
	}

	/// Resolves the top view controller from the active scene's window instead of
	/// `UIApplication.keyWindow`, which is often nil during a cold launch from the share sheet.
	private static func _topPresenter() -> UIViewController? {
		let scenes = UIApplication.shared.connectedScenes
			.compactMap { $0 as? UIWindowScene }
			.filter { $0.activationState == .foregroundActive || $0.activationState == .foregroundInactive }

		let windows = scenes.flatMap(\.windows)
		guard let window = windows.first(where: \.isKeyWindow) ?? windows.first(where: { !$0.isHidden }) else {
			return nil
		}

		var controller = window.rootViewController
		while let presented = controller?.presentedViewController, !presented.isBeingDismissed {
			controller = presented
		}
		return controller
	}

	private func _present(
		fileName: String,
		onFinish: @escaping @MainActor (_ confirmed: Bool, _ customize: Bool) -> Void
	) {
		guard
			let presenter = Self._topPresenter(),
			let window = presenter.viewIfLoaded?.window,
			window.windowScene?.activationState == .foregroundActive,
			!presenter.isBeingPresented,
			!presenter.isBeingDismissed
		else {
			// Give the scene and window a moment to appear on a cold launch from the share sheet.
			_attempts += 1
			if _attempts <= 100 {
				DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { [weak self] in
					guard let self else {
						Self._current = nil
						Self._presentNext()
						return
					}
					self._present(fileName: fileName, onFinish: onFinish)
				}
			} else {
				// Never leave a shared IPA doing nothing if the alert can't be shown.
				_finish(true, false)
			}
			return
		}

		let alert = UIAlertController(
			title: .localized("Sign & Install?"),
			message: fileName,
			preferredStyle: .alert
		)
		let signAction = UIAlertAction(title: .localized("Sign & Install"), style: .default) { [weak self] _ in
			self?._finish(true, false)
		}
		let customizeAction = UIAlertAction(title: .localized("Customize signing"), style: .default) { [weak self] _ in
			self?._finish(true, true)
		}
		let cancelAction = UIAlertAction(title: .localized("Cancel"), style: .cancel) { [weak self] _ in
			self?._finish(false, false)
		}
		alert.addAction(signAction)
		alert.addAction(customizeAction)
		alert.addAction(cancelAction)
		alert.preferredAction = signAction

		_alert = alert
		presenter.present(alert, animated: true)
	}

	private func _finish(_ confirmed: Bool, _ customize: Bool) {
		guard !_finished else { return }
		_finished = true
		_deliver(confirmed, customize)
	}

	private func _deliver(_ confirmed: Bool, _ customize: Bool) {
		let callback = _onFinish
		_onFinish = nil
		_alert = nil
		_attempts = 0
		if Self._current === self {
			Self._current = nil
		}
		callback?(confirmed, customize)
		Self._presentNext()
	}

	private static func _presentNext() {
		guard _current == nil, !_queue.isEmpty else { return }
		let next = _queue.removeFirst()
		let coordinator = SharedImportPromptPresenter()
		coordinator._onFinish = next.onFinish
		_current = coordinator
		// Let the previous alert finish dismissing before presenting the next one.
		DispatchQueue.main.asyncAfter(deadline: .now() + 0.45) {
			guard _current === coordinator else { return }
			coordinator._present(fileName: next.fileName, onFinish: next.onFinish)
		}
	}
}
