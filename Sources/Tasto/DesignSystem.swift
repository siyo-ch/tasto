import SwiftUI
import AppKit

// MARK: - Layout & Concentric Radius Tokens (4pt Grid, r = R - p)

enum TastoLayout {
    static let windowWidth: CGFloat = 344
    static let outerPadding: CGFloat = 12
    static let sectionGap: CGFloat = 12
    static let headerControlHeight: CGFloat = 28

    /// Unified corner radius for all same-level top containers.
    static let sectionRadius: CGFloat = 20

    /// Card/tray inner inset (8pt) -> nested controls get 20 - 8 = 12pt.
    static let trayPadding: CGFloat = 8
    static let nestedRadius: CGFloat = 12

    /// Standard card padding (12pt) -> nested badges/wells get 20 - 12 = 8pt.
    static let cardPadding: CGFloat = 12
    static let compactRadius: CGFloat = 8
}

// MARK: - Motion Tokens (Apple Fluid Interfaces + Sub-300ms Discipline)

enum TastoMotion {
    static let pressDown: Animation = .easeOut(duration: 0.12)
    static let pressRelease: Animation = .easeOut(duration: 0.14)
    static let hover: Animation = .easeOut(duration: 0.15)
    static let stateChange: Animation = .easeOut(duration: 0.18)
    /// Critically damped spring (zero overshoot) for non-momentum disclosure.
    static let drawer: Animation = .spring(response: 0.26, dampingFraction: 1.0)
    /// Asymmetric HUD timing: crisp entrance, shorter exit.
    static let hudEnter: Animation = .spring(response: 0.22, dampingFraction: 0.96)
    static let hudExit: Animation = .easeIn(duration: 0.15)
    static let reduced: Animation = .easeOut(duration: 0.15)
}

// MARK: - Adaptive Design Palette (Machined Graphite + Signal Vermilion)

struct TastoPalette {
    let colorScheme: ColorScheme
    let reduceTransparency: Bool

    init(colorScheme: ColorScheme, reduceTransparency: Bool = false) {
        self.colorScheme = colorScheme
        self.reduceTransparency = reduceTransparency
    }

    var isDark: Bool { colorScheme == .dark }

    // MARK: Translucent Window & Grouping Surfaces (Let Desktop Light Feed Liquid Glass)

    var windowTint: Color {
        if reduceTransparency {
            return isDark
                ? Color(red: 0.086, green: 0.090, blue: 0.106)
                : Color(red: 0.953, green: 0.957, blue: 0.965)
        }
        return isDark
            ? Color(red: 0.065, green: 0.070, blue: 0.085).opacity(0.36)
            : Color.white.opacity(0.24)
    }

    var sectionFill: Color {
        if reduceTransparency {
            return isDark
                ? Color(red: 0.125, green: 0.133, blue: 0.153)
                : Color.white
        }
        return isDark
            ? Color.white.opacity(0.065)
            : Color.white.opacity(0.56)
    }

    var recessedTray: Color {
        if reduceTransparency {
            return isDark
                ? Color(red: 0.094, green: 0.102, blue: 0.118)
                : Color(red: 0.918, green: 0.925, blue: 0.937)
        }
        return isDark
            ? Color.black.opacity(0.24)
            : Color(red: 0.059, green: 0.090, blue: 0.165).opacity(0.05)
    }

    var consoleFill: Color {
        isDark
            ? Color(red: 0.067, green: 0.075, blue: 0.090)
            : Color(red: 0.094, green: 0.106, blue: 0.129)
    }

    var fallbackGlassFill: Color {
        isDark
            ? Color.white.opacity(0.11)
            : Color.white.opacity(0.86)
    }

    var rowHover: Color {
        isDark ? Color.white.opacity(0.06) : Color(red: 0.059, green: 0.090, blue: 0.165).opacity(0.045)
    }

    var rowSelected: Color {
        isDark ? Color.white.opacity(0.085) : Color(red: 0.059, green: 0.090, blue: 0.165).opacity(0.055)
    }

    var hairline: Color {
        isDark ? Color.white.opacity(0.11) : Color(red: 0.059, green: 0.090, blue: 0.165).opacity(0.085)
    }

    var divider: Color {
        isDark ? Color.white.opacity(0.09) : Color(red: 0.059, green: 0.090, blue: 0.165).opacity(0.08)
    }

    // MARK: Text Hierarchy (WCAG AA Calibrated, Never Pure Black)

    var textPrimary: Color {
        isDark
            ? Color(red: 0.949, green: 0.953, blue: 0.961)
            : Color(red: 0.078, green: 0.090, blue: 0.122)
    }

