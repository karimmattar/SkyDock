import AppKit
import QuartzCore
import SwiftUI
import SkyDockKit

// MARK: - Leading / trailing renderers for live activities

struct ActivityLeadingView: View {
    let leading: ActivityLeading
    var size: CGFloat = 20

    var body: some View {
        switch leading {
        case .symbol(let name, let color):
            Image(systemName: name)
                .font(.system(size: size * 0.78, weight: .semibold))
                .foregroundStyle(color)
                .frame(width: size, height: size)
        case .artwork(let image, let fallback):
            Group {
                if let image {
                    Image(nsImage: image).resizable().aspectRatio(contentMode: .fill)
                } else {
                    ZStack {
                        Color.islandCard
                        Image(systemName: fallback).font(.system(size: size * 0.5)).foregroundStyle(Color.islandSecondary)
                    }
                }
            }
            .frame(width: size, height: size)
            .clipShape(RoundedRectangle(cornerRadius: size * 0.24, style: .continuous))
        case .agent(let kind):
            AgentIcon(kind: kind, size: size)
        case .image(let image):
            Image(nsImage: image).resizable().aspectRatio(contentMode: .fit)
                .frame(width: size, height: size)
                .clipShape(RoundedRectangle(cornerRadius: size * 0.22, style: .continuous))
        case .providers(let badges):
            ProviderBadgeRow(badges: badges, size: size)
        }
    }
}

struct ActivityTrailingView: View {
    let trailing: ActivityTrailing
    var size: CGFloat = 20

    var body: some View {
        switch trailing {
        case .none:
            EmptyView()
        case .text(let text, let color):
            Text(text)
                .font(.callout.weight(.medium))
                .monospacedDigit()
                .foregroundStyle(color)
                .lineLimit(1)
                .minimumScaleFactor(0.7)
        case .countdown(let end, let paused, let color):
            Group {
                if let paused {
                    Text(Format.clock(paused))
                } else if let end, end > Date() {
                    Text(timerInterval: Date()...end, countsDown: true)
                } else {
                    Text("0:00")
                }
            }
            .font(.body.weight(.medium))
            .monospacedDigit()
            .foregroundStyle(color)
            .lineLimit(1)
            .minimumScaleFactor(0.7)
            .frame(minWidth: 34, alignment: .trailing)
        case .elapsed(let since, let color):
            Text(since, style: .timer)
                .font(.body.weight(.medium))
                .monospacedDigit()
                .foregroundStyle(color)
                .lineLimit(1)
                .minimumScaleFactor(0.7)
                .frame(minWidth: 34, alignment: .trailing)
        case .audioBars(let playing, let color):
            AudioBarsView(playing: playing, color: NSColor(color))
                .frame(width: size * 0.9, height: size * 0.7)
        case .spinner(let color):
            SpinnerView(color: NSColor(color))
                .frame(width: size * 0.8, height: size * 0.8)
        case .progress(let value, let color):
            ProgressRing(value: value, color: color, lineWidth: 2.6)
                .frame(width: size * 0.8, height: size * 0.8)
        case .level(let value, let color):
            LevelBar(value: value, color: color)
                .frame(width: 52, height: 5)
        case .status(let success):
            Image(systemName: success ? "checkmark.circle.fill" : "xmark.circle.fill")
                .font(.system(size: size * 0.75, weight: .semibold))
                .foregroundStyle(success ? Color.success : Color.failure)
        case .attention(let color):
            PulsingDot(color: color)
                .frame(width: 9, height: 9)
        case .counts(let running, let waiting):
            HubCountsView(running: running, waiting: waiting)
        }
    }
}

// MARK: - Core Animation driven indicators (no per-frame work in the app process)

/// Reduce Motion for AppKit views, and a way to hear when it changes.
enum SystemMotion {
    static var reduced: Bool { DS.Motion.reduceMotion }

    /// Calls `body` on the main thread whenever accessibility display options change.
    static func observe(_ body: @escaping () -> Void) -> NSObjectProtocol {
        NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification, object: nil, queue: .main) { _ in body() }
    }
}

/// Four bars bouncing like an equalizer. Animations run in the render server.
struct AudioBarsView: NSViewRepresentable {
    var playing: Bool
    var color: NSColor

    func makeNSView(context: Context) -> AudioBarsNSView { AudioBarsNSView() }

    func updateNSView(_ view: AudioBarsNSView, context: Context) {
        view.update(playing: playing, color: color)
    }
}

