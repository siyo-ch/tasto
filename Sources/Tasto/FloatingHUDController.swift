import SwiftUI
import AppKit

@MainActor
final class FloatingHUDModel: ObservableObject {
    enum Tone: Equatable {
        case active
        case volumeDown
        case mute
        case connecting
        case warning
    }

    @Published var isVisible: Bool = false
    @Published var symbolName: String = "speaker.wave.3.fill"
    @Published var title: String = ""
    @Published var subtitle: String = ""
    @Published var tone: Tone = .active
    @Published var direction: MediaCommand.PulseDirection = .center
    @Published var pulseToken: UUID = UUID()
}

@MainActor
final class FloatingHUDController {
    private let model = FloatingHUDModel()
    private var panel: NSPanel?
    private var hideWorkItem: DispatchWorkItem?
    private var orderOutWorkItem: DispatchWorkItem?

    private let canvasSize = NSSize(width: 312, height: 92)

    func showCommand(_ command: MediaCommand, deviceName: String) {
        let l10n = L10n()
        let tone: FloatingHUDModel.Tone
        switch command {
        case .mute, .stop:
            tone = .mute
        case .volumeDown:
            tone = .volumeDown
        default:
            tone = .active
        }
        present(
            symbolName: command.symbolName,
            title: l10n.commandHUDTitle(command),
            subtitle: deviceName,
            tone: tone,
            direction: command.pulseDirection,
            duration: 1.1
        )
    }

    func showTarget(deviceName: String) {
        present(
            symbolName: "arrow.triangle.2.circlepath",
            title: L10n().shortcutTitle(.cycleTargetDevice),
            subtitle: deviceName,
            tone: .active,
            direction: .center,
            duration: 1.1
        )
    }

    func showConnecting(deviceName: String) {
        let l10n = L10n()
        present(
            symbolName: "antenna.radiowaves.left.and.right",
            title: l10n.hudConnecting,
            subtitle: deviceName,
            tone: .connecting,
            direction: .center,
            duration: 1.7
        )
    }

    func showDisconnected(message: String? = nil) {
        let l10n = L10n()
        present(
            symbolName: "bolt.horizontal.circle",
            title: message ?? l10n.hudDisconnectedTitle,
            subtitle: l10n.hudDisconnectedSubtitle,
            tone: .warning,
            direction: .mute,
            duration: 1.4
        )
    }

    private func present(
        symbolName: String,
        title: String,
        subtitle: String,
        tone: FloatingHUDModel.Tone,
        direction: MediaCommand.PulseDirection,
        duration: TimeInterval
    ) {
        hideWorkItem?.cancel()
        orderOutWorkItem?.cancel()

        let hudPanel = ensurePanel()
        positionOnActiveScreen(hudPanel)

        model.symbolName = symbolName
        model.title = title
        model.subtitle = subtitle
        model.tone = tone
        model.direction = direction
        model.pulseToken = UUID()

        let reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        if !hudPanel.isVisible || !model.isVisible {
            hudPanel.orderFrontRegardless()
            withAnimation(reduceMotion ? TastoMotion.reduced : TastoMotion.hudEnter) {
                model.isVisible = true
            }
        }

        let hideTask = DispatchWorkItem { [weak self] in
            guard let self else { return }
            let reduce = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
            withAnimation(reduce ? TastoMotion.reduced : TastoMotion.hudExit) {
                self.model.isVisible = false
            }
            let outTask = DispatchWorkItem { [weak self] in
                guard let self, !self.model.isVisible else { return }
                self.panel?.orderOut(nil)
            }
            self.orderOutWorkItem = outTask
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.18, execute: outTask)
        }
        hideWorkItem = hideTask
        DispatchQueue.main.asyncAfter(deadline: .now() + duration, execute: hideTask)
    }

    func dismissImmediately() {
        hideWorkItem?.cancel()
        orderOutWorkItem?.cancel()
        model.isVisible = false
        panel?.orderOut(nil)
    }

    private func ensurePanel() -> NSPanel {
        if let existing = panel {
            return existing
        }

        let newPanel = NSPanel(
            contentRect: NSRect(origin: .zero, size: canvasSize),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        newPanel.level = .statusBar
        newPanel.isOpaque = false
        newPanel.backgroundColor = .clear
        newPanel.hasShadow = false
        newPanel.ignoresMouseEvents = true
        newPanel.hidesOnDeactivate = false
        newPanel.isReleasedWhenClosed = false
        newPanel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle, .stationary]

        let hostingView = NSHostingView(rootView: FloatingHUDView(model: model))
        hostingView.frame = NSRect(origin: .zero, size: canvasSize)
        newPanel.contentView = hostingView

        self.panel = newPanel
        return newPanel
    }

    private func positionOnActiveScreen(_ panel: NSPanel) {
        let mouseLocation = NSEvent.mouseLocation
        let targetScreen = NSScreen.screens.first(where: { NSMouseInRect(mouseLocation, $0.frame, false) })
            ?? NSScreen.main
            ?? NSScreen.screens.first
        guard let screen = targetScreen else { return }

        let visible = screen.visibleFrame
        let x = visible.midX - canvasSize.width / 2.0
        let y = visible.minY + 56.0
        panel.setFrameOrigin(NSPoint(x: round(x), y: round(y)))
    }
}