    var textSecondary: Color {
        isDark
            ? Color(red: 0.620, green: 0.643, blue: 0.690)
            : Color(red: 0.353, green: 0.384, blue: 0.439)
    }

    var textTertiary: Color {
        isDark
            ? Color(red: 0.435, green: 0.459, blue: 0.510)
            : Color(red: 0.518, green: 0.549, blue: 0.604)
    }

    // MARK: Single Signature Accent — Matcha Botanical Sage (Low-Saturation Calm Green)

    /// High-contrast ink for connected labels, checkmarks, and icons.
    var accent: Color {
        isDark
            ? Color(red: 0.510, green: 0.788, blue: 0.541) // #82C98A
            : Color(red: 0.239, green: 0.420, blue: 0.259) // #3D6B42 (5.8:1 on white)
    }

    /// Cleaner, slightly brighter matcha shade for Liquid Glass tints, toggles, and wave meters.
    var accentTint: Color {
        isDark
            ? Color(red: 0.424, green: 0.710, blue: 0.455) // #6CB574
            : Color(red: 0.357, green: 0.604, blue: 0.384) // #5B9A62
    }

    var accentSoftFill: Color {
        accentTint.opacity(isDark ? 0.20 : 0.14)
    }

    // MARK: Strict Semantic Accents

    var destructive: Color {
        isDark
            ? Color(red: 0.949, green: 0.388, blue: 0.412) // #F26369
            : Color(red: 0.776, green: 0.184, blue: 0.208) // #C62F35
    }

    var caution: Color {
        isDark
            ? Color(red: 0.918, green: 0.702, blue: 0.031) // #EAB308
            : Color(red: 0.631, green: 0.384, blue: 0.027) // #A16207
    }

    func hotkeyStatusColor(_ status: GlobalShortcutStatus) -> Color {
        switch status {
        case .active: accent
        case .off, .starting: textSecondary
        case .permissionRequired, .unavailable: caution
        }
    }

    /// Warm orange ink for Volume Down HUD glyph and key highlight.
    var volumeDown: Color {
        isDark
            ? Color(red: 0.984, green: 0.573, blue: 0.235) // #FB923C
            : Color(red: 0.851, green: 0.373, blue: 0.024) // #D95F06
    }

    /// Brighter warm orange for Liquid Glass tints and acoustic wave meters on Volume Down.
    var volumeDownTint: Color {
        isDark
            ? Color(red: 0.976, green: 0.522, blue: 0.165) // #F9852A
            : Color(red: 0.918, green: 0.451, blue: 0.086) // #EA7316
    }

    var hudFallbackFill: Color {
        isDark
            ? Color(red: 0.125, green: 0.133, blue: 0.153).opacity(0.94)
            : Color.white.opacity(0.94)
    }
}

// MARK: - Native Apple Liquid Glass Primitives (macOS 26+ with macOS 14–15 Fallback)

struct TastoGlassGroup<Content: View>: View {
    let spacing: CGFloat
    @ViewBuilder let content: () -> Content

    init(spacing: CGFloat = 8, @ViewBuilder content: @escaping () -> Content) {
        self.spacing = spacing
        self.content = content
    }

    var body: some View {
        if #available(macOS 26.0, *) {
            GlassEffectContainer(spacing: spacing) {
                content()
            }
        } else {
            content()
        }
    }
}

extension View {
    /// Applies authentic Apple Liquid Glass (`glassEffect`) on macOS 26+, falling back
    /// cleanly to a crisp frosted surface on macOS 14–15 or when Reduce Transparency is on.
    @ViewBuilder
    func tastoLiquidGlass<S: InsettableShape>(
        in shape: S,
        tint: Color? = nil,
        interactive: Bool = false,
        clear: Bool = false,
        reduceTransparency: Bool = false,
        fallbackColor: Color
    ) -> some View {
        if #available(macOS 26.0, *), !reduceTransparency {
            let base: Glass = clear ? .clear : .regular
            let tinted: Glass = tint.map { base.tint($0) } ?? base
            let configured: Glass = interactive ? tinted.interactive() : tinted
            self.glassEffect(configured, in: shape)
        } else {
            self
                .background(shape.fill(fallbackColor))
                .overlay(
                    shape.strokeBorder(
                        reduceTransparency ? Color.black.opacity(0.14) : Color.white.opacity(0.26),
                        lineWidth: 0.75
                    )
                )
        }
    }
}

// MARK: - Native macOS Window Vibrancy & Chrome

struct VisualEffectBackdrop: NSViewRepresentable {
    var material: NSVisualEffectView.Material = .hudWindow
    var blendingMode: NSVisualEffectView.BlendingMode = .behindWindow
    var state: NSVisualEffectView.State = .active

