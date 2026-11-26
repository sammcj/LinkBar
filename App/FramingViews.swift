import CameraKit
import SwiftUI

/// The camera's modes as a row of tiles. One is always selected.
struct ModeTiles: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        if let descriptor = model.descriptor(.mode), case .choice(let options) = descriptor.kind {
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 6) {
                    ForEach(options) { option in
                        let isSelected = model.choice(.mode) == option.id
                        Button {
                            model.set(.mode, to: .choice(option.id))
                        } label: {
                            VStack(spacing: 5) {
                                Image(systemName: ModeSymbol.name(for: option.id))
                                    .font(.system(size: 15, weight: isSelected ? .semibold : .regular))
                                    .frame(height: 18)
                                Text(option.title)
                                    .font(.system(size: 10.5, weight: isSelected ? .semibold : .medium))
                                    .lineLimit(1)
                                    .minimumScaleFactor(0.8)
                            }
                            .padding(.horizontal, 4)
                            .frame(maxWidth: .infinity)
                            .frame(height: 54)
                        }
                        .buttonStyle(TileStyle(isSelected: isSelected))
                        .accessibilityAddTraits(isSelected ? .isSelected : [])
                    }
                }
                .accessibilityElement(children: .contain)
                .accessibilityLabel("Mode")
                WaitingNote(ids: [.mode])
                ControlIssue(id: .mode)
            }
        }
    }
}

/// Zoom on the left, the direction pad on the right.
struct FramingCard: View {
    @Environment(AppModel.self) private var model

    /// Zoom levels offered as one-press shortcuts.
    private static let stops: [Double] = [1, 1.5, 1.7, 2, 3, 4]

    var body: some View {
        if let zoom = model.descriptor(.zoom), case .range(let minimum, let maximum, _) = zoom.kind {
            let current = model.number(.zoom) ?? minimum
            VStack(alignment: .leading, spacing: 6) {
                HStack(alignment: .center, spacing: 14) {
                    VStack(alignment: .leading, spacing: 7) {
                        HStack(alignment: .firstTextBaseline) {
                            Text("Zoom")
                                .font(Theme.labelStrong)
                                .foregroundStyle(.secondary)
                            Spacer()
                            Text(current.formatted(.number.precision(.fractionLength(1))) + "×")
                                .font(.system(size: 13, weight: .semibold))
                                .monospacedDigit()
                        }
                        Slider(value: zoomBinding(default: minimum), in: minimum...maximum)
                            .controlSize(.small)
                            .accessibilityLabel("Zoom")
                        HStack(spacing: 4) {
                            ForEach(Self.stops.filter { (minimum...maximum).contains($0) }, id: \.self) { stop in
                                let isCurrent = abs(current - stop) < 0.005
                                Button(stop.formatted(.number.precision(.fractionLength(0...1))) + "×") {
                                    model.setNumber(.zoom, to: stop)
                                }
                                .buttonStyle(ChipStyle(isSelected: isCurrent, height: 22, fillsWidth: true))
                                .accessibilityAddTraits(isCurrent ? .isSelected : [])
                            }
                        }
                    }
                    .disabled(isAutoFraming)
                    .opacity(isAutoFraming ? 0.45 : 1)
                    if model.descriptor(.framingCentre) != nil {
                        DirectionPad(isEnabled: canMove)
                            .help(canMove ? "Move the view" : "Zoom in to move the view")
                    }
                }
                WaitingNote(ids: [.zoom, .framingCentre])
                ControlIssue(id: .zoom)
                ControlIssue(id: .framingCentre)
            }
            .card()
            .help(isAutoFraming ? "Auto framing is choosing the zoom and the view" : "")
        }
    }

    private func zoomBinding(default minimum: Double) -> Binding<Double> {
        Binding(
            get: { model.number(.zoom) ?? minimum },
            set: { model.setNumber(.zoom, to: $0) }
        )
    }

    /// Auto framing chooses the zoom and moves the view by itself.
    private var isAutoFraming: Bool { model.choice(.mode) == "auto-framing" }

    /// The view cannot move at 1x.
    private var canMove: Bool {
        (model.number(.zoom) ?? 1) > 1.001 && !isAutoFraming
    }
}

/// A round pad that moves the view, with a button in the middle to centre it.
private struct DirectionPad: View {
    @Environment(AppModel.self) private var model
    let isEnabled: Bool

    private static let diameter: CGFloat = 88
    private static let reach: CGFloat = 29
    /// Each press moves the view by this fraction of the half frame.
    private static let step = 0.04

    private struct Direction: Identifiable {
        let symbol: String
        let label: String
        let x: Double
        let y: Double
        var id: String { label }
    }

    private static let directions = [
        Direction(symbol: "chevron.up", label: "Up", x: 0, y: 1),
        Direction(symbol: "chevron.down", label: "Down", x: 0, y: -1),
        Direction(symbol: "chevron.left", label: "Left", x: -1, y: 0),
        Direction(symbol: "chevron.right", label: "Right", x: 1, y: 0),
    ]

    var body: some View {
        ZStack {
            Circle().fill(Theme.fill)
            Circle().strokeBorder(Theme.hairline)
            ForEach(Self.directions) { direction in
                Button {
                    model.nudge(x: direction.x * Self.step, y: direction.y * Self.step)
                } label: {
                    Image(systemName: direction.symbol)
                        .font(.system(size: 11, weight: .bold))
                        .frame(width: 28, height: 28)
                        .contentShape(Rectangle())
                }
                .buttonStyle(GlyphButtonStyle())
                .buttonRepeatBehavior(.enabled)
                .accessibilityLabel(direction.label)
                // The pad has y up. The screen has y down.
                .offset(x: direction.x * Self.reach, y: -direction.y * Self.reach)
            }
            Button {
                model.set(.framingCentre, to: .point(x: 0, y: 0))
            } label: {
                Image(systemName: "scope")
            }
            .buttonStyle(RoundButtonStyle(diameter: 30))
            .accessibilityLabel("Centre")
        }
        .frame(width: Self.diameter, height: Self.diameter)
        .disabled(!isEnabled)
        .opacity(isEnabled ? 1 : 0.4)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Move the view")
    }
}
