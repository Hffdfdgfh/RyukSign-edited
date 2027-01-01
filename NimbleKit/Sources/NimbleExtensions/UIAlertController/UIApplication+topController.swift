//
//  UIApplication+topController.swift
//  Loader
//
//  Created by samara on 18.03.2025.
//

import UIKit

extension UIApplication {
	/// This belongs to https://stackoverflow.com/a/30858591
	public class func topViewController(controller: UIViewController? = nil) -> UIViewController? {
		let controller = controller ?? _rootViewController()
		if let navigationController = controller as? UINavigationController {
			return topViewController(controller: navigationController.visibleViewController)
		}
		if let tabController = controller as? UITabBarController {
			if let selected = tabController.selectedViewController {
				return topViewController(controller: selected)
			}
		}
		if let presented = controller?.presentedViewController {
			return topViewController(controller: presented)
		}
		return controller
	}

	/// `keyWindow` is nil during a cold launch from a share sheet or file open
	private class func _rootViewController() -> UIViewController? {
		let windows = UIApplication.shared.connectedScenes
			.compactMap { $0 as? UIWindowScene }
			.flatMap(\.windows)
		let window = windows.first(where: \.isKeyWindow) ?? windows.first(where: { !$0.isHidden })
		return window?.rootViewController ?? UIApplication.shared.keyWindow?.rootViewController
	}
}