    func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.material = material
        view.blendingMode = blendingMode
        view.state = state
        return view
    }

    func updateNSView(_ nsView: NSVisualEffectView, context: Context) {
        nsView.material = material
        nsView.blendingMode = blendingMode
        nsView.state = state
    }
}

private final class NonHitTestingView: NSView {
    weak var windows: WindowLifecycle?

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if let window { windows?.registerMain(window) }
    }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

struct MainWindowConfigurator: NSViewRepresentable {
    let windows: WindowLifecycle

    func makeNSView(context: Context) -> NSView {
        let view = NonHitTestingView()
        view.windows = windows
        DispatchQueue.main.async {
            configure(window: view.window)
        }
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        DispatchQueue.main.async {
            configure(window: nsView.window)
        }
    }

    private func configure(window: NSWindow?) {
        guard let window else { return }
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        window.styleMask.insert(.fullSizeContentView)
        window.isMovableByWindowBackground = true
        window.isOpaque = false
        window.backgroundColor = .clear
        window.standardWindowButton(.zoomButton)?.isEnabled = false
    }
}

/// Keeps SwiftUI `MenuBarExtra(.window)` strictly matched to the dynamic SwiftUI content height
/// while keeping the top edge anchored beneath the macOS menu bar.
/// Works around the macOS SwiftUI bug where `MenuBarExtraWindow` expands when content grows
/// (e.g. opening Settings) but refuses to shrink back when collapsed, vertically centering the
/// shorter content with large empty gaps above and below.
struct PopoverWindowSizer: NSViewRepresentable {
    let targetSize: NSSize

    func makeNSView(context: Context) -> PopoverWindowSizerView {
        let view = PopoverWindowSizerView()
        view.targetSize = targetSize
        return view
    }

    func updateNSView(_ nsView: PopoverWindowSizerView, context: Context) {
        nsView.targetSize = targetSize
    }
}

final class PopoverWindowSizerView: NSView {
    var targetSize: NSSize = .zero {
        didSet {
            if abs(oldValue.width - targetSize.width) > 0.5 || abs(oldValue.height - targetSize.height) > 0.5 {
                scheduleResize()
            }
        }
    }

    private weak var observedWindow: NSWindow?
    private var observers: [NSObjectProtocol] = []
    private var anchoredTopY: CGFloat?
    private var isAdjustingFrame = false
    private var resizeWorkItem: DispatchWorkItem?
    private var settleWorkItem: DispatchWorkItem?

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        installObservers(for: window)
        if let window {
            anchoredTopY = window.frame.maxY
        }
        scheduleResize()
    }

    deinit {
        removeObservers()
    }

    private func removeObservers() {
        for token in observers {
            NotificationCenter.default.removeObserver(token)
        }
        observers.removeAll()
        observedWindow = nil
    }

    private func installObservers(for newWindow: NSWindow?) {
        guard observedWindow !== newWindow else { return }
        removeObservers()
        guard let newWindow else { return }
        observedWindow = newWindow

        let didBecomeKey = NotificationCenter.default.addObserver(
            forName: NSWindow.didBecomeKeyNotification,
            object: newWindow,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, let win = self.window else { return }
                // Capture the fresh top edge placed by macOS right under the menu bar on open.
                self.anchoredTopY = win.frame.maxY
                self.scheduleResize()
            }
        }

        let didResignKey = NotificationCenter.default.addObserver(
            forName: NSWindow.didResignKeyNotification,
            object: newWindow,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.anchoredTopY = nil
            }
        }

        let didChangeScreen = NotificationCenter.default.addObserver(
            forName: NSWindow.didChangeScreenNotification,
            object: newWindow,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, let win = self.window else { return }
                self.anchoredTopY = win.frame.maxY
                self.scheduleResize()
            }
        }

        let didResize = NotificationCenter.default.addObserver(
            forName: NSWindow.didResizeNotification,
            object: newWindow,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, !self.isAdjustingFrame else { return }
                self.scheduleResize()
            }
        }

        observers = [didBecomeKey, didResignKey, didChangeScreen, didResize]
    }

    private func scheduleResize() {
        resizeWorkItem?.cancel()
        settleWorkItem?.cancel()

        let immediate = DispatchWorkItem { [weak self] in
            self?.applySizeIfNeeded()
        }
        resizeWorkItem = immediate
        DispatchQueue.main.async(execute: immediate)

        // Catch any deferred MenuBarExtraWindow layout pass that re-inflates the window frame.
        let settle = DispatchWorkItem { [weak self] in
            self?.applySizeIfNeeded()
        }
        settleWorkItem = settle
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.06, execute: settle)
    }

    private func applySizeIfNeeded() {
        guard let window,
              targetSize.width > 10,
              targetSize.height > 10 else { return }

        let desiredContentSize = NSSize(
            width: ceil(targetSize.width),
            height: ceil(targetSize.height)
        )
        let desiredFrameSize = window.frameRect(
            forContentRect: NSRect(origin: .zero, size: desiredContentSize)
        ).size

        let currentFrame = window.frame
        let topY = anchoredTopY ?? currentFrame.maxY

        var newFrame = NSRect(
            x: currentFrame.origin.x,
            y: topY - desiredFrameSize.height,
            width: desiredFrameSize.width,
            height: desiredFrameSize.height
        )

        if let visible = (window.screen ?? NSScreen.main)?.visibleFrame {
            if newFrame.minY < visible.minY {
                newFrame.origin.y = visible.minY
            }
            if newFrame.maxY > visible.maxY {
                newFrame.origin.y = visible.maxY - newFrame.height
            }
        }

        let needsUpdate = abs(currentFrame.width - newFrame.width) > 0.5
            || abs(currentFrame.height - newFrame.height) > 0.5
            || abs(currentFrame.origin.y - newFrame.origin.y) > 0.5
        guard needsUpdate else { return }

        isAdjustingFrame = true
        defer { isAdjustingFrame = false }

        // Release any high-water min/max constraints latched during previous expansion.
        if window.contentMinSize.height > desiredContentSize.height {
            window.contentMinSize = NSSize(
                width: min(window.contentMinSize.width, desiredContentSize.width),
                height: 1
            )
        }
        if window.minSize.height > desiredFrameSize.height {
            window.minSize = NSSize(
                width: min(window.minSize.width, desiredFrameSize.width),
                height: 1
            )
        }
        if window.contentMaxSize.height < desiredContentSize.height {
            window.contentMaxSize = NSSize(
                width: max(window.contentMaxSize.width, desiredContentSize.width),
                height: 10_000
            )
        }

        window.setFrame(newFrame, display: true, animate: false)
        window.contentView?.needsLayout = true
        window.contentView?.layoutSubtreeIfNeeded()
        window.invalidateShadow()
    }
}

