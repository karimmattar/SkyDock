import AppKit
import SwiftUI
import SkyDockKit

// SkyDock's look is AffectUI's "clean" style, carried over to native SwiftUI: quiet neutral
// surfaces, hairline edges with a soft lift, near-black (or near-white) main buttons, and color
// kept for status. The token values and proportions come from AffectUI
// (https://github.com/flohoeller/affectui, MIT, © 2026 Florian Höller (adfects)); the code here
// is SkyDock's own. See THIRD_PARTY_NOTICES.md and docs/DesignSystem.md.

// MARK: - Tokens

extension Color {
    /// A color with a light and a dark version. `increased` is the opacity with Increase
    /// Contrast on, for the translucent tokens.
    static func ui(light: UInt32, _ lightAlpha: CGFloat = 1, dark: UInt32, _ darkAlpha: CGFloat = 1,
                   increased: CGFloat? = nil) -> Color {
        Color(nsColor: NSColor(name: nil) { appearance in
            let isDark = appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
            let hex = isDark ? dark : light
            var alpha = isDark ? darkAlpha : lightAlpha
            if let increased, NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast { alpha = max(alpha, increased) }
            return NSColor(srgbRed: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255,
                           blue: CGFloat(hex & 0xFF) / 255, alpha: alpha)
        })
    }

    // Surfaces: a window's canvas, and the cards on it.
    static let uiCanvas = ui(light: 0xFAFAFA, dark: 0x151517)
    static let uiSurface = ui(light: 0xFFFFFF, dark: 0x1D1D20)
    /// A sidebar drawn by SkyDock (the system draws its own on macOS 26).
    static let uiSidebar = ui(light: 0xF4F4F5, dark: 0x19191B)
    /// A surface that floats over others: the message box, menus, the tray's raised segment.
    static let uiRaised = ui(light: 0xFFFFFF, dark: 0x2A2A2E)

    // Text.
    static let uiInk = ui(light: 0x000000, 0.88, dark: 0xFFFFFF, 0.92, increased: 1)
    static let uiMuted = ui(light: 0x000000, 0.61, dark: 0xFFFFFF, 0.64, increased: 0.8)
    /// Small print. Keeps 4.5:1 on the canvas and on cards.
    static let uiFaint = ui(light: 0x000000, 0.55, dark: 0xFFFFFF, 0.54, increased: 0.75)
    static let uiPlaceholder = ui(light: 0x000000, 0.36, dark: 0xFFFFFF, 0.36, increased: 0.6)

    // Lines and fills.
    static let uiLine = ui(light: 0x000000, 0.07, dark: 0xFFFFFF, 0.08, increased: 0.35)
    static let uiEdge = ui(light: 0x000000, 0.08, dark: 0xFFFFFF, 0.10, increased: 0.45)
    static let uiEdgeStrong = ui(light: 0x000000, 0.16, dark: 0xFFFFFF, 0.20, increased: 0.6)
    static let uiEdgeFocus = ui(light: 0x000000, 0.34, dark: 0xFFFFFF, 0.42, increased: 0.9)
    static let uiWash = ui(light: 0x000000, 0.03, dark: 0xFFFFFF, 0.04)
    static let uiFill = ui(light: 0x000000, 0.055, dark: 0xFFFFFF, 0.08)
    static let uiFillStrong = ui(light: 0x000000, 0.10, dark: 0xFFFFFF, 0.14)

    // The main action: near-black on light, near-white on dark.
    static let uiPrimary = ui(light: 0x1C1C1F, dark: 0xEDEDEF)
    static let uiPrimaryTop = ui(light: 0x36363C, dark: 0xFFFFFF)
    static let uiPrimaryHover = ui(light: 0x323237, dark: 0xD6D6DA)
    static let uiOnPrimary = ui(light: 0xFCFCFC, dark: 0x161618)

    /// SkyDock's one accent: sky blue, for what is live, running or selected in a picture.
    static let uiAccent = ui(light: 0x1B74E8, dark: 0x4FB0FE)
    static let uiFocus = ui(light: 0x0060E2, 0.7, dark: 0x4D8DFF, 0.8)
}

/// What a status means, with AffectUI's tones: the text color and the badge's fill.
enum UITone {
    case neutral, info, success, warning, danger, purple

    var foreground: Color {
        switch self {
        case .neutral: return .uiMuted
        case .info: return Self.infoText
        case .success: return Self.successText
        case .warning: return Self.warningText
        case .danger: return Self.dangerText
        case .purple: return Self.purpleText
        }
    }

