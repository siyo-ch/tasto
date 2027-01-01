import SwiftUI

/// Short-lived visual feedback for the sessions that accepted the command.
struct DeviceCommandMotion {
    private var current: DeviceCommandPulse?
    // Alternate the two glyphs for consecutive presses. HID doesn't report playback state.
    private var showPlay = false

    var hasPulse: Bool { current != nil }

    func pulse(for address: String) -> DeviceCommandPulse? {
        guard let current, current.targets.contains(address) else { return nil }
        return current
    }

    mutating func clearPulse() { current = nil }

    mutating func trigger(
        _ feedback: CommandFeedback, reduceMotion: Bool, now: TimeInterval = ProcessInfo.processInfo.systemUptime
    ) {
        let targets = feedback.targetAddresses
        guard !targets.isEmpty else { return clearPulse() }
        switch feedback.command {
        case .playPause: showPlay.toggle()
        case .volumeUp, .volumeDown, .mute, .previousTrack, .nextTrack: break
        case .stop, .ejectKeyboardToggle: return clearPulse()
        }
        let previous = !reduceMotion && current?.targets == targets ? current : nil
        current = DeviceCommandPulse(command: feedback.command, targets: targets, showPlay: showPlay,
                                     start: now, previous: previous)
    }
}

private func unit(_ x: Double) -> Double { min(1, max(0, x)) }
private func ease(_ x: Double) -> Double { let t = unit(x); return t * t * (3 - 2 * t) }
private func out(_ x: Double) -> Double { 1 - pow(1 - unit(x), 3) }

struct DeviceCommandPulse {
    struct Pose: Equatable {
        var x = 0.0, y = 0.0, degrees = 0.0, scale = 1.0
        var ringScale = 1.0, shake = 0.0, warmth = 0.0, coral = 0.0, fade = 0.0

        func toward(_ p: Self, _ fraction: Double) -> Self {
            func mix(_ a: Double, _ b: Double) -> Double { a + (b - a) * fraction }
            return Self(x: mix(x, p.x), y: mix(y, p.y), degrees: mix(degrees, p.degrees),
                        scale: mix(scale, p.scale), ringScale: mix(ringScale, p.ringScale),
                        shake: mix(shake, p.shake), warmth: mix(warmth, p.warmth), coral: mix(coral, p.coral))
        }

        func ink(_ palette: TastoPalette) -> Color {
            palette.accent.mix(with: palette.destructive, by: unit(coral))
                .mix(with: palette.volumeDown, by: unit(warmth))
        }
    }

    let command: MediaCommand
    let targets: [String]
    let showPlay: Bool
    let start: TimeInterval
    private let origin: Pose
    private let waves: [TimeInterval]

    // Sample the interrupted pose once. A burst has at most three live arcs and no chain of old pulses.
    fileprivate init(command: MediaCommand, targets: [String], showPlay: Bool, start: TimeInterval, previous: Self?) {
        self.command = command
        self.targets = targets
        self.showPlay = showPlay
        self.start = start
        origin = previous.map { $0.pose(at: start - $0.start) } ?? Pose()
        if command == .volumeUp || command == .volumeDown {
            let echoes = previous?.command == command ? previous?.waves ?? [] : []
            waves = echoes.filter { start - $0 < 0.415 }.suffix(2) + [start]
        } else {
            waves = []
        }
    }

    func pose(at t: Double, reduceMotion: Bool = false) -> Pose {
        if reduceMotion {
            let amount = pow(sin(.pi * unit(t / 0.15)), 2)
            return Pose(warmth: command == .volumeDown ? amount : 0, coral: command == .mute ? amount : 0,
                        fade: 0.32 * amount)
        }
        func rebound(_ peak: Pose, attack: Double, tail: Double) -> Pose {
            if t <= attack { return origin.toward(peak, out(t / attack)) }
            let u = unit((t - attack) / tail)
            return Pose().toward(peak, exp(-4.8 * u) * cos(7.15 * u) * (1 - u * u))
        }
        switch command {
        case .volumeUp, .volumeDown:
            var pose = rebound(Pose(y: 1.55, ringScale: 0.90), attack: 0.075, tail: 0.245)
            let warmth = command == .volumeDown ? 1.0 : 0.0
            pose.warmth = (origin.warmth + (warmth - origin.warmth) * out(t / 0.042))
                * (1 - ease((t - 0.31) / 0.11))
            return pose
        case .mute:
            let a = Pose(shake: -2, coral: 0.92)
            let b = Pose(shake: 1.64, coral: 1)
            let c = Pose(shake: -0.74, coral: 1)
            let d = Pose(coral: 0.86)
            if t < 0.045 { return origin.toward(a, ease(t / 0.045)) }
            if t < 0.105 { return a.toward(b, ease((t - 0.045) / 0.06)) }
            if t < 0.165 { return b.toward(c, ease((t - 0.105) / 0.06)) }
            if t < 0.235 { return c.toward(d, ease((t - 0.165) / 0.07)) }
            return d.toward(Pose(), ease((t - 0.235) / 0.155))
        case .previousTrack, .nextTrack:
            let direction = command == .previousTrack ? -1.0 : 1.0
            return rebound(Pose(x: direction * 0.38, degrees: direction * 1.2), attack: 0.085, tail: 0.265)
        case .playPause:
            let down = Pose(scale: 0.93, ringScale: 0.956)
            let up = Pose(scale: 1.025, ringScale: 1.02)
            if t < 0.075 { return origin.toward(down, out(t / 0.075)) }
            if t < 0.170 { return down.toward(up, ease((t - 0.075) / 0.095)) }
            return up.toward(Pose(), ease((t - 0.170) / 0.175))
        case .stop, .ejectKeyboardToggle: return Pose()
        }
    }