// MARK: - Brand Mark (Matches Tasto.icon: Alabaster × Mid-Slate × Pure White Volume Tile)

struct TastoMark: View {
    let isConnected: Bool
    var size: CGFloat = 22

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let palette = TastoPalette(colorScheme: colorScheme)
        let scale = size / 22.0
        let outerRadius = 6.0 * scale

        ZStack {
            // Alabaster (Light) / Matte Obsidian (Dark) squircle
            RoundedRectangle(cornerRadius: outerRadius, style: .continuous)
                .fill(
                    LinearGradient(
                        colors: palette.isDark
                            ? [Color(red: 0.137, green: 0.145, blue: 0.173), Color(red: 0.078, green: 0.086, blue: 0.106)]
                            : [Color(red: 0.980, green: 0.984, blue: 0.992), Color(red: 0.937, green: 0.945, blue: 0.961)],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                )
                .overlay(
                    RoundedRectangle(cornerRadius: outerRadius, style: .continuous)
                        .strokeBorder(
                            palette.isDark ? Color.white.opacity(0.16) : Color.black.opacity(0.08),
                            lineWidth: 0.75
                        )
                )
                .shadow(color: Color.black.opacity(palette.isDark ? 0.35 : 0.10), radius: 2, x: 0, y: 1)

            // Outer Swiss Mid-Slate track + inset Pure White solid volume level
            ZStack(alignment: .bottom) {
                RoundedRectangle(cornerRadius: 3.0 * scale, style: .continuous)
                    .fill(
                        LinearGradient(
                            colors: [
                                Color(red: 0.639, green: 0.675, blue: 0.733),
                                Color(red: 0.702, green: 0.729, blue: 0.784)
                            ],
                            startPoint: .top,
                            endPoint: .bottom
                        )
                    )
                    .frame(width: 9.5 * scale, height: 15.5 * scale)

                UnevenRoundedRectangle(
                    topLeadingRadius: 0,
                    bottomLeadingRadius: 2.0 * scale,
                    bottomTrailingRadius: 2.0 * scale,
                    topTrailingRadius: 0,
                    style: .continuous
                )
                .fill(Color.white)
                .frame(width: 7.5 * scale, height: 8.5 * scale)
                .padding(.bottom, 1.0 * scale)
            }
        }
        .frame(width: size, height: size)
        .animation(reduceMotion ? TastoMotion.reduced : TastoMotion.stateChange, value: isConnected)
    }
}

// MARK: - Menu Bar Template Glyph (1:1 Tasto.icon Squircle Tile with Cutout Track & Solid Level)

@MainActor
enum TastoMenuBarIcon {
    private static let connectedImage: NSImage = render(isConnected: true)
    private static let idleImage: NSImage = render(isConnected: false)