    var background: Color {
        switch self {
        case .neutral: return .uiFill
        case .info: return Self.infoFill
        case .success: return Self.successFill
        case .warning: return Self.warningFill
        case .danger: return Self.dangerFill
        case .purple: return Self.purpleFill
        }
    }

    private static let infoText = Color.ui(light: 0x006DCB, dark: 0x70B8FF)
    private static let infoFill = Color.ui(light: 0x008FF5, 0.10, dark: 0x0077FF, 0.23)
    private static let successText = Color.ui(light: 0x16803C, dark: 0x5FC88A)
    private static let successFill = Color.ui(light: 0x00A433, 0.10, dark: 0x00F04A, 0.12)
    private static let warningText = Color.ui(light: 0xA8550A, dark: 0xFFB35C)
    private static let warningFill = Color.ui(light: 0xFF9C00, 0.16, dark: 0xFB6A00, 0.17)
    private static let dangerText = Color.ui(light: 0xC4320A, dark: 0xFF8A7A)
    private static let dangerFill = Color.ui(light: 0xF52B00, 0.09, dark: 0xFF3523, 0.17)
    private static let purpleText = Color.ui(light: 0x8A35D6, dark: 0xC9A2F5)
    private static let purpleFill = Color.ui(light: 0x8A35D6, 0.09, dark: 0x9B4DFF, 0.20)
}

// MARK: - Surfaces

extension View {
    /// AffectUI's card: a solid surface, a hairline edge and a soft lift.
    func uiCard(radius: CGFloat = DS.Radius.group, edge: Color = .uiEdge, fill: Color = .uiSurface) -> some View {
        let shape = RoundedRectangle.continuous(radius)
        return background(
            shape.fill(fill)
                .shadow(color: .black.opacity(0.05), radius: 1.5, y: 1)
        )
        .overlay(shape.strokeBorder(edge, lineWidth: 1).allowsHitTesting(false))
    }

    /// The box around a line of input: a hairline that gets firmer on hover and focus.
    func uiField(focused: Bool = false, height: CGFloat? = 28, horizontal: CGFloat = 9) -> some View {
        modifier(UIFieldChrome(focused: focused, height: height, horizontal: horizontal))
    }
}

private struct UIFieldChrome: ViewModifier {
    let focused: Bool
    let height: CGFloat?
    let horizontal: CGFloat
    @State private var hovering = false

    func body(content: Content) -> some View {
        content
            .padding(.horizontal, horizontal)
            .frame(height: height)
            .uiCard(radius: 7, edge: focused ? .uiEdgeFocus : hovering ? .uiEdgeStrong : .uiEdge)
            .animation(DS.Motion.hover, value: hovering)
            .animation(DS.Motion.hover, value: focused)
            .onHover { hovering = $0 }
    }
}

/// A one-line text field in AffectUI's box. The title is the placeholder's stand-in and the name
/// VoiceOver reads; the row or form around it shows it to everyone else.
struct UITextField: View {
    let title: String
    @Binding var text: String
    var prompt: String?
    var secure = false
    var font: Font = .body
    var width: CGFloat?
    @FocusState private var focused: Bool

    init(_ title: String, text: Binding<String>, prompt: String? = nil, secure: Bool = false,
         font: Font = .body, width: CGFloat? = nil) {
        self.title = title
        _text = text
        self.prompt = prompt
        self.secure = secure
        self.font = font
        self.width = width
    }

    var body: some View {
        Group {
            if secure {
                SecureField("", text: $text, prompt: placeholder)
            } else {
                TextField("", text: $text, prompt: placeholder)
            }
        }
        .textFieldStyle(.plain)
        .labelsHidden()
        .font(font)
        .foregroundStyle(Color.uiInk)
        .focused($focused)
        .uiField(focused: focused)
        .frame(width: width)
        .accessibilityLabel(title)
    }

    private var placeholder: Text {
        Text(prompt ?? title).foregroundColor(.uiPlaceholder)
    }
}

// MARK: - Buttons

/// AffectUI's buttons. The main action is solid ink, others are white with a hairline, quiet
/// ones only show a wash on hover. A button that answers Return (`.keyboardShortcut(.defaultAction)`)
/// is drawn as the main action by itself.
struct UIButtonStyle: ButtonStyle {
    enum Kind { case automatic, primary, secondary, ghost, danger }