    struct Wave {
        let radius: Double, rotation: Double, opacity: Double, width: Double
    }

    func volumeWaves(at t: Double) -> [Wave] {
        waves.compactMap { stamp in
            let phase = (t + (start - stamp)) / 0.415
            guard phase >= 0, phase < 1 else { return nil }
            // Both arcs contract. Positive rotation is clockwise in SwiftUI's coordinate space.
            return Wave(radius: 29 - 11.6 * out(phase), rotation: (command == .volumeUp ? 170 : -170) * phase,
                        opacity: ease(phase / 0.13) * (1 - ease((phase - 0.18) / 0.82)), width: 1.3 - 0.72 * phase)
        }
    }
}

// The ring and the unscaled symbol share an event clock. No timeline is mounted at rest.
private struct DevicePulseClock<Content: View>: View {
    let pulse: DeviceCommandPulse?
    @ViewBuilder var draw: (DeviceCommandPulse.Pose, Double?) -> Content
    @Environment(\.accessibilityReduceMotion) private var reduced

    var body: some View {
        if let pulse {
            TimelineView(.animation(minimumInterval: 1.0 / 60)) { _ in
                let age = max(0, ProcessInfo.processInfo.systemUptime - pulse.start)
                draw(pulse.pose(at: age, reduceMotion: reduced), reduced ? nil : age)
            }
        } else {
            draw(.init(), nil)
        }
    }
}

struct DeviceRingCenters: PreferenceKey {
    static let defaultValue: [String: Anchor<CGPoint>] = [:]

    static func reduce(value: inout [String: Anchor<CGPoint>], nextValue: () -> [String: Anchor<CGPoint>]) {
        value.merge(nextValue(), uniquingKeysWith: { _, latest in latest })
    }
}

struct DeviceControlRings: View {
    let centers: DeviceRingCenters.Value
    let targets: [String]
    let selected: String?
    let motion: DeviceCommandMotion
    let palette: TastoPalette
    @Environment(\.accessibilityReduceMotion) private var reduced

    var body: some View {
        GeometryReader { proxy in
            // Preserve the primary view's identity when switching rows or toggling Sync All.
            let primary = selected.flatMap { targets.contains($0) ? $0 : nil } ?? targets.first
            if let primary, let anchor = centers[primary] {
                ring(for: primary)
                    .position(proxy[anchor])
                    .animation(reduced ? nil : .timingCurve(0.2, 0.76, 0.22, 1, duration: 0.30), value: primary)
                    .transition(.identity)
            }
            ForEach(targets, id: \.self) { address in
                if address != primary, let anchor = centers[address] {
                    ring(for: address).position(proxy[anchor]).transition(.opacity)
                }
            }
        }
        .transaction { if reduced { $0.disablesAnimations = true; $0.animation = nil } }
    }

    private func ring(for address: String) -> some View {
        let pulse = motion.pulse(for: address)
        return DevicePulseClock(pulse: pulse) { pose, age in
            Circle()
                .strokeBorder(pose.ink(palette), lineWidth: 1.75)
                .opacity(1 - pose.fade)
                .scaleEffect(pose.ringScale)
                .overlay {
                    if let pulse, let age {
                        Canvas { context, _ in
                            pulse.drawRing(&context, at: age, scale: pose.ringScale, palette: palette)
                        }
                        .frame(width: 68, height: 68)
                    }
                }
                .offset(x: pose.shake)
        }
        .frame(width: 45, height: 45)
        .scaleEffect(0.76)
    }
}

struct DeviceSymbolFeedback: ViewModifier {
    let symbol: String
    let pulse: DeviceCommandPulse?
    let palette: TastoPalette
    let idleColor: Color

    func body(content: Content) -> some View {
        DevicePulseClock(pulse: pulse) { pose, age in
            content
                .foregroundStyle(pulse == nil ? idleColor : pose.ink(palette))
                .overlay {
                    if let pulse, let age, pulse.command == .playPause || pulse.command == .previousTrack || pulse.command == .nextTrack {
                        Canvas { context, _ in
                            pulse.drawScreen(&context, at: age, symbol: symbol, palette: palette)
                        }
                        .frame(width: 28, height: 28)
                    }
                }
                .scaleEffect(pose.scale)
                .rotationEffect(.degrees(pose.degrees))
                .offset(x: pose.x + pose.shake, y: pose.y)
        }
    }
}

