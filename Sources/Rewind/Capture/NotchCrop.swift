import AppKit
import CoreGraphics

enum NotchCrop {
	static func sourceRect(contentSize: CGSize, topInset: CGFloat) -> CGRect? {
		guard topInset.isFinite, topInset > 0, topInset < contentSize.height else { return nil }
		return CGRect(
			x: 0, y: topInset, width: contentSize.width, height: contentSize.height - topInset
		)
	}

	@MainActor
	static func topInset(displayID: CGDirectDisplayID) -> CGFloat {
		let screen = NSScreen.screens.first {
			($0.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID)
				== displayID
		}
		return screen?.safeAreaInsets.top ?? 0
	}

	@MainActor
	static func topInset(displaySize: CGSize) -> CGFloat {
		let insets = Set(
			NSScreen.screens.filter { $0.frame.size == displaySize }.map { $0.safeAreaInsets.top }
		)
		guard insets.count == 1, let inset = insets.first else { return 0 }
		return inset
	}
}