    var kind: Kind = .automatic
    /// Buttons that show only a symbol are square.
    var square = false

    func makeBody(configuration: Configuration) -> some View {
        UIButtonBody(configuration: configuration, kind: kind, square: square)
    }

    private struct UIButtonBody: View {
        let configuration: ButtonStyleConfiguration
        let kind: Kind
        let square: Bool
        @State private var hovering = false
        @Environment(\.isEnabled) private var isEnabled
        @Environment(\.controlSize) private var controlSize
        @Environment(\.keyboardShortcut) private var shortcut
        @Environment(\.accessibilityReduceMotion) private var reduceMotion

        private var resolved: Kind {
            guard kind == .automatic else { return kind }
            if shortcut == .defaultAction { return .primary }
            return configuration.role == .destructive ? .danger : .secondary
        }

        private var height: CGFloat {
            switch controlSize {
            case .mini: return 20
            case .small: return 24
            case .large: return 32
            default: return controlSize == .regular ? 28 : 36
            }
        }

        private var radius: CGFloat { height <= 24 ? 6 : height <= 28 ? 7 : 8 }

        var body: some View {
            let shape = RoundedRectangle.continuous(radius)
            configuration.label
                .font(.system(size: height <= 24 ? 12 : 13, weight: .medium))
                .lineLimit(1)
                .foregroundStyle(foreground)
                .padding(.horizontal, square ? 0 : height <= 24 ? 8 : height >= 32 ? 14 : 11)
                .frame(minWidth: height, minHeight: height)
                .background(background(shape))
                .contentShape(shape)
                .scaleEffect(configuration.isPressed && !reduceMotion ? 0.97 : 1)
                .opacity(isEnabled ? 1 : 0.45)
                .animation(DS.Motion.hover, value: hovering)
                .animation(DS.Motion.press, value: configuration.isPressed)
                .onHover { hovering = $0 }
        }

        private var active: Bool { isEnabled && (hovering || configuration.isPressed) }

        private var foreground: Color {
            switch resolved {
            case .primary: return .uiOnPrimary
            case .danger: return UITone.danger.foreground
            case .ghost: return active ? .uiInk : .uiMuted
            default: return .uiInk
            }
        }

        @ViewBuilder private func background(_ shape: RoundedRectangle) -> some View {
            switch resolved {
            case .primary:
                shape.fill(active ? AnyShapeStyle(Color.uiPrimaryHover)
                           : AnyShapeStyle(LinearGradient(colors: [.uiPrimaryTop, .uiPrimary], startPoint: .top, endPoint: .bottom)))
                    .shadow(color: .black.opacity(0.14), radius: 1, y: 1)
                    .overlay(shape.strokeBorder(Color.white.opacity(0.10), lineWidth: 1))
            case .ghost:
                shape.fill(configuration.isPressed ? Color.uiFillStrong : active ? Color.uiFill : .clear)
            case .danger:
                shape.fill(active ? UITone.danger.background : Color.uiSurface)
                    .shadow(color: .black.opacity(0.05), radius: 1, y: 1)
                    .overlay(shape.strokeBorder(active ? UITone.danger.foreground.opacity(0.35) : .uiEdge, lineWidth: 1))
            default:
                shape.fill(Color.uiSurface)
                    .overlay(shape.fill(configuration.isPressed ? Color.uiFill : active ? Color.uiWash : .clear))
                    .shadow(color: .black.opacity(0.06), radius: 1, y: 1)
                    .overlay(shape.strokeBorder(active ? Color.uiEdgeStrong : .uiEdge, lineWidth: 1))
            }
        }
    }
}

extension ButtonStyle where Self == UIButtonStyle {
    /// The main action in a view, once per view.
    static var uiPrimary: UIButtonStyle { UIButtonStyle(kind: .primary) }
    static var uiSecondary: UIButtonStyle { UIButtonStyle(kind: .secondary) }
    static var uiGhost: UIButtonStyle { UIButtonStyle(kind: .ghost) }
    static var uiDanger: UIButtonStyle { UIButtonStyle(kind: .danger) }
    /// A quiet square button that shows only a symbol.
    static var uiIcon: UIButtonStyle { UIButtonStyle(kind: .ghost, square: true) }
}

