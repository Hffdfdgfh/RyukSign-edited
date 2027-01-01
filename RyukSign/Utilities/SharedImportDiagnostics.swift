//
//  SharedImportDiagnostics.swift
//  RyukSign
//
//  Temporary trace for incoming shared/opened files. Remove once delivery is verified.
//

import Foundation
import SwiftUI
import Combine

final class SharedImportDiagnostics: ObservableObject {
	static let shared = SharedImportDiagnostics()
	static let buildTag = "FIX-20270101-01"

	@Published private(set) var lines: [String] = []

	private init() {
		log("build \(Self.buildTag) started")
	}

	func log(_ message: String) {
		let elapsed = String(format: "+%.2fs", ProcessInfo.processInfo.systemUptime)
		let line = "\(elapsed) \(message)"
		lines.append(line)
		if lines.count > 8 {
			lines.removeFirst(lines.count - 8)
		}
		_appendToFile(line)
	}

	/// Short description that is safe to show on screen.
	static func describe(_ url: URL) -> String {
		guard url.isFileURL else {
			return "\(url.scheme ?? "?")://\(url.host ?? "")"
		}
		let path = url.standardizedFileURL.path
		let home = NSHomeDirectory()
		let location: String
		if path.hasPrefix(home) {
			location = "home" + String(path.dropFirst(home.count))
		} else {
			location = "ext:" + String(path.suffix(40))
		}
		return "\(url.lastPathComponent) [\(location)]"
	}

	private func _appendToFile(_ line: String) {
		guard let documents = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first else { return }
		let fileURL = documents.appendingPathComponent("import-debug.log")
		let data = (line + "\n").data(using: .utf8) ?? Data()
		if FileManager.default.fileExists(atPath: fileURL.path),
		   let handle = try? FileHandle(forWritingTo: fileURL) {
			defer { try? handle.close() }
			_ = try? handle.seekToEnd()
			try? handle.write(contentsOf: data)
		} else {
			try? data.write(to: fileURL)
		}
	}
}

struct SharedImportDiagnosticBanner: View {
	@ObservedObject private var _diagnostics = SharedImportDiagnostics.shared

	var body: some View {
		VStack(alignment: .leading, spacing: 1) {
			Text("BUILD \(SharedImportDiagnostics.buildTag)")
				.font(.system(size: 10, weight: .bold, design: .monospaced))
			ForEach(_diagnostics.lines.indices.suffix(4), id: \.self) { index in
				Text(_diagnostics.lines[index])
					.font(.system(size: 9, design: .monospaced))
					.lineLimit(2)
					.truncationMode(.middle)
			}
		}
		.foregroundStyle(.white)
		.padding(.horizontal, 8)
		.padding(.vertical, 5)
		.frame(maxWidth: .infinity, alignment: .leading)
		.background(Color.black.opacity(0.78))
		.allowsHitTesting(false)
	}
}
