import CameraKit
import SwiftUI

/// The look shared by every LinkBar surface: one accent colour, soft filled cards, no default bezels.
enum Theme {
    static let gap: CGFloat = 10
    static let cardPadding: CGFloat = 10
    static let cardCorner: CGFloat = 12
    static let tileCorner: CGFloat = 10

    /// Fills that work on the light and the dark popover alike.
    static let fill = Color.primary.opacity(0.06)
    static let fillStrong = Color.primary.opacity(0.1)
    static let fillPressed = Color.primary.opacity(0.18)
    static let hairline = Color.primary.opacity(0.08)

    static let label = Font.system(size: 12)
    static let labelStrong = Font.system(size: 12, weight: .medium)
    static let caption = Font.system(size: 10.5, weight: .medium)
}

/// Accent colours the user can choose from. The raw value is what the settings file stores.
enum AccentChoice: String, CaseIterable, Identifiable {
    case system, blue, teal, green, orange, pink, purple

    var id: String { rawValue }
    var title: String { self == .system ? "macOS accent" : rawValue.capitalized }

    /// What the swatch in Settings shows. macOS draws its own default accent as a multicolour wheel.
    var swatch: AnyShapeStyle {
        guard self == .system else { return AnyShapeStyle(colour) }
        return AnyShapeStyle(
            AngularGradient(colors: [.red, .orange, .yellow, .green, .blue, .purple, .red], center: .center))
    }

    var colour: Color {
        switch self {
        case .system: .accentColor
        case .blue: .blue
        case .teal: .teal
        case .green: .green
        case .orange: .orange
        case .pink: .pink
        case .purple: .purple
        }
    }
}

/// Opens the settings window. The app's shell supplies the action. Without one it does nothing.
struct ShowSettingsAction {
    var perform: () -> Void = {}
    func callAsFunction() { perform() }
}

extension EnvironmentValues {
    @Entry var showSettings = ShowSettingsAction()
}

extension AppModel {
    var accent: Color { (accentOverride ?? AccentChoice(rawValue: preferences.accent) ?? .system).colour }
}

/// The solid fill of a selected chip or tile, and a label colour that reads on it whatever the accent is.
struct AccentFill {
    let fill: Color
    let label: Color

    init(_ accent: Color, in environment: EnvironmentValues) {
        // A little darker than the accent takes white text on the system blue past 4.5:1. An accent too
        // bright for that (yellow, green, teal, orange) keeps its own colour and gets black text.
        let darker = accent.mix(with: .black, by: 0.15)
        if Self.whiteContrast(on: accent, in: environment) >= 4.5 {
            (fill, label) = (accent, .white)
        } else if Self.whiteContrast(on: darker, in: environment) >= 4.5 {
            (fill, label) = (darker, .white)
        } else {
            (fill, label) = (accent, .black)
        }
    }

    /// The WCAG contrast ratio of white text on a colour.
    private static func whiteContrast(on colour: Color, in environment: EnvironmentValues) -> Double {
        let resolved = colour.resolve(in: environment)
        let luminance =
            0.2126 * Double(resolved.linearRed) + 0.7152 * Double(resolved.linearGreen)
            + 0.0722 * Double(resolved.linearBlue)
        return 1.05 / (luminance + 0.05)
    }
}

/// Fills a chip or tile: the accent while selected, a soft grey otherwise.
private struct SelectableFill<Outline: Shape>: ViewModifier {
    @Environment(AppModel.self) private var model
    @Environment(\.self) private var environment
    let isSelected: Bool
    let isPressed: Bool
    let shape: Outline

    func body(content: Content) -> some View {
        let accent = AccentFill(model.accent, in: environment)
        content
            .foregroundStyle(isSelected ? accent.label : .primary)
            .background(
                isSelected ? AnyShapeStyle(accent.fill) : AnyShapeStyle(isPressed ? Theme.fillPressed : Theme.fill),
                in: shape
            )
            .opacity(isSelected && isPressed ? 0.85 : 1)
            .contentShape(shape)
    }
}

extension View {
    /// A soft rounded container that groups related controls.
    func card() -> some View {
        padding(Theme.cardPadding)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Theme.fill, in: RoundedRectangle(cornerRadius: Theme.cardCorner, style: .continuous))
    }
}

/// A capsule button for presets and quick values.
struct ChipStyle: ButtonStyle {
    var isSelected = false
    var height: CGFloat = 26
    /// Takes an equal share of the row it is in, where the default is to hug its label.
    var fillsWidth = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(fillsWidth ? .system(size: 11, weight: .medium) : Theme.labelStrong)
            .lineLimit(1)
            .padding(.horizontal, fillsWidth ? 2 : 10)
            .frame(maxWidth: fillsWidth ? .infinity : nil)
            .frame(height: height)
            .modifier(SelectableFill(isSelected: isSelected, isPressed: configuration.isPressed, shape: Capsule()))
    }
}

/// A large tile that is one of a set of exclusive choices.
struct TileStyle: ButtonStyle {
    let isSelected: Bool

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .modifier(
                SelectableFill(
                    isSelected: isSelected, isPressed: configuration.isPressed,
                    shape: RoundedRectangle(cornerRadius: Theme.tileCorner, style: .continuous)))
    }
}

/// A round icon button. Filled red while it is on, which here always means something is switched off or muted.
struct RoundButtonStyle: ButtonStyle {
    var isOn = false
    var diameter: CGFloat = 28

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 12, weight: .semibold))
            .frame(width: diameter, height: diameter)
            .foregroundStyle(isOn ? AnyShapeStyle(.white) : AnyShapeStyle(.primary))
            .background(
                isOn
                    ? AnyShapeStyle(Color.red)
                    : AnyShapeStyle(configuration.isPressed ? Theme.fillPressed : Theme.fillStrong),
                in: Circle()
            )
            .contentShape(Circle())
    }
}

/// An icon with no background that brightens while pressed. Used inside the direction pad.
struct GlyphButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .foregroundStyle(configuration.isPressed ? AnyShapeStyle(.tint) : AnyShapeStyle(.secondary))
            .scaleEffect(configuration.isPressed ? 0.88 : 1)
    }
}

/// Says whether an app is using the camera right now.
struct StatusBadge: View {
    let isLive: Bool

    var body: some View {
        HStack(spacing: 4) {
            Circle()
                .fill(isLive ? AnyShapeStyle(.green) : AnyShapeStyle(.tertiary))
                .frame(width: 6, height: 6)
            Text(isLive ? "Live" : "Idle")
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(isLive ? .primary : .secondary)
        }
        .padding(.horizontal, 7)
        .frame(height: 18)
        .background((isLive ? Color.green : Color.primary).opacity(0.12), in: Capsule())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(isLive ? "Camera in use" : "Camera idle")
    }
}

/// Shown under a control the camera will only take once an app is using its video.
struct WaitingNote: View {
    @Environment(AppModel.self) private var model
    let ids: [ControlID]

    var body: some View {
        if ids.contains(where: model.waiting.contains) {
            Label("Applies when the camera is in use", systemImage: "clock")
                .font(Theme.caption)
                .foregroundStyle(.secondary)
        }
    }
}

/// Symbols for the modes cameras offer. An unknown mode gets a plain camera.
enum ModeSymbol {
    static func name(for optionID: String) -> String {
        switch optionID {
        case "normal": "person.crop.rectangle"
        case "auto-framing": "person.fill.viewfinder"
        case "whiteboard": "rectangle.and.pencil.and.ellipsis"
        case "deskview": "keyboard"
        default: "web.camera"
        }
    }
}
