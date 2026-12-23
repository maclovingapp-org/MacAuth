import AppKit
import SwiftUI

// MARK: - Buttons

/// MacAuth's buttons. `.wax` is the one main action on a surface; `.paper` is a
/// raised paper pill; `.quiet` is text only; `.danger` is for deleting.
struct SealButtonStyle: ButtonStyle {
    enum Kind { case wax, paper, quiet, danger }
    enum Size { case small, regular, large }

    var kind: Kind = .paper
    var size: Size = .regular
    var fullWidth = false

    func makeBody(configuration: Configuration) -> some View {
        SealButtonBody(configuration: configuration, kind: kind, size: size, fullWidth: fullWidth)
    }
}

private struct SealButtonBody: View {
    let configuration: ButtonStyleConfiguration
    let kind: SealButtonStyle.Kind
    let size: SealButtonStyle.Size
    let fullWidth: Bool
    @Environment(\.isEnabled) private var isEnabled
    @State private var hovering = false

    var body: some View {
        let height: CGFloat = switch size { case .small: 26; case .regular: 32; case .large: 40 }
        let font: Font = switch size { case .small: .system(size: 12, weight: .medium); case .regular: .system(size: 13, weight: .semibold); case .large: .system(size: 14, weight: .semibold) }
        configuration.label
            .font(font)
            .lineLimit(1)
            .labelStyle(SealLabelStyle())
            .foregroundStyle(foreground)
            .padding(.horizontal, kind == .quiet ? 6 : (size == .small ? 11 : 16))
            .frame(minHeight: height)
            .frame(maxWidth: fullWidth ? .infinity : nil)
            .background { background(height: height) }
            .contentShape(Capsule())
            .opacity(isEnabled ? 1 : 0.42)
            .scaleEffect(configuration.isPressed ? 0.97 : 1)
            .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
            .onHover { hovering = $0 }
    }

    private var foreground: Color {
        switch kind {
        case .wax: .white
        case .paper: Seal.ink
        case .quiet: hovering && isEnabled ? Seal.wax : Seal.ink2
        case .danger: Seal.wax
        }
    }

    @ViewBuilder
    private func background(height: CGFloat) -> some View {
        switch kind {
        case .wax:
            Capsule()
                .fill(LinearGradient(colors: [Seal.wax, Seal.waxDeep], startPoint: .top, endPoint: .bottom))
                .overlay(Capsule().strokeBorder(Color.white.opacity(0.28), lineWidth: 1).mask(LinearGradient(colors: [.black, .clear], startPoint: .top, endPoint: .center)))
                .brightness(hovering && isEnabled ? 0.04 : 0)
                .shadow(color: Seal.waxDeep.opacity(0.45), radius: 5, y: 3)
        case .paper, .danger:
            Capsule()
                .fill(hovering && isEnabled ? Seal.paper : Seal.paper2)
                .overlay(Capsule().strokeBorder(Seal.line.opacity(0.8), lineWidth: 0.5))
                .shadow(color: Seal.shadow, radius: 1, y: 1)
        case .quiet:
            Color.clear
        }
    }
}

/// Icon and title with MacAuth's spacing.
struct SealLabelStyle: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 6) {
            configuration.icon.font(.system(size: 0.92 * 13, weight: .semibold))
            configuration.title
        }
    }
}

/// A round icon button, as in the floating toolbar.
struct SealRoundButtonStyle: ButtonStyle {
    var isProminent = false
    var diameter: CGFloat = 46

    func makeBody(configuration: Configuration) -> some View {
        RoundBody(configuration: configuration, isProminent: isProminent, diameter: diameter)
    }

    private struct RoundBody: View {
        let configuration: ButtonStyleConfiguration
        let isProminent: Bool
        let diameter: CGFloat
        @Environment(\.isEnabled) private var isEnabled
        @State private var hovering = false

