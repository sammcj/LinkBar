import CameraKit
import SwiftUI

/// Draws any control from its descriptor: a switch, a slider or a menu.
struct ControlRow: View {
    @Environment(AppModel.self) private var model
    let descriptor: ControlDescriptor

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            switch descriptor.kind {
            case .toggle:
                HStack {
                    title
                    Spacer()
                    Toggle(descriptor.title, isOn: flagBinding)
                        .labelsHidden()
                        .toggleStyle(.switch)
                        .controlSize(.mini)
                }
            case .range(let minimum, let maximum, let step):
                HStack(spacing: 8) {
                    title
                        .frame(width: Self.titleWidth, alignment: .leading)
                    Slider(value: numberBinding(default: minimum), in: minimum...maximum)
                        .controlSize(.small)
                        .accessibilityLabel(descriptor.title)
                    Text(valueText(step: step))
                        .font(Theme.label)
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                        .frame(width: 34, alignment: .trailing)
                }
            case .choice:
                HStack {
                    title
                    Spacer()
                    ChoiceMenu(descriptor: descriptor)
                        .fixedSize()
                }
            case .point:
                EmptyView()
            }
            ControlIssue(id: descriptor.id)
        }
        .disabled(model.isOverridden(descriptor))
        .opacity(model.isOverridden(descriptor) ? 0.45 : 1)
    }

    /// Slider rows line their sliders up by giving every title the same width.
    private static let titleWidth: CGFloat = 112

    private var title: some View {
        HStack(spacing: 4) {
            Text(descriptor.title)
                .font(Theme.label)
                .lineLimit(1)
            if descriptor.experimental {
                Image(systemName: "flask")
                    .font(.system(size: 9))
                    .foregroundStyle(.orange)
                    .help("Not yet confirmed on this camera")
                    .accessibilityLabel("Experimental")
            }
        }
    }

    private func valueText(step: Double) -> String {
        guard let value = model.number(descriptor.id) else { return "-" }
        let digits = step >= 1 ? 0 : (step >= 0.1 ? 1 : 2)
        return value.formatted(.number.precision(.fractionLength(digits)).grouping(.never))
    }

    private var flagBinding: Binding<Bool> {
        Binding(get: { model.flag(descriptor.id) }, set: { model.set(descriptor.id, to: .bool($0)) })
    }

    private func numberBinding(default minimum: Double) -> Binding<Double> {
        Binding(
            get: { model.number(descriptor.id) ?? minimum },
            set: { model.setNumber(descriptor.id, to: $0) }
        )
    }
}

/// A pop-up menu for a control with a fixed list of options.
struct ChoiceMenu: View {
    @Environment(AppModel.self) private var model
    let descriptor: ControlDescriptor

    var body: some View {
        if case .choice(let options) = descriptor.kind {
            Picker(descriptor.title, selection: selection) {
                ForEach(options) { option in
                    Text(option.title).tag(Optional(option.id))
                }
            }
            .labelsHidden()
            .controlSize(.small)
            // A tinted menu draws its label in the accent colour, which is hard to read in yellow or green.
            .tint(.primary)
            .accessibilityLabel(descriptor.title)
        }
    }

    private var selection: Binding<String?> {
        Binding(
            get: { model.choice(descriptor.id) },
            set: { option in
                guard let option else { return }
                model.set(descriptor.id, to: .choice(option))
            }
        )
    }
}

/// Shows why the camera did not take the last value.
struct ControlIssue: View {
    @Environment(AppModel.self) private var model
    let id: ControlID

    var body: some View {
        if let message = model.failures[id] {
            Label(message, systemImage: "exclamationmark.triangle.fill")
                .font(Theme.caption)
                .foregroundStyle(.red)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}