final class AudioBarsNSView: NSView {
    private var bars: [CALayer] = []
    private var isPlaying: Bool?
    private var motionObserver: NSObjectProtocol?
    private static let durations: [CFTimeInterval] = [0.42, 0.31, 0.47, 0.36]
    private static let idleScales: [CGFloat] = [0.35, 0.55, 0.3, 0.45]
    /// With Reduce Motion the bars stand still, taller than when paused, so playing still shows.
    private static let stillPlayingScales: [CGFloat] = [0.6, 0.95, 0.5, 0.8]

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        for _ in 0..<4 {
            let bar = CALayer()
            bar.anchorPoint = CGPoint(x: 0.5, y: 0)
            layer?.addSublayer(bar)
            bars.append(bar)
        }
        motionObserver = SystemMotion.observe { [weak self] in self?.applyMotion() }
    }

    deinit {
        if let motionObserver { NSWorkspace.shared.notificationCenter.removeObserver(motionObserver) }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override var isFlipped: Bool { false }

    override func layout() {
        super.layout()
        let count = CGFloat(bars.count)
        let gap = bounds.width * 0.12
        let width = (bounds.width - gap * (count - 1)) / count
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for (i, bar) in bars.enumerated() {
            bar.bounds = CGRect(x: 0, y: 0, width: width, height: bounds.height)
            bar.position = CGPoint(x: CGFloat(i) * (width + gap) + width / 2, y: 0)
            bar.cornerRadius = width / 2
        }
        CATransaction.commit()
    }

    func update(playing: Bool, color: NSColor) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        bars.forEach { $0.backgroundColor = color.cgColor }
        CATransaction.commit()
        guard playing != isPlaying else { return }
        isPlaying = playing
        applyMotion()
    }

    private func applyMotion() {
        let playing = isPlaying ?? false
        let still = SystemMotion.reduced
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        for (i, bar) in bars.enumerated() {
            bar.removeAllAnimations()
            if playing && still {
                bar.transform = CATransform3DMakeScale(1, Self.stillPlayingScales[i], 1)
            } else if playing {
                bar.transform = CATransform3DIdentity
                let animation = CABasicAnimation(keyPath: "transform.scale.y")
                animation.fromValue = 0.22
                animation.toValue = 1.0
                animation.duration = Self.durations[i]
                animation.autoreverses = true
                animation.repeatCount = .infinity
                animation.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
                animation.timeOffset = Double(i) * 0.13
                bar.add(animation, forKey: "bounce")
            } else {
                bar.transform = CATransform3DMakeScale(1, Self.idleScales[i], 1)
            }
        }
    }
}

/// AffectUI's spinner: eight rays that light up and fade in turn. The render server animates it.
struct SpinnerView: NSViewRepresentable {
    var color: NSColor

    func makeNSView(context: Context) -> SpinnerNSView { SpinnerNSView() }
    func updateNSView(_ view: SpinnerNSView, context: Context) { view.color = color }
}

final class SpinnerNSView: NSView {
    private static let rays = 8
    private static let period: CFTimeInterval = 0.8
    private static let faintest: Float = 0.16
    private var layers: [CALayer] = []
    private var motionObserver: NSObjectProtocol?
    var color: NSColor = .white { didSet { applyColor() } }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        for _ in 0..<Self.rays {
            let ray = CALayer()
            layer?.addSublayer(ray)
            layers.append(ray)
        }
        applyColor()
        motionObserver = SystemMotion.observe { [weak self] in
            self?.layers.forEach { $0.removeAllAnimations() }
            self?.needsLayout = true
        }
    }

    deinit {
        if let motionObserver { NSWorkspace.shared.notificationCenter.removeObserver(motionObserver) }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        applyColor()
    }

    private func applyColor() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        effectiveAppearance.performAsCurrentDrawingAppearance {
            layers.forEach { $0.backgroundColor = color.cgColor }
        }
        CATransaction.commit()
    }

    override func layout() {
        super.layout()
        let side = min(bounds.width, bounds.height)
        let length = side * 0.27, width = max(side * 0.115, 1.2)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        for (index, ray) in layers.enumerated() {
            let angle = CGFloat(index) / CGFloat(Self.rays) * 2 * .pi
            ray.bounds = CGRect(x: 0, y: 0, width: width, height: length)
            ray.cornerRadius = width / 2
            let distance = side / 2 - length / 2
            // Clockwise from the top; AppKit's y axis points up.
            ray.position = CGPoint(x: bounds.midX + sin(angle) * distance, y: bounds.midY + cos(angle) * distance)
            ray.transform = CATransform3DMakeRotation(-angle, 0, 0, 1)
            let turn = Float(index) / Float(Self.rays)
            ray.opacity = Self.faintest + (1 - Self.faintest) * turn
            guard ray.animation(forKey: "ray") == nil else { continue }
            let fade = CABasicAnimation(keyPath: "opacity")
            fade.repeatCount = .infinity
            if SystemMotion.reduced {
                // Reduce Motion: the whole mark breathes gently, nothing turns.
                fade.fromValue = 0.9
                fade.toValue = 0.35
                fade.duration = 1.1
                fade.autoreverses = true
                fade.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            } else {
                fade.fromValue = 1
                fade.toValue = Self.faintest
                fade.duration = Self.period
                fade.timeOffset = Self.period * Double(1 - turn)
            }
            ray.add(fade, forKey: "ray")
        }
    }
}