        var body: some View {
            configuration.label
                .font(.system(size: diameter * 0.4, weight: .medium))
                .foregroundStyle(isProminent ? Color.white : (hovering ? Seal.ink : Seal.ink2))
                .frame(width: diameter, height: diameter)
                .background {
                    if isProminent {
                        Circle()
                            .fill(LinearGradient(colors: [Seal.wax, Seal.waxDeep], startPoint: .top, endPoint: .bottom))
                            .overlay(Circle().strokeBorder(Color.white.opacity(0.3), lineWidth: 1).mask(LinearGradient(colors: [.black, .clear], startPoint: .top, endPoint: .center)))
                            .shadow(color: Seal.waxDeep.opacity(0.5), radius: 6, y: 4)
                    } else if hovering {
                        Circle().fill(Seal.paper2)
                    }
                }
                .contentShape(Circle())
                .opacity(isEnabled ? 1 : 0.4)
                .scaleEffect(configuration.isPressed ? 0.93 : 1)
                .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
                .onHover { hovering = $0 }
        }
    }
}

/// A plain, borderless button with a hover wash: for rows and small icons.
struct SealPlainButtonStyle: ButtonStyle {
    var radius: CGFloat = 8
    func makeBody(configuration: Configuration) -> some View {
        PlainBody(configuration: configuration, radius: radius)
    }

    private struct PlainBody: View {
        let configuration: ButtonStyleConfiguration
        let radius: CGFloat
        @State private var hovering = false
        @Environment(\.isEnabled) private var isEnabled

        var body: some View {
            configuration.label
                .contentShape(RoundedRectangle(cornerRadius: radius, style: .continuous))
                .background(RoundedRectangle(cornerRadius: radius, style: .continuous)
                    .fill(hovering && isEnabled ? Seal.ink.opacity(0.06) : .clear))
                .opacity(configuration.isPressed ? 0.7 : (isEnabled ? 1 : 0.4))
                .onHover { hovering = $0 }
        }
    }
}

// MARK: - Text fields

/// A labelled text field in a pressed paper well.
struct SealField: View {
    var title: String
    @Binding var text: String
    var prompt: String = ""
    var isSecure = false
    var monospaced = false
    var axis: Axis = .horizontal
    var identifier: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            if !title.isEmpty {
                Text(title)
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(Seal.ink2)
                    .accessibilityHidden(true)
            }
            field
                .textFieldStyle(.plain)
                .font(monospaced ? .system(size: 13.5, design: .monospaced) : .system(size: 13.5))
                .foregroundStyle(Seal.ink)
                .tint(Seal.wax)
                .padding(.horizontal, 11)
                .padding(.vertical, 8)
                .frame(minHeight: 34)
                .pressedWell()
                .accessibilityLabel(title.isEmpty ? prompt : title)
                .modifier(OptionalIdentifier(identifier: identifier))
        }
    }

    @ViewBuilder
    private var field: some View {
        if isSecure {
            SecureField("", text: $text, prompt: Text(prompt).foregroundStyle(Seal.ink3))
        } else {
            TextField("", text: $text, prompt: Text(prompt).foregroundStyle(Seal.ink3), axis: axis)
                .lineLimit(axis == .vertical ? 2...5 : 1...1)
        }
    }
}

private struct OptionalIdentifier: ViewModifier {
    var identifier: String?
    func body(content: Content) -> some View {
        if let identifier { content.accessibilityIdentifier(identifier) } else { content }
    }
}

/// The search field: magnifier, plain text, clear button and a ⌘F hint.
struct SealSearchField: View {
    @Binding var text: String
    var prompt: String = "Search accounts"
    var focus: FocusState<Bool>.Binding
    var showsShortcut = true

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(Seal.ink3)
                .accessibilityHidden(true)
            TextField("", text: $text, prompt: Text(prompt).foregroundStyle(Seal.ink3))
                .textFieldStyle(.plain)
                .font(.system(size: 14))
                .foregroundStyle(Seal.ink)
                .tint(Seal.wax)
                .focused(focus)
                .onExitCommand { text = "" }
                .accessibilityLabel(prompt)
                .accessibilityIdentifier("search.field")
            if !text.isEmpty {
                Button { text = "" } label: {
                    Image(systemName: "xmark.circle.fill").foregroundStyle(Seal.ink3)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Clear search")
            } else if showsShortcut {
                KeyCap("⌘F")
            }
        }
        .padding(.horizontal, 13)
        .frame(height: 38)
        .pressedWell(radius: 14)
    }
}

/// A small key cap, for shortcut hints.
struct KeyCap: View {
    var text: String
    init(_ text: String) { self.text = text }