/// A text link: ink with a hairline under it that firms up on hover, so it doesn't add blue to
/// a quiet page.
struct UILinkStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View { LinkBody(configuration: configuration) }

    private struct LinkBody: View {
        let configuration: ButtonStyleConfiguration
        @State private var hovering = false
        @Environment(\.isEnabled) private var isEnabled

        var body: some View {
            configuration.label
                .foregroundStyle(hovering ? Color.uiInk : Color.uiMuted)
                .underline(true, color: hovering ? .uiEdgeFocus : .uiEdgeStrong)
                .contentShape(Rectangle())
                .opacity(isEnabled ? (configuration.isPressed ? 0.7 : 1) : 0.45)
                .animation(DS.Motion.hover, value: hovering)
                .onHover { hovering = $0 }
        }
    }
}

extension ButtonStyle where Self == UILinkStyle {
    static var uiLink: UILinkStyle { UILinkStyle() }
}

/// A whole card that's a button: it lifts its edge on hover.
struct UICardButtonStyle: ButtonStyle {
    var padding: CGFloat = 14
    var selected = false

    func makeBody(configuration: Configuration) -> some View {
        CardBody(configuration: configuration, padding: padding, selected: selected)
    }

    private struct CardBody: View {
        let configuration: ButtonStyleConfiguration
        let padding: CGFloat
        let selected: Bool
        @State private var hovering = false
        @Environment(\.accessibilityReduceMotion) private var reduceMotion

        var body: some View {
            configuration.label
                .padding(padding)
                .uiCard(radius: DS.Radius.panel, edge: selected ? .uiPrimary : hovering ? .uiEdgeStrong : .uiEdge)
                .contentShape(RoundedRectangle.continuous(DS.Radius.panel))
                .scaleEffect(configuration.isPressed && !reduceMotion ? 0.985 : 1)
                .animation(DS.Motion.hover, value: hovering)
                .animation(DS.Motion.press, value: configuration.isPressed)
                .onHover { hovering = $0 }
        }
    }
}

// MARK: - Menus

/// The arrow at the end of a menu's own label.
struct UIMenuChevron: View {
    var body: some View {
        Image(systemName: "chevron.down").font(.system(size: 8, weight: .semibold)).foregroundStyle(Color.uiFaint)
            .accessibilityHidden(true)
    }
}

extension View {
    /// A menu that shows its label as drawn, in ink: the system's borderless menus tint it.
    func uiMenuChip() -> some View {
        menuStyle(.button).menuIndicator(.hidden).buttonStyle(.plain).foregroundStyle(Color.uiInk)
    }
}

// MARK: - Switch

/// AffectUI's switch: an ink track when on, with a thumb that glides. `showsLabel` puts the
/// toggle's label at the leading edge and the switch at the trailing one, as a form row does.
struct UISwitchStyle: ToggleStyle {
    var showsLabel = true

    func makeBody(configuration: Configuration) -> some View {
        SwitchBody(configuration: configuration, showsLabel: showsLabel)
    }

    private struct SwitchBody: View {
        let configuration: ToggleStyleConfiguration
        let showsLabel: Bool
        @State private var hovering = false
        @Environment(\.isEnabled) private var isEnabled
        @Environment(\.controlSize) private var controlSize
        @Environment(\.accessibilityReduceMotion) private var reduceMotion