/// An arc that travels around an icon while its owner works.
struct RingSpinnerView: NSViewRepresentable {
    var color: NSColor

    func makeNSView(context: Context) -> RingSpinnerNSView { RingSpinnerNSView() }
    func updateNSView(_ view: RingSpinnerNSView, context: Context) { view.color = color }
}

final class RingSpinnerNSView: NSView {
    private let arc = CAShapeLayer()
    private var motionObserver: NSObjectProtocol?
    var color: NSColor = .white { didSet { arc.strokeColor = color.cgColor } }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        arc.fillColor = nil
        arc.lineWidth = 1.6
        arc.lineCap = .round
        arc.strokeStart = 0
        arc.strokeEnd = 0.3
        arc.strokeColor = color.cgColor
        layer?.addSublayer(arc)
        motionObserver = SystemMotion.observe { [weak self] in
            self?.arc.removeAllAnimations()
            self?.needsLayout = true
        }
    }

    deinit {
        if let motionObserver { NSWorkspace.shared.notificationCenter.removeObserver(motionObserver) }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        arc.frame = bounds
        let inset = arc.lineWidth / 2 + 0.5
        arc.path = CGPath(ellipseIn: bounds.insetBy(dx: inset, dy: inset), transform: nil)
        CATransaction.commit()
        if arc.animation(forKey: "spin") == nil {
            let spin: CABasicAnimation
            if SystemMotion.reduced {
                // Reduce Motion: a gentle fade says "working" without anything turning.
                spin = CABasicAnimation(keyPath: "opacity")
                spin.fromValue = 1
                spin.toValue = 0.35
                spin.duration = 1.1
                spin.autoreverses = true
                spin.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            } else {
                spin = CABasicAnimation(keyPath: "transform.rotation.z")
                spin.fromValue = 0
                spin.toValue = -Double.pi * 2
                spin.duration = 0.9
            }
            spin.repeatCount = .infinity
            arc.add(spin, forKey: "spin")
        }
    }
}

/// A dot that sends out a soft ring: something is live or waits for you.
struct PulsingDot: View {
    let color: Color
    @State private var pulse = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Circle()
            .fill(color)
            .background(Circle().fill(color.opacity(0.45)).scaleEffect(pulse ? 2.4 : 1).opacity(pulse ? 0 : 1))
            .onAppear {
                // With Reduce Motion the dot stays still; its color already says "needs you".
                guard !reduceMotion else { return }
                withAnimation(.easeOut(duration: 1.8).repeatForever(autoreverses: false)) { pulse = true }
            }
    }
}

struct ProgressRing: View {
    let value: Double
    let color: Color
    var lineWidth: CGFloat = 3

    var body: some View {
        ZStack {
            Circle().stroke(Color.islandSeparator, lineWidth: lineWidth)
            Circle()
                .trim(from: 0, to: max(0.001, min(value, 1)))
                .stroke(color, style: StrokeStyle(lineWidth: lineWidth, lineCap: .round))
                .rotationEffect(.degrees(-90))
                .animation(DS.Motion.settle, value: value)
        }
    }
}

struct LevelBar: View {
    let value: Double
    let color: Color

    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .leading) {
                Capsule().fill(Color.islandCardHover)
                Capsule().fill(color)
                    .frame(width: max(geo.size.height, geo.size.width * CGFloat(min(max(value, 0), 1))))
                    .animation(.spring(response: 0.25, dampingFraction: 0.9), value: value)
            }
        }
    }
}

/// Small sparkline for CPU / network history.
struct Sparkline: View {
    let values: [Double]
    let color: Color
    var maxValue: Double? = nil

