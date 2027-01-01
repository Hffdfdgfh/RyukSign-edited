//
//  SharedImportPromptView.swift
//  RyukSign
//

import SwiftUI
import UIKit
import NimbleExtensions

// MARK: - Alert view

/// System-alert style prompt with a tickable "Customize signing" option and two actions.
struct SharedImportAlertView: View {
	let fileName: String
	let onCancel: () -> Void
	let onSign: (Bool) -> Void

	@State private var _customizeSigning = false
	@State private var _shown = false

	var body: some View {
		ZStack {
			Color.black.opacity(0.28)
				.ignoresSafeArea()

			_card
				.frame(maxWidth: 300)
				.padding(.horizontal, 24)
				.opacity(_shown ? 1 : 0)
				.scaleEffect(_shown ? 1 : 0.9)
		}
		.onAppear {
			withAnimation(.spring(response: 0.32, dampingFraction: 0.86)) {
				_shown = true
			}
		}
	}

	@ViewBuilder
	private var _card: some View {
		if #available(iOS 26.0, *) {
			_cardContent
				.glassEffect(.regular, in: RoundedRectangle(cornerRadius: 32, style: .continuous))
				.shadow(color: .black.opacity(0.16), radius: 24, y: 10)
		} else {
			_cardContent
				.background(.regularMaterial, in: RoundedRectangle(cornerRadius: 32, style: .continuous))
				.overlay(
					RoundedRectangle(cornerRadius: 32, style: .continuous)
						.strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.5)
				)
				.shadow(color: .black.opacity(0.18), radius: 24, y: 10)
		}
	}

	private var _cardContent: some View {
		VStack(spacing: 14) {
			VStack(spacing: 4) {
				Text(.localized("Sign & Install?"))
					.font(.headline)
					.multilineTextAlignment(.center)

				Text(fileName)
					.font(.subheadline)
					.foregroundStyle(.secondary)
					.multilineTextAlignment(.center)
					.lineLimit(2)
					.truncationMode(.middle)
			}

			_customizeRow

			HStack(spacing: 10) {
				Button {
					onCancel()
				} label: {
					Text(.localized("Cancel"))
						.lineLimit(1)
						.frame(maxWidth: .infinity)
				}
				.buttonStyle(.bordered)
				.buttonBorderShape(.roundedRectangle(radius: 22))

				Button {
					onSign(_customizeSigning)
				} label: {
					Text(.localized("Sign & Install"))
						.lineLimit(1)
						.minimumScaleFactor(0.8)
						.frame(maxWidth: .infinity)
				}
				.buttonStyle(.borderedProminent)
				.buttonBorderShape(.roundedRectangle(radius: 22))
			}
			.controlSize(.large)
		}
		.padding(.horizontal, 18)
		.padding(.top, 20)
		.padding(.bottom, 18)
	}

	private var _customizeRow: some View {
		Button {
			_customizeSigning.toggle()
		} label: {
			HStack(alignment: .center, spacing: 10) {
				Image(systemName: _customizeSigning ? "checkmark.square.fill" : "square")
					.font(.system(size: 20, weight: .medium))
					.foregroundStyle(_customizeSigning ? Color.accentColor : Color.secondary)

				VStack(alignment: .leading, spacing: 2) {
					Text(.localized("Customize signing"))
						.font(.subheadline.weight(.medium))
						.foregroundStyle(.primary)

					Text(.localized("Choose the certificate, tweaks, icon, name and more before signing."))
						.font(.caption)
						.foregroundStyle(.secondary)
						.multilineTextAlignment(.leading)
						.fixedSize(horizontal: false, vertical: true)
				}

				Spacer(minLength: 0)
			}
			.padding(.horizontal, 10)
			.padding(.vertical, 8)
			.background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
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

/// Presents the incoming-IPA question as a system-alert style dialog.
@MainActor
final class SharedImportPromptPresenter: NSObject {
	private static var _current: SharedImportPromptPresenter?
	private static var _queue: [(fileName: String, onFinish: @MainActor (Bool, Bool) -> Void)] = []

	private var _host: UIViewController?
	private var _onFinish: (@MainActor (Bool, Bool) -> Void)?
	private var _finished = false
	private var _attempts = 0
	private var _presentTries = 0

	/// Asks about an incoming IPA. `onFinish` runs after the alert is gone with
	/// `confirmed == true` when the user chose Sign & Install and `customize` for the checkbox.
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
	static func topPresenter() -> UIViewController? {
		let scenes = UIApplication.shared.connectedScenes
			.compactMap { $0 as? UIWindowScene }
			.filter { $0.activationState == .foregroundActive || $0.activationState == .foregroundInactive }

		let windows = scenes.flatMap(\.windows).filter { !$0.isHidden && $0.rootViewController != nil }
		guard let window = windows.first(where: \.isKeyWindow) ?? windows.first else {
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
			let presenter = Self.topPresenter(),
			let window = presenter.viewIfLoaded?.window,
			window.windowScene?.activationState == .foregroundActive,
			!presenter.isBeingPresented,
			!presenter.isBeingDismissed
		else {
			// Give the scene and window a moment to appear on a cold launch from the share sheet.
			_attempts += 1
			if _attempts == 1 || _attempts % 20 == 0 {
				SharedImportDiagnostics.shared.log("prompt wait attempt=\(_attempts) presenter=\(Self.topPresenter() != nil)")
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
				// Never leave a shared IPA doing nothing if the alert can't be shown.
				_finish(true, false)
			}
			return
		}

		let view = SharedImportAlertView(
			fileName: fileName,
			onCancel: { [weak self] in self?._finish(false, false) },
			onSign: { [weak self] customize in self?._finish(true, customize) }
		)
		let host = UIHostingController(rootView: view)
		host.view.backgroundColor = .clear
		host.modalPresentationStyle = .overFullScreen
		host.modalTransitionStyle = .crossDissolve
		_host = host
		presenter.present(host, animated: true)
		SharedImportDiagnostics.shared.log("prompt presented attempt=\(_attempts)")

		// UIKit drops a presentation during a transition; try again if it never took.
		DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { [weak self] in
			guard let self, !self._finished, self._host === host, host.presentingViewController == nil else { return }
			guard self._presentTries < 6 else {
				self._finish(true, false)
				return
			}
			self._presentTries += 1
			self._host = nil
			self._attempts = 0
			self._present(fileName: fileName, onFinish: onFinish)
		}
	}

	private func _finish(_ confirmed: Bool, _ customize: Bool) {
		guard !_finished else { return }
		_finished = true

		guard let host = _host, host.presentingViewController != nil else {
			_deliver(confirmed, customize)
			return
		}
		host.dismiss(animated: true) { [weak self] in
			self?._deliver(confirmed, customize)
		}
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
		DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) {
			guard _current === coordinator else { return }
			coordinator._present(fileName: next.fileName, onFinish: next.onFinish)
		}
	}
}
