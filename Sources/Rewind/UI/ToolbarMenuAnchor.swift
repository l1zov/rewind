import AppKit
import SwiftUI

struct ToolbarMenuItem {
	let title: String
	let action: () -> Void
}

// a toolbar Menu draws its glyph lower than plain toolbar buttons, so dropdowns are buttons that pop an NSMenu
@MainActor
final class ToolbarMenuAnchor {
	fileprivate weak var view: NSView?

	func popUp(_ items: [ToolbarMenuItem]) {
		let menu = NSMenu()
		menu.autoenablesItems = false
		for item in items {
			let target = ToolbarMenuTarget(action: item.action)
			let menuItem = NSMenuItem(
				title: item.title, action: #selector(ToolbarMenuTarget.invoke), keyEquivalent: ""
			)
			menuItem.target = target
			menuItem.representedObject = target
			menu.addItem(menuItem)
		}

		if let view {
			let y = view.isFlipped ? view.bounds.maxY : view.bounds.minY
			menu.popUp(positioning: nil, at: NSPoint(x: 0, y: y), in: view)
		} else {
			menu.popUp(positioning: nil, at: NSEvent.mouseLocation, in: nil)
		}
	}
}

@MainActor
private final class ToolbarMenuTarget: NSObject {
	let action: () -> Void

	init(action: @escaping () -> Void) {
		self.action = action
	}

	@objc func invoke() {
		action()
	}
}

struct ToolbarMenuAnchorView: NSViewRepresentable {
	let anchor: ToolbarMenuAnchor

	func makeNSView(context: Context) -> NSView {
		let view = NSView()
		anchor.view = view
		return view
	}

	func updateNSView(_ view: NSView, context: Context) {
		anchor.view = view
	}
}