        var body: some View {
            Button { configuration.isOn.toggle() } label: {
                HStack(spacing: DS.Space.m) {
                    if showsLabel {
                        configuration.label
                        Spacer(minLength: DS.Space.s)
                    }
                    track
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .opacity(isEnabled ? 1 : 0.45)
            .onHover { hovering = $0 }
            // A system toggle by name: this style's own would represent itself forever.
            .accessibilityRepresentation { Toggle(isOn: configuration.$isOn) { configuration.label }.toggleStyle(.switch) }
        }

        private var track: some View {
            let small = controlSize == .small || controlSize == .mini
            let height: CGFloat = small ? 16 : 20
            let width: CGFloat = small ? 27 : 34
            let on = configuration.isOn
            return ZStack(alignment: on ? .trailing : .leading) {
                Capsule().fill(on ? (hovering ? Color.uiPrimaryHover : .uiPrimary) : (hovering ? Self.offHover : Self.off))
                Circle().fill(on ? Color.uiRaisedThumbOn : .white)
                    .shadow(color: .black.opacity(0.2), radius: 1, y: 0.5)
                    .padding(2)
            }
            .frame(width: width, height: height)
            .animation(reduceMotion ? nil : DS.Motion.glide, value: on)
            .animation(DS.Motion.hover, value: hovering)
        }

        private static let off = Color.ui(light: 0x000000, 0.14, dark: 0xFFFFFF, 0.18, increased: 0.5)
        private static let offHover = Color.ui(light: 0x000000, 0.20, dark: 0xFFFFFF, 0.24, increased: 0.6)
    }
}

private extension Color {
    static let uiRaisedThumbOn = ui(light: 0xFFFFFF, dark: 0x161618)
}

extension ToggleStyle where Self == UISwitchStyle {
    /// A whole row: the label, then the switch at the end.
    static var uiRow: UISwitchStyle { UISwitchStyle() }
    /// Only the switch. The toggle's label is still its name for VoiceOver.
    static var uiSwitch: UISwitchStyle { UISwitchStyle(showsLabel: false) }
}

/// A checkbox for lists of things to include.
struct UICheckboxStyle: ToggleStyle {
    func makeBody(configuration: Configuration) -> some View {
        Button { configuration.isOn.toggle() } label: {
            HStack(spacing: DS.Space.s) {
                UICheckbox(isOn: configuration.isOn)
                configuration.label
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityRepresentation { Toggle(isOn: configuration.$isOn) { configuration.label }.toggleStyle(.checkbox) }
    }
}

struct UICheckbox: View {
    let isOn: Bool

    var body: some View {
        let shape = RoundedRectangle.continuous(5)
        shape.fill(isOn ? Color.uiPrimary : .uiSurface)
            .overlay(shape.strokeBorder(isOn ? Color.clear : .uiEdgeStrong, lineWidth: 1))
            .overlay {
                if isOn {
                    Image(systemName: "checkmark").font(.system(size: 9, weight: .bold)).foregroundStyle(Color.uiOnPrimary)
                }
            }
            .frame(width: 16, height: 16)
            .animation(DS.Motion.hover, value: isOn)
    }
}

// MARK: - Segmented control

/// AffectUI's "tray": a light track with a raised chip that slides to the selected segment.
struct UISegmented<Value: Hashable>: View {
    struct Segment {
        let value: Value
        let title: String
        var symbol: String?
        var count: Int?
    }

    let label: String
    @Binding var selection: Value
    let segments: [Segment]
    /// Equal segments across the full width.
    var fills = false
    @Namespace private var thumb
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    init(_ label: String, selection: Binding<Value>, segments: [Segment], fills: Bool = false) {
        self.label = label
        _selection = selection
        self.segments = segments
        self.fills = fills
    }

    var body: some View {
        HStack(spacing: 0) {
            ForEach(segments, id: \.value) { segment in
                let selected = segment.value == selection
                Button {
                    withAnimation(reduceMotion ? nil : DS.Motion.glide) { selection = segment.value }
                } label: {
                    HStack(spacing: 5) {
                        if let symbol = segment.symbol { Image(systemName: symbol).font(.system(size: 11, weight: .medium)) }
                        Text(segment.title).lineLimit(1)
                        if let count = segment.count, count > 0 {
                            Text("\(count)").font(.system(size: 10, weight: .medium)).monospacedDigit()
                                .padding(.horizontal, 4).frame(minWidth: 16, minHeight: 15)
                                .background(RoundedRectangle.continuous(4).fill(Color.uiFill))
                        }
                    }
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(selected ? Color.uiInk : .uiMuted)
                    .padding(.horizontal, 10)
                    .frame(maxWidth: fills ? .infinity : nil)
                    .frame(height: 24)
                    .background {
                        if selected {
                            Color.clear.uiCard(radius: 6, fill: .uiRaised)
                                .matchedGeometryEffect(id: "thumb", in: thumb)
                        }
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(selected ? .isSelected : [])
            }
        }
        .padding(2)
        .background(RoundedRectangle.continuous(8).fill(Color.uiFill))
        .accessibilityElement(children: .contain)
        .accessibilityLabel(label)
    }
}

// MARK: - Badges and chips

/// A small status label: the tone's text on its soft fill. A live one starts with a dot that
/// sends out a ring.
struct UIBadge: View {
    let text: String
    var tone: UITone = .neutral
    var symbol: String?
    var live = false

    var body: some View {
        HStack(spacing: 4) {
            if live {
                PulsingDot(color: tone.foreground).frame(width: 5, height: 5).padding(.horizontal, 1)
            } else if let symbol {
                Image(systemName: symbol).font(.system(size: 9, weight: .semibold))
            }
            Text(text).font(.system(size: 11, weight: .medium)).monospacedDigit().lineLimit(1)
        }
        .foregroundStyle(tone.foreground)
        .padding(.horizontal, 6)
        .frame(height: 18)
        .background(RoundedRectangle.continuous(5).fill(tone.background))
        .fixedSize()
    }
}

/// A key or shortcut, tinted from the text around it so it reads on any surface.
struct UIKbd: View {
    let keys: String
    init(_ keys: String) { self.keys = keys }

    var body: some View {
        Text(keys)
            .font(.system(size: 10.5, weight: .medium))
            .monospacedDigit()
            .padding(.horizontal, 5)
            .frame(minWidth: 18, minHeight: 18)
            .background(RoundedRectangle.continuous(5).fill(.primary.opacity(0.07)))
            .overlay(RoundedRectangle.continuous(5).strokeBorder(.primary.opacity(0.06), lineWidth: 1))
            .fixedSize()
    }
}

/// A symbol on a small raised tile, as beside AffectUI's tool calls and settings.
struct UITile: View {
    let symbol: String
    var size: CGFloat = 28
    var tint: Color = .uiInk

    var body: some View {
        Image(systemName: symbol)
            .font(.system(size: size * 0.44, weight: .medium))
            .foregroundStyle(tint)
            .frame(width: size, height: size)
            .uiCard(radius: size * 0.27, fill: .uiRaised)
            .accessibilityHidden(true)
    }
}

// MARK: - Progress

/// The eight-ray spinner at text size, for windows.
struct UISpinner: View {
    var size: CGFloat = 14
    var color: Color = .uiAccent

    var body: some View {
        SpinnerView(color: NSColor(color)).frame(width: size, height: size)
            .accessibilityElement()
            .accessibilityLabel("Working")
    }
}

/// A label with a band of light passing over it while something is under way. With Reduce
/// Motion it's plain text.
struct UIShimmerText: View {
    let text: String
    var font: Font = .system(size: 13, weight: .medium)
    @State private var phase: CGFloat = -0.4
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Text(text).font(font).foregroundStyle(Color.uiFaint)
            .overlay {
                if !reduceMotion {
                    Text(text).font(font).foregroundStyle(Color.uiInk)
                        .mask {
                            GeometryReader { geo in
                                LinearGradient(colors: [.clear, .black, .clear], startPoint: .leading, endPoint: .trailing)
                                    .frame(width: max(geo.size.width * 0.6, 40))
                                    .offset(x: geo.size.width * phase)
                            }
                        }
                        .accessibilityHidden(true)
                }
            }
            .onAppear {
                guard !reduceMotion else { return }
                withAnimation(.linear(duration: 1.6).repeatForever(autoreverses: false)) { phase = 1.1 }
            }
    }
}

/// A thin bar on a soft track.
struct UIProgressBar: View {
    let value: Double
    var color: Color = .uiAccent
    var height: CGFloat = 4

    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .leading) {
                Capsule().fill(Color.uiFillStrong)
                Capsule().fill(color)
                    .frame(width: max(value > 0 ? height : 0, geo.size.width * CGFloat(min(max(value, 0), 1))))
                    .animation(DS.Motion.settle, value: value)
            }
        }
        .frame(height: height)
        .accessibilityElement()
        .accessibilityValue("\(Int((min(max(value, 0), 1) * 100).rounded())) percent")
    }
}

// MARK: - Forms

/// Draws each view it's given as a row, with a hairline between rows.
private struct DividedRows: _VariadicView_MultiViewRoot {
    @ViewBuilder func body(children: _VariadicView.Children) -> some View {
        let last = children.last?.id
        VStack(alignment: .leading, spacing: 0) {
            ForEach(children) { child in
                child
                    .frame(maxWidth: .infinity, minHeight: 24, alignment: .leading)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 9)
                if child.id != last {
                    Rectangle().fill(Color.uiLine).frame(height: 1).padding(.leading, 14)
                }
            }
        }
    }
}

/// A titled card of rows: AffectUI's settings card. Every view inside is a row.
struct UISection<Content: View>: View {
    var title: String?
    var footer: String?
    let content: Content