    static func image(isConnected: Bool) -> NSImage {
        isConnected ? connectedImage : idleImage
    }

    private static func squircle(in rect: NSRect, cornerSpan c: CGFloat, handle h: CGFloat) -> NSBezierPath {
        let x0 = rect.minX
        let x1 = rect.maxX
        let y0 = rect.minY
        let y1 = rect.maxY
        let p = NSBezierPath()
        p.move(to: NSPoint(x: x0 + c, y: y0))
        p.line(to: NSPoint(x: x1 - c, y: y0))
        p.curve(
            to: NSPoint(x: x1, y: y0 + c),
            controlPoint1: NSPoint(x: x1 - h, y: y0),
            controlPoint2: NSPoint(x: x1, y: y0 + h)
        )
        p.line(to: NSPoint(x: x1, y: y1 - c))
        p.curve(
            to: NSPoint(x: x1 - c, y: y1),
            controlPoint1: NSPoint(x: x1, y: y1 - h),
            controlPoint2: NSPoint(x: x1 - h, y: y1)
        )
        p.line(to: NSPoint(x: x0 + c, y: y1))
        p.curve(
            to: NSPoint(x: x0, y: y1 - c),
            controlPoint1: NSPoint(x: x0 + h, y: y1),
            controlPoint2: NSPoint(x: x0, y: y1 - h)
        )
        p.line(to: NSPoint(x: x0, y: y0 + c))
        p.curve(
            to: NSPoint(x: x0 + c, y: y0),
            controlPoint1: NSPoint(x: x0, y: y0 + h),
            controlPoint2: NSPoint(x: x0 + h, y: y0)
        )
        p.close()
        return p
    }

    private static func render(isConnected: Bool) -> NSImage {
        let canvasSize = NSSize(width: 16, height: 18)
        let tileSize: CGFloat = 15.0
        let image = NSImage(size: canvasSize, flipped: true) { _ in
            let ox = (canvasSize.width - tileSize) / 2.0
            let oy = (canvasSize.height - tileSize) / 2.0
            let s = tileSize / 1024.0
            func pt(_ x: CGFloat, _ y: CGFloat) -> NSPoint {
                NSPoint(x: ox + x * s, y: oy + y * s)
            }

            // 1. Outer continuous macOS squircle tile (100% crisp foreground)
            let tile = squircle(
                in: NSRect(x: ox, y: oy, width: tileSize, height: tileSize),
                cornerSpan: 300 * s,
                handle: 110 * s
            )

            // 2. Punched-out vertical track (transparent cutout, optically widened for 15pt clarity)
            let tx0: CGFloat = 260
            let tx1: CGFloat = 764
            let ty0: CGFloat = 116
            let ty1: CGFloat = 908
            let track = squircle(
                in: NSRect(x: ox + tx0 * s, y: oy + ty0 * s, width: (tx1 - tx0) * s, height: (ty1 - ty0) * s),
                cornerSpan: 180 * s,
                handle: 64 * s
            )

            // 3. Inset solid level (100% crisp foreground, flat 90-degree top, concentric bottom)
            let gap: CGFloat = 78
            let lx0 = tx0 + gap
            let lx1 = tx1 - gap
            let ly1 = ty1 - gap
            let ly0: CGFloat = isConnected ? 446 : 504
            let lc: CGFloat = 180 - gap
            let lh: CGFloat = 36

            let level = NSBezierPath()
            level.move(to: pt(lx0, ly0))
            level.line(to: pt(lx1, ly0))
            level.line(to: pt(lx1, ly1 - lc))
            level.curve(
                to: pt(lx1 - lc, ly1),
                controlPoint1: pt(lx1, ly1 - lh),
                controlPoint2: pt(lx1 - lh, ly1)
            )
            level.line(to: pt(lx0 + lc, ly1))
            level.curve(
                to: pt(lx0, ly1 - lc),
                controlPoint1: pt(lx0 + lh, ly1),
                controlPoint2: pt(lx0, ly1 - lh)
            )
            level.close()

            // Even-odd compound fill: pure 100% opaque template glyph (zero muddy half-alpha)
            let combined = NSBezierPath()
            combined.windingRule = .evenOdd
            combined.append(tile)
            combined.append(track)
            combined.append(level)
            NSColor.black.setFill()
            combined.fill()

            return true
        }
        image.isTemplate = true
        return image
    }
}

// MARK: - Interactive Native Liquid Glass Remote Key (Concentric 12pt Radius + Hold Repeat)