    var body: some View {
        GeometryReader { geo in
            let top = max(maxValue ?? (values.max() ?? 1), 0.0001)
            let points = values.enumerated().map { index, value -> CGPoint in
                let x = values.count > 1 ? geo.size.width * CGFloat(index) / CGFloat(values.count - 1) : 0
                let y = geo.size.height * (1 - CGFloat(min(value / top, 1)))
                return CGPoint(x: x, y: y)
            }
            ZStack {
                if points.count > 1 {
                    Path { path in
                        path.move(to: CGPoint(x: points[0].x, y: geo.size.height))
                        points.forEach { path.addLine(to: $0) }
                        path.addLine(to: CGPoint(x: points.last!.x, y: geo.size.height))
                        path.closeSubpath()
                    }
                    .fill(LinearGradient(colors: [color.opacity(0.26), color.opacity(0)], startPoint: .top, endPoint: .bottom))
                    Path { path in
                        path.addLines(points)
                    }
                    .stroke(color, style: StrokeStyle(lineWidth: 1.5, lineCap: .round, lineJoin: .round))
                }
            }
        }
    }
}

// MARK: - Buttons & containers

/// The island's buttons. Plain ones only show a wash on hover; `kind` gives a button a body:
/// solid near-white for the main action, a hairline chip for the others, a red wash for one that
/// stops or removes something.
struct IslandButtonStyle: ButtonStyle {
    enum Kind { case plain, secondary, primary, danger }

    var padding: CGFloat = 6
    var cornerRadius: CGFloat = DS.Radius.control
    var kind: Kind = .plain

    func makeBody(configuration: Configuration) -> some View {
        IslandButtonBody(configuration: configuration, padding: padding, cornerRadius: cornerRadius, kind: kind)
    }

    private struct IslandButtonBody: View {
        let configuration: ButtonStyleConfiguration
        let padding: CGFloat
        let cornerRadius: CGFloat
        let kind: Kind
        @State private var hovering = false
        @Environment(\.isEnabled) private var isEnabled
        @Environment(\.accessibilityReduceMotion) private var reduceMotion

        private var fill: Color {
            let pressed = configuration.isPressed
            switch kind {
            case .plain: return pressed ? .islandPressed : hovering ? .islandFill : .clear
            case .secondary: return pressed ? .islandPressed : hovering ? .islandCardHover : .islandCard
            case .primary: return .white.opacity(pressed ? 0.76 : hovering ? 0.84 : 0.94)
            case .danger: return Color.failure.opacity(pressed ? 0.34 : hovering ? 0.27 : 0.18)
            }
        }

        var body: some View {
            let shape = RoundedRectangle.continuous(cornerRadius)
            configuration.label
                .padding(padding)
                .background(shape.fill(fill))
                .overlay {
                    if kind == .secondary { shape.strokeBorder(Color.islandCardEdge, lineWidth: 1).allowsHitTesting(false) }
                }
                .contentShape(shape)
                .scaleEffect(configuration.isPressed && !reduceMotion ? 0.97 : 1)
                .opacity(isEnabled ? 1 : 0.4)
                .animation(DS.Motion.hover, value: hovering)
                .animation(DS.Motion.press, value: configuration.isPressed)
                .onHover { hovering = isEnabled && $0 }
        }
    }
}

extension IslandButtonStyle.Kind {
    /// The label's color on this kind of button.
    var label: Color {
        switch self {
        case .plain, .secondary: return .islandPrimary
        case .primary: return Color(hex: 0x161618)
        case .danger: return .failure
        }
    }
}

struct IconButton: View {
    let symbol: String
    var size: CGFloat = 13
    var tint: Color = .islandSecondary
    var help: String? = nil
    /// The hover highlight's corner radius. Pass a large value for a round button.
    var cornerRadius: CGFloat = DS.Radius.control - 1
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: size, weight: .semibold))
                .foregroundStyle(tint)
                .frame(width: size + 8, height: size + 8)
        }
        .buttonStyle(IslandButtonStyle(padding: 3, cornerRadius: cornerRadius))
        .help(help ?? "")
        .accessibilityLabel(help ?? symbol)
    }
}

/// A labelled button in the island: a hairline chip, or solid near-white for a view's one main
/// action (`.primary`), or a red wash for one that stops or removes something (`.danger`).
struct PillButton: View {
    let title: String
    var symbol: String? = nil
    var kind: IslandButtonStyle.Kind = .secondary
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: DS.Space.xs) {
                if let symbol { Image(systemName: symbol).font(.system(size: 10, weight: .semibold)) }
                Text(title).font(.subheadline.weight(.medium)).lineLimit(1)
            }
            .foregroundStyle(kind.label)
            .padding(.horizontal, DS.Space.xs)
        }
        .buttonStyle(IslandButtonStyle(padding: 5, cornerRadius: 7, kind: kind))
    }
}

