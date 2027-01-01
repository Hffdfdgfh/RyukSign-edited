//
//  URLRouter.swift
//  RyukSign
//

import UIKit
import NimbleExtensions

private enum SharedFileStageError: Error {
	case copy(Error)
	case missing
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
	private static let _dedupWindow: TimeInterval = 5
	private static var _recentKeys: [String: Date] = [:]
	/// File names accepted as open-in-place IPAs, used to discard duplicate Inbox copies.
	private static var _recentFileNames: [String: Date] = [:]
	private static var _pendingIPA: (key: String, url: URL)?
	private static var _stagingKey: String?
	private static var _waitTicks = 0
	private static var _waitScheduled = false

	static func handle(_ url: URL, source: String = "url") {
		// Files in Documents/Inbox are owned by the Inbox consumer so cold-launch URL
		// delivery and inbox sweeps never race over the same copy.
		if isPackageFile(url), isInDocumentsInbox(url) {
			sweepInboxIfNeeded(source: "urlInbox")
			return
		}

		let now = Date()
		_pruneRecent(now)
		let key = _dedupKey(for: url)
		if let last = _recentKeys[key], now.timeIntervalSince(last) < _dedupWindow {
			// A duplicate callback for a queued IPA may carry a fresher security-scoped URL.
			if isPackageFile(url), url.isFileURL {
				_refreshQueuedIPA(url, key: key)
			}
			return
		}
		_recentKeys[key] = now
		_route(url, source: source, key: key)
	}

	private static func isPackageFile(_ url: URL) -> Bool {
		let ext = url.pathExtension.lowercased()
		return ext == "ipa" || ext == "tipa"
	}

	private static func _dedupKey(for url: URL) -> String {
		if url.isFileURL {
			return "file:" + url.standardizedFileURL.path
		}
		return url.absoluteString
	}

	private static func _pruneRecent(_ now: Date) {
		_recentKeys = _recentKeys.filter { now.timeIntervalSince($0.value) < _dedupWindow }
		_recentFileNames = _recentFileNames.filter { now.timeIntervalSince($0.value) < _dedupWindow }
	}

	private static func _route(_ url: URL, source: String, key: String) {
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
				// Wait for a visible window, copy off the main thread, then ask what to do.
				_enqueueOpenInPlaceIPA(url, key: key)
				return
			}

			// Tweak files shared into the app (Open in / share sheet / AirDrop) → Tweak Manager.
			let tweakExtensions: Set<String> = ["dylib", "deb", "framework", "bundle", "zip"]
			if tweakExtensions.contains(ext) {
				_importSharedTweak(url)
				return
			}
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