struct LiquidGlassDeckKey: View {
    let symbolName: String
    let label: String?
    let accessibilityTitle: String
    let isEnabled: Bool
    let isHighlighted: Bool
    let highlightTint: Color?
    let isEmphasized: Bool
    let repeatOnHold: Bool
    let action: () -> Void

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    @State private var isPressed = false
    @State private var holdStartTask: Task<Void, Never>?
    @State private var holdRepeatTask: Task<Void, Never>?

    init(
        symbolName: String,
        label: String? = nil,
        accessibilityTitle: String,
        isEnabled: Bool = true,
        isHighlighted: Bool = false,
        highlightTint: Color? = nil,
        isEmphasized: Bool = false,
        repeatOnHold: Bool = false,
        action: @escaping () -> Void
    ) {
        self.symbolName = symbolName
        self.label = label
        self.accessibilityTitle = accessibilityTitle
        self.isEnabled = isEnabled
        self.isHighlighted = isHighlighted
        self.highlightTint = highlightTint
        self.isEmphasized = isEmphasized
        self.repeatOnHold = repeatOnHold
        self.action = action
    }

    var body: some View {
        let palette = TastoPalette(colorScheme: colorScheme, reduceTransparency: reduceTransparency)
        let activeColor = highlightTint ?? palette.accent
        let keyShape = RoundedRectangle(cornerRadius: TastoLayout.nestedRadius, style: .continuous)

        VStack(spacing: 4) {
            Image(systemName: symbolName)
                .font(.system(size: isEmphasized ? 17 : 15, weight: .semibold))
                .foregroundStyle(
                    isHighlighted
                        ? activeColor
                        : (isEnabled ? palette.textPrimary : palette.textTertiary.opacity(0.65))
                )
                .symbolRenderingMode(.hierarchical)

            if let label {
                Text(label)
                    .font(.system(size: 11, weight: .medium))
                    .tracking(0.15)
                    .foregroundStyle(
                        isHighlighted
                            ? activeColor
                            : (isEnabled ? palette.textSecondary : palette.textTertiary.opacity(0.70))
                    )
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .contentShape(keyShape)
        .tastoLiquidGlass(
            in: keyShape,
            tint: isHighlighted ? (highlightTint ?? palette.accentTint).opacity(0.24) : nil,
            interactive: isEnabled,
            reduceTransparency: reduceTransparency,
            fallbackColor: palette.fallbackGlassFill
        )
        .opacity(isEnabled ? 1.0 : 0.65)
        .scaleEffect((!reduceMotion && isPressed) ? 0.965 : 1.0)
        .animation(
            reduceMotion ? TastoMotion.reduced : (isPressed ? TastoMotion.pressDown : TastoMotion.pressRelease),
            value: isPressed
        )
        .animation(reduceMotion ? TastoMotion.reduced : TastoMotion.stateChange, value: isHighlighted)
        .gesture(
            DragGesture(minimumDistance: 0)
                .onChanged { value in
                    guard isEnabled else { return }
                    let withinBounds = abs(value.translation.width) < 48 && abs(value.translation.height) < 48
                    if withinBounds && !isPressed {
                        beginPress()
                    } else if !withinBounds && isPressed {
                        endPress()
                    }
                }
                .onEnded { _ in
                    endPress()
                }
        )
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(accessibilityTitle)
        .accessibilityAddTraits(.isButton)
        .accessibilityAction {
            guard isEnabled else { return }
            action()
        }
        .onDisappear {
            endPress()
        }
    }

    private func beginPress() {
        isPressed = true
        NSHapticFeedbackManager.defaultPerformer.perform(.generic, performanceTime: .default)
        action()

        guard repeatOnHold else { return }
        holdStartTask?.cancel()
        holdRepeatTask?.cancel()

        holdStartTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 290_000_000)
            guard !Task.isCancelled, isPressed, isEnabled else { return }
            holdRepeatTask = Task { @MainActor in
                while !Task.isCancelled && isPressed && isEnabled {
                    action()
                    try? await Task.sleep(nanoseconds: 110_000_000)
                }
            }
        }
    }

    private func endPress() {
        isPressed = false
        holdStartTask?.cancel()
        holdStartTask = nil
        holdRepeatTask?.cancel()
        holdRepeatTask = nil
    }
}

// MARK: - Native Liquid Glass Keycap Badge (8pt Concentric Radius)

struct KeycapBadge: View {
    enum Content {
        case text(String)
        case symbol(String)
    }

    let content: Content
    let isAccent: Bool
    let interactive: Bool

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    init(_ text: String, isAccent: Bool = false, interactive: Bool = false) {
        self.content = .text(text)
        self.isAccent = isAccent
        self.interactive = interactive
    }

    init(symbol: String, isAccent: Bool = false, interactive: Bool = false) {
        self.content = .symbol(symbol)
        self.isAccent = isAccent
        self.interactive = interactive
    }

