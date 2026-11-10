import SwiftUI
import QuartzCore

/// The activity pill's voice bars (30 October): five small bars in the theme accent. Ready: a low wave
/// that rocks back and forth; Thinking: lively, like speech; a heartbeat lights them one by one as it
/// loads; Done: green with a wave running left to right; Needs you: red, knocking twice.
/// Moving bars are Core Animation layers with looping keyframes (9 November), so the render server
/// animates them and the app does no work per frame; changing state or colour eases from what is on
/// screen, so it never jumps. Held still (Reduce Motion or the app's Motion setting) they are plain shapes.
struct VoiceBars: View {
    enum Mood: Equatable { case ready, thinking, working(Double?), done, attention }
    var mood: Mood
    var accent: Color
    var height: CGFloat = 18
    var reduceMotion = false
    @Environment(\.accessibilityReduceMotion) private var systemReduceMotion
    @Environment(\.colorScheme) private var scheme
    var body: some View {
        let still = reduceMotion || systemReduceMotion
        let colour = VoiceBarsMotion.colour(mood, accent: accent, dark: scheme == .dark)
        let metrics = VoiceBarsMotion.Metrics(height: height)
        Group {
            if still {
                let target = VoiceBarsMotion.target(mood, time: 0, sinceDone: 0, still: true)
                HStack(spacing: metrics.spacing) {
                    ForEach(0..<5, id: \.self) { index in
                        Capsule().fill(Color(colour)).opacity(target.opacity[index])
                            .frame(width: metrics.barWidth, height: metrics.barHeight(target.heights[index]))
                    }
                }
            } else {
                VoiceBarsLayers(mood: VoiceBarsMotion.shown(mood), colour: colour, metrics: metrics).frame(width: metrics.totalWidth)
            }
        }
        .frame(height: height)
        .accessibilityHidden(true)
    }
}

/// Shapes, colours and the motion of each mood, shared by the still bars and the animated layers.
enum VoiceBarsMotion {
    struct Metrics: Equatable {
        var height: CGFloat
        var barWidth: CGFloat { max(2.5, height * 0.17) }
        var spacing: CGFloat { height * 0.14 }
        var totalWidth: CGFloat { barWidth * 5 + spacing * 4 }
        func barHeight(_ fraction: Double) -> CGFloat { max(2.5, height * fraction) }
    }

    static func colour(_ mood: VoiceBars.Mood, accent: Color, dark: Bool) -> SIMD3<Double> {
        switch mood {
        case .done: return dark ? SIMD3(0.36, 0.82, 0.48) : SIMD3(0.12, 0.62, 0.27)
        case .attention: return dark ? SIMD3(1, 0.42, 0.38) : SIMD3(0.85, 0.19, 0.21)
        default:
            let rgb = NSColor(accent).usingColorSpace(.sRGB) ?? .systemBlue
            return SIMD3(Double(rgb.redComponent), Double(rgb.greenComponent), Double(rgb.blueComponent))
        }
    }

    /// A heartbeat's progress only shows as which bar is lit, so finer progress ticks map to the same
    /// mood. Otherwise every tick restarted the loops and the talking bar paused for the settle.
    static func shown(_ mood: VoiceBars.Mood) -> VoiceBars.Mood {
        guard case .working(let progress?) = mood else { return mood }
        let lit = Int(min(5, max(0, progress * 5)))
        return .working((Double(lit) + 0.5) / 5) // the middle of that bar's range, safe from rounding
    }

    /// How long one bar's motion takes to repeat, or nil when it holds a steady height.
    static func period(_ mood: VoiceBars.Mood, bar: Int) -> Double? {
        switch mood {
        case .ready: return 3.4
        case .thinking, .working(nil): return .pi / thinkingSpeed[bar]
        case .working(let progress?): return bar == Int(min(5, max(0, progress * 5))) ? .pi / 7 : nil
        case .done: return 1.3
        case .attention: return 2.6
        }
    }

    /// Frames per second worth drawing: the slow Ready swell needs fewer than speech or a knock.
    static func frameRate(_ mood: VoiceBars.Mood) -> Float { mood == .ready ? 30 : 60 }

    private static let thinkingSpeed = [7.1, 5.3, 8.2, 6.1, 7.7]

