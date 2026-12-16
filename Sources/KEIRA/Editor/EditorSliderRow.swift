import SwiftUI

/// Give the slider all remaining width after the same two columns in every
/// inspector section. Indicators live inside the label column so changing a
/// value (and revealing its Reset button) never moves the track.
struct EditorSliderRow: View {
    let label: String
    @Binding var value: Double
    let range: ClosedRange<Double>
    let step: Double?
    let percent: Bool
    let inputRange: ClosedRange<Double>
    let precision: Int
    let linked: Bool
    let reset: (() -> Void)?

    init(_ label: String, value: Binding<Double>, in range: ClosedRange<Double>,
         step: Double? = nil, percent: Bool = false, inputRange: ClosedRange<Double>? = nil,
         precision: Int = 4, linked: Bool = false, reset: (() -> Void)? = nil) {
        self.label = label
        _value = value
        self.range = range
        self.step = step
        self.percent = percent
        self.inputRange = inputRange ?? range
        self.precision = precision
        self.linked = linked
        self.reset = reset
    }

    private var number: Binding<Double> {
        Binding(get: { value }, set: { next in
            guard next.isFinite else { return }
            var bounded = min(inputRange.upperBound, max(inputRange.lowerBound, next))
            if let step {
                bounded = inputRange.lowerBound + ((bounded - inputRange.lowerBound) / step).rounded() * step
            }
            value = min(inputRange.upperBound, max(inputRange.lowerBound, bounded))
        })
    }

    var body: some View {
        HStack(spacing: 6) {
            HStack(spacing: 3) {
                Text(verbatim: label).lineLimit(label.count <= 10 ? 1 : 2).minimumScaleFactor(0.88).help(label)
                if linked {
                    Image(systemName: "link").font(.caption).help("Linked to a property, animation or script.")
                }
                if let reset {
                    Button("Reset", systemImage: "arrow.counterclockwise", action: reset)
                        .labelStyle(.iconOnly).buttonStyle(.borderless).controlSize(.small)
                        .help("Reset \(label)")
                }
            }
            .frame(width: 78, alignment: .leading)

            // Round stepped values in the binding to avoid a native tick for
            // every font size. Hide the Form's automatic slider label column.
            Slider(value: number, in: range)
                .labelsHidden()
                .frame(minWidth: 0, maxWidth: .infinity)
                .accessibilityLabel(label)

            Group {
                if percent {
                    TextField(label, value: number, format: .percent.precision(.fractionLength(0...1)))
                } else {
                    TextField(label, value: number, format: .number.precision(.fractionLength(0...precision)).grouping(.never))
                }
            }
            .labelsHidden().multilineTextAlignment(.trailing).monospacedDigit()
            .frame(width: 58)
        }
        .frame(maxWidth: .infinity)
    }
}
