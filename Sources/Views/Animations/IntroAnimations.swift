import SwiftUI

// MARK: - Infinite-Resolution Vector Margin Mark (Exact SVG Paths)

/// Exact first path of `Assets/Brand/margin-mark.svg` (the slanted left loop), normalized to a tight bounding box.
struct MarginLoopShape: Shape {
    func path(in rect: CGRect) -> Path {
        let srcW: CGFloat = 270
        let srcH: CGFloat = 209
        let scale = min(rect.width / srcW, rect.height / srcH)
        let ox = rect.midX - (srcW * scale) / 2
        let oy = rect.midY - (srcH * scale) / 2
        func pt(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
            CGPoint(x: ox + (x - 116) * scale, y: oy + (y - 155) * scale)
        }

        var p = Path()
        p.move(to: pt(192, 196))
        p.addLine(to: pt(138, 306))
        p.addCurve(to: pt(162, 346), control1: pt(126, 330), control2: pt(140, 348))
        p.addCurve(to: pt(198, 314), control1: pt(178, 344), control2: pt(190, 332))
        p.addLine(to: pt(246, 214))
        p.addCurve(to: pt(222, 172), control1: pt(258, 190), control2: pt(244, 170))
        p.addCurve(to: pt(192, 196), control1: pt(206, 174), control2: pt(198, 184))
        p.closeSubpath()
        return p
    }
}

/// Exact second path of `Assets/Brand/margin-mark.svg` (the sweeping right arch), normalized to the same bounding box.
struct MarginArchShape: Shape {
    func path(in rect: CGRect) -> Path {
        let srcW: CGFloat = 270
        let srcH: CGFloat = 209
        let scale = min(rect.width / srcW, rect.height / srcH)
        let ox = rect.midX - (srcW * scale) / 2
        let oy = rect.midY - (srcH * scale) / 2
        func pt(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
            CGPoint(x: ox + (x - 116) * scale, y: oy + (y - 155) * scale)
        }

        var p = Path()
        p.move(to: pt(212, 286))
        p.addCurve(to: pt(262, 296), control1: pt(214, 318), control2: pt(244, 326))
        p.addLine(to: pt(306, 206))
        p.addCurve(to: pt(368, 216), control1: pt(322, 174), control2: pt(368, 176))
        p.addLine(to: pt(368, 328))
        return p
    }
}

/// Infinite-resolution SwiftUI vector view of the Margin trademark mark with optional continuous stroke-drawing progress (`0...1`).
struct MarginMarkView: View {
    var size: CGFloat = 44
    var drawProgress: Double = 1.0
    var color: Color = Theme.ink

    var body: some View {
        let width = size * 1.28
        let height = size
        let strokeWidth = max(2.2, height * (34.0 / 209.0))
        let loopTrim = clamp01(drawProgress / 0.62)
        let archTrim = clamp01((drawProgress - 0.44) / 0.56)

        ZStack {
            MarginLoopShape()
                .trim(from: 0, to: loopTrim)
                .stroke(color, style: StrokeStyle(lineWidth: strokeWidth, lineCap: .round, lineJoin: .round))
            MarginArchShape()
                .trim(from: 0, to: archTrim)
                .stroke(color, style: StrokeStyle(lineWidth: strokeWidth, lineCap: .round, lineJoin: .round))
        }
        .frame(width: width, height: height)
    }
}

// MARK: - Math & Easing Helpers

private func clamp01(_ x: Double) -> Double { min(1, max(0, x)) }

private func progress(_ t: Double, from start: Double, to end: Double) -> Double {
    guard end > start else { return t >= end ? 1 : 0 }
    return clamp01((t - start) / (end - start))
}

private func easeOutCubic(_ x: Double) -> Double {
    let t = clamp01(x)
    return 1 - pow(1 - t, 3)
}

private func easeInOutCubic(_ x: Double) -> Double {
    let t = clamp01(x)
    return t < 0.5 ? 4 * t * t * t : 1 - pow(-2 * t + 2, 3) / 2
}

private func easeOutQuint(_ x: Double) -> Double {
    let t = clamp01(x)
    return 1 - pow(1 - t, 5)
}