    init(_ title: String? = nil, footer: String? = nil, @ViewBuilder content: () -> Content) {
        self.title = title
        self.footer = footer
        self.content = content()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: DS.Space.s) {
            if let title {
                Text(title).font(.system(size: 13, weight: .semibold)).foregroundStyle(Color.uiInk)
                    .padding(.leading, 2)
                    .accessibilityAddTraits(.isHeader)
            }
            _VariadicView.Tree(DividedRows()) { content }
                .toggleStyle(.uiRow)
                .uiCard(radius: 12)
            if let footer {
                Text(footer).font(.caption).foregroundStyle(Color.uiFaint)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 2)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// A column of `UISection`s: a settings page, an editor or a sheet's fields. It scrolls unless
/// it's in a sheet that is as tall as what it holds.
struct UIForm<Content: View>: View {
    var maxWidth: CGFloat?
    var scrolls = true
    let content: Content

    init(maxWidth: CGFloat? = nil, scrolls: Bool = true, @ViewBuilder content: () -> Content) {
        self.maxWidth = maxWidth
        self.scrolls = scrolls
        self.content = content()
    }

    var body: some View {
        Group {
            if scrolls { ScrollView { column } } else { column }
        }
        .foregroundStyle(Color.uiInk)
        .background(Color.uiCanvas)
    }

    private var column: some View {
        VStack(alignment: .leading, spacing: DS.Space.xxl) { content }
            .padding(DS.Space.xl)
            .frame(maxWidth: maxWidth)
            .frame(maxWidth: .infinity)
    }
}

/// A form row with a pop-up menu at the end.
struct SelectRow<Value: Hashable>: View {
    let title: String
    var subtitle: String?
    @Binding var selection: Value
    let options: [(value: Value, title: String)]
    var dividerAfter: Int?

    init(_ title: String, subtitle: String? = nil, selection: Binding<Value>, options: [(value: Value, title: String)],
         dividerAfter: Int? = nil) {
        self.title = title
        self.subtitle = subtitle
        _selection = selection
        self.options = options
        self.dividerAfter = dividerAfter
    }

    var body: some View {
        SettingRow(title: title, subtitle: subtitle) {
            MenuPicker(selection: $selection, options: options, width: nil, dividerAfter: dividerAfter)
        }
    }
}

/// A form row with a one-line text field that takes the room beside its title.
struct FieldRow: View {
    let title: String
    @Binding var text: String
    var prompt: String?
    var secure = false
    var font: Font = .body

    init(_ title: String, text: Binding<String>, prompt: String? = nil, secure: Bool = false, font: Font = .body) {
        self.title = title
        _text = text
        self.prompt = prompt
        self.secure = secure
        self.font = font
    }

    var body: some View {
        HStack(spacing: DS.Space.m) {
            Text(title).lineLimit(1).layoutPriority(1).accessibilityHidden(true)
            Spacer(minLength: DS.Space.s)
            UITextField(title, text: $text, prompt: prompt ?? "", secure: secure, font: font).frame(maxWidth: 320)
        }
    }
}

/// A number with − and + buttons.
struct UIStepper: View {
    let title: String
    let text: String
    @Binding var value: Int
    let range: ClosedRange<Int>
    var step = 1

    init(_ title: String, text: String, value: Binding<Int>, in range: ClosedRange<Int>, step: Int = 1) {
        self.title = title
        self.text = text
        _value = value
        self.range = range
        self.step = step
    }

    var body: some View {
        HStack(spacing: 2) {
            Text(text).monospacedDigit().padding(.leading, 6).padding(.trailing, 4).lineLimit(1)
            button("minus", enabled: value > range.lowerBound) { value = max(range.lowerBound, value - step) }
            button("plus", enabled: value < range.upperBound) { value = min(range.upperBound, value + step) }
        }
        .uiField(horizontal: 3)
        .fixedSize()
        .accessibilityRepresentation {
            Stepper(value: $value, in: range, step: step) { Text(title) }.accessibilityValue(text)
        }
    }

    private func button(_ symbol: String, enabled: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) { Image(systemName: symbol).font(.system(size: 10, weight: .semibold)) }
            .buttonStyle(.uiIcon)
            .controlSize(.mini)
            .repeatsWhileHeld()
            .disabled(!enabled)
    }
}

private extension View {
    /// Holding − or + keeps counting where the system supports it (macOS 14).
    @ViewBuilder func repeatsWhileHeld() -> some View {
        if #available(macOS 14.0, *) { buttonRepeatBehavior(.enabled) } else { self }
    }
}

// MARK: - Sidebar selection

/// Turns off the table's own blue selection in a sidebar list, so rows can draw AffectUI's quiet
/// one. Arrow keys, type-select and VoiceOver keep working: it's the same list.
struct QuietListSelection: NSViewRepresentable {
    func makeNSView(context: Context) -> NSView { Finder() }
    func updateNSView(_ view: NSView, context: Context) { (view as? Finder)?.apply() }

