//
//  URLRouter.swift
//  RyukSign
//

import UIKit
import NimbleExtensions

private enum SharedFileStageError: Error {
	case copy(Error)
	case coordinator(NSError)
	case missing

	var reason: String {
		switch self {
		case .copy(let error): return error.localizedDescription
		case .coordinator(let error): return error.localizedDescription
		case .missing: return .localized("The shared file could not be copied into the app.")
		}
	}
}

/// True when the file lives in `Documents/Inbox`, where the system copies "Open in" files.
private func isInDocumentsInbox(_ url: URL) -> Bool {
	guard url.isFileURL, let documents = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first else {
		return false
	}
	let inbox = documents.appendingPathComponent("Inbox", isDirectory: true).standardizedFileURL.path
	let path = url.standardizedFileURL.path
	return path == inbox || path.hasPrefix(inbox + "/")
}

/// Routes URLs and shared files opened in RyukSign, no matter which UIKit entry point delivers them.
@MainActor
enum URLRouter {
	private static var _lastHandled: (key: String, date: Date)?

	static func handle(_ url: URL, source: String = "url") {
		// Files in Documents/Inbox are owned by the Inbox consumer so cold-launch URL
		// delivery and inbox sweeps never race over the same copy.
		if isPackageFile(url), isInDocumentsInbox(url) {
			let key = _dedupKey(for: url)
			if let last = _lastHandled, last.key == key, Date().timeIntervalSince(last.date) < 5 {
				SharedImportDiagnostics.shared.log("dupInbox[\(source)] \(url.lastPathComponent)")
				return
			}
			if let last = _lastHandled, last.key == key {
				_lastHandled = nil
			}
			SharedImportDiagnostics.shared.log("recvInbox[\(source)] \(url.lastPathComponent)")
			sweepInboxSoon(source: "urlInbox")
			return
		}

		let now = Date()
		let key = _dedupKey(for: url)
		if let last = _lastHandled, last.key == key, now.timeIntervalSince(last.date) < 5 {
			SharedImportDiagnostics.shared.log("dup[\(source)] \(SharedImportDiagnostics.describe(url))")
			return
		}
		_lastHandled = (key, now)
		SharedImportDiagnostics.shared.log("recv[\(source)] \(SharedImportDiagnostics.describe(url))")
		_route(url, source: source)
	}

	private static func isPackageFile(_ url: URL) -> Bool {
		let ext = url.pathExtension.lowercased()
		return ext == "ipa" || ext == "tipa"
	}

	private static func _dedupKey(for url: URL) -> String {
		if url.isFileURL {
			return "file:" + url.lastPathComponent.lowercased()
		}
		return url.absoluteString
	}