		let now = Date()
		for item in items {
			let ext = item.pathExtension.lowercased()
			guard ext == "ipa" || ext == "tipa" else { continue }
			guard (try? item.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) != true else { continue }

			let nameKey = item.lastPathComponent.lowercased()
			if let accepted = _recentFileNames[nameKey], now.timeIntervalSince(accepted) < _dedupWindow {
				// Same file is already being staged from its open-in-place URL; drop the duplicate copy.
				try? fm.removeItem(at: item)
				continue
			}

			let tempDir = fm.uniqueTemporaryDirectory("FeatherShared")
			let destination = tempDir.appendingPathComponent(item.lastPathComponent)
			do {
				try fm.createDirectory(at: tempDir, withIntermediateDirectories: true)
				try fm.moveItem(at: item, to: destination)
				SharedIPAImport.handle(destination)
			} catch {
				try? fm.removeItem(at: tempDir)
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

	private static func _enqueueOpenInPlaceIPA(_ url: URL, key: String) {
		_recentFileNames[url.lastPathComponent.lowercased()] = Date()
		if _stagingKey == key {
			return
		}
		if let pending = _pendingIPA, pending.key == key {
			_pendingIPA = (key: key, url: url)
			return
		}
		_pendingIPA = (key: key, url: url)
		_waitTicks = 0
		_schedulePendingIPACheck()
	}

	/// A duplicate callback during launch can carry a fresh security-scoped URL.
	private static func _refreshQueuedIPA(_ url: URL, key: String) {
		if _stagingKey == key { return }
		if let pending = _pendingIPA, pending.key == key {
			_pendingIPA = (key: key, url: url)
		}
	}

	private static func _schedulePendingIPACheck() {
		guard !_waitScheduled else { return }
		_waitScheduled = true
		_checkPendingIPA()
	}

	private static func _hasVisibleWindow() -> Bool {
		UIApplication.shared.connectedScenes
			.compactMap { $0 as? UIWindowScene }
			.filter { $0.activationState == .foregroundActive || $0.activationState == .foregroundInactive }
			.flatMap(\.windows)
			.contains { !$0.isHidden && $0.rootViewController != nil }
	}

	private static func _checkPendingIPA() {
		_waitScheduled = false
		guard let pending = _pendingIPA, _stagingKey == nil else { return }

		// On a cold launch from Files the scene and window appear a moment after the URL arrives.
		if !_hasVisibleWindow(), _waitTicks < 300 {
			_waitTicks += 1
			_waitScheduled = true
			DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) {
				_checkPendingIPA()
			}
			return
		}

		let sourceURL = pending.url
		let key = pending.key
		_pendingIPA = nil
		_waitTicks = 0
		_stagingKey = key
		DispatchQueue.global(qos: .userInitiated).async {
			let result = _copySharedFile(from: sourceURL)
			DispatchQueue.main.async {
				_stagingKey = nil
				switch result {
				case .success(let staged):
					SharedIPAImport.handle(staged)
				case .failure(let error):
					_recentKeys.removeValue(forKey: key)
					_presentStageError(error, fileName: sourceURL.lastPathComponent)
				}
				if _pendingIPA != nil {
					_waitTicks = 0
					_schedulePendingIPACheck()
				}
			}
		}
	}

	private nonisolated static func _copySharedFile(from url: URL) -> Result<URL, SharedFileStageError> {
		let fm = FileManager.default
		let tempDir = fm.uniqueTemporaryDirectory("FeatherShared")
		let destinationURL = tempDir.appendingPathComponent(url.lastPathComponent)

		let didStartAccessing = url.startAccessingSecurityScopedResource()
		defer {
			if didStartAccessing { url.stopAccessingSecurityScopedResource() }
		}

		do {
			try fm.createDirectory(at: tempDir, withIntermediateDirectories: true)
		} catch {
			try? fm.removeItem(at: tempDir)
			return .failure(.copy(error))
		}

		// Open-in-place URLs handed over by Files are security-scoped and readable directly.
		var copyFailure: Error?
		do {
			try fm.copyItem(at: url, to: destinationURL)
		} catch {
			copyFailure = error
			try? fm.removeItem(at: destinationURL)
		}

		// Some providers reject whole-item copying; stream the bytes before trying coordination.
		if copyFailure != nil {
			if let streamFailure = _streamCopy(from: url, to: destinationURL, fileManager: fm) {
				try? fm.removeItem(at: destinationURL)
				let outcome = _coordinatedCopy(from: url, to: destinationURL, fileManager: fm)
				if !outcome.ok {
					try? fm.removeItem(at: tempDir)
					return .failure(.copy(outcome.error ?? streamFailure))
				}
			}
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

	private nonisolated static func _streamCopy(from source: URL, to destination: URL, fileManager fm: FileManager) -> Error? {
		do {
			try fm.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
			_ = fm.createFile(atPath: destination.path, contents: nil)
			let input = try FileHandle(forReadingFrom: source)
			defer { try? input.close() }
			let output = try FileHandle(forWritingTo: destination)
			defer { try? output.close() }
			while true {
				guard let chunk = try input.read(upToCount: 1024 * 1024), !chunk.isEmpty else { break }
				try output.write(contentsOf: chunk)
			}
			return nil
		} catch {
			try? fm.removeItem(at: destination)
			return error
		}
	}

	/// Last resort for provider-hosted files. Bounded so a stuck coordinator cannot block staging.
	private nonisolated static func _coordinatedCopy(
		from source: URL,
		to destination: URL,
		fileManager fm: FileManager
	) -> (ok: Bool, error: Error?) {
		let semaphore = DispatchSemaphore(value: 0)
		let lock = NSLock()
		var coordinatorError: NSError?
		var copyError: Error?

		DispatchQueue.global(qos: .utility).async {
			let coordinator = NSFileCoordinator()
			var error: NSError?
			coordinator.coordinate(readingItemAt: source, options: .withoutChanges, error: &error) { coordinatedURL in
				do {
					if fm.fileExists(atPath: destination.path) {
						try fm.removeItem(at: destination)
					}
					try fm.copyItem(at: coordinatedURL, to: destination)
				} catch {
					lock.lock()
					copyError = error
					lock.unlock()
				}
			}
			lock.lock()
			coordinatorError = error
			lock.unlock()
			semaphore.signal()
		}

		if semaphore.wait(timeout: .now() + 10) == .timedOut {
			let error = NSError(
				domain: NSCocoaErrorDomain,
				code: NSFileReadUnknownError,
				userInfo: [NSLocalizedDescriptionKey: String.localized("The shared file could not be copied into the app.")]
			)
			return (false, error)
		}

		lock.lock()
		let copyFailure = copyError
		let coordinationFailure = coordinatorError
		lock.unlock()

		if let copyFailure { return (false, copyFailure) }
		if let coordinationFailure { return (false, coordinationFailure) }
		guard fm.fileExists(atPath: destination.path) else { return (false, nil) }
		return (true, nil)
	}

	private static func _presentStageError(_ error: SharedFileStageError, fileName: String, attempts: Int = 0) {
		guard let presenter = SharedImportPromptPresenter.topPresenter() else {
			guard attempts < 150 else { return }
			DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) {
				_presentStageError(error, fileName: fileName, attempts: attempts + 1)
			}
			return
		}

		switch error {
		case .copy(let underlying):
			UIAlertController.showErrorWithCopy(
				presenter,
				title: .localized("Import Failed"),
				message: .localized("Could not copy the shared file into the app.\n\nFile: %@\nReason: %@", arguments: fileName, underlying.localizedDescription)
			)
		case .missing:
			UIAlertController.showErrorWithCopy(
				presenter,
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