private struct FloatingHUDView: View {
    @ObservedObject var model: FloatingHUDModel
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    @State private var kick = false
    @State private var kickResetTask: Task<Void, Never>?

    var body: some View {
        let palette = TastoPalette(colorScheme: colorScheme, reduceTransparency: reduceTransparency)
        let accent = toneColor(palette)

        ZStack {
            TastoGlassGroup(spacing: 8) {
                HStack(spacing: 12) {
                    // Clean bare icon (no circular frame around the glyph)
                    Image(systemName: model.symbolName)
                        .font(.system(size: 18, weight: .semibold))
                        .symbolRenderingMode(.hierarchical)
                        .foregroundStyle(accent)
                        .contentTransition(.symbolEffect(.replace))
                        .frame(width: 24, height: 24)
                        .scaleEffect((!reduceMotion && kick) ? 1.06 : 1.0)

                    VStack(alignment: .leading, spacing: 2) {
                        Text(model.title)
                            .font(.system(size: 13.5, weight: .semibold))
                            .tracking(-0.1)
                            .foregroundStyle(palette.textPrimary)
                            .lineLimit(1)

                        Text(model.subtitle)
                            .font(.system(size: 11.5, weight: .regular))
                            .foregroundStyle(palette.textSecondary)
                            .lineLimit(1)
                            .truncationMode(.tail)
                    }

                    Spacer(minLength: 8)

                    HStack(spacing: 3) {
                        ForEach(0..<5, id: \.self) { idx in
                            Capsule(style: .continuous)
                                .fill(accent.opacity(pipOpacity(idx)))
                                .frame(width: 2.5, height: pipHeight(idx))
                        }
                    }
                    .frame(height: 16)
                }
                .padding(.horizontal, 16)
                .frame(width: 260, height: 54)
                .tastoLiquidGlass(
                    in: Capsule(style: .continuous),
                    reduceTransparency: reduceTransparency,
                    fallbackColor: palette.hudFallbackFill
                )
            }
            .shadow(color: Color.black.opacity(palette.isDark ? 0.34 : 0.12), radius: 16, x: 0, y: 8)
            .opacity(model.isVisible ? 1.0 : 0.0)
            .scaleEffect((!reduceMotion && !model.isVisible) ? 0.96 : 1.0)
            .offset(y: (!reduceMotion && !model.isVisible) ? 6 : 0)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onChange(of: model.pulseToken) { _, _ in
            guard !reduceMotion else { return }
            kickResetTask?.cancel()
            withAnimation(.easeOut(duration: 0.12)) {
                kick = true
            }
            kickResetTask = Task { @MainActor in
                try? await Task.sleep(nanoseconds: 160_000_000)
                guard !Task.isCancelled else { return }
                withAnimation(.easeOut(duration: 0.18)) {
                    kick = false
                }
            }
        }
        .onDisappear {
            kickResetTask?.cancel()
        }
    }

    private func toneColor(_ palette: TastoPalette) -> Color {
        switch model.tone {
        case .active: return palette.accent
        case .volumeDown: return palette.volumeDown
        case .mute: return palette.destructive
        case .connecting: return palette.textPrimary
        case .warning: return palette.caution
        }
    }

    private func pipHeight(_ index: Int) -> CGFloat {
        guard kick && !reduceMotion else { return 4.5 }
        switch model.direction {
        case .up: return CGFloat([5, 8, 11, 14, 16][index])
        case .down: return CGFloat([16, 14, 11, 8, 5][index])
        case .center: return CGFloat([6, 11, 16, 11, 6][index])
        case .mute: return 3
        }
    }

    private func pipOpacity(_ index: Int) -> Double {
        guard kick && !reduceMotion else { return 0.30 }
        switch model.direction {
        case .up: return 0.35 + Double(index) * 0.16
        case .down: return 0.35 + Double(4 - index) * 0.16
        case .center: return index == 2 ? 1.0 : 0.65
        case .mute: return 0.72
        }
    }
}