struct Card<Content: View>: View {
    var padding: CGFloat = 10
    @ViewBuilder var content: () -> Content

    var body: some View {
        content()
            .padding(padding)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .islandCard()
    }
}

extension View {
    /// The island's card surface: a soft fill with a hairline edge. The default radius is
    /// concentric with the open island's corners; anything that sits beside a card should
    /// use the same radius, so a row of tiles and cards reads as one set.
    func islandCard(cornerRadius: CGFloat = DS.Radius.card, highlighted: Bool = false) -> some View {
        background(RoundedRectangle.continuous(cornerRadius).fill(highlighted ? Color.islandCardHover : Color.islandCard))
            .overlay(RoundedRectangle.continuous(cornerRadius).strokeBorder(Color.islandCardEdge, lineWidth: 1))
    }
}

struct SectionLabel: View {
    let title: String
    var symbol: String? = nil
    var trailing: AnyView? = nil

    var body: some View {
        HStack(spacing: DS.Space.xs) {
            if let symbol { Image(systemName: symbol).font(.caption.weight(.semibold)) }
            Text(title).font(.caption.weight(.medium))
            Spacer(minLength: 0)
            if let trailing { trailing }
        }
        .foregroundStyle(Color.islandSecondary)
        .accessibilityAddTraits(.isHeader)
    }
}

/// Friendly empty state used by every tab.
struct EmptyStateView: View {
    let symbol: String
    let title: String
    var message: String? = nil
    var actionTitle: String? = nil
    var action: (() -> Void)? = nil

    var body: some View {
        VStack(spacing: 6) {
            Image(systemName: symbol)
                .font(.system(size: 15, weight: .medium))
                .foregroundStyle(Color.islandSecondary)
                .frame(width: 34, height: 34)
                .islandCard(cornerRadius: 10)
                .padding(.bottom, 2)
                .accessibilityHidden(true)
            Text(title).font(.body.weight(.medium)).foregroundStyle(Color.islandPrimary)
            if let message {
                Text(message)
                    .font(.subheadline)
                    .foregroundStyle(Color.islandTertiary)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: 320)
            }
            if let actionTitle, let action {
                PillButton(title: actionTitle, kind: .primary, action: action).padding(.top, 4)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// Search field styled for the dark island.
struct IslandSearchField: View {
    let placeholder: String
    @Binding var text: String

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass").font(.subheadline.weight(.semibold)).foregroundStyle(Color.islandTertiary)
            TextField(placeholder, text: $text)
                .textFieldStyle(.plain)
                .font(.callout)
                .foregroundStyle(Color.islandPrimary)
            if !text.isEmpty {
                Button { text = "" } label: {
                    Image(systemName: "xmark.circle.fill").font(.subheadline).foregroundStyle(Color.islandTertiary)
                        .frame(width: 24, height: 24)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .padding(.vertical, -6)
                .help("Clear")
                .accessibilityLabel("Clear search")
            }
        }
        .padding(.horizontal, 9)
        .padding(.vertical, 5)
        .islandCard(cornerRadius: DS.Radius.control)
    }
}

/// Wraps a horizontally scrolling row that fades at the edges.
struct FadingScrollRow<Content: View>: View {
    @ViewBuilder var content: () -> Content

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            content().padding(.horizontal, 2)
        }
        .mask(
            LinearGradient(stops: [.init(color: .clear, location: 0), .init(color: .black, location: 0.03),
                                   .init(color: .black, location: 0.97), .init(color: .clear, location: 1)],
                           startPoint: .leading, endPoint: .trailing)
        )
    }
}

extension View {
    /// Applies a modifier only on macOS 14+ where the API exists.
    @ViewBuilder
    func scrollBounceDisabled() -> some View {
        if #available(macOS 13.3, *) {
            self.scrollBounceBehavior(.basedOnSize)
        } else {
            self
        }
    }
}

extension View {
    /// Fades the bottom edge of a scrolling list so a cut-off row reads as "scroll for more".
    func scrollEdgeFade() -> some View {
        mask(LinearGradient(stops: [.init(color: .black, location: 0),
                                    .init(color: .black, location: 0.86),
                                    .init(color: .black.opacity(0.15), location: 1)],
                            startPoint: .top, endPoint: .bottom))
    }
}
