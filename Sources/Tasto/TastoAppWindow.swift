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
        host.safeAreaRegions = []
        host.sizingOptions = [.intrinsicContentSize]
        let size = host.fittingSize
        self.init(title: "Tasto", size: size)

        // AppKit positions the traffic lights on the deck's header row. The
        // transparent toolbar leaves the SwiftUI controls underneath interactive.
        toolbarStyle = .unified
        toolbar = NSToolbar(identifier: "TastoMainToolbar")
        isOpaque = false
        backgroundColor = .clear

        // The material must cover the entire frame, including the titlebar.
        // A fixed-size SwiftUI background can end inside a transparent window.
        let backdrop = NSVisualEffectView(frame: NSRect(origin: .zero, size: size))
        backdrop.material = .hudWindow
        backdrop.blendingMode = .behindWindow
        backdrop.state = .active
        backdrop.wantsLayer = true
        backdrop.layer?.cornerCurve = .continuous
        backdrop.layer?.cornerRadius = 20
        backdrop.layer?.masksToBounds = true
        contentView = backdrop

        // Size the window with the deck as devices and pairing guidance change.
        // Pin to the full backdrop, never the titlebar-excluding contentLayoutGuide.
        host.translatesAutoresizingMaskIntoConstraints = false
        backdrop.addSubview(host)
        host.setContentHuggingPriority(.required, for: .vertical)
        host.setContentCompressionResistancePriority(.required, for: .vertical)
        NSLayoutConstraint.activate([
            host.leadingAnchor.constraint(equalTo: backdrop.leadingAnchor),
            host.trailingAnchor.constraint(equalTo: backdrop.trailingAnchor),
            host.topAnchor.constraint(equalTo: backdrop.topAnchor),
            host.bottomAnchor.constraint(equalTo: backdrop.bottomAnchor)
        ])
        setContentSize(size)
    }
}