/// Gentle spring-like overshoot curve (`0 → 1.08 → 1.0`) for playful color pill pops.
private func easeOutBack(_ x: Double, overshoot: Double = 1.55) -> Double {
    let t = clamp01(x) - 1.0
    return 1.0 + (overshoot + 1.0) * pow(t, 3) + overshoot * pow(t, 2)
}

// MARK: - Full-Window Intro Overlay

struct FullWindowIntroOverlay: View {
    let onFinish: () -> Void

    private let duration: Double = 4.8
    private let reducedMotionDuration: Double = 1.5
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var startDate = Date()
    @State private var completed = false
    @State private var fadingOut = false
    @State private var hovering = false

    init(onFinish: @escaping () -> Void) {
        self.onFinish = onFinish
    }

    var body: some View {
        ZStack {
            Theme.canvas
                .ignoresSafeArea()

            if reduceMotion {
                MarginReducedMotionIntro()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .task {
                        try? await Task.sleep(for: .seconds(reducedMotionDuration))
                        if !Task.isCancelled && !completed {
                            finish()
                        }
                    }
            } else {
                TimelineView(.animation(minimumInterval: 1.0 / 120.0, paused: false)) { timeline in
                    let elapsed = max(0, timeline.date.timeIntervalSince(startDate))
                    let t = min(elapsed, duration)

                    MarginColorPillsIntro(t: t, duration: duration)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .onChange(of: timeline.date) { _, _ in
                            if !completed && elapsed >= duration {
                                completed = true
                                finish()
                            }
                        }
                }
                .onAppear {
                    startDate = Date()
                    completed = false
                }
            }

            VStack {
                HStack {
                    Spacer()
                    Button {
                        finish()
                    } label: {
                        Text("Skip")
                            .font(.system(size: 11.5, weight: .medium))
                            .foregroundStyle(Theme.muted)
                            .padding(.horizontal, 13)
                            .padding(.vertical, 6)
                            .background(Theme.surface, in: Capsule())
                            .overlay(Capsule().stroke(Theme.border, lineWidth: 1))
                    }
                    .buttonStyle(.plain)
                    .opacity(reduceMotion ? (hovering ? 1 : 0.8) : (hovering ? 1 : 0.55))
                    .animation(reduceMotion ? nil : .easeOut(duration: 0.2), value: hovering)
                    .keyboardShortcut(.escape, modifiers: [])
                    .accessibilityLabel("Skip intro")
                }
                .padding(20)
                Spacer()
            }
        }
        .opacity(fadingOut ? 0 : 1)
        .scaleEffect(!reduceMotion && fadingOut ? 1.02 : 1)
        .onHover { hovering = $0 }
    }

    private func finish() {
        guard !fadingOut else { return }
        completed = true
        if reduceMotion {
            withAnimation(.linear(duration: 0.16)) {
                fadingOut = true
            }
            Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(170))
                onFinish()
            }
        } else {
            withAnimation(.easeInOut(duration: 0.38)) {
                fadingOut = true
            }
            Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(390))
                onFinish()
            }
        }
    }
}