    private final class Finder: NSView {
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            apply()
        }

        func apply() {
            var next = superview
            while let view = next {
                if let table = view as? NSTableView {
                    if table.selectionHighlightStyle != .none { table.selectionHighlightStyle = .none }
                    return
                }
                next = view.superview
            }
        }
    }
}

extension View {
    /// The sidebar's own gray behind a split view's list. macOS 26 keeps its floating glass;
    /// before that the system's material is lighter than the page in Dark Mode.
    @ViewBuilder func uiSidebarColumn() -> some View {
        if #available(macOS 26.0, *) {
            self
        } else {
            scrollContentBackground(.hidden).background(Color.uiSidebar.ignoresSafeArea())
        }
    }

    /// The background of a row in a sidebar list: a soft fill when selected.
    func quietSelection(_ selected: Bool) -> some View {
        listRowBackground(
            RoundedRectangle.continuous(7)
                .fill(selected ? Color.uiFill : .clear)
                .padding(.horizontal, 8)
                .background(QuietListSelection())
        )
    }
}

// MARK: - Glow

/// AffectUI's sky: a soft wash of blue, cyan and violet behind a page's first line. Drawn with
/// plain gradients (no blur), so it costs nothing to keep on screen.
struct GlowBackdrop: View {
    var strength: Double = 1
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        GeometryReader { geo in
            let w = geo.size.width, h = geo.size.height
            let k = strength * (colorScheme == .dark ? 0.34 : 0.42)
            ZStack {
                spot(Color(hex: 0x4AC8F5), k, center: UnitPoint(x: 0.32, y: 0.18), radius: max(w * 0.36, h * 0.6))
                spot(Color(hex: 0x5B8CFF), k * 0.9, center: UnitPoint(x: 0.56, y: 0.08), radius: max(w * 0.38, h * 0.65))
                spot(Color(hex: 0xB48CFF), k * 0.7, center: UnitPoint(x: 0.76, y: 0.24), radius: max(w * 0.30, h * 0.5))
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private func spot(_ color: Color, _ opacity: Double, center: UnitPoint, radius: CGFloat) -> some View {
        // Several stops ease the falloff, so no edge or banding shows.
        RadialGradient(stops: [.init(color: color.opacity(opacity), location: 0),
                               .init(color: color.opacity(opacity * 0.62), location: 0.3),
                               .init(color: color.opacity(opacity * 0.22), location: 0.62),
                               .init(color: color.opacity(0), location: 1)],
                       center: center, startRadius: 0, endRadius: radius)
    }
}

extension Binding where Value == Double {
    /// The same number, kept to multiples of `step`: a slider without the row of tick marks
    /// that `Slider(step:)` draws.
    func stepped(by step: Double) -> Binding<Double> {
        Binding(get: { wrappedValue }, set: { wrappedValue = ($0 / step).rounded() * step })
    }

    /// The same number for a control that counts in whole steps.
    var whole: Binding<Int> {
        Binding<Int>(get: { Int(wrappedValue.rounded()) }, set: { wrappedValue = Double($0) })
    }
}

/// A line that folds open: the label, then a small chevron that turns.
struct UIDisclosureStyle: DisclosureGroupStyle {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeBody(configuration: Configuration) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Button {
                withAnimation(reduceMotion ? nil : DS.Motion.content) { configuration.isExpanded.toggle() }
            } label: {
                HStack(spacing: DS.Space.s) {
                    configuration.label
                    Spacer(minLength: 0)
                    Image(systemName: "chevron.right")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(Color.uiFaint)
                        .rotationEffect(.degrees(configuration.isExpanded ? 90 : 0))
                        .accessibilityHidden(true)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityValue(configuration.isExpanded ? "expanded" : "collapsed")
            if configuration.isExpanded { configuration.content }
        }
    }
}

/// The dots of a guide with steps: the current one is a longer bar.
struct UIStepDots: View {
    let count: Int
    let current: Int

    var body: some View {
        HStack(spacing: 5) {
            ForEach(0..<count, id: \.self) { index in
                Capsule()
                    .fill(index == current ? Color.uiPrimary : .uiFillStrong)
                    .frame(width: index == current ? 18 : 6, height: 6)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Step \(current + 1) of \(count)")
    }
}
