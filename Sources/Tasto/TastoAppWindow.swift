import AppKit
import SwiftUI

/// Both standalone windows belong to AppKit. The menu bar popover stays in SwiftUI.
final class TastoAppWindow: NSWindow {
    init(title: String, size: NSSize) {
        super.init(
            contentRect: NSRect(origin: .zero, size: size),
            styleMask: [.titled, .closable, .miniaturizable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        self.title = title
        titlebarAppearsTransparent = true
        titleVisibility = .hidden
        titlebarSeparatorStyle = .none
        isMovableByWindowBackground = true
        isReleasedWhenClosed = false
        isRestorable = false
        collectionBehavior = [.moveToActiveSpace]
        standardWindowButton(.zoomButton)?.isEnabled = false
    }

    convenience init<Content: View>(deck: Content) {
        let host = NSHostingView(rootView: deck)
        // The deck already reserves space for traffic lights in its header.
        host.safeAreaRegions = []
        host.sizingOptions = .standardBounds
        let size = host.fittingSize
        self.init(title: "Tasto", size: size)
        isOpaque = false
        backgroundColor = .clear
        contentView = host
        setContentSize(size)
    }
}