    var body: some View {
        let palette = TastoPalette(colorScheme: colorScheme, reduceTransparency: reduceTransparency)
        let shape = RoundedRectangle(cornerRadius: TastoLayout.compactRadius, style: .continuous)

        Group {
            switch content {
            case .text(let value):
                Text(value)
                    .font(.system(size: 12, weight: .semibold))
            case .symbol(let name):
                Image(systemName: name)
                    .font(.system(size: 10.5, weight: .semibold))
            }
        }
        .foregroundStyle(isAccent ? palette.accent : palette.textPrimary)
        .padding(.horizontal, 7)
        .frame(minWidth: 26, minHeight: 26)
        .tastoLiquidGlass(
            in: shape,
            tint: isAccent ? palette.accentTint.opacity(0.20) : nil,
            interactive: interactive,
            reduceTransparency: reduceTransparency,
            fallbackColor: palette.fallbackGlassFill
        )
    }
}

// MARK: - Native Liquid Glass Circular Icon Button

struct GlassIconButton: View {
    let systemName: String
    let isActive: Bool
    let helpText: String
    let action: () -> Void

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    init(
        _ systemName: String,
        isActive: Bool = false,
        help: String,
        action: @escaping () -> Void
    ) {
        self.systemName = systemName
        self.isActive = isActive
        self.helpText = help
        self.action = action
    }

    var body: some View {
        let palette = TastoPalette(colorScheme: colorScheme, reduceTransparency: reduceTransparency)

        Button(action: action) {
            Image(systemName: systemName)
                .font(.system(size: 11.5, weight: .semibold))
                .foregroundStyle(isActive ? palette.accent : palette.textPrimary)
                .frame(width: TastoLayout.headerControlHeight, height: TastoLayout.headerControlHeight)
                .contentShape(Circle())
                .tastoLiquidGlass(
                    in: Circle(),
                    tint: isActive ? palette.accentTint.opacity(0.20) : nil,
                    interactive: true,
                    reduceTransparency: reduceTransparency,
                    fallbackColor: isActive ? palette.accentSoftFill : palette.fallbackGlassFill
                )
        }
        .buttonStyle(.plain)
        .help(helpText)
        .accessibilityLabel(helpText)
        .animation(reduceMotion ? TastoMotion.reduced : TastoMotion.stateChange, value: isActive)
    }
}

// MARK: - Acoustic Impulse Strip (Minimal Hardware LED Meter)

struct AcousticPulseStrip: View {
    let isConnected: Bool
    let feedback: CommandFeedback?

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @State private var pulseActive = false
    @State private var activeDirection: MediaCommand.PulseDirection = .center
    @State private var activeCommand: MediaCommand?
    @State private var decayTask: Task<Void, Never>?

    private let barCount = 15

    var body: some View {
        let palette = TastoPalette(colorScheme: colorScheme)

        HStack(spacing: 3) {
            ForEach(0..<barCount, id: \.self) { index in
                Capsule(style: .continuous)
                    .fill(barColor(index: index, palette: palette))
                    .frame(width: 2.5, height: barHeight(index: index))
                    .animation(
                        reduceMotion
                            ? TastoMotion.reduced
                            : .spring(response: 0.22, dampingFraction: 0.82)
                                .delay(barDelay(index: index)),
                        value: pulseActive
                    )
                    .animation(TastoMotion.stateChange, value: isConnected)
            }
        }
        .frame(height: 16)
        .accessibilityHidden(true)
        .onChange(of: feedback?.id) { _, _ in
            guard let feedback else { return }
            triggerPulse(command: feedback.command)
        }
        .onDisappear {
            decayTask?.cancel()
        }
    }