    /// Bar heights (fractions of the full height) and brightness for a mood at a moment.
    static func target(_ mood: VoiceBars.Mood, time t: Double, sinceDone: Double, still: Bool) -> (heights: [Double], opacity: [Double]) {
        let bars = Array(0..<5).map(Double.init)
        func bump(_ x: Double, _ centre: Double, _ width: Double) -> Double { exp(-pow((x - centre) / width, 2)) }
        switch mood {
        case .ready:
            if still { return (Array(repeating: 0.32, count: 5), Array(repeating: 0.8, count: 5)) }
            // A low swell that rocks from end to end and back.
            let phase = (t / 1.7).truncatingRemainder(dividingBy: 2), crest = (1 - abs(phase - 1)) * 4
            let eased = (1 - cos(crest / 4 * .pi)) / 2 * 4 // slows at each end before turning back
            return (bars.map { 0.24 + 0.22 * bump($0, eased, 1.2) }, Array(repeating: 0.8, count: 5))
        case .thinking, .working(nil):
            if still { return ([0.45, 0.75, 1, 0.75, 0.45], Array(repeating: 1, count: 5)) }
            let offset = [0, 1.3, 2.1, 0.7, 2.9]
            return (bars.indices.map { 0.28 + 0.72 * abs(sin(t * thinkingSpeed[$0] + offset[$0])) }, Array(repeating: 1, count: 5))
        case .working(let progress?):
            // Loading: bars light one by one; the one being filled keeps talking.
            let lit = min(5, max(0, progress * 5)), full = Int(lit)
            let heights = bars.indices.map { index -> Double in
                if index < full { return 0.85 }
                if index == full && full < 5 { return still ? 0.6 : 0.35 + 0.5 * abs(sin(t * 7 + Double(index))) }
                return 0.24
            }
            return (heights, bars.indices.map { $0 <= full ? 1 : 0.35 })
        case .done:
            if still { return ([0.4, 0.6, 0.85, 1, 0.7], Array(repeating: 1, count: 5)) }
            // A wave running left to right, over and over while it stays green.
            let crest = (sinceDone / 1.3).truncatingRemainder(dividingBy: 1) * 6.4 - 1
            return (bars.map { 0.3 + 0.62 * bump($0, crest, 0.95) }, Array(repeating: 1, count: 5))
        case .attention:
            if still { return (Array(repeating: 0.8, count: 5), Array(repeating: 1, count: 5)) }
            // Two quick knocks, then a rest.
            let beat = t.truncatingRemainder(dividingBy: 2.6)
            let knock = min(1, bump(beat, 0.18, 0.08) + bump(beat, 0.57, 0.08))
            return (bars.map { 0.3 + (0.6 + 0.04 * $0.truncatingRemainder(dividingBy: 2)) * knock }, Array(repeating: 1, count: 5))
        }
    }
}

/// The moving bars: five capsule layers whose looping keyframes are sampled once per mood change
/// from `VoiceBarsMotion.target`, then left to the render server (nothing runs while the window is hidden).
private struct VoiceBarsLayers: NSViewRepresentable {
    var mood: VoiceBars.Mood
    var colour: SIMD3<Double>
    var metrics: VoiceBarsMotion.Metrics
    func makeNSView(context: Context) -> VoiceBarsLayerView { VoiceBarsLayerView() }
    func updateNSView(_ view: VoiceBarsLayerView, context: Context) { view.show(mood: mood, colour: colour, metrics: metrics) }
}

final class VoiceBarsLayerView: NSView {
    private let bars = (0..<5).map { _ in CALayer() }
    private var mood: VoiceBars.Mood?
    private var colour: SIMD3<Double>?
    private var metrics = VoiceBarsMotion.Metrics(height: 18)
    private var doneStart = CACurrentMediaTime()
    /// Heights ease into a new mood over this long; colour and brightness take a little longer.
    private let moodEase = 0.25, colourEase = 1.3, opacityEase = 0.6

    override init(frame: NSRect) {
        super.init(frame: frame)
        layer = CALayer() // layer-hosting: the bars are ours, AppKit draws nothing here
        wantsLayer = true
        bars.forEach { layer?.addSublayer($0) }
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    #if DEBUG
    /// What Core Animation is showing now (frame and brightness per bar), for the design snapshot's trace.
    var presentedBars: [(frame: CGRect, opacity: Float)] { bars.map { let shown = $0.presentation() ?? $0; return (shown.frame, shown.opacity) } }
    #endif

    override func layout() {
        super.layout()
        place()
    }

    /// Back in a window (a toolbar rebuild, say): start the loops again from the current mood.
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window != nil, mood != nil { animateMood(ease: false) }
    }