	private static func _route(_ url: URL, source: String) {
		if url.scheme == "feather" {
			/// feather://import-certificate?p12=<base64>&mobileprovision=<base64>&password=<base64>
			if url.host == "import-certificate" {
				guard
					let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
					let queryItems = components.queryItems
				else {
					return
				}
				
				func queryValue(_ name: String) -> String? {
					queryItems.first(where: { $0.name == name })?.value?.removingPercentEncoding
				}
				
				guard
					let p12Base64 = queryValue("p12"),
					let provisionBase64 = queryValue("mobileprovision"),
					let passwordBase64 = queryValue("password"),
					let passwordData = Data(base64Encoded: passwordBase64),
					let password = String(data: passwordData, encoding: .utf8)
				else {
					return
				}
				
				let generator = UINotificationFeedbackGenerator()
				generator.prepare()
				
				guard
					let p12URL = FileManager.default.decodeAndWrite(base64: p12Base64, pathComponent: ".p12"),
					let provisionURL = FileManager.default.decodeAndWrite(base64: provisionBase64, pathComponent: ".mobileprovision"),
					FR.checkPasswordForCertificate(for: p12URL, with: password, using: provisionURL)
				else {
					generator.notificationOccurred(.error)
					UIAlertController.showAlertWithOk(
						title: .localized("Import Failed"),
						message: .localized("Failed to import certificate. Please check that the certificate and password are valid.")
					)
					return
				}
				
				FR.handleCertificateFiles(
					p12URL: p12URL,
					provisionURL: provisionURL,
					p12Password: password
				) { error in
					if let error = error {
						UIAlertController.showAlertWithOk(title: .localized("Error"), message: error.localizedDescription)
					} else {
						generator.notificationOccurred(.success)
					}
				}
				
				return
			}
			/// feather://export-certificate?callback_template=<template>
			/// ?callback_template=: This is how we callback to the application requesting the certificate, this will be a url scheme
			/// 	example: livecontainer%3A%2F%2Fcertificate%3Fcert%3D%24%28BASE64_CERT%29%26password%3D%24%28PASSWORD%29
			/// 	decoded: livecontainer://certificate?cert=$(BASE64_CERT)&password=$(PASSWORD)
			/// $(BASE64_CERT) and $(PASSWORD) must be presenting in the callback template so we can replace them with the proper content
			if url.host == "export-certificate" {
				guard
					let components = URLComponents(url: url, resolvingAgainstBaseURL: false)
				else {
					return
				}
				
				let queryItems = components.queryItems?.reduce(into: [String: String]()) { $0[$1.name.lowercased()] = $1.value } ?? [:]
				guard let callbackTemplate = queryItems["callback_template"]?.removingPercentEncoding else { return }
				
				FR.exportCertificateAndOpenUrl(using: callbackTemplate)
			}
			/// feather://source/<url>
			if let fullPath = url.validatedScheme(after: "/source/") {
				FR.handleSource(fullPath) { _ in }
			}
			/// feather://install/<url.ipa>
			if
				let fullPath = url.validatedScheme(after: "/install/"),
				let downloadURL = URL(string: fullPath)
			{
				UIAlertController.showAlertWithCancel(
					title: .localized("Install"),
					message: .localized("Do you want to download and install this file?") + "\n\n\(downloadURL)",
					actions: [
						UIAlertAction(title: .localized("Install"), style: .default) { _ in
							_ = DownloadManager.shared.startDownload(from: downloadURL)
						}
					]
				)
			}
		} else if let route = url.scheme == "ryuksign" ? url.host.flatMap(AppRoute.init(rawValue:)) : nil {
			route.open()
		} else if url.scheme == "ryuksign" {
			/// ryuksign://premium?key=RYK-XXXX-XXXX-XXXX
			guard
				url.host == "premium",
				let value = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first(where: { $0.name == "key" })?.value,
				let key = RyukSignAPI.normalizedKey(value)
			else {
				return
			}

			TabSelectionObserver.shared.open(.sources)
			DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
				PremiumPrompt.redeem(prefill: key)
			}
		} else {
			let ext = url.pathExtension.lowercased()
			if ext == "ipa" || ext == "tipa" {
				// Copy off the main thread, then ask what to do with the file.
				SharedImportDiagnostics.shared.log("staging ipa")
				_stageAndPromptIPA(url)
				return
			}

			// Tweak files shared into the app (Open in / share sheet / AirDrop) → Tweak Manager.
			let tweakExtensions: Set<String> = ["dylib", "deb", "framework", "bundle", "zip"]
			if tweakExtensions.contains(ext) {
				_importSharedTweak(url)
				return
			}

			SharedImportDiagnostics.shared.log("ignored[\(source)] ext=\(ext) scheme=\(url.scheme ?? "")")
		}
	}

	/// Handles files the system copied into `Documents/Inbox` without delivering a URL callback.
	static func sweepInboxIfNeeded(source: String) {
		let fm = FileManager.default
		guard let documents = fm.urls(for: .documentDirectory, in: .userDomainMask).first else { return }
		let inbox = documents.appendingPathComponent("Inbox", isDirectory: true)
		guard let items = try? fm.contentsOfDirectory(
			at: inbox,
			includingPropertiesForKeys: [.isDirectoryKey],
			options: [.skipsHiddenFiles]
		) else {
			return
		}

		for item in items {
			let ext = item.pathExtension.lowercased()
			guard ext == "ipa" || ext == "tipa" else { continue }
			guard (try? item.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) != true else { continue }

			let now = Date()
			let key = _dedupKey(for: item)
			if let last = _lastHandled, last.key == key, now.timeIntervalSince(last.date) < 5 {
				// Same file was already delivered through a URL callback; drop the duplicate copy.
				try? fm.removeItem(at: item)
				continue
			}
			_lastHandled = (key, now)

			SharedImportDiagnostics.shared.log("inbox[\(source)] \(item.lastPathComponent)")
			let tempDir = fm.uniqueTemporaryDirectory("FeatherShared")
			let destination = tempDir.appendingPathComponent(item.lastPathComponent)
			do {
				try fm.createDirectory(at: tempDir, withIntermediateDirectories: true)
				try fm.moveItem(at: item, to: destination)
				SharedIPAImport.handle(destination)
			} catch {
				try? fm.removeItem(at: tempDir)
				SharedImportDiagnostics.shared.log("inbox fail: \(error.localizedDescription)")
			}
		}
	}

	/// The system can finish copying an "Open in" file just after launch or activation, so sweep a few times.
	static func sweepInboxSoon(source: String) {
		sweepInboxIfNeeded(source: source)
		for delay in [0.6, 2.0] {
			DispatchQueue.main.asyncAfter(deadline: .now() + delay) {
				sweepInboxIfNeeded(source: "\(source)+\(delay)")
			}
		}
	}

	private static func _stageAndPromptIPA(_ url: URL) {
		DispatchQueue.global(qos: .userInitiated).async {
			let result = _copySharedFile(from: url)
			DispatchQueue.main.async {
				switch result {
				case .success(let staged):
					SharedImportDiagnostics.shared.log("staged ok")
					SharedIPAImport.handle(staged)
				case .failure(let error):
					SharedImportDiagnostics.shared.log("stage fail: \(error.reason)")
					_showStageError(error, fileName: url.lastPathComponent)
				}
			}
		}
	}

	private nonisolated static func _copySharedFile(from url: URL) -> Result<URL, SharedFileStageError> {
		let fm = FileManager.default
		// Handle file import using NSFileCoordinator for proper access control
		let tempDir = fm.uniqueTemporaryDirectory("FeatherShared")
		let destinationURL = tempDir.appendingPathComponent(url.lastPathComponent)

		let didStartAccessing = url.startAccessingSecurityScopedResource()
		defer {
			if didStartAccessing { url.stopAccessingSecurityScopedResource() }
		}

		let coordinator = NSFileCoordinator()
		var coordinatorError: NSError?
		var copyError: Error?
		coordinator.coordinate(readingItemAt: url, options: .withoutChanges, error: &coordinatorError) { sourceURL in
			do {
				try fm.createDirectory(at: tempDir, withIntermediateDirectories: true)
				try fm.copyItem(at: sourceURL, to: destinationURL)
			} catch {
				copyError = error
			}
		}

		if let error = copyError {
			try? fm.removeItem(at: tempDir)
			return .failure(.copy(error))
		}
		if let error = coordinatorError {
			try? fm.removeItem(at: tempDir)
			return .failure(.coordinator(error))
		}
		guard fm.fileExists(atPath: destinationURL.path) else {
			try? fm.removeItem(at: tempDir)
			return .failure(.missing)
		}
		// Don't leave an Inbox copy behind for the next sweep to handle a second time.
		if isInDocumentsInbox(url) {
			try? fm.removeItem(at: url)
		}
		return .success(destinationURL)
	}

	private static func _showStageError(_ error: SharedFileStageError, fileName: String) {
		switch error {
		case .copy(let underlying):
			UIAlertController.showErrorWithCopy(
				title: .localized("Import Failed"),
				message: .localized("Could not copy the shared file into the app.\n\nFile: %@\nReason: %@", arguments: fileName, underlying.localizedDescription)
			)
		case .coordinator(let underlying):
			UIAlertController.showErrorWithCopy(
				title: .localized("Import Failed"),
				message: .localized("Could not read the shared file. The other app may have denied access.\n\nFile: %@\nReason: %@", arguments: fileName, underlying.localizedDescription)
			)
		case .missing:
			UIAlertController.showErrorWithCopy(
				title: .localized("Import Failed"),
				message: .localized("The shared file could not be copied into the app. It may be inaccessible, or storage may be full.\n\nFile: %@", arguments: fileName)
			)
		}
	}

	// Manual download to show progress in the header; completion reports the real outcome.
	private static func _importSharedApp(_ url: URL) {
		_ = DownloadManager.shared.startArchive(from: url, id: "FeatherManualDownload_\(UUID().uuidString)") { result in
			switch result {
			case .failure(let error):
				UIAlertController.showErrorWithCopy(
					title: .localized("Import Failed"),
					message: error.localizedDescription
				)
			case .success:
				Toast.success(.localized("Imported successfully"), systemImage: "square.and.arrow.down.fill")
			}
		}
	}

	/// Imports a tweak file shared into the app. Archives are unpacked and scanned for
	/// injectables; everything else is added directly. Cleans up its temp copy afterwards.
	private static func _importSharedTweak(_ url: URL) {
		let ext = url.pathExtension.lowercased()
		let tempDir = FileManager.default.temporaryDirectory
			.appendingPathComponent("FeatherSharedTweak_\(UUID().uuidString)", isDirectory: true)
		let destinationURL = tempDir.appendingPathComponent(url.lastPathComponent)

		let didStartAccessing = url.startAccessingSecurityScopedResource()
		let coordinator = NSFileCoordinator()
		var coordinatorError: NSError?
		coordinator.coordinate(readingItemAt: url, options: .withoutChanges, error: &coordinatorError) { sourceURL in
			do {
				try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
				try FileManager.default.copyItem(at: sourceURL, to: destinationURL)
			} catch {
				DispatchQueue.main.async { Toast.error(.localized("Import Failed"), duration: .long) }
			}
		}
		if didStartAccessing { url.stopAccessingSecurityScopedResource() }

		guard coordinatorError == nil, FileManager.default.fileExists(atPath: destinationURL.path) else {
			Toast.error(.localized("Import Failed"), duration: .long)
			return
		}

		if ext == "zip", ZipListing.wrapsApps(destinationURL) {
			_importSharedApp(destinationURL)
		} else if ext == "zip" {
			Task {
				do {
					let result = try await TweakExtractor.extract(fromZip: destinationURL)
					await MainActor.run {
						// Ignore artifacts inside a packaged app (a zipped .app/Payload).
						let injectables = result.candidates.filter { !$0.url.path.contains(".app/") }
						var added = 0
						for candidate in injectables {
							if TweakManager.shared.addTweak(
								name: candidate.url.deletingPathExtension().lastPathComponent,
								from: candidate.url
							) != nil { added += 1 }
						}
						try? FileManager.default.removeItem(at: result.workDir)
						try? FileManager.default.removeItem(at: tempDir)
						if added > 0 {
							Toast.success(String.localized("Added %lld tweaks", arguments: added), systemImage: "wrench.and.screwdriver.fill")
						} else {
							Toast.error(.localized("No tweaks found in the archive"), duration: .long)
						}
					}
				} catch {
					await MainActor.run {
						try? FileManager.default.removeItem(at: tempDir)
						Toast.error(error.localizedDescription, duration: .long)
					}
				}
			}
		} else {
			if TweakManager.shared.addTweak(
				name: destinationURL.deletingPathExtension().lastPathComponent,
				from: destinationURL
			) != nil {
				Toast.success(.localized("Added to Tweak Manager"), systemImage: "wrench.and.screwdriver.fill")
			} else {
				Toast.error(.localized("Couldn't import tweak"), duration: .sticky)
			}
			try? FileManager.default.removeItem(at: tempDir)
		}
	}
}