private struct MarginReducedMotionIntro: View {
    var body: some View {
        GeometryReader { geo in
            let isFull = geo.size.height > 360
            let tileSize: CGFloat = isFull ? 114 : 76
            let tileCorner: CGFloat = isFull ? 28 : 20
            let markSize: CGFloat = isFull ? 50 : 34
            let titleSize: CGFloat = isFull ? 50 : 32
            let subtitleSize: CGFloat = isFull ? 17 : 13
            let stackSpacing: CGFloat = isFull ? 24 : 16

            ZStack {
                // Static radial wave micro-pill field
                FlowingWaveParticleField(t: 2.15, duration: 4.8, staticFrame: true)
                    .opacity(0.82)

                VStack(spacing: stackSpacing) {
                    ZStack {
                        RoundedRectangle(cornerRadius: tileCorner, style: .continuous)
                            .fill(Theme.card)
                            .frame(width: tileSize, height: tileSize)
                            .shadow(color: .black.opacity(0.09), radius: isFull ? 24 : 14, y: isFull ? 10 : 6)

                        RoundedRectangle(cornerRadius: tileCorner, style: .continuous)
                            .stroke(Theme.borderStrong, lineWidth: isFull ? 1.8 : 1.4)
                            .frame(width: tileSize, height: tileSize)

                        MarginMarkView(size: markSize, drawProgress: 1.0)
                    }

                    VStack(spacing: isFull ? 12 : 8) {
                        Text("Margin")
                            .font(.system(size: titleSize, weight: .bold))
                            .tracking(isFull ? -1.3 : -0.8)
                            .foregroundStyle(Theme.ink)
                        .overlay(alignment: .topTrailing) {
                            MarginBetaPill(isFull: isFull)
                                .alignmentGuide(.trailing) { $0[.leading] - (isFull ? 7 : 5) }
                                .offset(y: isFull ? 5 : 3)
                                .accessibilityHidden(true)
                        }
                        .accessibilityLabel("Margin, beta")

                        Text("No bots. No cloud. Just your meetings.")
                            .font(.system(size: subtitleSize, weight: .medium))
                            .foregroundStyle(Theme.muted)
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .accessibilityElement(children: .combine)
            .accessibilityLabel("Margin, beta. No bots. No cloud. Just your meetings.")
        }
    }
}

// MARK: - Flowing Radial Wave Micro-Pill Field

private struct WaveParticleSpec: Sendable {
    /// Normalized radial coordinate from center (`0.16...1.22` of canvas half-diagonal).
    let rBase: Double
    /// Base polar angle in radians.
    let thetaBase: Double
    /// Subtle per-particle length/thickness multiplier (`0.78...1.26`).
    let sizeScale: Double
    /// Per-particle phase offset for organic cross-wave interference.
    let phaseOffset: Double
    /// Subtle per-particle hue nudge (`-0.03...0.03`) to enrich spectrum depth.
    let hueJitter: Double
}

private struct RGBStop: Sendable {
    let r: Double
    let g: Double
    let b: Double
}

private struct FlowingWaveParticleField: View {
    let t: Double
    let duration: Double
    var staticFrame: Bool = false

    @Environment(\.colorScheme) private var colorScheme

    private static let particleCount = 340

    private static let specs: [WaveParticleSpec] = {
        let goldenAngle = Double.pi * (3.0 - sqrt(5.0))
        var result: [WaveParticleSpec] = []
        result.reserveCapacity(particleCount)

        func hash01(_ seed: UInt64) -> Double {
            var x = seed &* 0x9E3779B97F4A7C15
            x = (x ^ (x >> 30)) &* 0xBF58476D1CE4E5B9
            x = (x ^ (x >> 27)) &* 0x94D049BB133111EB
            x = x ^ (x >> 31)
            return Double(x & 0x00FF_FFFF) / Double(0x0100_0000)
        }

        for i in 0..<particleCount {
            let frac = (Double(i) + 0.5) / Double(particleCount)
            let h1 = hash01(UInt64(i * 4 + 1))
            let h2 = hash01(UInt64(i * 4 + 2))
            let h3 = hash01(UInt64(i * 4 + 3))
            let h4 = hash01(UInt64(i * 4 + 4))

            let rBase = 0.16 + pow(frac, 0.54) * 1.06 + (h1 - 0.5) * 0.045
            let thetaBase = Double(i) * goldenAngle + (h2 - 0.5) * 0.18
            let sizeScale = 0.78 + h3 * 0.48
            let phaseOffset = h4 * Double.pi * 2.0
            let hueJitter = (h1 - 0.5) * 0.055

            result.append(
                WaveParticleSpec(
                    rBase: rBase,
                    thetaBase: thetaBase,
                    sizeScale: sizeScale,
                    phaseOffset: phaseOffset,
                    hueJitter: hueJitter
                )
            )
        }
        return result
    }()

    /// Smooth cyclic spectrum: royal blue -> cobalt -> violet -> magenta/rose -> warm coral/amber -> deep indigo.
    private static let lightStops: [RGBStop] = [
        RGBStop(r: 0.16, g: 0.40, b: 0.96), // Electric royal blue
        RGBStop(r: 0.36, g: 0.35, b: 0.92), // Indigo
        RGBStop(r: 0.56, g: 0.27, b: 0.88), // Vibrant violet
        RGBStop(r: 0.84, g: 0.23, b: 0.52), // Magenta rose
        RGBStop(r: 0.93, g: 0.36, b: 0.26), // Warm coral
        RGBStop(r: 0.93, g: 0.62, b: 0.10), // Luminous amber
        RGBStop(r: 0.44, g: 0.31, b: 0.88), // Deep plum-indigo
    ]

    private static let darkStops: [RGBStop] = [
        RGBStop(r: 0.29, g: 0.56, b: 1.00), // Luminous cobalt blue
        RGBStop(r: 0.49, g: 0.49, b: 0.98), // Bright indigo
        RGBStop(r: 0.68, g: 0.42, b: 0.98), // Electric violet
        RGBStop(r: 0.96, g: 0.36, b: 0.64), // Neon rose
        RGBStop(r: 1.00, g: 0.47, b: 0.36), // Coral glow
        RGBStop(r: 1.00, g: 0.72, b: 0.22), // Warm gold
        RGBStop(r: 0.58, g: 0.44, b: 0.98), // Orchid indigo
    ]

    private func spectrumColor(position: Double, isDark: Bool) -> Color {
        let stops = isDark ? Self.darkStops : Self.lightStops
        let wrapped = position - floor(position)
        let scaled = wrapped * Double(stops.count)
        let idx0 = Int(floor(scaled)) % stops.count
        let idx1 = (idx0 + 1) % stops.count
        let f = scaled - floor(scaled)
        let smoothF = f * f * (3.0 - 2.0 * f)
        let c0 = stops[idx0]
        let c1 = stops[idx1]
        return Color(
            red: c0.r + (c1.r - c0.r) * smoothF,
            green: c0.g + (c1.g - c0.g) * smoothF,
            blue: c0.b + (c1.b - c0.b) * smoothF
        )
    }

    var body: some View {
        let isDark = colorScheme == .dark
        let u = staticFrame ? 2.15 : t
        let wavefront = staticFrame ? 2.0 : easeOutCubic(progress(u, from: 0.03, to: 1.15)) * 1.48
        let exitFrac = staticFrame ? 0.0 : easeInOutCubic(progress(u, from: duration - 0.58, to: duration))

        Canvas { context, size in
            let cx = size.width * 0.5
            let cy = size.height * 0.5
            let halfDiag = hypot(size.width, size.height) * 0.52
            let scaleFactor = min(1.15, max(0.72, min(size.width, size.height) / 760.0))

            // Elliptical legibility halo around the central Margin tile & tagline
            let haloRX = max(175.0, min(size.width * 0.27, 290.0))
            let haloRY = max(135.0, min(size.height * 0.24, 210.0))

            for spec in Self.specs {
                let reveal = staticFrame
                    ? 1.0
                    : easeOutCubic(progress(wavefront - spec.rBase, from: -0.16, to: 0.24))
                guard reveal > 0.005 else { continue }

                // Traveling radial + harmonic wave interference
                let angularWarp = sin(spec.thetaBase * 2.0 - u * 0.92) * 0.95
                    + cos(spec.thetaBase * 3.0 + u * 0.62) * 0.52
                let wavePhase = spec.rBase * 10.2 - u * 2.95 + angularWarp
                let primaryWave = sin(wavePhase)
                let swellWave = sin(spec.rBase * 4.8 + spec.thetaBase * 1.5 - u * 1.65 + spec.phaseOffset)

                let wave = 0.68 * primaryWave + 0.32 * swellWave
                let crest = (wave + 1.0) * 0.5
                let crestRidge = crest * crest

                // Liftoff & continuous fluid undulation
                let liftoffScale = 0.86 + 0.14 * reveal
                let exitDrift = exitFrac * 0.09
                let radialRipple = (wave * 15.0 * Double(scaleFactor)) / max(1.0, Double(halfDiag))
                let rNorm = spec.rBase * liftoffScale + radialRipple + exitDrift

                let tangentialSway = cos(spec.rBase * 6.0 - u * 1.8 + spec.thetaBase * 2.0) * 0.042
                let theta = spec.thetaBase + tangentialSway + u * 0.055

                let x = cx + CGFloat(cos(theta) * rNorm) * halfDiag
                let y = cy + CGFloat(sin(theta) * rNorm) * halfDiag

                // Skip off-screen particles early
                guard x > -24 && x < size.width + 24 && y > -24 && y < size.height + 24 else {
                    continue
                }

                // Softly clear the center behind the Margin card & wordmark
                let ex = Double(x - cx) / Double(haloRX)
                let ey = Double(y - cy) / Double(haloRY)
                let haloDist = hypot(ex, ey)
                let haloMask = easeOutCubic(progress(haloDist, from: 0.68, to: 1.24))
                guard haloMask > 0.01 else { continue }

                // Dash angle aligns radially with a smooth wave-slope tilt
                let waveSlope = cos(wavePhase) * 0.28 + swellWave * 0.14
                let dashAngle = theta + waveSlope

                // Wave crests stretch into crisp capsule dashes; troughs contract into fine dots
                let energy = clamp01(crestRidge)
                let dashLength = CGFloat((1.4 + energy * 9.8) * spec.sizeScale) * scaleFactor
                let thickness = CGFloat((1.65 + energy * 1.45) * spec.sizeScale) * scaleFactor
                let halfLen = dashLength * 0.5

                let cosA = CGFloat(cos(dashAngle))
                let sinA = CGFloat(sin(dashAngle))
                let p1 = CGPoint(x: x - cosA * halfLen, y: y - sinA * halfLen)
                let p2 = CGPoint(x: x + cosA * halfLen, y: y + sinA * halfLen)

                // Smooth angular + wave-modulated color spectrum
                let huePos = (theta / (Double.pi * 2.0)) + 0.62 + wave * 0.055 + u * 0.025 + spec.hueJitter
                let baseAlpha = isDark
                    ? (0.28 + energy * 0.68)
                    : (0.26 + energy * 0.66)
                let alpha = baseAlpha * reveal * haloMask * (1.0 - exitFrac * 0.9)
                guard alpha > 0.015 else { continue }

                var segment = Path()
                segment.move(to: p1)
                segment.addLine(to: p2)

                context.stroke(
                    segment,
                    with: .color(spectrumColor(position: huePos, isDark: isDark).opacity(alpha)),
                    style: StrokeStyle(lineWidth: thickness, lineCap: .round)
                )
            }
        }
        .allowsHitTesting(false)
    }
}

// MARK: - Rotating Sunburst Spinner + Joyful Color-Pill Intro

private struct SunburstSpinner: View {
    let angle: Double
    let size: CGFloat

    var body: some View {
        ZStack {
            ForEach(0..<8, id: \.self) { i in
                Capsule()
                    .fill(Theme.ink.opacity(0.85))
                    .frame(width: max(1.4, size * 0.11), height: size * 0.28)
                    .offset(y: -size * 0.34)
                    .rotationEffect(.degrees(Double(i) * 45))
            }
        }
        .frame(width: size, height: size)
        .rotationEffect(.degrees(angle))
    }
}

private struct MarginColorPillsIntro: View {
    let t: Double
    let duration: Double

    private let phrase1 = "Private by design. Always on your Mac."
    private let phrase2 = "Think in the margin. Remember everything."

    private var typedPhrase: String {
        if t < 1.35 {
            return ""
        } else if t < 2.25 {
            let frac = progress(t, from: 1.35, to: 2.25)
            return String(phrase1.prefix(Int(round(Double(phrase1.count) * frac))))
        } else if t < 2.80 {
            return phrase1
        } else if t < 3.20 {
            let frac = 1.0 - progress(t, from: 2.80, to: 3.20)
            return String(phrase1.prefix(Int(round(Double(phrase1.count) * frac))))
        } else if t < 4.15 {
            let frac = progress(t, from: 3.25, to: 4.15)
            return String(phrase2.prefix(Int(round(Double(phrase2.count) * frac))))
        } else {
            return phrase2
        }
    }

    var body: some View {
        let tilePop = easeOutBack(progress(t, from: 0.06, to: 0.72), overshoot: 1.25)
        let tileOpacity = easeOutCubic(progress(t, from: 0.06, to: 0.40))
        let markDraw = easeInOutCubic(progress(t, from: 0.28, to: 1.18))
        let wordIn = easeOutQuint(progress(t, from: 0.78, to: 1.48))
        let typerIn = easeOutCubic(progress(t, from: 1.25, to: 1.65))
        let isTyping = (t >= 1.35 && t <= 2.25) || (t >= 2.80 && t <= 4.15)
        let cursorBlink = Int(t * 4) % 2 == 0
        let spinAngle = (t >= 1.25 ? (min(t, 4.45) - 1.25) * 95.0 : 0.0)

        GeometryReader { geo in
            let isFull = geo.size.height > 360
            let tileSize: CGFloat = isFull ? 114 : 76
            let tileCorner: CGFloat = isFull ? 28 : 20
            let markSize: CGFloat = isFull ? 50 : 34
            let titleSize: CGFloat = isFull ? 52 : 34
            let typerSize: CGFloat = isFull ? 17.5 : 13
            let spinnerSize: CGFloat = isFull ? 17 : 13
            let cursorHeight: CGFloat = isFull ? 20 : 15
            let stackSpacing: CGFloat = isFull ? 24 : 16

            ZStack {
                // Flowing radial wave micro-pill field
                FlowingWaveParticleField(t: t, duration: duration)

                VStack(spacing: stackSpacing) {
                    ZStack {
                        RoundedRectangle(cornerRadius: tileCorner, style: .continuous)
                            .fill(Theme.card)
                            .frame(width: tileSize, height: tileSize)
                            .shadow(color: .black.opacity(0.09 * tileOpacity), radius: isFull ? 24 : 14, y: isFull ? 10 : 6)

                        RoundedRectangle(cornerRadius: tileCorner, style: .continuous)
                            .stroke(Theme.borderStrong, lineWidth: isFull ? 1.6 : 1.3)
                            .frame(width: tileSize, height: tileSize)

                        MarginMarkView(size: markSize, drawProgress: markDraw)
                    }
                    .scaleEffect(max(0.01, CGFloat(tilePop)))
                    .opacity(tileOpacity)

                    VStack(spacing: isFull ? 14 : 9) {
                        Text("Margin")
                            .font(.system(size: titleSize, weight: .bold))
                            .tracking((isFull ? 6.0 : 4.0) * (1 - wordIn) - (isFull ? 1.3 : 0.8) * wordIn)
                            .foregroundStyle(Theme.ink)
                        .overlay(alignment: .topTrailing) {
                            MarginBetaPill(isFull: isFull)
                                .alignmentGuide(.trailing) { $0[.leading] - (isFull ? 7 : 5) }
                                .offset(y: isFull ? 5 : 3)
                                .accessibilityHidden(true)
                        }
                        .accessibilityLabel("Margin, beta")
                        .opacity(wordIn)
                        .offset(y: (1 - wordIn) * (isFull ? 14 : 9))

                        HStack(spacing: isFull ? 9 : 6) {
                            SunburstSpinner(angle: spinAngle, size: spinnerSize)
                            HStack(spacing: 1.5) {
                                Text(typedPhrase)
                                    .font(.system(size: typerSize, weight: .medium))
                                    .tracking(-0.2)
                                    .foregroundStyle(Theme.muted)
                                Rectangle()
                                    .fill(Theme.ink)
                                    .frame(width: isFull ? 1.8 : 1.4, height: cursorHeight)
                                    .opacity(isTyping || cursorBlink ? 0.9 : 0)
                            }
                        }
                        .frame(height: cursorHeight + 4)
                        .opacity(typerIn)
                        .offset(y: (1 - typerIn) * 6)
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }
}

struct MarginBetaPill: View {
    var isFull: Bool = false

    var body: some View {
        Text("BETA")
            .font(.system(size: isFull ? 9.5 : 8, weight: .bold, design: .rounded))
            .tracking(0.9)
            .foregroundStyle(Theme.ink.opacity(0.75))
            .padding(.horizontal, isFull ? 8 : 6.5)
            .padding(.vertical, isFull ? 4 : 3)
            .background(Theme.card, in: Capsule())
            .overlay(Capsule().strokeBorder(Theme.borderStrong, lineWidth: 1))
            .shadow(color: .black.opacity(0.06), radius: isFull ? 6 : 4, y: isFull ? 2 : 1)
            .fixedSize()
    }
}