    func show(mood next: VoiceBars.Mood, colour nextColour: SIMD3<Double>, metrics nextMetrics: VoiceBarsMotion.Metrics) {
        let resized = nextMetrics != metrics
        metrics = nextMetrics
        if nextColour != colour { setColour(nextColour, ease: colour != nil) }
        if next == .done && mood != .done { doneStart = CACurrentMediaTime() }
        let first = mood == nil
        if next != mood || resized {
            mood = next
            if resized { place() }
            animateMood(ease: !first && !resized)
        }
    }

    private func place() {
        CATransaction.begin(); CATransaction.setDisableActions(true)
        let width = metrics.barWidth, step = width + metrics.spacing
        let left = (bounds.width - metrics.totalWidth) / 2 + width / 2
        for (index, bar) in bars.enumerated() {
            bar.anchorPoint = CGPoint(x: 0.5, y: 0.5)
            bar.cornerRadius = width / 2
            bar.bounds.size.width = width
            bar.position = CGPoint(x: left + step * CGFloat(index), y: bounds.midY)
        }
        CATransaction.commit()
    }

    private func setColour(_ rgb: SIMD3<Double>, ease: Bool) {
        colour = rgb
        let goal = CGColor(srgbRed: rgb.x, green: rgb.y, blue: rgb.z, alpha: 1)
        CATransaction.begin(); CATransaction.setDisableActions(true)
        for bar in bars {
            let from = bar.presentation()?.backgroundColor ?? bar.backgroundColor
            bar.backgroundColor = goal
            bar.removeAnimation(forKey: "colour")
            guard ease, let from else { continue }
            let fade = CABasicAnimation(keyPath: "backgroundColor")
            fade.fromValue = from; fade.toValue = goal; fade.duration = colourEase
            fade.timingFunction = CAMediaTimingFunction(controlPoints: 0.2, 0.7, 0.3, 1)
            bar.add(fade, forKey: "colour")
        }
        CATransaction.commit()
    }

    /// Replaces each bar's loop with the new mood's, easing from the height and brightness on screen.
    private func animateMood(ease: Bool) {
        guard let mood else { return }
        let delay = ease ? moodEase : 0
        let start = CACurrentMediaTime() + delay
        let clock = Date.timeIntervalSinceReferenceDate + delay, sinceDone = start - doneStart
        let rate = VoiceBarsMotion.frameRate(mood)
        func sample(_ offset: Double) -> (heights: [Double], opacity: [Double]) {
            VoiceBarsMotion.target(mood, time: clock + offset, sinceDone: sinceDone + offset, still: false)
        }
        let opening = sample(0)
        CATransaction.begin(); CATransaction.setDisableActions(true)
        for (index, bar) in bars.enumerated() {
            let shown = bar.presentation() ?? bar
            let fromHeight = shown.bounds.height, fromOpacity = shown.opacity
            for key in ["height", "heightEase", "opacity"] { bar.removeAnimation(forKey: key) }
            let height = metrics.barHeight(opening.heights[index]), opacity = Float(opening.opacity[index])
            bar.bounds.size.height = height
            bar.opacity = opacity
            if let period = VoiceBarsMotion.period(mood, bar: index) {
                let steps = max(24, Int(period * 60))
                let loop = CAKeyframeAnimation(keyPath: "bounds.size.height")
                loop.values = (0...steps).map { metrics.barHeight(sample(period * Double($0) / Double(steps)).heights[index]) }
                loop.duration = period
                loop.repeatCount = .infinity
                loop.beginTime = start
                loop.isRemovedOnCompletion = false
                loop.preferredFrameRateRange = CAFrameRateRange(minimum: rate / 2, maximum: rate, preferred: rate)
                bar.add(loop, forKey: "height")
            }
            guard ease else { continue }
            if abs(fromHeight - height) > 0.01 {
                let settle = CABasicAnimation(keyPath: "bounds.size.height")
                settle.fromValue = fromHeight; settle.toValue = height; settle.duration = delay
                settle.timingFunction = CAMediaTimingFunction(name: .easeOut)
                bar.add(settle, forKey: "heightEase")
            }
            if abs(fromOpacity - opacity) > 0.01 {
                let fade = CABasicAnimation(keyPath: "opacity")
                fade.fromValue = fromOpacity; fade.toValue = opacity; fade.duration = opacityEase
                fade.timingFunction = CAMediaTimingFunction(name: .easeOut)
                bar.add(fade, forKey: "opacity")
            }
        }
        CATransaction.commit()
    }
}