    private func triggerPulse(command: MediaCommand) {
        decayTask?.cancel()
        activeCommand = command
        activeDirection = command.pulseDirection
        pulseActive = true

        decayTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 280_000_000)
            guard !Task.isCancelled else { return }
            pulseActive = false
        }
    }

    private func barHeight(index: Int) -> CGFloat {
        let mid = CGFloat(barCount - 1) / 2.0
        let distFromMid = abs(CGFloat(index) - mid) / mid
        let normPos = CGFloat(index) / CGFloat(barCount - 1)

        if !pulseActive || reduceMotion {
            return isConnected ? (3.0 + (1.0 - distFromMid) * 2.5) : 2.5
        }

        switch activeDirection {
        case .up:
            return 4.0 + pow(normPos, 1.15) * 11.5
        case .down:
            return 4.0 + pow(1.0 - normPos, 1.15) * 11.0
        case .center:
            return 3.5 + pow(1.0 - distFromMid, 1.5) * 12.0
        case .mute:
            return 2.5
        }
    }

    private func barColor(index: Int, palette: TastoPalette) -> Color {
        if pulseActive {
            if activeDirection == .mute {
                return palette.destructive.opacity(0.84)
            }
            let norm = Double(index) / Double(barCount - 1)
            let intensity: Double
            switch activeDirection {
            case .up: intensity = 0.35 + norm * 0.65
            case .down: intensity = 0.35 + (1.0 - norm) * 0.65
            case .center:
                let dist = abs(norm - 0.5) * 2.0
                intensity = 0.40 + (1.0 - dist) * 0.60
            case .mute: intensity = 0.7
            }
            let baseColor = (activeCommand == .volumeDown) ? palette.volumeDownTint : palette.accentTint
            return baseColor.opacity(intensity)
        }

        if isConnected {
            let mid = Double(barCount - 1) / 2.0
            let dist = abs(Double(index) - mid) / mid
            return palette.textTertiary.opacity(0.32 + (1.0 - dist) * 0.24)
        }
        return palette.textTertiary.opacity(0.24)
    }

    private func barDelay(index: Int) -> Double {
        guard pulseActive, !reduceMotion else { return 0 }
        let step = 0.008
        switch activeDirection {
        case .up: return Double(index) * step
        case .down: return Double(barCount - 1 - index) * step
        case .center:
            let mid = Double(barCount - 1) / 2.0
            return abs(Double(index) - mid) * step
        case .mute: return 0
        }
    }
}

// MARK: - Native AppKit Popup Menu Button (Reliable Hit-Testing + Liquid Glass Preserved)

enum NativeMenuEntry {
    case sectionHeader(String)
    case item(
        title: String,
        symbolName: String? = nil,
        isChecked: Bool = false,
        isEnabled: Bool = true,
        action: @MainActor () -> Void
    )
    case separator
}

@MainActor
private final class NativeMenuActionProxy: NSObject {
    let action: @MainActor () -> Void

    init(action: @escaping @MainActor () -> Void) {
        self.action = action
    }

    @objc func invoke(_ sender: Any?) {
        action()
    }
}

private final class FlippedMenuAnchorView: NSView {
    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

@MainActor
private final class NativeMenuPresenter: ObservableObject {
    weak var anchorView: NSView?
    private var activeProxies: [NativeMenuActionProxy] = []
    private var activeMenu: NSMenu?

    func showMenu(entries: [NativeMenuEntry]) {
        guard let anchor = anchorView, anchor.window != nil else { return }

        let menu = NSMenu()
        menu.autoenablesItems = false
        var proxies: [NativeMenuActionProxy] = []

        for entry in entries {
            switch entry {
            case .sectionHeader(let title):
                menu.addItem(NSMenuItem.sectionHeader(title: title))
            case .separator:
                menu.addItem(.separator())
            case .item(let title, let symbolName, let isChecked, let isEnabled, let action):
                let proxy = NativeMenuActionProxy(action: action)
                proxies.append(proxy)

                let item = NSMenuItem(
                    title: title,
                    action: #selector(NativeMenuActionProxy.invoke(_:)),
                    keyEquivalent: ""
                )
                item.target = proxy
                item.isEnabled = isEnabled
                item.state = isChecked ? .on : .off
                if let symbolName,
                   let img = NSImage(systemSymbolName: symbolName, accessibilityDescription: title) {
                    img.isTemplate = true
                    item.image = img
                }
                menu.addItem(item)
            }
        }

        activeProxies = proxies
        activeMenu = menu

        let origin = NSPoint(x: 0, y: anchor.bounds.maxY + 4)
        menu.popUp(positioning: nil, at: origin, in: anchor)
    }
}

private struct MenuAnchorRepresentable: NSViewRepresentable {
    let presenter: NativeMenuPresenter

    func makeNSView(context: Context) -> NSView {
        let view = FlippedMenuAnchorView()
        presenter.anchorView = view
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        presenter.anchorView = nsView
    }
}

/// Real SwiftUI Button preserving interactive Liquid Glass visuals while presenting
/// a native macOS NSMenu directly below the trigger (avoids SwiftUI borderless Menu hit-test bugs).
struct NativePopupMenuButton<Label: View>: View {
    let entries: () -> [NativeMenuEntry]
    let helpText: String
    let accessibilityLabelText: String
    @ViewBuilder let label: () -> Label

    @StateObject private var presenter = NativeMenuPresenter()

    var body: some View {
        Button {
            presenter.showMenu(entries: entries())
        } label: {
            label()
        }
        .buttonStyle(.plain)
        .background(
            MenuAnchorRepresentable(presenter: presenter)
                .allowsHitTesting(false)
        )
        .help(helpText)
        .accessibilityLabel(accessibilityLabelText)
    }
}
