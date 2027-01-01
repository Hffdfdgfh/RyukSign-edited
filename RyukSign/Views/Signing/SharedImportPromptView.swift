//
//  SharedImportPromptView.swift
//  RyukSign
//

import SwiftUI
import UIKit
import NimbleExtensions

// MARK: - View
struct SharedImportPromptView: View {
	let fileName: String
	let onCancel: () -> Void
	let onSign: (Bool) -> Void

	@State private var _customizeSigning = false

	var body: some View {
		VStack(spacing: 0) {
			Spacer(minLength: 0)
			VStack(spacing: 16) {
				Image(systemName: "square.and.arrow.down.on.square")
					.font(.system(size: 30, weight: .semibold))
					.foregroundStyle(.tint)
					.frame(height: 36)

				VStack(spacing: 4) {
					Text(.localized("Sign & Install?"))
						.font(.title3.bold())
						.multilineTextAlignment(.center)

					Text(fileName)
						.font(.subheadline)
						.foregroundStyle(.secondary)
						.multilineTextAlignment(.center)
						.lineLimit(2)
						.truncationMode(.middle)
				}

				_customizeRow

				HStack(spacing: 12) {
					Button {
						onCancel()
					} label: {
						Text(.localized("Cancel"))
							.lineLimit(1)
							.frame(maxWidth: .infinity)
					}
					.buttonStyle(.bordered)

					Button {
						onSign(_customizeSigning)
					} label: {
						Text(.localized("Sign & Install"))
							.lineLimit(1)
							.minimumScaleFactor(0.8)
							.frame(maxWidth: .infinity)
					}
					.buttonStyle(.borderedProminent)
				}
				.controlSize(.large)
			}
			.padding(.horizontal, 24)
			.padding(.bottom, 20)
			Spacer(minLength: 0)
		}
		.background(Color(uiColor: .systemBackground))
	}

	private var _customizeRow: some View {
		Button {
			_customizeSigning.toggle()
		} label: {
			HStack(alignment: .center, spacing: 12) {
				Image(systemName: _customizeSigning ? "checkmark.square.fill" : "square")
					.font(.title3)
					.foregroundStyle(_customizeSigning ? Color.accentColor : Color.secondary)

				VStack(alignment: .leading, spacing: 2) {
					Text(.localized("Customize signing"))
						.font(.body)
						.foregroundStyle(.primary)

					Text(.localized("Choose the certificate, tweaks, icon, name and more before signing."))
						.font(.caption)
						.foregroundStyle(.secondary)
						.multilineTextAlignment(.leading)
						.fixedSize(horizontal: false, vertical: true)
				}

				Spacer(minLength: 0)
			}
			.padding(14)
			.background(
				Color(uiColor: .secondarySystemGroupedBackground),
				in: RoundedRectangle(cornerRadius: 14, style: .continuous)
			)
			.contentShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
		}
		.buttonStyle(.plain)
		.accessibilityElement(children: .ignore)
		.accessibilityLabel(Text(.localized("Customize signing")))
		.accessibilityValue(Text(.localized(_customizeSigning ? "On" : "Off")))
		.accessibilityHint(Text(.localized("Choose the certificate, tweaks, icon, name and more before signing.")))
		.accessibilityAddTraits(_customizeSigning ? [.isButton, .isSelected] : [.isButton])
	}
}

// MARK: - Presenter
@MainActor
final class SharedImportPromptPresenter: NSObject, UISheetPresentationControllerDelegate {
	private static var _current: SharedImportPromptPresenter?
	private static var _queue: [(fileName: String, onFinish: @MainActor (Bool, Bool) -> Void)] = []

	private var _host: UIViewController?
	private var _onFinish: (@MainActor (Bool, Bool) -> Void)?
	private var _finished = false
	private var _attempts = 0
	private var _presentTries = 0

	/// Asks about an incoming IPA. `onFinish` runs after the sheet is gone with
	/// `confirmed == true` when the user chose Sign & Install and `customize` for the checkbox.
	static func present(
		fileName: String,
		onFinish: @escaping @MainActor (_ confirmed: Bool, _ customize: Bool) -> Void
	) {
		SharedImportDiagnostics.shared.log("prompt request \(fileName)")
		guard _current == nil else {
			SharedImportDiagnostics.shared.log("prompt queued")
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
			if _attempts == 1 || _attempts % 20 == 0 {
				SharedImportDiagnostics.shared.log("wait presenter try=\(_attempts)")
			}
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
				SharedImportDiagnostics.shared.log("prompt timeout -> auto import")
				// Never leave a shared IPA doing nothing if the prompt can't be shown.
				_finish(true, false)
			}
			return
		}

		let view = SharedImportPromptView(
			fileName: fileName,
			onCancel: { [weak self] in self?._finish(false, false) },
			onSign: { [weak self] customize in self?._finish(true, customize) }
		)
		let host = UIHostingController(rootView: view)
		host.modalPresentationStyle = .pageSheet
		if let sheet = host.sheetPresentationController {
			sheet.delegate = self
			sheet.detents = [.custom(resolver: { _ in 400 })]
			sheet.prefersGrabberVisible = true
			sheet.preferredCornerRadius = 28
		}
		_host = host
		SharedImportDiagnostics.shared.log("prompt presenting try=\(_presentTries + 1)")
		presenter.present(host, animated: true)

		// UIKit drops a presentation during a transition; try again if it never took.
		DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { [weak self] in
			guard let self, !self._finished, self._host === host, host.presentingViewController == nil else { return }
			guard self._presentTries < 6 else {
				SharedImportDiagnostics.shared.log("prompt not shown -> auto import")
				self._finish(true, false)
				return
			}
			self._presentTries += 1
			SharedImportDiagnostics.shared.log("prompt retry \(self._presentTries)")
			self._host = nil
			self._attempts = 0
			self._present(fileName: fileName, onFinish: onFinish)
		}
	}

	private func _finish(_ confirmed: Bool, _ customize: Bool) {
		guard !_finished else { return }
		_finished = true
		SharedImportDiagnostics.shared.log("prompt finish ok=\(confirmed) custom=\(customize)")

		guard let host = _host, host.presentingViewController != nil else {
			_deliver(confirmed, customize)
			return
		}
		host.dismiss(animated: true) { [weak self] in
			self?._deliver(confirmed, customize)
		}
	}

	func presentationControllerDidDismiss(_ presentationController: UIPresentationController) {
		guard !_finished else { return }
		_finished = true
		SharedImportDiagnostics.shared.log("prompt swiped away")
		_deliver(false, false)
	}

	private func _deliver(_ confirmed: Bool, _ customize: Bool) {
		let callback = _onFinish
		_onFinish = nil
		_host = nil
		_attempts = 0
		_presentTries = 0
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
		coordinator._present(fileName: next.fileName, onFinish: next.onFinish)
	}
}
