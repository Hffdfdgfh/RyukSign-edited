//
//  SharedImportDiagnostics.swift
//  RyukSign
//
//  Temporary on-screen trace for incoming shared/opened files.
//

import Foundation
import SwiftUI
import Combine

final class SharedImportDiagnostics: ObservableObject {
	static let shared = SharedImportDiagnostics()
	static let buildTag = "DIAG-20270101-03"

	@Published private(set) var lines: [String] = []

	private init() {
		log("build \(Self.buildTag) started")
	}

	func log(_ message: String) {
		let elapsed = String(format: "+%.1fs", ProcessInfo.processInfo.systemUptime)
		lines.append("\(elapsed) \(message)")
		if lines.count > 8 {
			lines.removeFirst(lines.count - 8)
		}
	}

	/// Short description that is safe to show on screen (no long paths or secrets).
	static func describe(_ url: URL) -> String {
		if url.isFileURL {
			return "file:\(url.lastPathComponent)(\(url.pathExtension))"
		}
		return "\(url.scheme ?? "?")://\(url.host ?? "")"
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
					.lineLimit(1)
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