private extension DeviceCommandPulse {
    func drawRing(_ ctx: inout GraphicsContext, at t: Double, scale: Double, palette: TastoPalette) {
        func arc(_ radius: Double, _ start: Double, _ length: Double, _ width: Double, _ color: Color) {
            var path = Path()
            path.addArc(center: CGPoint(x: 34, y: 34), radius: radius, startAngle: .degrees(start),
                        endAngle: .degrees(start + length), clockwise: length < 0)
            ctx.stroke(path, with: .color(color), style: StrokeStyle(lineWidth: width, lineCap: .round))
        }
        switch command {
        case .volumeUp, .volumeDown:
            let ink = command == .volumeUp ? palette.accent : palette.volumeDown
            for wave in volumeWaves(at: t) {
                let r = wave.radius
                let circle = Path(ellipseIn: CGRect(x: 34 - r, y: 34 - r, width: 2 * r, height: 2 * r))
                ctx.stroke(circle, with: .color(ink.opacity(0.67 * wave.opacity)), lineWidth: wave.width)
                for start in [2.0, 182.0] {
                    arc(r, start + wave.rotation, 78, 2.6, ink.opacity(0.66 * wave.opacity))
                }
            }
        case .mute:
            let end = 22 + 24 * out(t / 0.145)
            let alpha = 1 - ease((t - 0.205) / 0.155)
            var slash = Path()
            slash.addLines([CGPoint(x: 22, y: 22), CGPoint(x: end, y: end)])
            ctx.stroke(slash, with: .color(palette.destructive.opacity(0.20 * alpha)),
                       style: StrokeStyle(lineWidth: 4, lineCap: .round))
            ctx.stroke(slash, with: .color(palette.destructive.opacity(alpha)),
                       style: StrokeStyle(lineWidth: 1.55, lineCap: .round))
        case .previousTrack, .nextTrack:
            let next = command == .nextTrack
            let progress = unit(t / 0.345)
            let direction = next ? 1.0 : -1.0
            let angle = (next ? 0 : 180) + direction * (-74 + 185 * ease(progress))
            let gleam = palette.accent.mix(with: .white, by: palette.isDark ? 0.28 : 0.32)
            for j in 0..<12 {
                let v = Double(j) / 12
                arc(21.625 * scale, angle - direction * v * 46, -direction * 46 / 12,
                    2.8 * (1 - 0.56 * v), gleam.opacity(sin(.pi * progress) * (1 - v)))
            }
        default: break
        }
    }

    func drawScreen(_ ctx: inout GraphicsContext, at t: Double, symbol: String, palette: TastoPalette) {
        // In the 28 pt canvas leave room for the symbol's bezel, camera and home bar.
        let rect: CGRect
        switch symbol {
        case "ipad": rect = CGRect(x: 8.4, y: 6.2, width: 11.2, height: 14.8)
        case "appletv.fill": rect = CGRect(x: 8, y: 8, width: 12, height: 12)
        case "laptopcomputer": rect = CGRect(x: 6, y: 8, width: 16, height: 10)
        case "applewatch": rect = CGRect(x: 9, y: 9, width: 10, height: 10)
        case "iphone", "iphone.radiowaves.left.and.right": rect = CGRect(x: 10.2, y: 7.3, width: 7.6, height: 13.2)
        default: return
        }
        ctx.clip(to: Path(roundedRect: rect, cornerRadius: 0.8))
        if command == .playPause {
            let ink = palette.accent.opacity(1 - ease((t - 0.06) / 0.24))
            if showPlay {
                var play = Path()
                play.addLines([CGPoint(x: 11.8, y: 10.4), CGPoint(x: 17, y: 14), CGPoint(x: 11.8, y: 17.6)])
                play.closeSubpath()
                ctx.fill(play, with: .color(ink))
            } else {
                for x in [11.7, 15.0] {
                    let bar = CGRect(x: x, y: 10.8, width: 1.5, height: 6.4)
                    ctx.fill(Path(roundedRect: bar, cornerRadius: 0.5), with: .color(ink))
                }
            }
        } else {
            let direction = command == .previousTrack ? -1.0 : 1.0
            let alpha = 1 - ease((t - 0.205) / 0.14)
            for i in 0...1 {
                let x = (Double(i) - ease(t / 0.225)) * direction * (rect.width + 1)
                let card = rect.insetBy(dx: 0.55, dy: 1.75).offsetBy(dx: x, dy: 0)
                let ink = i == 0 ? palette.accentTint.opacity(alpha * 0.53) : palette.accent.opacity(alpha * 0.9)
                ctx.fill(Path(roundedRect: card, cornerRadius: 1.3), with: .color(ink))
                let bar = CGRect(x: card.minX + 1, y: card.maxY - 2.4, width: card.width * 0.54, height: 0.95)
                ctx.fill(Path(roundedRect: bar, cornerRadius: 0.44), with: .color(.white.opacity(alpha * 0.88)))
            }
        }
    }
}