    var body: some View {
        Text(text)
            .font(.system(size: 11, weight: .medium))
            .foregroundStyle(Seal.ink2)
            .padding(.horizontal, 6)
            .padding(.vertical, 1.5)
            .background(Seal.paper, in: RoundedRectangle(cornerRadius: 5, style: .continuous))
            .shadow(color: Seal.line, radius: 0, y: 1)
            .accessibilityHidden(true)
    }
}

// MARK: - Toggles

/// A switch: a pressed paper track with a raised paper knob that fills with wax when on.
struct SealSwitchStyle: ToggleStyle {
    func makeBody(configuration: Configuration) -> some View {
        SwitchBody(configuration: configuration)
    }

    private struct SwitchBody: View {
        let configuration: ToggleStyleConfiguration
        @Environment(\.isEnabled) private var isEnabled
        @Environment(\.accessibilityReduceMotion) private var reduceMotion

        var body: some View {
            Button {
                configuration.isOn.toggle()
            } label: {
                HStack(alignment: .center, spacing: 12) {
                    configuration.label
                        .frame(maxWidth: .infinity, alignment: .leading)
                    ZStack(alignment: configuration.isOn ? .trailing : .leading) {
                        Capsule()
                            .fill(configuration.isOn ? AnyShapeStyle(LinearGradient(colors: [Seal.wax, Seal.waxDeep], startPoint: .top, endPoint: .bottom)) : AnyShapeStyle(Seal.track))
                            .overlay(Capsule().stroke(Seal.shadow, lineWidth: 1).blur(radius: 1).offset(y: 1).mask(Capsule()))
                            .frame(width: 38, height: 22)
                        Circle()
                            .fill(Seal.paper)
                            .shadow(color: Seal.shadowStrong.opacity(0.5), radius: 1.5, y: 1)
                            .frame(width: 18, height: 18)
                            .padding(2)
                    }
                    .animation(reduceMotion ? nil : .spring(response: 0.25, dampingFraction: 0.8), value: configuration.isOn)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .opacity(isEnabled ? 1 : 0.45)
            .accessibilityRepresentation {
                Toggle(isOn: configuration.$isOn) { configuration.label }
            }
        }
    }
}

/// A check box drawn as a small paper square that takes a wax tick.
struct SealCheckboxStyle: ToggleStyle {
    func makeBody(configuration: Configuration) -> some View {
        Button {
            configuration.isOn.toggle()
        } label: {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                ZStack {
                    RoundedRectangle(cornerRadius: 5, style: .continuous)
                        .fill(configuration.isOn ? Seal.wax : Seal.paper2)
                        .overlay(RoundedRectangle(cornerRadius: 5, style: .continuous).strokeBorder(configuration.isOn ? .clear : Seal.ink3, lineWidth: 1))
                    if configuration.isOn {
                        Image(systemName: "checkmark").font(.system(size: 10, weight: .heavy)).foregroundStyle(.white)
                    }
                }
                .frame(width: 17, height: 17)
                .alignmentGuide(.firstTextBaseline) { $0[VerticalAlignment.center] + 4 }
                configuration.label
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityRepresentation {
            Toggle(isOn: configuration.$isOn) { configuration.label }
        }
    }
}

// MARK: - Choosers

/// One option of a `SealChooser` or `SealSegments`.
struct SealOption<Value: Hashable>: Identifiable {
    var value: Value
    var title: String
    var id: Value { value }
}

/// A segmented choice for two or three options: paper pills in a pressed track.
struct SealSegments<Value: Hashable>: View {
    var title: String
    @Binding var selection: Value
    var options: [SealOption<Value>]

    var body: some View {
        HStack(spacing: 2) {
            ForEach(options) { option in
                let isOn = option.value == selection
                Button { selection = option.value } label: {
                    Text(option.title)
                        .font(.system(size: 12.5, weight: isOn ? .semibold : .medium))
                        .foregroundStyle(isOn ? Seal.ink : Seal.ink2)
                        .padding(.horizontal, 12)
                        .frame(minHeight: 26)
                        .frame(maxWidth: .infinity)
                        .background {
                            if isOn {
                                Capsule().fill(Seal.paper).shadow(color: Seal.shadow, radius: 2, y: 1)
                            }
                        }
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(isOn ? .isSelected : [])
            }
        }
        .padding(3)
        .pressedWell(radius: 16)
        .fixedSize(horizontal: true, vertical: false)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(title)
    }
}

/// A drop-down choice: a paper pill showing the current value that opens a
/// MacAuth menu of the options.
struct SealChooser<Value: Hashable>: View {
    var title: String
    @Binding var selection: Value
    var options: [SealOption<Value>]
    @Environment(SealOverlayCenter.self) private var overlay
    @State private var frame: CGRect = .zero

