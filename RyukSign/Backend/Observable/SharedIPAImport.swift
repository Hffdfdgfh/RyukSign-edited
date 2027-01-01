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
		SharedImportDiagnostics.shared.log("prompting \(url.lastPathComponent)")
		SharedImportPromptPresenter.present(fileName: url.lastPathComponent) { confirmed, customize in
			SharedImportDiagnostics.shared.log("choice confirmed=\(confirmed) customize=\(customize)")
			guard confirmed else {
				_removeStagedFile(at: url)
				return
			}

			if customize || AutoSignManager.canSign {
				_importApp(at: url, customize: customize)
			} else {
				_promptForCertificate(url)
			}
		}
	}

	private static func _importApp(at url: URL, customize: Bool) {
		_ = DownloadManager.shared.startArchive(
			from: url,
			id: "FeatherManualDownload_\(UUID().uuidString)",
			action: customize ? .keep : .install
		) { result in
			_removeStagedFile(at: url)

			switch result {
			case .failure(let error):
				if let presenter = SharedImportPromptPresenter.topPresenter() {
					UIAlertController.showErrorWithCopy(
						presenter,
						title: .localized("Import Failed"),
						message: error.localizedDescription
					)
				}
			case .success(let app):
				if customize {
					SourceAppActions.sign(app)
				}
			}
		}
	}

	private static func _promptForCertificate(_ url: URL, attempts: Int = 0) {
		guard let presenter = SharedImportPromptPresenter.topPresenter() else {
			guard attempts < 150 else {
				_removeStagedFile(at: url)
				return
			}
			DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) {
				_promptForCertificate(url, attempts: attempts + 1)
			}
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
