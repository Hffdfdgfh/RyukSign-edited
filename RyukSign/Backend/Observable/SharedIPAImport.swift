//
//  SharedIPAImport.swift
//  RyukSign
//

import UIKit
import NimbleExtensions

/// Handles IPAs opened in RyukSign from the Files app or shared into it.
@MainActor
enum SharedIPAImport {
	/// Asks whether to sign & install the incoming app, optionally opening the signing screen first.
	static func handle(_ url: URL) {
		SharedImportDiagnostics.shared.log("handle \(url.lastPathComponent)")
		SharedImportPromptPresenter.present(fileName: url.lastPathComponent) { confirmed, customize in
			SharedImportDiagnostics.shared.log("choice ok=\(confirmed) custom=\(customize)")
			guard confirmed else {
				_removeStagedFile(at: url)
				return
			}

			if customize || AutoSignManager.canSign {
				_importApp(at: url, customize: customize)
			} else {
				SharedImportDiagnostics.shared.log("no certificate")
				_promptForCertificate(url)
			}
		}
	}

	private static func _importApp(at url: URL, customize: Bool) {
		SharedImportDiagnostics.shared.log("import start custom=\(customize)")
		_ = DownloadManager.shared.startArchive(
			from: url,
			id: "FeatherManualDownload_\(UUID().uuidString)",
			action: customize ? .keep : .install
		) { result in
			_removeStagedFile(at: url)

			switch result {
			case .failure(let error):
				SharedImportDiagnostics.shared.log("import failed: \(error.localizedDescription)")
				UIAlertController.showErrorWithCopy(
					title: .localized("Import Failed"),
					message: error.localizedDescription
				)
			case .success(let app):
				SharedImportDiagnostics.shared.log("import ok custom=\(customize)")
				if customize {
					SourceAppActions.sign(app)
				}
			}
		}
	}

	private static func _promptForCertificate(_ url: URL) {
		guard let presenter = UIApplication.topViewController() else {
			SharedImportDiagnostics.shared.log("no cert alert: no presenter")
			_removeStagedFile(at: url)
			return
		}
		UIAlertController.showAlert(
			presenter,
			title: .localized("No Certificate"),
			message: .localized("Import a certificate to start signing."),
			style: .alert,
			actions: [
				UIAlertAction(title: .localized("Add Certificate"), style: .default) { _ in
					_importApp(at: url, customize: true)
				},
				UIAlertAction(title: .localized("Cancel"), style: .cancel) { _ in
					_removeStagedFile(at: url)
				}
			]
		)
	}

	private static func _removeStagedFile(at url: URL) {
		try? FileManager.default.removeItem(at: url.deletingLastPathComponent())
	}
}