    var body: some View {
        let current = options.first { $0.value == selection }?.title ?? ""
        Button {
            overlay.showMenu(at: frame, items: options.map { option in
                .action(option.title, symbol: option.value == selection ? "checkmark" : nil) { selection = option.value }
            })
        } label: {
            HStack(spacing: 6) {
                Text(current).lineLimit(1)
                Image(systemName: "chevron.up.chevron.down")
                    .font(.system(size: 9, weight: .bold))
                    .foregroundStyle(Seal.ink3)
            }
        }
        .buttonStyle(SealButtonStyle(kind: .paper, size: .small))
        .sealFrame($frame)
        .accessibilityLabel(title)
        .accessibilityValue(current)
    }
}

// MARK: - Layout pieces

/// A titled group of settings or details on a paper card.
struct SealSection<Content: View>: View {
    var title: String?
    var footer: String?
    @ViewBuilder var content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let title {
                Text(title.uppercased())
                    .font(.system(size: 11, weight: .bold))
                    .tracking(0.9)
                    .foregroundStyle(Seal.ink2)
                    .padding(.leading, 4)
                    .accessibilityAddTraits(.isHeader)
            }
            VStack(alignment: .leading, spacing: 12) { content }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(16)
                .paperCard(radius: 18, elevation: 0.6)
            if let footer {
                Text(footer)
                    .font(.system(size: 12))
                    .foregroundStyle(Seal.ink2)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 4)
            }
        }
    }
}

/// A label and a value on one line.
struct SealRow<Trailing: View>: View {
    var title: String
    @ViewBuilder var trailing: Trailing

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Text(title)
                .font(.system(size: 13.5))
                .foregroundStyle(Seal.ink)
                .frame(maxWidth: .infinity, alignment: .leading)
            trailing
                .font(.system(size: 13.5, weight: .medium))
                .foregroundStyle(Seal.ink2)
                .multilineTextAlignment(.trailing)
        }
        .accessibilityElement(children: .combine)
    }
}

extension SealRow where Trailing == Text {
    init(_ title: String, value: String) {
        self.title = title
        trailing = Text(value)
    }
}

/// A hairline in the paper.
struct SealDivider: View {
    var body: some View {
        Rectangle().fill(Seal.line.opacity(0.7)).frame(height: 1).accessibilityHidden(true)
    }
}

/// A spinner: a short arc of wax going round.
struct SealSpinner: View {
    var size: CGFloat = 16
    @State private var spinning = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Circle()
            .trim(from: 0, to: 0.7)
            .stroke(Seal.wax, style: StrokeStyle(lineWidth: max(2, size / 8), lineCap: .round))
            .frame(width: size, height: size)
            .rotationEffect(.degrees(spinning ? 360 : 0))
            .animation(reduceMotion ? nil : .linear(duration: 0.9).repeatForever(autoreverses: false), value: spinning)
            .onAppear { spinning = true }
            .accessibilityLabel("In progress")
    }
}

/// A short status line with an icon, for errors, warnings and notes.
struct SealNotice: View {
    enum Tone { case note, warning, error, success }
    var text: String
    var tone: Tone = .note
    var identifier: String?

    var body: some View {
        let (symbol, color): (String, Color) = switch tone {
        case .note: ("info.circle", Seal.ink2)
        case .warning: ("exclamationmark.triangle", Seal.caution)
        case .error: ("xmark.octagon", Seal.wax)
        case .success: ("checkmark.seal", Seal.good)
        }
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: symbol).foregroundStyle(color).accessibilityHidden(true)
            Text(text)
                .font(.system(size: 12.5))
                .foregroundStyle(tone == .note ? Seal.ink2 : Seal.ink)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .accessibilityElement(children: .combine)
        .modifier(OptionalIdentifier(identifier: identifier))
    }
}
