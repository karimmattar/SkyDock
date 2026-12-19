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
                .font(.system(.callout, design: .rounded).weight(.semibold))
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
            .font(.system(.body, design: .rounded).weight(.semibold))
            .monospacedDigit()
            .foregroundStyle(color)
            .lineLimit(1)
            .minimumScaleFactor(0.7)
            .frame(minWidth: 34, alignment: .trailing)
        case .elapsed(let since, let color):
            Text(since, style: .timer)
                .font(.system(.body, design: .rounded).weight(.semibold))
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

struct SpinnerView: NSViewRepresentable {
    var color: NSColor

    func makeNSView(context: Context) -> SpinnerNSView { SpinnerNSView() }
    func updateNSView(_ view: SpinnerNSView, context: Context) { view.color = color }
}

final class SpinnerNSView: NSView {
    private let arc = CAShapeLayer()
    private var motionObserver: NSObjectProtocol?
    var color: NSColor = .white { didSet { arc.strokeColor = color.cgColor } }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        arc.fillColor = nil
        arc.lineWidth = 2.4
        arc.lineCap = .round
        arc.strokeStart = 0
        arc.strokeEnd = 0.72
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

struct PulsingDot: View {
    let color: Color
    @State private var pulse = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Circle()
            .fill(color)
            .overlay(Circle().stroke(color.opacity(0.6), lineWidth: 2).scaleEffect(pulse ? 2.2 : 1).opacity(pulse ? 0 : 1))
            .onAppear {
                // With Reduce Motion the dot stays still; its color already says "needs you".
                guard !reduceMotion else { return }
                withAnimation(.easeOut(duration: 1.2).repeatForever(autoreverses: false)) { pulse = true }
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
                .animation(.easeOut(duration: 0.3), value: value)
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
                    .fill(LinearGradient(colors: [color.opacity(0.35), color.opacity(0.02)], startPoint: .top, endPoint: .bottom))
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

/// Plain island button with a soft hover highlight.
struct IslandButtonStyle: ButtonStyle {
    var padding: CGFloat = 6
    var cornerRadius: CGFloat = DS.Radius.control
    var prominent = false
    var tint: Color = .white
    /// Scales the prominent fill: 1 for tinted buttons, lower for the neutral gray ones.
    var fillStrength: Double = 1

    func makeBody(configuration: Configuration) -> some View {
        IslandButtonBody(configuration: configuration, padding: padding, cornerRadius: cornerRadius,
                         prominent: prominent, tint: tint, fillStrength: fillStrength)
    }

    private struct IslandButtonBody: View {
        let configuration: ButtonStyleConfiguration
        let padding: CGFloat
        let cornerRadius: CGFloat
        let prominent: Bool
        let tint: Color
        let fillStrength: Double
        @State private var hovering = false
        @Environment(\.isEnabled) private var isEnabled
        @Environment(\.accessibilityReduceMotion) private var reduceMotion

        var body: some View {
            configuration.label
                .padding(padding)
                .background(
                    RoundedRectangle.continuous(cornerRadius)
                        .fill(prominent ? tint.opacity((configuration.isPressed ? 0.42 : (hovering ? 0.34 : 0.24)) * fillStrength)
                              : (configuration.isPressed ? Color.islandPressed : (hovering ? Color.islandFill : Color.clear)))
                )
                .contentShape(RoundedRectangle.continuous(cornerRadius))
                .scaleEffect(configuration.isPressed && !reduceMotion ? 0.96 : 1)
                .opacity(isEnabled ? 1 : 0.4)
                .animation(DS.Motion.hover, value: hovering)
                .animation(DS.Motion.press, value: configuration.isPressed)
                .onHover { hovering = isEnabled && $0 }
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

/// A capsule-shaped labelled button, the shape macOS 26 uses for buttons.
///
/// `prominent` with a color is the tinted style: a soft fill of the color with the label in
/// it. Without `prominent` it's a neutral gray capsule.
struct PillButton: View {
    let title: String
    var symbol: String? = nil
    var tint: Color = .white
    var prominent = false
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: DS.Space.xs) {
                if let symbol { Image(systemName: symbol).font(.subheadline.weight(.semibold)) }
                Text(title).font(.subheadline.weight(.semibold)).lineLimit(1)
            }
            // Tinted text on a fill of the same tint: lifted toward white as far as AA needs
            // at the pressed fill (42 %), the strongest the button draws.
            .foregroundStyle(prominent ? Color.legibleLabel(on: tint, fillOpacity: 0.42) : Color.islandPrimary)
            .padding(.horizontal, DS.Space.xs)
        }
        // A corner radius larger than half the height draws a capsule.
        .buttonStyle(IslandButtonStyle(padding: 5, cornerRadius: 100, prominent: true,
                                       tint: prominent ? tint : .white, fillStrength: prominent ? 1 : 0.6))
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
            Text(title).font(.caption.weight(.semibold))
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
                .font(.title)
                .foregroundStyle(Color.islandTertiary)
            Text(title).font(.body.weight(.semibold)).foregroundStyle(Color.islandSecondary)
            if let message {
                Text(message)
                    .font(.subheadline)
                    .foregroundStyle(Color.islandTertiary)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: 320)
            }
            if let actionTitle, let action {
                PillButton(title: actionTitle, prominent: true, action: action).padding(.top, 2)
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
        .background(RoundedRectangle.continuous(DS.Radius.control).fill(Color.islandFill))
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
